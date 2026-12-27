import Foundation
import Observation

/// 鳴らし直しを減らすための記憶
struct RenderCache {
    struct Entry { var track: Track; var clip: Clip?; var tempo: [TempoEvent]; var stem: Stem }
    var stems: [UUID: Entry] = [:]
    var voices: [UUID: (clip: Clip, voice: Voice)] = [:]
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
            return try? JSONDecoder().decode(Project.self, from: data)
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
    for t in p.tracks {
        try Task.checkCancellation()
        let clip = p.clips.first { $0.id == t.clip }
        if let clip, t.mode != .song, next.voices[clip.id] == nil {
            if let v = old.voices[clip.id], v.clip == clip { next.voices[clip.id] = v }
            else if let v = try await loadVoice(clip, p) { next.voices[clip.id] = (clip, v) }
        }
        if let e = old.stems[t.id], e.track.sameSound(t), e.clip == clip, e.tempo == p.tempo { next.stems[t.id] = e; continue }
        var song: Stereo?
        if t.mode == .song, let clip, let m = p.media.first(where: { $0.id == clip.media }) {
            song = try await MediaIO.decode(Files.dir(p.id).appendingPathComponent(m.file), from: clip.start, to: clip.end)
        }
        let voice = clip.flatMap { next.voices[$0.id]?.voice }
        next.changed = true
        next.stems[t.id] = .init(track: t, clip: clip, tempo: p.tempo, stem: renderTrack(t, p, voice: voice, song: song))
    }
    return next
}

@MainActor @Observable
final class Editor {
    private(set) var project: Project
    private(set) var busy = false
    private(set) var playing = false
    var selected: UUID?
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

    private func refresh() {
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

    func addMedia(_ url: URL) async {
        busy = true; defer { busy = false }
        do { let m = try await MediaIO.add(url, to: dir); edit { $0.media.append(m) } }
        catch { message = "読み込めませんでした: \(error.localizedDescription)" }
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
