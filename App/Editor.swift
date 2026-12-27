import Foundation
import Observation

/// 鳴らし直しを減らすための記憶
struct RenderCache {
    struct Entry { var track: Track; var clips: [Clip]; var tempo: [TempoEvent]; var overlap: Overlap; var stem: Stem }
    var stems: [UUID: Entry] = [:]
    var voices: [UUID: (clip: Clip, voice: Voice)] = [:]
    var items = ItemCache()
    var changed = false          // 作り直したトラックがあるか
}

enum Files {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("projects")
    }
    static func dir(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }
    static func save(_ p: Project) throws {
        try FileManager.default.createDirectory(at: dir(p.id), withIntermediateDirectories: true)
        try JSONEncoder().encode(p).write(to: dir(p.id).appendingPathComponent("project.json"), options: .atomic)
    }
    static func all() -> [Project] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d in
            guard let data = try? Data(contentsOf: d.appendingPathComponent("project.json")) else { return nil }
            return try? decodeProject(data)
        }.sorted { $0.name < $1.name }
    }
}

func loadVoice(_ c: Clip, _ p: Project) async throws -> Voice? {
    guard let m = p.media.first(where: { $0.id == c.media }) else { return nil }
    let s = try await MediaIO.decode(Files.dir(p.id).appendingPathComponent(m.file), from: c.start, to: c.end)
    return Voice(s.mono, vowelSeconds: c.vowel - c.start, root: c.root)
}

func renderAll(_ p: Project, _ old: RenderCache) async throws -> RenderCache {
    var next = RenderCache()
    next.items = old.items
    next.items.trim()
    for t in p.tracks {
        try Task.checkCancellation()
        let clip = p.clips.first { $0.id == t.clip }
        let used = t.mode == .items ? p.clips.filter { c in t.items.contains { $0.takes.contains { $0.clip == c.id } } } : clip.map { [$0] } ?? []
        if let clip, t.mode != .song, t.mode != .items, next.voices[clip.id] == nil {
            if let v = old.voices[clip.id], v.clip == clip { next.voices[clip.id] = v }
            else if let v = try await loadVoice(clip, p) { next.voices[clip.id] = (clip, v) }
        }
        if let e = old.stems[t.id], e.track.sameSound(t), e.clips == used, e.tempo == p.tempo, t.mode != .items || e.overlap == p.overlap { next.stems[t.id] = e; continue }
        var song: Stereo?
        if t.mode == .song, let clip, let m = p.media.first(where: { $0.id == clip.media }) {
            song = try await MediaIO.decode(Files.dir(p.id).appendingPathComponent(m.file), from: clip.start, to: clip.end)
        }
        let voice = clip.flatMap { next.voices[$0.id]?.voice }
        next.changed = true
        let stem: Stem
        if t.mode == .items {
            stem = try await renderItems(t, p, &next.items) { id, a, b in
                guard let m = p.media.first(where: { $0.id == id }) else { throw AppError("元のファイルがありません") }
                return try await MediaIO.decode(Files.dir(p.id).appendingPathComponent(m.file), from: a, to: b)
            }
        } else { stem = renderTrack(t, p, voice: voice, song: song) }
        next.stems[t.id] = .init(track: t, clips: used, tempo: p.tempo, overlap: p.overlap, stem: stem)
    }
    return next
}

@MainActor @Observable
final class Editor {
    private(set) var project: Project
    private(set) var busy = false
    private(set) var playing = false
    var selected: UUID?
    var picked: Set<UUID> = []              // 選択中のアイテム
    private(set) var peaks: [UUID: [Float]] = [:]
    @ObservationIgnored private var scanning: Set<UUID> = []
    var message: String?
    @ObservationIgnored let player = Player()
    @ObservationIgnored private var cache = RenderCache()
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var lastEdit = Date.distantPast
    private var past: [Project] = []
    private var future: [Project] = []
    /// 再生位置を手で動かしたことを画面に伝える
    private(set) var cursor = 0
    @ObservationIgnored private var loaded: [UUID] = []

    init(_ p: Project) { project = p; selected = p.tracks.first?.id; refresh() }

    var dir: URL { Files.dir(project.id) }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var length: Double { cache.stems.values.map { Double($0.stem.l.count) / sampleRate }.max() ?? 0 }

    /// すべての変更はここを通す。続けざまの変更（つまみ操作など）は1回分の取り消しにまとめる
    func edit(_ change: (inout Project) -> Void) {
        var p = project; change(&p)
        guard p != project else { return }
        if Date().timeIntervalSince(lastEdit) > 0.6 { past.append(project); if past.count > 100 { past.removeFirst() } }
        lastEdit = Date(); future = []; project = p
        refresh()
    }
    func undo() { guard let p = past.popLast() else { return }; future.append(project); project = p; lastEdit = .distantPast; refresh() }
    func redo() { guard let p = future.popLast() else { return }; past.append(project); project = p; lastEdit = .distantPast; refresh() }

    func track(_ id: UUID?) -> Track? { project.tracks.first { $0.id == id } }
    func editTrack(_ id: UUID, _ change: (inout Track) -> Void) {
        edit { p in if let i = p.tracks.firstIndex(where: { $0.id == id }) { change(&p.tracks[i]) } }
    }

    // MARK: アイテム

    var pickedItems: [Item] { project.tracks.flatMap(\.items).filter { picked.contains($0.id) } }

    func editItems(_ ids: Set<UUID>, _ change: (inout Item) -> Void) {
        edit { p in
            for t in p.tracks.indices { for i in p.tracks[t].items.indices where ids.contains(p.tracks[t].items[i].id) { change(&p.tracks[t].items[i]) } }
        }
    }
    func deletePicked() {
        edit { p in for t in p.tracks.indices { p.tracks[t].items.removeAll { picked.contains($0.id) && !$0.lock } } }
        picked = []
    }
    /// 選択範囲の長さだけ後ろにずらして複製する
    func duplicatePicked() {
        let src = pickedItems
        guard let a = src.map(\.beat).min(), let b = src.map({ $0.beat + $0.length }).max() else { return }
        var ids: Set<UUID> = []
        edit { p in
            for t in p.tracks.indices {
                let new = p.tracks[t].items.filter { picked.contains($0.id) }.map { i -> Item in
                    var n = i; n.id = UUID(); n.beat += b - a; ids.insert(n.id); return n
                }
                p.tracks[t].items += new
            }
        }
        picked = ids
    }
    func splitPicked() {
        let at = project.beat(player.seconds); var hit = false
        edit { p in
            for t in p.tracks.indices {
                p.tracks[t].items = p.tracks[t].items.flatMap { i -> [Item] in
                    guard picked.isEmpty ? p.tracks[t].id == selected : picked.contains(i.id), !i.lock, let (a, b) = p.split(i, at: at) else { return [i] }
                    hit = true; return [a, b]
                }
            }
        }
        if !hit { message = "赤い再生位置をアイテムの上に置いてから分割してください" }
    }
    /// 選択中の音声トラック（なければ新しく作る）の再生位置に置く
    func place(clip: Clip? = nil, media: Media? = nil) {
        guard let sec = clip.map({ $0.end - $0.start }) ?? media?.duration, sec > 0 else { return }
        var take = Take(name: clip?.name ?? media?.name ?? "", clip: clip?.id, media: media?.id)
        if clip == nil { take.method = .music }
        let at = project.beat(player.seconds)
        let item = Item(beat: at, length: project.beat(project.seconds(at) + sec) - at, takes: [take])
        edit { p in
            if let i = p.tracks.firstIndex(where: { $0.id == selected && $0.mode == .items }) { p.tracks[i].items.append(item) }
            else {
                var t = Track(name: "音声\(p.tracks.count + 1)", mode: .items)
                t.items = [item]; p.tracks.append(t); selected = t.id
            }
        }
        picked = [item.id]
    }
    /// 全アイテムにフェードを書き込む
    func bakeFades(_ id: UUID) {
        editTrack(id) { t in
            for i in t.items.indices { t.items[i].fadeIn = t.fadeIn; t.items[i].fadeOut = t.fadeOut }
            t.fadeOn = false
        }
    }
    func toItems(_ t: Track, _ o: NoteSplit) {
        let new = itemTracks(from: t, o)
        edit { p in
            guard let i = p.tracks.firstIndex(where: { $0.id == t.id }) else { return }
            p.tracks[i].mute = true                 // 元のMIDIは残して消音する
            p.tracks.insert(contentsOf: new, at: i + 1)
        }
        selected = new.first?.id
        picked = o.clip == nil ? Set(new.flatMap(\.items).map(\.id)) : []
    }
    /// 最大音量が0dBになるようにそろえる
    func normalize(_ ids: Set<UUID>) async {
        busy = true; defer { busy = false }
        let p = project, d = dir
        var gain: [UUID: Double] = [:]
        do {
            for i in p.tracks.flatMap(\.items) where ids.contains(i.id) {
                guard let r = p.region(i.take), let m = p.media.first(where: { $0.id == r.media }) else { continue }
                let from = max(0, min(r.length, i.take.offset))
                let sec = (p.seconds(i.beat + i.length) - p.seconds(i.beat)) * i.take.speed
                let to = i.loop ? r.length : min(r.length, from + sec)
                let a = i.loop ? 0 : from
                let lo = i.take.reverse ? r.length - to : a, hi = i.take.reverse ? r.length - a : to
                let s = try await MediaIO.decode(d.appendingPathComponent(m.file), from: r.start + lo, to: r.start + hi)
                let peak = max(s.l.reduce(0) { max($0, abs($1)) }, (s.r ?? []).reduce(0) { max($0, abs($1)) })
                if peak > 1e-4 { gain[i.id] = -20 * log10(Double(peak)) }
            }
        } catch { message = error.localizedDescription; return }
        editItems(ids) { i in if let g = gain[i.id] { i.take.volume = g } }
    }
    private func scanPeaks() {
        for m in project.media where peaks[m.id] == nil && !scanning.contains(m.id) {
            scanning.insert(m.id)
            let url = dir.appendingPathComponent(m.file)
            Task {
                if let v = try? await Task.detachedValue({ try await MediaIO.peaks(url, duration: m.duration) }) { peaks[m.id] = v }
            }
        }
    }

    private func refresh() {
        scanPeaks()
        player.setGains(project.gains())
        job?.cancel()
        let p = project, old = cache
        job = Task {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
            do { try Files.save(p) } catch { message = "保存できませんでした: \(error.localizedDescription)" }
            busy = true
            do {
                let next = try await Task.detachedValue { try await renderAll(p, old) }
                if Task.isCancelled { return }
                cache = next
                let ids = p.tracks.map(\.id)
                // 音量などだけの変更では再生を途切れさせない
                if next.changed || ids != loaded { player.load(p.tracks.map { next.stems[$0.id]?.stem ?? Stem() }); loaded = ids }
                player.setGains(project.gains())
            } catch is CancellationError { return } catch { message = error.localizedDescription }
            busy = false
        }
    }

    func seek(_ s: Double) { player.seconds = s; cursor += 1 }

    func toggle() {
        if playing { player.stop(); playing = false; return }
        if player.seconds >= length { seek(0) }
        do { try player.play(); playing = true } catch { message = error.localizedDescription }
    }
    func tick() {
        guard playing else { return }
        if player.seconds > length + 0.3 || !player.running { player.stop(); playing = false }
    }
    func close() { player.stop(); playing = false; try? Files.save(project) }

    @discardableResult
    func addMedia(_ url: URL) async -> Media? {
        busy = true; defer { busy = false }
        do { let m = try await MediaIO.add(url, to: dir); edit { $0.media.append(m) }; return m }
        catch { message = "読み込めませんでした: \(error.localizedDescription)"; return nil }
    }

    func export() async -> URL? {
        busy = true; defer { busy = false }
        let p = project, old = cache
        do {
            return try await Task.detachedValue {
                let c = try await renderAll(p, old)
                let m = mixdown(p.tracks.map { c.stems[$0.id]?.stem ?? Stem() }, p.gains())
                guard !m.l.isEmpty else { throw AppError("鳴っているトラックがありません") }
                let safe = p.name.replacingOccurrences(of: "/", with: "-")
                let url = FileManager.default.temporaryDirectory.appendingPathComponent((safe.isEmpty ? "mix" : safe) + ".wav")
                try wavData(m.l, m.r).write(to: url, options: .atomic)
                return url
            }
        } catch { message = error.localizedDescription; return nil }
    }
}

extension Task where Success == Never, Failure == Never {
    /// 画面を止めずに計算し、呼び出し側の取り消しも伝える
    static func detachedValue<T>(_ work: @escaping () async throws -> T) async throws -> T {
        let t = Task<T, Error>.detached(priority: .userInitiated) { try await work() }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }
}
