import SwiftUI
import AVFoundation
import Speech

/// iPhone内の音声認識。言葉ごとの時刻つきで返す
enum Hearing {
    static var available: Bool { if #available(iOS 26, *) { return SpeechTranscriber.isAvailable } else { return false } }

    static func phrases(_ x: [Float], note: @escaping @Sendable (String) -> Void) async throws -> [Phrase] {
        guard #available(iOS 26, *) else { throw AppError("自動の書き起こしにはiOS 26以降が必要です") }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "ja-JP")) else { throw AppError("このiPhoneでは日本語の書き起こしを使えません") }
        let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let r = try await AssetInventory.assetInstallationRequest(supporting: [t]) { note("日本語の認識データをダウンロードしています（初回だけ）"); try await r.downloadAndInstall() }
        note("言葉を聞き取っています")
        // 音をファイルにして渡す
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hear-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try WavWriter(url, frames: x.count)
        try x.withUnsafeBufferPointer { p in var i = 0; while i < p.count { let n = min(65_536, p.count - i); try w.add(p.baseAddress! + i, p.baseAddress! + i, n); i += n } }
        try w.close()
        let file = try AVAudioFile(forReading: url), a = SpeechAnalyzer(modules: [t])
        let collect = Task { () -> [(String, Double, Double)] in
            var out: [(String, Double, Double)] = []
            for try await r in t.results where r.isFinal {
                for run in r.text.runs { if let g = run.audioTimeRange { out.append((String(r.text[run.range].characters), g.start.seconds, g.end.seconds)) } }
            }
            return out
        }
        do {
            if let last = try await a.analyzeSequence(from: file) { try await a.finalizeAndFinish(through: last) } else { await a.cancelAndFinishNow() }
        } catch { collect.cancel(); throw error }
        let words = try await collect.value
        return join(words)
    }
    /// 細かく分かれた結果を、息継ぎまでの短いまとまりにして、読みを付ける
    private static func join(_ words: [(String, Double, Double)]) -> [Phrase] {
        var groups: [(text: String, start: Double, end: Double)] = []
        for (s, a, b) in words where b > a {
            let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            if let l = groups.last, a - l.end < 0.12, b - l.start < 2.5 { groups[groups.count - 1].text += s; groups[groups.count - 1].end = b } else { groups.append((s, a, b)) }
        }
        return groups.compactMap { g in let k = reading(g.text); return k.isEmpty ? nil : Phrase(start: g.start, end: g.end, kana: k) }
    }
    /// 漢字まじりの文を、ひらがなの読みにする
    static func reading(_ s: String) -> String {
        let text = s as CFString, all = CFRange(location: 0, length: CFStringGetLength(text)); var out = ""
        guard let t = CFStringTokenizerCreate(nil, text, all, kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale) else { return s }
        while CFStringTokenizerAdvanceToNextToken(t) != [] {
            let r = CFStringTokenizerGetCurrentTokenRange(t), raw = (s as NSString).substring(with: NSRange(location: r.location, length: r.length))
            // かなだけの語はそのまま使う（助詞の「は」が「わ」になるのは、認識の表記どおりで構わない）
            if raw.unicodeScalars.allSatisfy({ (0x3041...0x30FC).contains($0.value) }) { out += raw.applyingTransform(.hiraganaToKatakana, reverse: true) ?? raw; continue }
            if let l = CFStringTokenizerCopyCurrentTokenAttribute(t, kCFStringTokenizerAttributeLatinTranscription) as? String, let k = l.applyingTransform(.latinToHiragana, reverse: false) { out += k }
        }
        return out.filter { !Mora.split(String($0)).isEmpty || "ーゃゅょぁぃぅぇぉっ".contains($0) }
    }
}

/// 声を1文字ずつに分けて、素材にする
struct KanaSheet: View {
    let editor: Editor
    let media: Media
    let clip: Clip?                 // 切り出した素材から分けるとき
    init(editor: Editor, from m: Material) { self.editor = editor; media = m.media; clip = m.clip }
    private var low: Double { clip?.start ?? 0 }
    private var high: Double { clip?.end ?? media.duration }
    private var title: String { clip?.name ?? media.name }
    @Environment(\.dismiss) private var dismiss
    @State private var from = 0.0
    @State private var length = 30.0
    @State private var clean = false
    @State private var stage = ""
    @State private var working = false
    @State private var phrases: [Phrase] = []
    @State private var typed = ""
    @State private var pieces: [Piece] = []
    @State private var error: String?
    @State private var used: Media?                  // 実際に切り出す音（抽出した声など）
    @State private var sound: [Float] = []           // 48kHz
    @State private var gate = Scribe.Gate()
    @State private var folder = ""
    @AppStorage("kana.library") private var share = false
    struct Piece: Identifiable { var id = UUID(); var p: KanaPiece; var on = true }

    private var end: Double { min(high, from + length) }
    private var groups: [(String, [Int])] {
        let d = Dictionary(grouping: pieces.indices, by: { pieces[$0].p.mora.kana })
        return d.sorted { (pieces[$0.value[0]].p.mora.rank, $0.key) < (pieces[$1.value[0]].p.mora.rank, $1.key) }.map { ($0.key, $0.value) }
    }

    var body: some View {
        NavigationStack {
            Form {
                if working { Section { HStack { ProgressView(); Text(stage) }; Button("中止", role: .destructive) { gate.stop() } } }
                if let error { Section { Text(error).foregroundStyle(.red).font(.callout) } }
                if phrases.isEmpty { setup } else {
                    if !pieces.isEmpty {
                        Section {
                            TextField("フォルダの名前", text: $folder)
                            Toggle("ライブラリにも保存（ほかのプロジェクトでも使う）", isOn: $share)
                        } header: { Text("保存先のフォルダ") }
                    }
                    words; if !pieces.isEmpty { list }
                }
            }
            .disabled(working && phrases.isEmpty && stage.isEmpty)
            .navigationTitle("五十音に切り抜く").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { gate.stop(); editor.hush(); dismiss() } }
                if pieces.contains(where: \.on) { ToolbarItem(placement: .confirmationAction) { Button("\(pieces.filter(\.on).count)個を保存") { save() }.disabled(working) } }
            }
            .interactiveDismissDisabled(working || !pieces.isEmpty)
            .onAppear { if folder.isEmpty { from = low; length = min(60, high - low); folder = "五十音 " + title } }
        }
    }
    @ViewBuilder private var setup: some View {
        Section(title) {
            Knob(title: "始まり（秒）", value: $from, range: low...max(low + 0.1, high - 0.5), format: "%.1f")
            Knob(title: "長さ（秒）", value: $length, range: 0.5...max(1, min(180, high - low)), format: "%.1f")
            if Extract.available { Toggle("先にボーカル抽出をかける（BGMがあるとき）", isOn: $clean) }
        }
        Section {
            Button("自動で書き起こして切り抜く", systemImage: "text.bubble") { start(auto: true) }.disabled(working || !Hearing.available)
            Button("音だけで聞き取って切り抜く", systemImage: "waveform") { start(auto: true, plain: true) }.disabled(working)
        } footer: { Text((Hearing.available ? "書き起こしは、日本語のセリフを言葉として聞き取ります。初回は認識データのダウンロードがあります。" : "書き起こしは、iOS 26以降の対応機種で使えます。") + "「音だけ」は、叫び声や意味のない言葉など、書き起こしで抜ける声向きです。読みは間違いやすいので、あとで直してください。BGMがあると境目がずれやすくなります") }
        Section {
            TextField("例：こんにちは", text: $typed, axis: .vertical).lineLimit(1...4)
            Button("入力した言葉で切り抜く") { start(auto: false) }.disabled(working || Mora.split(Hearing.reading(typed)).isEmpty)
        } header: { Text("言っている言葉がわかっているとき") } footer: { Text("上の範囲でしゃべっている言葉を、そのまま入力します。短く区切るほど正確です") }
    }
    private var words: some View {
        Section {
            ForEach($phrases) { $p in
                HStack {
                    HearButton(editor: editor, key: p.id, size: 26) { play(p.id, p.start, p.end) }
                    TextField("読み", text: $p.kana)
                    Text(String(format: "%.1f秒", from + p.start)).font(.caption2).foregroundStyle(.secondary)
                }
            }.onDelete { phrases.remove(atOffsets: $0) }
            HStack { Button("この読みで分け直す") { again() }; Spacer(); Button("最初から") { phrases = []; pieces = [] } }.buttonStyle(.borderless).disabled(working)
        } header: { Text("聞き取った言葉（ひらがなで直せます）") } footer: { Text("違っている所を直してから分け直すと、境目も正確になります。いらない行は左へ払って消します") }
    }
    private var list: some View {
        Section("切り抜いた音（▶で聞く）") {
            ForEach(groups, id: \.0) { g in
                VStack(alignment: .leading, spacing: 6) {
                    Text(g.0).font(.headline)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(g.1, id: \.self) { i in
                                HStack(spacing: 4) {
                                    Button { pieces[i].on.toggle() } label: { Image(systemName: pieces[i].on ? "checkmark.circle.fill" : "circle") }
                                    HearButton(editor: editor, key: pieces[i].id, size: 26) { play(pieces[i].id, pieces[i].p.start, pieces[i].p.end) }
                                    Text(String(format: "%.0fms", (pieces[i].p.end - pieces[i].p.start) * 1000)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                                .buttonStyle(.borderless).padding(.horizontal, 8).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(pieces[i].on ? 0.14 : 0.05)))
                            }
                        }
                    }
                }
            }
            HStack { Button("全部選ぶ") { for i in pieces.indices { pieces[i].on = true } }; Spacer(); Button("各文字1つだけ") { best() } }.buttonStyle(.borderless)
        }
    }

    private func start(auto: Bool, plain: Bool = false) {
        let g = Scribe.Gate(); gate = g; working = true; error = nil; pieces = []
        Task {
            defer { working = false }
            do {
                var m = media
                if clean {
                    // 同じ動画から抽出済みなら使い回す
                    if let v = editor.project.media.first(where: { ($0.name == "vocal_" + media.name || $0.name == media.name + "（声）") && $0.duration == media.duration }) { m = v }
                    else { stage = "声を取り出しています"; m = try await editor.extract(media) { v in Task { @MainActor in stage = "声を取り出しています \(Int(v * 100))%" }; return g.pass() }[0] }
                }
                used = m; stage = "音を読んでいます"
                let url = editor.dir.appendingPathComponent(m.file), a = from, b = end
                sound = try await Task.detachedValue { try await MediaIO.decode(url, from: a, to: b).mono }
                if auto {
                    let x = sound; var found: [Phrase] = []
                    if !plain { found = try await Hearing.phrases(x) { s in Task { @MainActor in stage = s } } }
                    if !g.pass() { return }
                    // 言葉として聞き取れなければ、音だけで聞き取る
                    if found.isEmpty {
                        stage = "音だけで聞き取っています"; let file = try Self.model
                        found = try await Task.detachedValue { () async throws -> [Phrase] in try sounds(Self.thin(x), by: Sayer(file)) { _ in g.pass() } }
                    }
                    if !g.pass() { return }
                    guard !found.isEmpty else { error = "言葉を聞き取れませんでした。範囲を変えるか、ボーカル抽出を使うか、言葉を入力してください"; return }
                    phrases = found
                } else { phrases = [Phrase(start: 0, end: Double(sound.count) / sampleRate, kana: Hearing.reading(typed))] }
                try await cut()
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
    private static var model: URL { get throws { if let u = Bundle.main.url(forResource: "kana", withExtension: "bin") { return u }; throw AppError("声を分ける部品がありません") } }
    /// 48kHzを16kHzへ。3つの平均で高い音を抑えてから間引く
    private nonisolated static func thin(_ x: [Float]) -> [Float] { (0..<(x.count / 3)).map { (i: Int) -> Float in let s: Float = x[i * 3] + x[i * 3 + 1] + x[i * 3 + 2]; return s / 3 } }
    private func again() {
        gate = Scribe.Gate(); working = true
        Task { defer { working = false }; do { try await cut() } catch is CancellationError {} catch { self.error = error.localizedDescription } }
    }
    private func cut() async throws {
        stage = "1文字ずつに分けています"; error = nil
        let x = sound, p = phrases, g = gate, file = try Self.model
        let out = try await Task.detachedValue { () async throws -> [KanaPiece] in
            try align(Self.thin(x), p, by: Sayer(file)) { v in Task { @MainActor in stage = "1文字ずつに分けています \(Int(v * 100))%" }; return g.pass() }
        }
        pieces = out.filter { $0.end - $0.start > 0.025 && $0.mora.head != "q" }.map { Piece(p: $0) }
        let short = p.count - Set(p.indices.filter { i in out.contains { $0.start >= p[i].start - 0.1 && $0.end <= p[i].end + 0.1 } }).count
        if out.isEmpty { error = "分けられませんでした。範囲が短すぎるか、文字が多すぎます" } else if short > 0 { error = "\(short)行は、長さに対して文字が多すぎるため分けられませんでした" }
    }
    /// 同じ文字のうち、響きが一番その文字らしく、短すぎないものを選ぶ
    private func best() {
        for g in groups { let k = g.1.min { a, b in value(a) < value(b) }; for i in g.1 { pieces[i].on = i == k } }
    }
    private func value(_ i: Int) -> Double { let p = pieces[i].p; return p.score + max(0, 0.12 - (p.end - p.start)) * 60 }
    private func play(_ key: UUID, _ a: Double, _ b: Double) {
        let s = max(0, Int(a * sampleRate)), e = min(sound.count, Int(b * sampleRate))
        if e > s { let x = Array(sound[s..<e]); editor.listen(key) { x } }
    }
    private func save() {
        guard let m = used else { return }
        let picked = pieces.filter(\.on).map(\.p).sorted { ($0.mora.rank, $0.start) < ($1.mora.rank, $1.start) }, x = sound, at = from
        working = true; stage = "音程を調べて保存しています"
        Task {
            defer { working = false }
            let heard = (try? await Task.detachedValue { () async throws -> [(Double?, Vocal)] in
                picked.map { p -> (Double?, Vocal) in
                    let a = max(0, Int(p.start * sampleRate)), b = min(x.count, Int(p.end * sampleRate))
                    let v = max(a, min(b, Int(p.vowel * sampleRate)))
                    let root = b - v > 2400 ? analyze(Array(x[v..<b])).root ?? analyze(Array(x[a..<b])).root : analyze(Array(x[a..<b])).root
                    return (root, weighVoice(Array(x[a..<b]), vowel: Double(v - a) / sampleRate))
                }
            }) ?? []
            let roots = heard.map(\.0)
            let known = roots.compactMap { $0 }.sorted(), middle = known.isEmpty ? 60 : known[known.count / 2]
            let name = folder.trimmingCharacters(in: .whitespaces), home: String? = name.isEmpty ? nil : name; var ids: Set<UUID> = []
            var list: [Clip] = []
            do {
                let p = editor.project; var count: [String: Int] = [:]
                for c in p.clips where c.folder == home { if let k = Mora.split(c.name).first?.kana, c.name.hasPrefix(k) { count[k, default: 0] += 1 } }
                for (i, k) in picked.enumerated() {
                    count[k.mora.kana, default: 0] += 1; let n = count[k.mora.kana]!
                    let s = at + k.start, e = at + k.end
                    var made = Clip(name: n == 1 ? k.mora.kana : "\(k.mora.kana)\(n)", media: m.id, start: s, vowel: min(e - 0.01, at + k.vowel), end: e, root: (i < roots.count ? roots[i] : nil) ?? middle)
                    made.vocal = i < heard.count ? heard[i].1 : nil
                    made.folder = home; ids.insert(made.id); list.append(made)
                }
            }
            // 1文字ずつ、元の動画や音声から独立したファイルにする
            stage = "1文字ずつファイルにしています"; let g = Scribe.Gate(); gate = g
            do {
                let s = try await editor.stand(list) { v in Task { @MainActor in stage = "1文字ずつファイルにしています \(Int(v * 100))%" }; return g.pass() }
                editor.edit { $0.media += s.media; $0.clips += s.clips }
            } catch is CancellationError { return } catch { self.error = "保存できませんでした: \(error.localizedDescription)"; return }
            if share { do { _ = try Shelf.shared.save(ids, from: editor) } catch { editor.message = "ライブラリに保存できませんでした: \(error.localizedDescription)" } }
            editor.hush(); dismiss()
        }
    }
}
