import SwiftUI

/// トラックの行き先と、受け取っているもの
struct SendSheet: View {
    let editor: Editor
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var loop = false
    private func bind<T>(_ s: Send, _ k: WritableKeyPath<Send, T>) -> Binding<T> {
        Binding(get: { (editor.track(id)?.sends.first { $0.id == s.id } ?? s)[keyPath: k] }, set: { v in
            editor.editTrack(id) { t in if let i = t.sends.firstIndex(where: { $0.id == s.id }) { t.sends[i][keyPath: k] = v } }
        })
    }
    private func name(_ x: UUID) -> String { editor.track(x)?.name ?? "なし" }
    var body: some View {
        let p = editor.project, t = editor.track(id) ?? Track(name: ""), free = p.tracks.filter { o in o.id != id && !t.sends.contains { $0.to == o.id } }
        NavigationStack {
            Form {
                Section {
                    Toggle("マスターへ出す", isOn: editor.bind(id, \.toMaster, true))
                } footer: { Text("オフにすると直接は鳴らず、下の送り先を通った音だけが聞こえます") }
                ForEach(t.sends) { s in row(s, t) }
                Section {
                    Menu("送り先を追加", systemImage: "plus") {
                        ForEach(free) { o in Button(o.name) { add(o) } }
                    }.disabled(free.isEmpty)
                } footer: { if free.isEmpty { Text("ほかのトラックがありません。先に送り先のトラックを作ってください") } }
                received(p)
            }
            .navigationTitle("\(t.name)のセンド").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完了") { dismiss() } }
            .alert("そこへは送れません", isPresented: $loop) { Button("OK") {} } message: { Text("音の行き先が輪になってしまいます") }
        }
    }
    private func add(_ o: Track) {
        let t = editor.track(id), notes = t?.sings == true && t?.notes.isEmpty == false
        // 音符のあるトラックは音符を、音声のトラックは音を送るのを初めの形にする
        let loops = !editor.project.canSend(id, o.id)
        if !notes, loops { loop = true; return }
        editor.editTrack(id) { $0.sends.append(Send(to: o.id, midi: notes, audio: !notes)) }
    }
    private func row(_ s: Send, _ t: Track) -> some View {
        Section {
            if t.sings {
                Toggle("音符（MIDI）を送る", isOn: bind(s, \.midi))
                if s.midi {
                    Stepper("移調：\(s.transpose)半音", value: bind(s, \.transpose), in: -48...48)
                    Stepper("オクターブ：\(s.transpose / 12)", onIncrement: { shift(s, 12) }, onDecrement: { shift(s, -12) })
                    if let o = editor.track(s.to), !(o.fx.kero.on && o.fx.kero.toMidi) {
                        Button("送り先の「ピッチ補正」をオンにする") { editor.editTrack(s.to) { $0.fx.kero.on = true; $0.fx.kero.toMidi = true } }
                    }
                }
            }
            Toggle("音を送る", isOn: Binding(get: { s.audio }, set: { v in
                if v, !editor.project.canSend(id, s.to) { loop = true; return }
                bind(s, \.audio).wrappedValue = v
            }))
            if s.audio {
                Knob(title: "送る音量（dB）", value: bind(s, \.volume), range: -60...12)
                Knob(title: "パン", value: bind(s, \.pan), range: -1...1, format: "%.2f")
                Picker("取り出す所", selection: bind(s, \.pre)) { Text("フェーダーの後").tag(false); Text("フェーダーの前").tag(true) }
            }
            Toggle("一時的に止める", isOn: bind(s, \.mute))
            Button("このセンドを削除", role: .destructive) { editor.editTrack(id) { $0.sends.removeAll { $0.id == s.id } } }
        } header: { Text("→ \(name(s.to))") } footer: {
            if s.midi { Text("音符は、このトラックをミュートしていても届きます。このトラック自体の音がいらないときは、ミュートしてください") }
        }
    }
    private func shift(_ s: Send, _ d: Int) { let b = bind(s, \.transpose); b.wrappedValue = max(-48, min(48, b.wrappedValue + d)) }
    @ViewBuilder private func received(_ p: Project) -> some View {
        let from = p.tracks.filter { $0.sends.contains { $0.to == id } }
        if !from.isEmpty {
            Section("受け取っているもの") {
                ForEach(from) { t in
                    let s = t.sends.filter { $0.to == id }, m = s.contains { $0.midi && !$0.mute }, a = s.contains { $0.audio && !$0.mute }
                    LabeledContent(t.name, value: m && a ? "音符と音" : m ? "音符" : a ? "音" : "停止中")
                }
            }
        }
    }
}

/// 音程の自動補正
struct KeroSection: View {
    @Binding var k: Kero
    var editor: Editor?
    var track: UUID?
    @State private var root = 0
    private static let names = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    var body: some View {
        Section {
            Toggle("使う", isOn: $k.on)
            if k.on {
                if let editor, let track { source(editor, track) }
                Toggle("音階に合わせる（Scale）", isOn: $k.toScale)
                if k.toScale { keys }
                Knob(title: "TuneSpeed 合わせる速さ", value: $k.speed, range: 0...100, format: "%.0f")
                Knob(title: "Nuance 揺れも平らにする", value: $k.nuance, range: 0...100, format: "%.0f")
                Knob(title: "Amount 補正の量", value: $k.amount, range: 0...100, format: "%.0f")
                HStack {
                    Button("ケロケロ") { k.speed = 100; k.nuance = 100; k.amount = 100 }; Button("自然") { k.speed = 75; k.nuance = 30; k.amount = 100 }; Button("控えめ") { k.speed = 60; k.nuance = 0; k.amount = 70 }
                }.buttonStyle(.bordered)
                DisclosureGroup("Tone1") { tone($k.tone1) }
                DisclosureGroup("Tone2（重ねる声）") { tone($k.tone2) }
                DisclosureGroup("原音・全体") {
                    Knob(title: "Bypass 原音の量（%）", value: $k.bypass, range: 0...100, format: "%.0f")
                    Knob(title: "原音のパン", value: $k.bypassPan, range: -1...1, format: "%.2f")
                    Knob(title: "MasterVol 全体の音量（dB）", value: $k.master, range: -24...12)
                    Knob(title: "Calib 基準の高さ（Hz）", value: $k.calib, range: 430...450)
                }
                Button("ピッチ補正を初期値に戻す") { k = Kero(on: true) }
            }
        } header: { Text("ピッチ補正（KeroVee型）") } footer: {
            if k.on { Text("声が1つだけの音に使います。和音や伴奏の入った音では、うまく合いません") }
        }
    }
    @ViewBuilder private func source(_ editor: Editor, _ track: UUID) -> some View {
        let all = editor.project.tracks.filter { $0.id != track && $0.sings }
        let now = all.first { $0.sends.contains { $0.to == track && $0.midi && !$0.mute } }?.id
        Picker("音符を受け取るトラック", selection: Binding(get: { now }, set: { v in editor.edit { p in
            p.setNotes(from: v, to: track)
            if v != nil, let i = p.tracks.firstIndex(where: { $0.id == track }) { p.tracks[i].fx.kero.toMidi = true }
        } })) {
            Text("なし").tag(UUID?.none)
            ForEach(all) { t in Text("\(t.name)（\(t.notes.count)音）").tag(UUID?.some(t.id)) }
        }
        if now != nil {
            Toggle("音符に合わせる（MIDI）", isOn: $k.toMidi)
            if k.toMidi {
                Toggle("和音の近い音に合わせる（MIDI Chord）", isOn: $k.chord)
                Toggle("音符が終わっても、鳴り終わるまで保つ", isOn: $k.hold)
            }
        }
    }
    private var keys: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 3) {
                ForEach(0..<12, id: \.self) { i in
                    let on = i < k.scale.count && k.scale[i]
                    Button { if i < k.scale.count { k.scale[i].toggle() } } label: {
                        Text(Self.names[i]).font(.caption2.bold()).frame(maxWidth: .infinity, minHeight: 36)
                            .foregroundStyle(on ? Color.black : Color.white).background(on ? Color.green : Color(white: Self.names[i].count > 1 ? 0.18 : 0.34), in: .rect(cornerRadius: 4))
                    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack {
                Picker("主音", selection: $root) { ForEach(0..<12, id: \.self) { Text(Self.names[$0]).tag($0) } }.labelsHidden()
                Menu("音階を選ぶ") { ForEach(Kero.shapes, id: \.0) { s in Button(s.0) { k.setScale(root, s.1) } } }
            }
        }
    }
    @ViewBuilder private func tone(_ t: Binding<Kero.Tone>) -> some View {
        Knob(title: "Level 音量（%）", value: t.level, range: 0...150, format: "%.0f")
        Knob(title: "Pan パン", value: t.pan, range: -1...1, format: "%.2f")
        Knob(title: "Transpose 移調（半音）", value: t.transpose, range: -24...24, format: "%.0f")
        Knob(title: "Fine 微調整（セント）", value: t.fine, range: -100...100, format: "%.0f")
        Knob(title: "Shift 声質（半音）", value: t.shift, range: -12...12)
        Toggle("Presv 音程が変わっても声質を保つ", isOn: t.keep)
    }
}
