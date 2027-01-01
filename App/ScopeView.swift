import SwiftUI
import UniformTypeIdentifiers

extension Hall {
    /// 波形に使うファイルの音を読む。もう読んであるものは使い回す
    static func open(_ p: Project, _ dir: URL, have: [UUID: Bank] = [:]) async -> [UUID: Bank] {
        var out: [UUID: Bank] = [:]
        for id in p.scoped {
            if let b = have[id] { out[id] = b; continue }
            guard let m = p.media.first(where: { $0.id == id }), m.hasSound else { continue }
            let n = Int(min(m.duration, 1800) * sampleRate) + 1; var x = [Float](repeating: 0, count: n)
            let ok: Void? = try? await MediaIO.read(dir.appendingPathComponent(m.file), from: 0, to: min(m.duration, 1800)) { p, at in
                for i in 0..<(p.count / 2) where at + i >= 0 && at + i < n { x[at + i] = (p[i * 2] + p[i * 2 + 1]) / 2 }
            }
            if ok != nil { out[id] = Bank(Stem(l: x)) }
        }
        return out
    }
}

/// 音声波形の設定
struct ScopeSection: View {
    let editor: Editor
    let id: UUID
    @State private var files = false
    private var o: VisualObject { editor.object(id) ?? VisualObject() }
    private var s: Scope { o.scope ?? Scope() }
    private func change(_ f: (inout Scope) -> Void) { editor.editObject(id) { var s = $0.scope ?? Scope(); f(&s); $0.scope = s } }
    private func bind<T>(_ k: WritableKeyPath<Scope, T>) -> Binding<T> { Binding(get: { s[keyPath: k] }, set: { v in change { $0[keyPath: k] = v } }) }
    private func whole(_ k: WritableKeyPath<Scope, Int>) -> Binding<Double> { Binding(get: { Double(s[keyPath: k]) }, set: { v in change { $0[keyPath: k] = Int(v.rounded()) } }) }
    private var color: Binding<Color> {
        Binding(get: { Color(red: o.color.r, green: o.color.g, blue: o.color.b) }, set: { v in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(v).getRed(&r, green: &g, blue: &b, alpha: &a)
            let c = Paint(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b))); editor.editObject(id) { $0.color = c }
        })
    }
    private var sounds: [Media] { editor.project.media.filter(\.hasSound) }
    var body: some View {
        Section("波形") {
            Picker("種類", selection: Binding(get: { s.preset }, set: { p in if let p { change { $0.use(p) } } })) {
                ForEach(Scope.Preset.allCases) { Text($0.label).tag(Optional($0)) }
                if s.preset == nil { Text("自分で調整").tag(Scope.Preset?.none) }
            }
            ColorPicker("色", selection: color, supportsOpacity: false)
            Knob(title: "音量（倍）", value: bind(\.gain), range: 0...10, format: "%.2f")
            if s.bars { Knob(title: "落ち方のゆっくりさ", value: bind(\.hold), range: 0...1, format: "%.2f") }
            else if s.rows == 0 { Knob(title: "線の太さ", value: bind(\.thick), range: 1...40, format: "%.1f") }
        }
        Section {
            Picker("元にする音", selection: bind(\.source)) { ForEach(Scope.Source.allCases) { Text($0.label).tag($0) } }
            switch s.source {
            case .all: EmptyView()
            case .track:
                Picker("トラック", selection: bind(\.track)) {
                    Text("選んでいません").tag(UUID?.none)
                    ForEach(editor.project.tracks) { Text($0.name).tag(Optional($0.id)) }
                }
            case .file:
                Menu {
                    Button("ファイルから選ぶ", systemImage: "folder") { files = true }
                    ForEach(sounds) { m in Button(m.name) { editor.editObject(id) { $0.media = m.id } } }
                } label: { LabeledContent("ファイル", value: sounds.first { $0.id == o.media }?.name ?? "選んでください") }
                Knob(title: "再生位置（秒）", value: bind(\.shift), range: 0...max(1, sounds.first { $0.id == o.media }?.duration ?? 1), format: "%.2f")
            }
        } header: { Text("音") } footer: {
            Text(s.source == .all ? "ミュートしたトラックの音には反応しません" : s.source == .track ? "ミュートしたトラックでも動きます。声だけ、ドラムだけに反応させるときに使います" : "このファイルの音は鳴らず、波形だけが動きます")
        }
        .background(Color.clear.fileImporter(isPresented: $files, allowedContentTypes: [.audio, .movie]) { r in
            if case .success(let u) = r { Task { if let m = await editor.addMedia(u) { if m.hasSound { editor.editObject(id) { $0.media = m.id } } else { editor.message = "音声が入っていません" } } } }
        })
        Section {
            Picker("形", selection: bind(\.bars)) { Text("波").tag(false); Text("高さごとの棒").tag(true) }.pickerStyle(.segmented)
            Knob(title: "横の区切り（0で一番細かく）", value: whole(\.cols), range: 0...1024, format: "%.0f")
            Knob(title: "縦の区切り（0で一番細かく）", value: whole(\.rows), range: 0...200, format: "%.0f")
            Knob(title: "横のすき間", value: bind(\.gapX), range: 0...0.95, format: "%.2f")
            if s.rows > 0 { Knob(title: "縦のすき間", value: bind(\.gapY), range: 0...0.95, format: "%.2f") }
            if s.bars { Toggle("上下対称にする", isOn: bind(\.mirror)) }
        } header: { Text("細かい調整") } footer: { Text("丸くするには「効果」の「極座標変換」を足します。大きさは「位置」の枠の幅と高さで変わります") }
    }
}
