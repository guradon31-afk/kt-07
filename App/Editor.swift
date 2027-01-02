import Foundation
import Observation

/// 鳴らし直しを減らすための記憶
struct RenderCache {
    struct Entry { var track: Track; var clips: [Clip]; var tempo: [TempoEvent]; var overlap: Overlap; var stem: Bank; var notes: [SentNote] = []; var from: [Source] = []; var stamp = UUID() }
    /// 受け取った音がどれで、どの大きさだったか
    struct Source: Equatable { var stamp: UUID; var l: Float; var r: Float }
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

func renderAll(_ p: Project, _ old: RenderCache, keep: (UUID, RenderCache.Entry) -> Void = { _, _ in }) async throws -> RenderCache {
    var next = RenderCache()
    next.items = old.items
    for t in p.renderOrder {
        try Task.checkCancellation()
        if MediaIO.freeMemory < 300 { next.items = ItemCache() }     // 残りが少なければ作業用の音を捨てる
        let clip = t.mode == .synth ? nil : p.clips.first { $0.id == t.clip }
        let used = t.mode == .items ? p.clips.filter { c in t.items.contains { $0.takes.contains { $0.clip == c.id } } } : clip.map { [$0] } ?? []
        if let clip, t.mode != .song, t.mode != .items, next.voices[clip.id] == nil {
            if let v = old.voices[clip.id], v.clip == clip { next.voices[clip.id] = v }
            else if let v = try await loadVoice(clip, p) { next.voices[clip.id] = (clip, v) }
        }
        // ほかのトラックから送られてきた音符と音。送り元は先に出来ている
        var feed = Feed(), from: [RenderCache.Source] = []
        if t.fx.kero.on, t.fx.kero.toMidi { feed.notes = p.notes(to: t.id) }
        for s in p.sources(t.id) { if let e = next.stems[s.from] { feed.sounds.append((e.stem, s.l, s.r)); from.append(.init(stamp: e.stamp, l: s.l, r: s.r)) } }
        if let e = old.stems[t.id], e.notes == feed.notes, e.from == from, e.track.sameSound(t), e.clips == used, e.tempo == p.tempo, t.mode != .items || e.overlap == p.overlap { next.stems[t.id] = e; continue }
        var song: Stereo?
        if t.mode == .song, let clip, let m = p.media.first(where: { $0.id == clip.media }) {
            song = try await MediaIO.decode(Files.dir(p.id).appendingPathComponent(m.file), from: clip.start, to: clip.end)
        }
        let voice = clip.flatMap { next.voices[$0.id]?.voice }
        next.changed = true
        let stem: Stem
        if t.mode == .items {
            stem = try await renderItems(t, p, &next.items, feed: feed) { id, a, b in
                guard let m = p.media.first(where: { $0.id == id }) else { throw AppError("元のファイルがありません") }
                return try await MediaIO.decode(Files.dir(p.id).appendingPathComponent(m.file), from: a, to: b)
            }
        } else { stem = renderTrack(t, p, voice: voice, song: song, feed: feed) }
        let e = RenderCache.Entry(track: t, clips: used, tempo: p.tempo, overlap: p.overlap, stem: Bank(stem), notes: feed.notes, from: from)
        next.stems[t.id] = e; keep(t.id, e)
    }
    return next
}

@MainActor @Observable
final class Editor {
    private(set) var project: Project
    var busy = false
    private(set) var playing = false
    var selected: UUID?
    var picked: Set<UUID> = []              // 選択中のアイテム
    private(set) var range: ClosedRange<Double>?        // 時間範囲（拍）
    private(set) var looping = false
    private(set) var peaks: [UUID: [Float]] = [:]
    @ObservationIgnored private var scanning: Set<UUID> = []
    @ObservationIgnored private var scan = false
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
    @ObservationIgnored var hearing: Task<Void, Never>?       // 試し聞き
    var sounding: UUID?                      // 今試し聞きしているもの
    var soundFrom: Date?
    @ObservationIgnored var soundFor = 1.0

    init(_ p: Project) { var p = p; p.dropUnused(); p.link(from: nil); project = p; selected = p.tracks.first?.id; sweep(); refresh() }

    var dir: URL { Files.dir(project.id) }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var length: Double {
        let sound = cache.stems.values.map { Double($0.stem.count) / sampleRate }.max() ?? 0
        let film = project.objects.map { $0.beat + $0.length }.max() ?? 0
        return max(sound, project.seconds(film))
    }

    /// すべての変更はここを通す。続けざまの変更（つまみ操作など）は1回分の取り消しにまとめる
    func edit(_ change: (inout Project) -> Void) {
        var p = project; change(&p)
        guard p != project else { return }
        p.link(from: project); p.tidySends()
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

    // MARK: 素材の保存

    /// 加工があれば音を作って素材にする。元の範囲と加工の内容も残すので、何度でもやり直せる
    func saveClip(_ c: Clip) async -> Bool {
        var c = c, own: [Media] = []
        c.vocal = nil                           // 範囲が変わるので、強さは測り直す
        // 使う範囲だけの新しいファイルにする
        busy = true
        do { let s = try await stand([c]); c = s.clips[0]; own = s.media; busy = false } catch { busy = false; message = "切り出せませんでした: \(error.localizedDescription)"; return false }
        if let e = c.edit?.fitted(start: c.start, end: c.end), !e.isPlain {
            guard let m = own.first ?? project.media.first(where: { $0.id == c.media }) else { message = "元のファイルがありません"; return false }
            busy = true; defer { busy = false }
            let from = dir.appendingPathComponent(m.file), file = "made-\(UUID().uuidString).wav", to = dir.appendingPathComponent(file), raw = c
            do {
                let (count, center) = try await Task.detachedValue { () async throws -> (Int, Double?) in
                    let s = try await MediaIO.decode(from, from: raw.start, to: raw.end), t = detectPitch(s.mono), f = e.heard(t)
                    let y = render(e, s, Voice(s.mono, vowelSeconds: 0, root: raw.root, pitch: f))
                    let w = try WavWriter(to, frames: y.l.count)
                    try y.l.withUnsafeBufferPointer { l in try (y.r ?? y.l).withUnsafeBufferPointer { r in
                        if let a = l.baseAddress, let b = r.baseAddress { try w.add(a, b, l.count) }
                    } }
                    try w.close()
                    return (y.l.count, root(e, f.f0))
                }
                let made = Media(name: c.name, file: file, duration: Double(count) / sampleRate, hasVideo: false, made: true)
                c.raw = RawClip(media: c.media, start: c.start, vowel: c.vowel, end: c.end, root: c.root)
                c.edit = e; c.media = made.id
                c.vowel = min(made.duration - 0.01, max(0, e.toOutput(raw.vowel - raw.start)))
                c.start = 0; c.end = made.duration; c.root = center ?? c.root
                edit { $0.media += own + [made]; put(c, &$0) }
                return true
            } catch { message = "加工した音を作れませんでした: \(error.localizedDescription)"; return false }
        }
        c.edit = nil; c.raw = nil
        edit { $0.media += own; put(c, &$0) }
        return true
    }
    /// 音程を調べずに保存されていた素材を、まとめて検出する
    func hearClips(_ ids: [UUID]) async {
        busy = true; defer { busy = false }
        var found: [UUID: ClipAnalysis] = [:]
        for c in project.clips where ids.contains(c.id) {
            guard let m = project.media.first(where: { $0.id == c.media }) else { continue }
            let url = dir.appendingPathComponent(m.file), a = c.start, b = min(c.end, c.start + 30)
            if let r = try? await Task.detachedValue({ analyze(try await MediaIO.decode(url, from: a, to: b).mono) }), r.root != nil { found[c.id] = r }
        }
        edit { p in
            for i in p.clips.indices {
                guard let a = found[p.clips[i].id], let root = a.root else { continue }
                var c = p.clips[i]; c.root = root; c.vocal = nil
                c.vowel = min(c.end - 0.01, c.start + a.vowel)
                p.replaceClip(c)
            }
        }
        message = found.count == ids.count ? "\(found.count)個の音程を検出しました" : "\(found.count)個の音程を検出しました。残りの\(ids.count - found.count)個は、はっきりした音程がありませんでした"
    }
    private func put(_ c: Clip, _ p: inout Project) {
        p.replaceClip(c)
        // もう使っていない加工済みの音を一覧から外す（ファイルは次に開いたとき消す）
        p.dropUnused()
    }
    /// 取り消し履歴が空のとき（開いた直後）だけ、使われていない加工済みファイルを消す
    private func sweep() {
        let used = Set(project.media.map(\.file))
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasPrefix("made-") && !used.contains(f) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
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
    /// 選択中のピッチを同じだけ上下する（互いの音程差は保つ）
    func pitchPicked(_ d: Double) { editItems(picked) { if !$0.lock { $0.take.pitch = max(-60, min(60, $0.take.pitch + d)) } } }
    /// 選択中の音の鳴り始めを、素材の中で同じだけずらす
    func slipPicked(_ sec: Double) { let p = project; editItems(picked) { if !$0.lock { $0 = p.slipped($0, by: sec) } } }
    /// 選択中の音を全部、素材の同じ位置から鳴らす
    func alignPicked(_ offset: Double) { editItems(picked) { if !$0.lock { $0.take.offset = offset } } }
    func restorePicked(wholeFile: Bool) {
        let p = project
        editItems(picked) { if !$0.lock { $0 = p.restored($0, wholeFile: wholeFile) } }
    }
    func resetSpeedPicked() {
        let p = project
        editItems(picked) { i in
            guard !i.lock, i.take.rate != 1 else { return }
            let sec = (p.seconds(i.beat + i.length) - p.seconds(i.beat)) * i.take.rate
            i.length = p.beat(p.seconds(i.beat) + sec) - i.beat
            i.take.rate = 1
        }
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
    /// 選んだ音声をコピーする。選んでいなければ、選択中のトラックの範囲の中
    func copyPicked(cut: Bool = false) {
        let ids = picked
        guard let c = project.copied(ids, track: selected, range: range) else { message = "コピーしたい音声を選ぶか、目盛りをなぞって範囲を決めてください"; return }
        ClipBoard.shared.hold(c, dir)
        // 続けて貼るとき、同じ段に入るようにする
        if let t = c.rows.first?.from { selected = t }
        if cut { if ids.isEmpty { carve(.erase) } else { deletePicked() } }
        message = nil
    }
    /// 赤い線の位置に貼り付け、線を貼ったものの終わりへ進める
    func paste() {
        guard let c = ClipBoard.shared.item, let from = ClipBoard.shared.dir else { return }
        do {
            let have = Set(project.media.map(\.id))
            for m in c.media where !have.contains(m.id) {
                let to = dir.appendingPathComponent(m.file)
                if !FileManager.default.fileExists(atPath: to.path) { try FileManager.default.copyItem(at: from.appendingPathComponent(m.file), to: to) }
            }
        } catch { message = "コピー元のファイルが見つかりません。もう一度コピーしてください"; return }
        let at = project.beat(player.seconds); var new: Set<UUID> = []
        edit { new = $0.paste(c, at: at, selected: selected) }
        picked = new
        if let t = project.tracks.first(where: { $0.items.contains { new.contains($0.id) } }) { selected = t.id }
        if !playing { seek(project.seconds(at + c.length)) }
    }
    /// 操作の対象。選択がなければ、選択中トラックのアイテム
    private func targets(_ p: Project) -> Set<UUID> {
        picked.isEmpty ? Set((track(selected)?.items ?? []).map(\.id)) : picked
    }
    /// 時間範囲があればその両端で、なければ再生位置で分ける
    func splitPicked() {
        let at = range.map { [$0.lowerBound, $0.upperBound] } ?? [project.beat(player.seconds)]
        if picked.isEmpty, let t = track(selected), t.sings {
            var hit = false; edit { hit = $0.splitNotes(t.id, at: at) }
            if !hit { message = "赤い線か範囲の端を、音符の上に置いてください" }
            return
        }
        slice(at) { _ in true }
    }
    /// 時間範囲の外側を消す
    func cropPicked() {
        guard let r = range else { message = "先に上の目盛りを横になぞって範囲を決めてください"; return }
        slice([r.lowerBound, r.upperBound]) { $0.beat >= r.lowerBound - 1e-6 && $0.beat + $0.length <= r.upperBound + 1e-6 }
    }
    /// 範囲をその場で切り抜く。音声を選んでいればそれだけ、なければ選択中のトラック（MIDIも）
    func carve(_ how: Carve) {
        guard let r = range else { message = "先に上の目盛りを横になぞって範囲を決めてください"; return }
        let only: Set<UUID>? = picked.isEmpty ? nil : picked
        let ids = only == nil ? [selected].compactMap { $0 } : project.tracks.filter { $0.items.contains { picked.contains($0.id) } }.map(\.id)
        var hit = false, made: [UUID] = []
        edit { p in for t in ids { let x = p.carve(t, r, how, only: only); hit = hit || x.hit; if let m = x.made { made.append(m) } } }
        if !hit { message = "範囲の中に、切り抜くものがありません。トラックか音声を選んでください"; return }
        let left = Set(project.tracks.flatMap(\.items).map(\.id)); picked = made.isEmpty ? picked.intersection(left) : Set(project.tracks.filter { made.contains($0.id) }.flatMap(\.items).map(\.id))
        if let m = made.first { selected = m }
    }
    /// 選んだ音声（範囲があればその部分）を、画面を開かずに素材にする
    func quickClips() async {
        let ids = targets(project), list = project.tracks.flatMap(\.items).filter { ids.contains($0.id) && !$0.isEmpty }.sorted { $0.beat < $1.beat }
        var new: [Clip] = [], long = false
        for i in list {
            let a = max(i.beat, range?.lowerBound ?? i.beat), b = min(i.beat + i.length, range?.upperBound ?? .infinity)
            guard b > a, let s = project.sourceRange(i, a, b) else { continue }
            if s.end - s.start > 30 { long = true; continue }
            new.append(Clip(name: "素材\(project.clips.count + new.count + 1)", media: s.media, start: s.start, vowel: s.start, end: s.end))
        }
        guard !new.isEmpty else { message = long ? "30秒を超える所は素材にできません。目盛りをなぞって範囲を決めてください" : "素材にしたい音声を選ぶか、範囲を決めてください"; return }
        busy = true
        do { let s = try await stand(new); new = s.clips; edit { $0.media += s.media; $0.clips += s.clips } } catch { busy = false; message = "切り出せませんでした: \(error.localizedDescription)"; return }
        await hearClips(new.map(\.id))
        message = "\(new.count)個を「素材」に加えました"
    }
    /// 選んだ音声、なければ選択中のトラックの音符の端から端までを範囲にする
    func rangeFromPicked() {
        let i = pickedItems, n = track(selected)?.notes ?? []
        let a = i.isEmpty ? n.map(\.beat).min() : i.map(\.beat).min(), b = i.isEmpty ? n.map { $0.beat + $0.length }.max() : i.map { $0.beat + $0.length }.max()
        guard let a, let b, b > a else { message = "音声か、MIDIのトラックを選んでください"; return }
        setRange(a...b)
    }
    /// まだプロジェクトに入れていない、切り出しのもとになる音
    @ObservationIgnored var loose: [Media] = []
    /// 置いてある音声を、セリフや五十音に切り出すための材料にする。範囲があれば、重なる所だけ
    func material(lines: Bool) async -> Material? {
        let all = project.tracks.flatMap(\.items).filter { targets(project).contains($0.id) && !$0.isEmpty }.sorted { $0.beat < $1.beat }, r = range
        let hit = r.map { r in all.filter { $0.beat < r.upperBound - 1e-6 && $0.beat + $0.length > r.lowerBound + 1e-6 } } ?? all
        guard let whole = hit.first else { message = "切り出したい音声をタップで選んでください"; return nil }
        if hit.count > 1 { message = "切り出す音声は、1つだけ選んでください"; return nil }
        var i = whole
        if let r { i = project.pieces(whole, at: [r.lowerBound, r.upperBound]).first { $0.beat >= r.lowerBound - 1e-6 && $0.beat + $0.length <= r.upperBound + 1e-6 } ?? whole }
        if playing { toggle() }
        let src = EarSource(project: project, item: i, dir: dir), sec = src.seconds, k = i.take
        var name = k.name
        if name.isEmpty, let c = project.clips.first(where: { $0.id == k.clip }) { name = c.name }
        if name.isEmpty, let m = project.media.first(where: { $0.id == k.media }) { name = m.name }
        if name.isEmpty { name = "音声" }
        guard sec > 0.1 else { message = "短すぎて切り出せません"; return nil }
        if let p = src.plain, let g = project.region(k), let m = project.media.first(where: { $0.id == g.media }) {
            return Material(media: m, clip: Clip(name: name, media: m.id, start: p.from, vowel: p.from, end: min(m.duration, p.from + sec)), lines: lines)
        }
        // 速さや音程を変えてあるものは、聞こえるとおりの音を作ってから切り出す
        guard sec <= 600 else { message = "速さや音程を変えた音声は、10分までです。上の目盛りをなぞって範囲を決めてください"; return nil }
        busy = true; defer { busy = false }
        let file = "made-\(UUID().uuidString).wav", to = dir.appendingPathComponent(file)
        do {
            let n = try await Task.detachedValue { () async throws -> Double in let s = try await src.wave(); return try saveSound(Stereo(l: s.l, r: s.r), to) }
            let m = Media(name: name, file: file, duration: n, hasVideo: false, made: true); loose.append(m)
            return Material(media: m, lines: lines)
        } catch { message = "音声を読み込めませんでした: \(error.localizedDescription)"; return nil }
    }
    @discardableResult
    func newTrack(audio: Bool) -> UUID {
        let n = project.tracks.count + 1, t = audio ? Track(name: "音声\(n)", mode: .items) : Track(name: "MIDI \(n)", mode: .synth)
        edit { p in if let i = p.tracks.firstIndex(where: { $0.id == selected }) { p.tracks.insert(t, at: i + 1) } else { p.tracks.append(t) } }
        selected = t.id; picked = []; return t.id
    }
    func duplicateTrack(_ id: UUID) { var n: UUID?; edit { n = $0.duplicateTrack(id) }; if let n { selected = n; picked = [] } }
    /// ファイルを、曲の頭から新しい音声トラックに置く
    func placeSong(_ m: Media) -> UUID {
        var k = Take(name: m.name, media: m.id); k.method = .peak
        let i = Item(beat: 0, length: project.beat(m.duration), takes: [k]); var t = Track(name: m.name, mode: .items); t.items = [i]
        edit { $0.tracks.append(t) }; selected = t.id; picked = [i.id]; return i.id
    }
    private func slice(_ at: [Double], keep: (Item) -> Bool) {
        let ids = targets(project); var hit = false, inside: Set<UUID> = []
        let r = range
        edit { p in
            for t in p.tracks.indices {
                p.tracks[t].items = p.tracks[t].items.flatMap { i -> [Item] in
                    guard ids.contains(i.id), !i.lock else { return [i] }
                    let parts = p.pieces(i, at: at)
                    if parts.count == 1 { return parts }        // 線がかかっていないものは触らない
                    hit = true
                    let left = parts.filter(keep)
                    for x in left where r.map({ x.beat >= $0.lowerBound - 1e-6 && x.beat < $0.upperBound - 1e-6 }) ?? (x.id != i.id) { inside.insert(x.id) }
                    return left
                }
            }
        }
        if hit { picked = inside } else { message = "アイテムを選び、赤い線か範囲をその上に置いてください" }
    }
    /// 配置画面の音から、素材の切り出しを始める
    func clipFromItem() -> Clip? {
        let now = project.beat(player.seconds), a = range?.lowerBound ?? now, b = range?.upperBound ?? now
        let all = project.tracks.flatMap(\.items).filter { targets(project).contains($0.id) && !$0.isEmpty }.sorted { $0.beat < $1.beat }
        guard let i = all.first(where: { $0.beat < max(b, a + 1e-6) && $0.beat + $0.length > a }) ?? (picked.isEmpty ? nil : all.first) else {
            message = "切り出したい音声をタップで選んでください"; return nil
        }
        var from = i.beat, to = i.beat + i.length
        if let r = range, r.lowerBound < to, r.upperBound > from { from = max(from, r.lowerBound); to = min(to, r.upperBound) }
        else if project.seconds(to) - project.seconds(from) > 5 {
            // 長い音声は、再生位置から1秒を初めの候補にする
            if now > from, now < to { from = now }
            to = min(to, project.beat(project.seconds(from) + 1))
        }
        guard let s = project.sourceRange(i, from, to) else { message = "この位置には音がありません"; return nil }
        return Clip(name: "素材\(project.clips.count + 1)", media: s.media, start: s.start, vowel: s.start, end: s.end)
    }

    // MARK: レイヤーに置く映像

    func object(_ id: UUID?) -> VisualObject? { project.objects.first { $0.id == id } }
    func editObject(_ id: UUID, _ change: (inout VisualObject) -> Void) {
        edit { p in
            guard let i = p.objects.firstIndex(where: { $0.id == id }) else { return }
            let old = p.objects[i].caption; change(&p.objects[i])
            // 文字の中身や書体が変わったら、中心をそのままに枠を合わせ直す
            if p.objects[i].kind == .text, p.objects[i].caption != old { Drawing.wrap(&p.objects[i], p.video) }
        }
    }
    /// 再生位置で、その項目の状態を変える。キーがなければ作る
    func pose(_ id: UUID, _ part: Part, _ change: (inout Pose) -> Void = { _ in }) {
        let now = project.beat(player.seconds)
        edit { p in
            guard let i = p.objects.firstIndex(where: { $0.id == id }) else { return }
            let o = p.objects[i], k = p.objects[i].addKey(max(0, min(o.length, now - o.beat)), part)
            change(&p.objects[i].keys[k].pose)
        }
    }
    /// 項目の、キーから次のキーまでの動き方。k は項目の中での番号、nil なら全部
    func ease(_ id: UUID, _ part: Part, _ k: Int?, _ e: Ease) {
        editObject(id) { o in
            for (n, i) in o.keys.indices.filter({ o.keys[$0].part == part }).enumerated() where k == nil || n == k { o.keys[i].ease = e; o.keys[i].from = 0; o.keys[i].to = 1 }
        }
    }
    func item(_ id: UUID?) -> Item? { project.tracks.lazy.flatMap(\.items).first { $0.id == id } }

    /// 再生位置の空いているレイヤーに置く
    func put(_ o: VisualObject, seconds sec: Double) -> UUID {
        var o = o; let at = player.seconds
        o.beat = project.beat(at); o.length = project.beat(at + sec) - o.beat; o.layer = project.freeLayer(o.beat, o.beat + o.length)
        edit { $0.objects.append(o) }
        return o.id
    }
    /// 赤い線から最後まで、音に合わせて動く波形を置く
    func putWave() -> UUID {
        var o = VisualObject(name: "音声波形", kind: .wave); o.scope = Scope(); o.video.flip = .none
        o.video.w = 0.8; o.video.h = 0.3; o.video.x = 0.1; o.video.y = 0.35
        return put(o, seconds: max(3, length - player.seconds))
    }
    func putModel(_ m: Media) -> UUID {
        var o = VisualObject(name: m.name, kind: .model, media: m.id); let s = project.video, n = 0.6 * Double(min(s.width, s.height))
        o.statue = Statue(); o.video.fill = false; o.video.flip = .none
        o.video.w = n / Double(s.width); o.video.h = n / Double(s.height); o.video.x = (1 - o.video.w) / 2; o.video.y = (1 - o.video.h) / 2
        return put(o, seconds: 3)
    }
    /// 3Dモデルを読み込んで置く
    func addModels(_ urls: [URL]) async -> UUID? {
        busy = true; defer { busy = false }
        do {
            let to = dir, got = try await Task.detachedValue { try Sculpt.add(urls, to: to) }
            edit { $0.media += got.media }; var id: UUID?; for m in got.media { id = putModel(m) }
            if let n = got.note { message = n }
            return id
        } catch { message = "読み込めませんでした: \(error.localizedDescription)"; return nil }
    }
    func put(_ m: Media) async -> UUID {
        if m.solid { return putModel(m) }
        var o = VisualObject(name: m.name, kind: m.still ? .image : .movie, media: m.id)
        if let z = await MediaIO.size(dir.appendingPathComponent(m.file), still: m.still) { o.fit(z.width, z.height, project.video) }
        o.video.fill = false; o.video.flip = .none
        return put(o, seconds: m.still ? 3 : m.duration)
    }

    /// 範囲があればその間、なければ赤い線から最後まで、手前の全部をまとめるグループを置く
    func putGroup() -> UUID {
        let p = project, now = p.beat(player.seconds), last = p.objects.map { $0.beat + $0.length }.max() ?? 0
        let a = range?.lowerBound ?? now, b = range?.upperBound ?? max(last, p.beat(player.seconds + 3))
        var id = UUID()
        edit { id = $0.addGroup(a, b) }
        return id
    }
    func putCamera() -> UUID {
        let p = project, now = p.beat(player.seconds), last = p.objects.map { $0.beat + $0.length }.max() ?? 0
        let a = range?.lowerBound ?? now, b = range?.upperBound ?? max(last, p.beat(player.seconds + 3))
        var id = UUID()
        edit { id = $0.addCamera(a, b) }
        return id
    }
    /// 赤い線に一番近い映像の切れ目に、場面の切り替えを置く
    func putCross(_ k: Cross.Kind) -> UUID {
        let p = project, now = p.beat(player.seconds), at = p.seam(now, within: 1.5) ?? now, t = p.seconds(at), half = k.half
        var o = VisualObject(name: k.label, kind: .cross); o.cross.kind = k
        o.beat = p.beat(max(0, t - half)); o.length = p.beat(t + half) - o.beat; o.cross.cut = t < half ? max(0.05, t / (t + half)) : 0.5
        // 今ある映像より手前に置く
        let end = o.beat + o.length, under = p.objects.filter { $0.beat < end && $0.beat + $0.length > o.beat }.map(\.layer).max() ?? 0
        o.layer = min(100, under + 1)
        edit { $0.objects.append(o) }
        return o.id
    }
    func snapCross(_ id: UUID) {
        let p = project; guard let o = object(id) else { return }
        let a = p.seconds(o.beat), n = p.seconds(o.beat + o.length) - a, now = a + n * o.cross.cut
        guard let at = p.seam(p.beat(now), within: 5) else { message = "近くに映像の切れ目がありません"; return }
        let s = max(0, p.seconds(at) - n * o.cross.cut)
        editObject(id) { $0.beat = p.beat(s); $0.length = p.beat(s + n) - $0.beat }
    }

    // MARK: 時間範囲とループ

    /// 範囲の始まりか終わりを、赤い線に合わせる
    func markRange(start: Bool) {
        let b = project.beat(player.seconds), last = max(project.beat(length), b + 1)
        if start {
            var to: Double = last
            if let r = range, r.upperBound > b + 0.05 { to = r.upperBound }
            setRange(b...max(b + 0.05, to))
        } else {
            var a: Double = 0
            if let r = range, r.lowerBound < b - 0.05 { a = r.lowerBound }
            guard b > a + 0.05 else { message = "赤い線を、始まりより後ろに動かしてください"; return }; setRange(a...b) }
    }
    var rangeText: String { range.map { String(format: "%.1f〜%.1f秒", project.seconds($0.lowerBound), project.seconds($0.upperBound)) } ?? "" }

    func setRange(_ r: ClosedRange<Double>?) { range = r; if r == nil { looping = false }; updateLoop() }
    func toggleLoop() {
        guard range != nil else { message = "先に「配置」の目盛りを横になぞって範囲を決めてください"; return }
        looping.toggle(); updateLoop()
    }
    private var loopSeconds: ClosedRange<Double>? {
        guard looping, let r = range else { return nil }
        return project.seconds(r.lowerBound)...project.seconds(r.upperBound)
    }
    private func updateLoop() { player.setLoop(loopSeconds) }

    func moveTrack(_ id: UUID, _ by: Int) {
        edit { p in
            guard let i = p.tracks.firstIndex(where: { $0.id == id }), p.tracks.indices.contains(i + by) else { return }
            p.tracks.swapAt(i, i + by)
        }
    }
    /// トラックを、今の並びの gap 番目のすき間へ移す
    func dropTrack(_ id: UUID, gap: Int) { edit { $0.dropTrack(id, gap: gap) } }

    /// 選択中の音声トラック（なければ新しく作る）の再生位置に置く
    func place(clip: Clip? = nil, media: Media? = nil) {
        guard let sec = clip.map({ $0.end - $0.start }) ?? media?.duration, sec > 0 else { return }
        var take = Take(name: clip?.name ?? media?.name ?? "", clip: clip?.id, media: media?.id)
        if clip == nil { take.method = .peak }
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
        let new = itemTracks(from: t, o, in: project)
        edit { p in
            guard let i = p.tracks.firstIndex(where: { $0.id == t.id }) else { return }
            p.tracks[i].mute = true                 // 元のMIDIは残して消音する
            p.tracks.insert(contentsOf: new, at: i + 1)
        }
        selected = new.first?.id
        picked = o.clip == nil ? Set(new.flatMap(\.items).map(\.id)) : []
    }
    /// ハモリのトラックを、元のトラックのすぐ下に作る
    func addHarmony(_ t: Track, _ plan: HarmonyPlan) {
        let new = project.harmonies(t, plan)
        guard !new.isEmpty else { message = "調を推定できませんでした。調を選んでからもう一度試してください"; return }
        edit { p in if let i = p.tracks.firstIndex(where: { $0.id == t.id }) { p.tracks.insert(contentsOf: new, at: i + 1) } }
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
        // 素材が何百個あっても詰まらないように、1つずつ読む
        guard !scan else { return }
        scan = true
        Task {
            while let m = project.media.first(where: { !$0.still && !$0.silent && peaks[$0.id] == nil && !scanning.contains($0.id) }) {
                scanning.insert(m.id); let url = dir.appendingPathComponent(m.file)
                if let v = try? await Task.detachedValue({ try await MediaIO.peaks(url, duration: m.duration) }) { peaks[m.id] = v }
            }
            scan = false
        }
    }

    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var sounded: Project?         // 最後に音を作り始めたときの内容
    @ObservationIgnored private let kept = Kept()
    @ObservationIgnored private var lastLoad = Date.distantPast
    private(set) var proxies = 0                              // 軽い映像ができるたびに増える
    private(set) var proxying = false

    private func refresh() {
        scanPeaks()
        updateLoop()
        if project.tracks.map(\.id) == loaded { player.setGains(project.gains(), master: project.masterGain, fx: project.masterFX) }
        let p = project
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            do { try Files.save(p) } catch { message = "保存できませんでした: \(error.localizedDescription)" }
        }
        // 映像だけの変更では、進行中の音の計算を邪魔しない
        let sound = p.soundOnly
        if sound == sounded { return }
        sounded = sound
        job?.cancel()
        let kept = kept
        job = Task {
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
            busy = true
            cache.stems.merge(kept.take()) { $1 }
            let old = cache
            do {
                let next = try await Task.detachedValue { try await renderAll(p, old) { id, e in
                    kept.put(id, e)
                    Task { @MainActor in self.early(p) }
                } }
                if Task.isCancelled { return }
                cache = next; _ = kept.take()
                let ids = p.tracks.map(\.id)
                // 音量などだけの変更では再生を途切れさせない
                if next.changed || ids != loaded { load(ids) }
                player.setGains(project.gains(), master: project.masterGain, fx: project.masterFX)
            } catch is CancellationError { return } catch { message = error.localizedDescription; sounded = nil }
            busy = false
        }
    }
    private func load(_ ids: [UUID]) { player.load(ids.map { cache.stems[$0]?.stem ?? Bank(Stem()) }); loaded = ids; lastLoad = Date(); player.prefetch() }
    var stems: RenderCache { cache }
    @ObservationIgnored private var tapes: [UUID: Bank] = [:]
    @ObservationIgnored private var taping = false
    /// 波形の絵に使う、今の音
    var hall: Hall {
        var h = Hasher(); for t in project.tracks { h.combine(cache.stems[t.id]?.stamp) }; h.combine(Set(tapes.keys))
        return Hall(project, cache.stems.mapValues(\.stem), files: tapes, stamp: h.finalize())
    }
    /// 波形に使うファイルを読んでおく
    func openTapes() {
        guard !taping, Set(tapes.keys) != project.scoped else { return }
        taping = true; let p = project, d = dir, have = tapes
        Task {
            let got = (try? await Task.detachedValue { await Hall.open(p, d, have: have) }) ?? have
            tapes = got; taping = false
            if project.scoped != p.scoped { openTapes() }
        }
    }
    /// 今の再生位置の手前で鳴っていた、そのトラックの音（左右を混ぜたもの）
    func heard(_ id: UUID, _ n: Int) -> [Float] {
        var l = [Float](repeating: 0, count: n), r = l
        guard let b = cache.stems[id]?.stem else { return l }
        let end = Int(player.seconds * sampleRate), from = max(0, end - n)
        l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { c in _ = b.mix(a.baseAddress!, c.baseAddress!, at: from, frames: n, 0.5, 0.5) } }
        for i in l.indices { l[i] += r[i] }
        return l
    }
    /// 全部できるのを待たずに、できたトラックから鳴らせるようにする
    private func early(_ p: Project) {
        guard busy, !playing || loaded.isEmpty, Date().timeIntervalSince(lastLoad) > 0.7, p.tracks.map(\.id) == project.tracks.map(\.id) else { return }
        let new = kept.take()
        guard !new.isEmpty else { return }
        cache.stems.merge(new) { $1 }
        load(p.tracks.map(\.id))
        player.setGains(project.gains(), master: project.masterGain, fx: project.masterFX)
    }

    /// プレビュー用の軽い映像を、足りない分だけ順に作る
    func makeProxies() {
        guard !proxying, !Filmer.shared.running, let m = project.media.first(where: { $0.hasVideo && $0.clear != true && !($0.made && $0.duration < 5) && !Proxy.ready($0.id, dir) && !failed.contains($0.id) }) else { return }
        proxying = true; let d = dir
        Task {
            do { try await Task.detachedValue { try await Proxy.make(m, d) }; proxies += 1 } catch { failed.insert(m.id) }
            proxying = false
            makeProxies()
        }
    }
    @ObservationIgnored private var failed: Set<UUID> = []

    func seek(_ s: Double) { player.seconds = s; cursor += 1; player.prefetch() }

    func toggle() {
        if playing { player.stop(); playing = false; return }
        if let r = loopSeconds { if !r.contains(player.seconds) || player.seconds >= r.upperBound - 0.01 { seek(r.lowerBound) } }
        else if player.seconds >= length { seek(0) }
        do { try player.play(); playing = true } catch { message = error.localizedDescription }
    }
    func tick() {
        guard playing else { return }
        player.prefetch()
        if (loopSeconds == nil && player.seconds > length + 0.3) || !player.running { player.stop(); playing = false }
    }
    /// iOSからメモリ不足の知らせが来たら、作り直せるものと古い取り消し履歴を捨てる
    func lowMemory() {
        cache.items = ItemCache(); cache.voices = [:]
        if past.count > 10 { past.removeFirst(past.count - 10) }
    }
    func close() { hearing?.cancel(); player.stop(); playing = false; try? Files.save(project) }

    @discardableResult
    func addMedia(_ url: URL) async -> Media? {
        busy = true; defer { busy = false }
        do { let m = try await MediaIO.add(url, to: dir); edit { $0.media.append(m) }; return m }
        catch { message = "読み込めませんでした: \(error.localizedDescription)"; return nil }
    }

    /// range（拍）を渡すとその間だけ、only を渡すとその音声だけを書き出す
    func export(range: ClosedRange<Double>? = nil, only: Set<UUID>? = nil) async -> URL? {
        busy = true; defer { busy = false }
        let p = only.map { project.only($0) } ?? project, old = cache
        let part = range.map { (r: ClosedRange<Double>) -> Range<Int> in let a = Int((project.seconds(r.lowerBound) * sampleRate).rounded()); return a..<max(a + 1, Int((project.seconds(r.upperBound) * sampleRate).rounded())) }
        do {
            return try await Task.detachedValue {
                let c = try await renderAll(p, old)
                let banks = p.tracks.map { c.stems[$0.id]?.stem ?? Bank(Stem()) }, gains = p.gains()
                let frames = zip(banks, gains).filter { $0.1.0 > 0 || $0.1.1 > 0 }.map { $0.0.count }.max() ?? 0
                guard frames > 0 else { throw AppError("鳴っているトラックがありません") }
                let safe = p.name.replacingOccurrences(of: "/", with: "-") + (part.map { String(format: "_%.1f-%.1f秒", Double($0.lowerBound) / sampleRate, Double($0.upperBound) / sampleRate) } ?? "")
                let url = FileManager.default.temporaryDirectory.appendingPathComponent((safe.isEmpty ? "mix" : safe) + ".wav")
                let out = try WavWriter(url, frames: part?.count ?? frames)
                try mixdown(banks, gains, master: p.masterGain, fx: p.masterFX, range: part) { l, r, n in try Task.checkCancellation(); try out.add(l, r, n) }
                try out.close()
                return url
            }
        } catch { message = error.localizedDescription; return nil }
    }
}

/// コピーした音声の置き場所。プロジェクトを開き直しても残る（アプリを終えると消える）
@MainActor @Observable final class ClipBoard {
    static let shared = ClipBoard()
    private(set) var item: Copied?
    @ObservationIgnored private(set) var dir: URL?
    func hold(_ c: Copied, _ d: URL) { item = c; dir = d }
}
