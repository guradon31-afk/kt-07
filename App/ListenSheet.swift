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
struct EarMemo: Codable { var media: UUID; var seconds: Double; var grid: BeatGrid?; var heard: [Heard]; var item: Item?; var lead: Double? }

/// 途中で止まった耳コピ
struct EarHalf: Codable {
    var media: UUID, kind: String, groups: [Int], seconds: Double, part: EarPart, item: Item?
    var done: Double { min(1, Double(part.next) * 5 / max(1, seconds)) }
    static func url(_ save: URL) -> URL { save.deletingLastPathComponent().appendingPathComponent("half-" + save.lastPathComponent) }
    static func read(_ save: URL) -> EarHalf? { (try? Data(contentsOf: url(save))).flatMap { try? JSONDecoder().decode(EarHalf.self, from: $0) } }
}

/// 耳コピの作業。画面を閉じても、アプリを離れても続ける
@MainActor @Observable
final class Scribe {
    static let shared = Scribe()
    var stage = ""
    var done = 0.0
    var found = 0
    var memo: EarMemo?
    var error: String?
    private(set) var project: UUID?
    private(set) var running = false
    private(set) var job = EarJob.notes
    @ObservationIgnored private var begun: Double?        // 続きから始めたときの、最初の割合
    private(set) var paused = false
    private(set) var stopped: String?       // 最後に止められたときの様子
    @ObservationIgnored private var lost = false
    @ObservationIgnored private var worked = 0.0          // 止まっていた時間を除いた作業時間
    @ObservationIgnored private var tick = Date.now
    @ObservationIgnored private var gate = Gate()
    @ObservationIgnored private var behind: Behind?

    /// 計算中のスレッドから見る、一時停止と中止の印
    final class Gate: @unchecked Sendable {
        private let lock = NSCondition(); private var stopped = false, held = false
        private static let once: Void = Diary.shared.note("計算が画面のスレッドで動いています")
        private static func warn() { _ = once }
        func stop() { lock.withLock { stopped = true; lock.broadcast() } }
        func hold(_ on: Bool) { lock.withLock { held = on; lock.broadcast() } }
        /// 一時停止中はここで待つ。中止なら false
        func pass() -> Bool {
            // 万一画面のスレッドで動いていたら、記録に残す（休ませると画面が固まるので、休まない）
            if Thread.isMainThread { Gate.warn(); return lock.withLock { !stopped } }
            let go = lock.withLock { while held && !stopped { lock.wait() }; return !stopped }
            if go { Pace.shared.rest() }
            return go
        }
    }

    func use(_ m: EarMemo, project: UUID) { guard !running else { return }; memo = m; job = .notes; self.project = project }

    /// kind を渡すと音符を聞き取り、渡さなければ拍とBPMだけを調べる
    func start(_ from: EarSource, kind: EarFiles.Kind?, groups: [Int], save: URL, resume old: EarHalf? = nil) {
        guard !running, let beatURL = Bundle.main.url(forResource: "beat", withExtension: "bin") else { return }
        running = true; paused = false; error = nil; memo = nil; found = 0; done = 0; begun = nil; project = from.project.id; stopped = nil; lost = false; job = kind == nil ? .tempo : .notes
        let gate = Gate(); self.gate = gate
        if !Behind.available { UIApplication.shared.isIdleTimerDisabled = true }
        if kind != nil { hand() }
        let media = from.item.take.media ?? from.item.id, seconds = from.seconds, item = from.item, lead = from.lead
        Task {
            var note = "中止しました", ok = false
            do {
                worked = 0; enter(kind == nil ? "拍を調べています" : "曲を読み込んでいます")
                let report: @Sendable (Double, Int) -> Void = { v, n in Task { @MainActor in self.move(gate, v, n) } }
                var m = EarMemo(media: media, seconds: seconds, grid: nil, heard: [], item: item, lead: lead)
                if let kind {
                    m.heard = try await Task.detachedValue {
                        let x = try await from.mono(16_000)
                        if !gate.pass() { throw CancellationError() }
                        let net = try EarNet(EarFiles.url(kind)), half = EarHalf.url(save)
                        return try listen(x, net, groups: groups, from: old?.part, save: { p in
                            // 途中で止められたり、アプリごと消されたりしても、ここから続けられる
                            try? JSONEncoder().encode(EarHalf(media: media, kind: kind.id, groups: groups, seconds: seconds, part: p, item: item)).write(to: half, options: .atomic)
                        }) { v, n in
                            if !gate.pass() { throw CancellationError() }
                            report(v, n)
                        }
                    }
                    try? JSONEncoder().encode(m).write(to: save, options: .atomic); try? FileManager.default.removeItem(at: EarHalf.url(save))
                    note = "\(m.heard.count)音を聞き取りました"
                } else {
                    m.grid = try await Task.detachedValue { () async throws -> BeatGrid? in
                        let x = try await from.mono(22_050)
                        let c = try beatClues(x, model: beatURL) { report($0, 0); return gate.pass() }
                        return BeatGrid(beat: c.beat, down: c.down, seconds: seconds)
                    }
                    note = "BPMを調べました"
                }
                memo = m; ok = true
            } catch is CancellationError {} catch { self.error = error.localizedDescription; note = "失敗しました" }
            running = false; paused = false; UIApplication.shared.isIdleTimerDisabled = false
            behind?.finish(ok, note); behind = nil
        }
    }
    func cancel() { gate.stop() }
    /// 裏での続行を止められたら、途中までの結果を捨てずに待つ。開いている間に止められたときは、そのまま続ける
    private func hand() { behind = Behind("耳コピ") { [weak self] in
        guard let self, self.running else { return }
        self.stopped = Behind.report(self.done)
        if Front.active { self.lost = true } else { self.paused = true; self.gate.hold(true) }
    } }
    /// アプリに戻ったら自動で続ける
    func returned() { Quiet.shared.run(); if paused { resume() } else if running, lost { hand() }; lost = false }
    func resume() { guard paused else { return }; paused = false; tick = .now; hand(); gate.hold(false) }

    private func enter(_ s: String) { stage = s; tick = .now }
    private func move(_ g: Gate, _ v: Double, _ n: Int) {
        guard running, g === gate else { return }
        let now = Date.now; worked += min(30, now.timeIntervalSince(tick)); tick = now       // 眠っていた時間は数えない
        if Int(v * 10) != Int(done * 10) { Diary.shared.note("\(stage) \(Int(v * 100))%\(Front.active ? "" : "（裏）")") }
        if begun == nil { begun = v }
        done = v; found = n; behind?.update(v, "\(Int(v * 100))%・\(n)音")
    }
    var left: String {
        let v = done - (begun ?? 0)
        guard v > 0.02, worked > 3 else { return "残り時間を計算中" }
        let s = Int(worked / v * (1 - done))
        return s >= 60 ? "残り約\(s / 60)分\(s % 60)秒" : "残り約\(s)秒"
    }
}

struct ListenSheet: View {
    let editor: Editor
    var job = EarJob.notes
    @State var item: UUID?
    @Environment(\.dismiss) private var dismiss
    private let work = Scribe.shared
    @State private var short = false
    @State private var inRange = false
    @State private var align = true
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
    @State private var made: MidiSong?

    private var shown: EarJob { work.running || work.memo != nil ? work.job : job }
    /// トラックに置いてある音声。長いものから
    private var sounds: [Item] {
        let p = editor.project
        func len(_ i: Item) -> Double { p.seconds(i.beat + i.length) - p.seconds(i.beat) }
        let all = p.tracks.flatMap(\.items).filter { !$0.isEmpty && $0.sung == nil && len($0) >= 1 }.sorted { len($0) > len($1) }
        let top = Array(all.prefix(40)); return top + all.dropFirst(40).filter { $0.id == item }
    }
    private func label(_ i: Item) -> String {
        let p = editor.project, s = p.seconds(i.beat), n = p.seconds(i.beat + i.length) - s, t = p.tracks.first { $0.items.contains { $0.id == i.id } }?.name ?? ""
        return "\(t)：\(i.take.name)（\(Int(s) / 60):\(String(format: "%02d", Int(s) % 60))から\(Int(n.rounded()))秒）"
    }
    /// 調べる音。範囲や「最初の30秒だけ」で短くしたもの
    private var target: EarSource? {
        let p = editor.project
        guard var i = editor.item(item) else { return nil }
        let start = p.seconds(i.beat)
        if inRange, let r = editor.range, let q = p.pieces(i, at: [r.lowerBound, r.upperBound]).first(where: { $0.beat >= r.lowerBound - 1e-6 && $0.beat + $0.length <= r.upperBound + 1e-6 }) { i = q }
        let at = p.seconds(i.beat); if short { i.length = min(i.length, p.beat(at + 30) - i.beat) }
        i.id = item!
        return EarSource(project: p, item: i, dir: editor.dir, lead: at - start)
    }
    private func whole(_ t: EarSource) -> Bool { !short && !(inRange && editor.range != nil) }
    /// 結果の保存先。前の版で曲のファイルごとに残した結果も、そのまま使える
    private func memoURL(_ t: EarSource) -> URL {
        let own = editor.dir.appendingPathComponent("ear-\(t.item.id.uuidString)\(whole(t) ? "" : "-part").json"), fm = FileManager.default
        if whole(t), !fm.fileExists(atPath: own.path), !fm.fileExists(atPath: EarHalf.url(own).path), let m = t.item.take.media, t.item.take.offset == 0, t.plain != nil {
            let old = editor.dir.appendingPathComponent("ear-\(m.uuidString).json")
            if fm.fileExists(atPath: old.path) || fm.fileExists(atPath: EarHalf.url(old).path) { return old }
        }
        return own
    }

    var body: some View {
        NavigationStack {
            Form {
                if work.running { progress }
                else if let m = work.memo, work.project == editor.project.id { result(m) }
                else { source; if job == .notes { model }; start }
            }
            .navigationTitle(shown == .notes ? "耳コピ" : "BPMを測る").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() } }
                if !work.running, work.memo != nil { ToolbarItem(placement: .primaryAction) { Button("やり直す") { work.memo = nil } } }
            }
        }
        .interactiveDismissDisabled(adding)
        // 読み込み画面は1つの画面に1つずつ付ける
        .background(Color.clear.fileImporter(isPresented: $pickSong, allowedContentTypes: [.audio, .movie]) { r in
            if case .success(let u) = r { Task { if let m = await editor.addMedia(u) { item = editor.placeSong(m) } } }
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
            if let made { MidiSheet(editor: editor, song: made, tempo: false, done: { work.memo = nil; dismiss() }) }
        }
        .onAppear { if !work.running, work.memo != nil, work.job != job { work.memo = nil }; if !sounds.contains(where: { $0.id == item }) { item = sounds.first?.id }; if !kinds.contains(where: { $0.id == kind }) { kind = kinds.first?.id ?? "small" } }
    }

    // MARK: 準備

    private var source: some View {
        let list = sounds, placed = Set(editor.project.tracks.flatMap(\.items).compactMap(\.take.media)), loose = editor.project.media.filter { $0.hasSound && !placed.contains($0.id) }
        return Section {
            if list.isEmpty { Text("トラックに音声がありません。下から曲を選ぶと、トラックに置いてから調べます").font(.callout).foregroundStyle(.secondary) }
            else { Picker("トラックの音声", selection: $item) { ForEach(list) { i in Text(label(i)).tag(UUID?.some(i.id)) } } }
            if editor.range != nil, !list.isEmpty { Toggle("目盛りで選んだ範囲だけ", isOn: $inRange) }
            if !list.isEmpty { Toggle("最初の30秒だけ試す", isOn: $short) }
            if !loose.isEmpty { Menu("読み込み済みの曲をトラックに置く") { ForEach(loose) { m in Button(m.name) { item = editor.placeSong(m) } } } }
            Button("ファイルから選んでトラックに置く") { pickSong = true }
        } header: { Text("調べる音") } footer: { if job == .notes { Text("速さや音程を変えてある音声は、変えたあとの音を聞き取ります。伴奏だけ、歌だけにしたいときは、先にボーカル抽出で分けたものを置いてください") } }
    }
    private var model: some View {
        Section {
            if adding { HStack { ProgressView(); Text("モデルを取り込んでいます") } }
            else if kinds.isEmpty {
                Text("耳コピには、無料のモデルを1回だけ入れる必要があります").font(.subheadline)
                Link("1. 配布ページを開く（small）", destination: EarFiles.page)
                Text("①ログインする ②最初のページにある条件の枠で「Agree and access repository」を押す ③「Files」から model.safetensors をダウンロードする").font(.caption).foregroundStyle(.secondary)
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
    @ViewBuilder private var start: some View {
        if job == .tempo {
            Section { Button("BPMを測る") { if let t = target { run(t, nil) } }.disabled(target == nil) } footer: { Text("BPMと小節の頭を調べます。測ったあとで、プロジェクトのテンポに使えます") }
        } else {
            Section {
                QuietToggle()
                if let t = target {
                    let url = memoURL(t), half = EarHalf.read(url).flatMap { h in h.item == nil || t.matches(h.item, h.seconds) ? h : nil }
                    if let h = half, let k = kinds.first(where: { $0.id == h.kind }) { Button("続きから耳コピする（\(Int(h.done * 100))%まで済み）") { run(t, k, h) }.disabled(adding) }
                    Button(half == nil ? "耳コピする" : "最初から耳コピする") { if let k = kinds.first(where: { $0.id == kind }) { run(t, k) } }.disabled(kinds.isEmpty || adding)
                    if FileManager.default.fileExists(atPath: url.path) {
                        Button("前回の耳コピ結果を使う") {
                            if let d = try? Data(contentsOf: url), var m = try? JSONDecoder().decode(EarMemo.self, from: d) { if m.item == nil { m.item = t.item }; reset(); work.use(m, project: editor.project.id) } else { work.error = "前回の結果を読めませんでした" }
                        }
                    }
                }
            }
        }
    }
    private func run(_ t: EarSource, _ k: EarFiles.Kind?, _ half: EarHalf? = nil) {
        if Filmer.shared.running { work.error = "動画の書き出しが終わってから試してください"; return }
        if editor.playing { editor.toggle() }
        reset()
        work.start(t, kind: k, groups: half?.groups ?? groups.sorted(), save: memoURL(t), resume: half)
    }
    private func reset() { octave = 0; shift = 0; typed = nil; snap = -1 }

    private var progress: some View {
        Section {
            if work.project != editor.project.id { Text("別のプロジェクトの曲を処理しています").foregroundStyle(.orange) }
            Text(work.paused ? "一時停止中" : work.stage)
            ProgressView(value: work.done)
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let _ = tl.date
                HStack { Text(work.paused ? "ここまでの結果は残っています" : work.left); Spacer(); if work.found > 0 { Text("\(work.found)音") } }.font(.caption).foregroundStyle(.secondary)
            }
            if let s = work.stopped { Text(s).font(.caption).foregroundStyle(.orange) }
            if work.paused { Button("続きから再開") { work.resume() } }
            Button("中止", role: .destructive) { work.cancel() }
        } footer: { Text(Behind.available ? "この画面を閉じて編集したり、ほかのアプリを使ったりしても続きます。裏ではゆっくり進みます。途中で止まっても、5秒分ごとに保存しているので続きから再開できます" : "画面を閉じても続きますが、ほかのアプリに切り替えると止まり、戻ると続きから進みます") }
    }

    // MARK: 結果

    /// 調べた音の先頭が、今タイムラインの何秒にあるか
    private func origin(_ m: EarMemo) -> Double { let i = editor.item(m.item?.id) ?? m.item; return (i.map { editor.project.seconds($0.beat) } ?? 0) + (m.lead ?? 0) }

    @ViewBuilder private func result(_ m: EarMemo) -> some View { if work.job == .notes { notes(m) } else { tempo(m) } }

    // 耳コピ：プロジェクトのテンポはそのままで、聞こえた場所に音符を置く
    @ViewBuilder private func notes(_ m: EarMemo) -> some View {
        let p = editor.project, at = origin(m)
        var g = BeatGrid(p, start: at, seconds: m.seconds)
        let fits = g.measure(m.heard), cut = snap < 0 ? (fits ? g.division : 0) : snap
        Section {
            LabeledContent("聞き取った音", value: "\(m.heard.count)音")
            Picker("タイミングをそろえる", selection: $snap) {
                Text(fits ? "自動（1拍を\(g.division)つに）" : "自動（そろえない）").tag(-1); Text("そろえない").tag(0)
                Text("8分").tag(2); Text("16分").tag(4); Text("32分").tag(8); Text("3連").tag(3); Text("6連").tag(6)
            }
            Toggle("ドラムを種類ごとのトラックに分ける", isOn: $split)
            if !fits { Text("今のテンポ（BPM \(p.tempo[0].bpm.formatted(.number.precision(.fractionLength(0...2))))）の拍と、曲の拍が合っていないようです。このままでも聞こえた位置に置けますが、先に「BPMを測る」でテンポを合わせておくと、小節の線にそろいます").font(.caption).foregroundStyle(.orange) }
        } header: { Text("音符") }
        Section {
            Button("音色や素材を選んでトラックに追加") { made = score(m.heard, delay: cut > 0 ? g.delay : 0, snap: cut, splitDrums: split, tempo: p.tempo, meter: p.meter) { p.beat(max(0, at + $0)) } }.disabled(m.heard.isEmpty)
        } footer: { Text("調べた音声と同じ位置に音符が並びます。聞き間違いは残るので、元の曲と聴き比べながらロールで直してください") }
    }

    // BPM測定
    private func grid(_ m: EarMemo) -> BeatGrid {
        var g = m.grid ?? BeatGrid(bpm: editor.project.tempo[0].bpm, first: 0, perBar: 4, seconds: m.seconds)
        if octave > 0 { g.double() }
        if octave < 0 { g.halve() }
        g.nudge(shift)
        if let v = typed {
            let first = g.steady ? g.origin + Double(g.phase) * 60 / g.bpm : g.beats[min(g.phase, g.beats.count - 1)]
            g = BeatGrid(bpm: v, first: first, perBar: g.perBar, seconds: m.seconds)
        }
        return g
    }
    @ViewBuilder private func tempo(_ m: EarMemo) -> some View {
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
        Section {
            Toggle("曲を小節の頭にそろえて置き直す", isOn: $align)
            Button("このテンポをプロジェクトに使う") { apply(m, g) }
        } footer: { Text("ほかの音声は「アイテムの時間基準」の設定に従って動きます。MIDIは新しいテンポに合わせて鳴ります") }
    }
    private func apply(_ m: EarMemo, _ g: BeatGrid) {
        editor.edit { p in
            var spot: (Int, Int)?
            for t in p.tracks.indices { if let i = p.tracks[t].items.firstIndex(where: { $0.id == m.item?.id }) { spot = (t, i) } }
            let old = spot.map { p.tracks[$0.0].items[$0.1] }, len = old.map { p.seconds($0.beat + $0.length) - p.seconds($0.beat) } ?? 0
            p.setTempo(g.tempo); p.meter = [MeterEvent(beat: 0, num: g.perBar, den: 4)]
            guard align, let (t, i) = spot, var n = old else { return }
            // 調べた部分より前がはみ出すなら、小節ごと後ろへ送る
            let lead = m.lead ?? 0; var at = g.position(0)
            while p.seconds(at) < lead - 1e-6 { at += Double(g.perBar) }
            n.beat = p.beat(p.seconds(at) - lead); n.length = p.beat(p.seconds(n.beat) + len) - n.beat
            p.tracks[t].items[i] = n
        }
        work.memo = nil; dismiss()
    }
}
