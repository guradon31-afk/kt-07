import SwiftUI
import UniformTypeIdentifiers

/// 耳コピのモデルの置き場所。大きいのでバックアップには含めない
enum EarFiles {
    struct Kind: Identifiable, Equatable { var id: String; var label: String; var layers: Int }
    static let kinds = [Kind(id: "small", label: "small（速い）", layers: 14), Kind(id: "medium", label: "medium（高精度・遅い）", layers: 24)]
    static let page = URL(string: "https://huggingface.co/MuScriptor/muscriptor-small")!
    static let pageMedium = URL(string: "https://huggingface.co/MuScriptor/muscriptor-medium")!
    static var dir: URL { URL.applicationSupportDirectory.appendingPathComponent("nets") }
    static func url(_ k: Kind) -> URL { dir.appendingPathComponent(k.id + ".kn") }
    static func installed() -> [Kind] { kinds.filter { FileManager.default.fileExists(atPath: url($0).path) } }
    static func remove(_ k: Kind) { try? FileManager.default.removeItem(at: url(k)) }

    static func add(_ from: URL) throws -> Kind {
        let ok = from.startAccessingSecurityScopedResource()
        defer { if ok { from.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var place = dir, v = URLResourceValues(); v.isExcludedFromBackup = true
        try? place.setResourceValues(v)
        let tmp = dir.appendingPathComponent("new.part")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try EarNet.importFile(from, tmp)
        let layers = try EarNet(tmp).layers
        guard let k = kinds.first(where: { $0.layers == layers }) else { throw AppError("このiPhoneで使えるのは small と medium だけです") }
        try? FileManager.default.removeItem(at: url(k))
        try FileManager.default.moveItem(at: tmp, to: url(k))
        return k
    }
}

/// 時間のかかる結果なので、プロジェクトに残して次に使えるようにする
struct EarMemo: Codable { var media: UUID; var seconds: Double; var grid: BeatGrid?; var heard: [Heard] }

@MainActor @Observable
final class Scribe {
    var stage = ""
    var done = 0.0
    var found = 0
    var began = Date.now
    var memo: EarMemo?
    var error: String?
    private(set) var running = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private let stop = Flag()

    /// 計算中のスレッドから見る中止の印
    final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var on = false
        var value: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
    }

    func start(_ url: URL, media: UUID, seconds: Double, kind: EarFiles.Kind?, groups: [Int], save: URL) {
        guard !running, let beatURL = Bundle.main.url(forResource: "beat", withExtension: "bin") else { return }
        running = true; error = nil; memo = nil; found = 0; stop.value = false
        UIApplication.shared.isIdleTimerDisabled = true
        let stop = stop
        job = Task {
            defer { running = false; UIApplication.shared.isIdleTimerDisabled = false }
            do {
                enter("拍を調べています")
                let report: @Sendable (Double, Int) -> Void = { v, n in Task { @MainActor in self.done = v; self.found = n } }
                var grid = try await Task.detachedValue { () async throws -> BeatGrid? in
                    let x = try await MediaIO.mono(url, rate: 22_050, seconds: seconds)
                    let c = try beatClues(x, model: beatURL) { report($0, 0); return !stop.value }
                    return BeatGrid(beat: c.beat, down: c.down, seconds: seconds)
                }
                var heard: [Heard] = []
                if let kind {
                    enter("音符を聞き取っています")
                    heard = try await Task.detachedValue {
                        let x = try await MediaIO.mono(url, rate: 16_000, seconds: seconds)
                        let net = try EarNet(EarFiles.url(kind))
                        return try listen(x, net, groups: groups) { v, n in
                            if stop.value { throw CancellationError() }
                            report(v, n)
                        }
                    }
                    grid?.measure(heard)
                }
                let m = EarMemo(media: media, seconds: seconds, grid: grid, heard: heard)
                if kind != nil { try? JSONEncoder().encode(m).write(to: save, options: .atomic) }
                memo = m
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
    func cancel() { stop.value = true; job?.cancel() }
    private func enter(_ s: String) { stage = s; done = 0; began = .now }
    var left: String {
        let t = Date.now.timeIntervalSince(began)
        guard done > 0.03, t > 3 else { return "残り時間を計算中" }
        let s = Int(t / done * (1 - done))
        return s >= 60 ? "残り約\(s / 60)分\(s % 60)秒" : "残り約\(s)秒"
    }
}

struct ListenSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var work = Scribe()
    @State private var media: UUID?
    @State private var short = false
    @State private var kinds = EarFiles.installed()
    @State private var kind = "small"
    @State private var groups: Set<Int> = []
    @State private var pickSong = false
    @State private var pickModel = false
    @State private var adding = false
    @State private var octave = 0
    @State private var shift = 0
    @State private var typed: Double?
    @State private var snap = -1
    @State private var split = true
    @State private var withSong = true
    @State private var made: MidiSong?

    private var songs: [Media] { editor.project.media.filter { !$0.made } }
    private var song: Media? { songs.first { $0.id == media } }
    private var seconds: Double { short ? min(30, song?.duration ?? 0) : song?.duration ?? 0 }
    private func memoURL(_ id: UUID) -> URL { editor.dir.appendingPathComponent("ear-\(id.uuidString).json") }

    var body: some View {
        NavigationStack {
            Form {
                if work.running { progress }
                else if let m = work.memo { result(m) }
                else { source; model; start }
            }
            .navigationTitle("曲を調べる").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { work.cancel(); dismiss() } }
                if work.memo != nil { ToolbarItem(placement: .primaryAction) { Button("やり直す") { work.memo = nil } } }
            }
        }
        .interactiveDismissDisabled(work.running || work.memo != nil || adding)
        // 読み込み画面は1つの画面に1つずつ付ける
        .background(Color.clear.fileImporter(isPresented: $pickSong, allowedContentTypes: [.audio, .movie]) { r in
            if case .success(let u) = r { Task { if let m = await editor.addMedia(u) { media = m.id } } }
        })
        .background(Color.clear.fileImporter(isPresented: $pickModel, allowedContentTypes: [.data]) { r in
            guard case .success(let u) = r else { return }
            adding = true
            Task {
                defer { adding = false }
                do { let k = try await Task.detachedValue { try EarFiles.add(u) }; kinds = EarFiles.installed(); kind = k.id }
                catch { work.error = error.localizedDescription }
            }
        })
        .alert("お知らせ", isPresented: Binding(get: { work.error != nil }, set: { if !$0 { work.error = nil } })) { Button("OK") {} } message: { Text(work.error ?? "") }
        .sheet(isPresented: Binding(get: { made != nil }, set: { if !$0 { made = nil } })) {
            if let made { MidiSheet(editor: editor, song: made, extra: placeSong, done: { dismiss() }) }
        }
        .onAppear { if media == nil { media = songs.first?.id }; if !kinds.contains(where: { $0.id == kind }) { kind = kinds.first?.id ?? "small" } }
        .onDisappear { work.cancel() }
    }

    // MARK: 準備

    private var source: some View {
        Section("曲") {
            if !songs.isEmpty { Picker("曲", selection: $media) { ForEach(songs) { Text($0.name).tag(UUID?.some($0.id)) } } }
            Button("ファイルから選ぶ") { pickSong = true }
            Toggle("最初の30秒だけ試す", isOn: $short)
        }
    }
    private var model: some View {
        Section {
            if adding { HStack { ProgressView(); Text("モデルを取り込んでいます") } }
            else if kinds.isEmpty {
                Text("耳コピには、無料のモデルを1回だけ入れる必要があります").font(.subheadline)
                Link("1. 配布ページを開く（small）", destination: EarFiles.page)
                Text("ログインして利用条件に同意し、「Files」から model.safetensors をダウンロードします").font(.caption).foregroundStyle(.secondary)
                Button("2. ダウンロードしたファイルを選ぶ") { pickModel = true }
            } else {
                Picker("モデル", selection: $kind) { ForEach(kinds) { Text($0.label).tag($0.id) } }
                DisclosureGroup("入っている楽器を指定（\(groups.isEmpty ? "おまかせ" : "\(groups.count)種類")）") {
                    ForEach(Voicing.all) { v in
                        Toggle(v.name, isOn: Binding(get: { groups.contains(v.id) }, set: { if $0 { groups.insert(v.id) } else { groups.remove(v.id) } }))
                    }
                }
                DisclosureGroup("モデルの管理") {
                    if kinds.count < 2 { Link("mediumの配布ページを開く", destination: EarFiles.pageMedium) }
                    Button("モデルのファイルを追加") { pickModel = true }
                    ForEach(kinds) { k in Button("\(k.id) を削除", role: .destructive) { EarFiles.remove(k); kinds = EarFiles.installed(); kind = kinds.first?.id ?? "small" } }
                }
            }
        } header: { Text("耳コピのモデル（MuScriptor）") } footer: {
            Text("モデルは非商用限定です。配布元の条件により、耳コピしてよい権利のある曲だけに使えます。計算はすべてこのiPhoneの中で行い、曲は送信しません")
        }
    }
    private var start: some View {
        Section {
            Button("耳コピする") { run(true) }.disabled(song == nil || kinds.isEmpty || adding)
            Button("BPMと小節頭だけ調べる") { run(false) }.disabled(song == nil || adding)
            if let id = media, FileManager.default.fileExists(atPath: memoURL(id).path) {
                Button("前回の耳コピ結果を使う") {
                    if let d = try? Data(contentsOf: memoURL(id)), let m = try? JSONDecoder().decode(EarMemo.self, from: d) { reset(); work.memo = m } else { work.error = "前回の結果を読めませんでした" }
                }
            }
        }
    }
    private func run(_ notes: Bool) {
        guard let s = song else { return }
        if editor.playing { editor.toggle() }
        reset()
        work.start(editor.dir.appendingPathComponent(s.file), media: s.id, seconds: seconds, kind: notes ? kinds.first { $0.id == kind } : nil,
                   groups: groups.sorted(), save: memoURL(s.id))
    }
    private func reset() { octave = 0; shift = 0; typed = nil; snap = -1 }

    private var progress: some View {
        Section {
            Text(work.stage)
            ProgressView(value: work.done)
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let _ = tl.date
                HStack { Text(work.left); Spacer(); if work.found > 0 { Text("\(work.found)音") } }.font(.caption).foregroundStyle(.secondary)
            }
            Button("中止", role: .destructive) { work.cancel() }
        } footer: { Text("終わるまでこの画面を開いたままにしてください。ほかのアプリに切り替えると止まり、戻ると続きから進みます") }
    }

    // MARK: 結果

    private func grid(_ m: EarMemo) -> BeatGrid {
        var g = m.grid ?? BeatGrid(bpm: editor.project.tempo[0].bpm, first: 0, perBar: 4, seconds: m.seconds)
        if octave > 0 { g.double() }
        if octave < 0 { g.halve() }
        g.nudge(shift)
        if let v = typed {
            let n = BeatGrid(bpm: v, first: g.steady ? g.origin + Double(g.phase) * 60 / g.bpm : g.beats[min(g.phase, g.beats.count - 1)], perBar: g.perBar, seconds: m.seconds)
            let d = g.delay, s = g.division
            g = n; g.delay = d; g.division = s
        }
        return g
    }
    @ViewBuilder private func result(_ m: EarMemo) -> some View {
        let g = grid(m)
        Section {
            if m.grid == nil { Text("拍がはっきりしないため、BPMを決められませんでした。下で入力してください").foregroundStyle(.orange) }
            LabeledContent("BPM") {
                TextField("BPM", value: Binding(get: { g.bpm }, set: { typed = $0 }), format: .number.precision(.fractionLength(0...3)))
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
            HStack {
                Button("半分") { typed = nil; octave = max(-1, octave - 1) }.disabled(octave < 0)
                Spacer()
                Button("倍") { typed = nil; octave = min(1, octave + 1) }.disabled(octave > 0)
            }.buttonStyle(.bordered)
            LabeledContent("拍子", value: "\(g.perBar)拍で1小節")
            Stepper("小節の頭を1拍ずらす", value: $shift, in: -11...11)
            if !g.steady { Text("テンポが揺れる曲なので、小節ごとの変化として取り込みます").font(.caption).foregroundStyle(.secondary) }
        } header: { Text("テンポ") }
        if !m.heard.isEmpty {
            Section("音符") {
                LabeledContent("聞き取った音", value: "\(m.heard.count)音")
                Picker("タイミングをそろえる", selection: $snap) {
                    Text("自動（1拍を\(g.division)つに）").tag(-1); Text("そろえない").tag(0)
                    Text("8分").tag(2); Text("16分").tag(4); Text("32分").tag(8); Text("3連").tag(3); Text("6連").tag(6)
                }
                Toggle("ドラムを種類ごとのトラックに分ける", isOn: $split)
            }
        }
        Section {
            Toggle("元の曲も音声トラックとして置く", isOn: $withSong)
            if m.heard.isEmpty { Button("このテンポをプロジェクトに使う") { apply(g) } }
            else { Button("素材を選んでトラックに追加") { made = score(m.heard, g, snap: snap < 0 ? g.division : snap, splitDrums: split) } }
        } footer: { if !m.heard.isEmpty { Text("聞き間違いは残ります。元の曲と聴き比べながらロールで直してください") } }
    }
    private func apply(_ g: BeatGrid) {
        editor.edit { p in p.setTempo(g.tempo); p.meter = [MeterEvent(beat: 0, num: g.perBar, den: 4)]; placeSong(&p) }
        dismiss()
    }
    private func placeSong(_ p: inout Project) {
        guard withSong, let m = work.memo, let s = p.media.first(where: { $0.id == m.media }) else { return }
        let at = grid(m).position(0)
        var take = Take(name: s.name, clip: nil, media: s.id); take.method = .music
        var t = Track(name: "元の曲", mode: .items)
        t.items = [Item(beat: at, length: p.beat(p.seconds(at) + m.seconds) - at, takes: [take])]
        p.tracks.append(t)
    }
}
