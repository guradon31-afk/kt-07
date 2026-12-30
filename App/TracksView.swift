import SwiftUI
import UniformTypeIdentifiers

struct TracksView: View {
    let editor: Editor
    let openRoll: () -> Void
    let openArrange: () -> Void
    @State private var converting: Track?
    @State private var harmony: Track?
    @State private var sending: Track?
    @State private var singing: Track?
    @State private var fixing: Track?
    @State private var picking = false
    @State private var song: MidiSong?
    @State private var editing: Track?
    @State private var asking: EarAsk?
    private var earLabel: String {
        let s = Scribe.shared
        if s.running { return s.paused ? "耳コピは一時停止中" : "\(s.job == .notes ? "耳コピ中" : "BPMを測定中") \(Int(s.done * 100))%" }
        if s.memo != nil, s.project == editor.project.id { return s.job == .notes ? "耳コピの結果を見る" : "耳コピする（音符を作る）" }
        return "耳コピする（音符を作る）"
    }
    var body: some View {
        List {
            Section {
                Button("MIDIを読み込む", systemImage: "pianokeys") { picking = true }
                Button(earLabel, systemImage: "ear") { asking = EarAsk(job: .notes, item: editor.picked.first) }
                Button("BPMを測る", systemImage: "metronome") { asking = EarAsk(job: .tempo, item: editor.picked.first) }.disabled(Scribe.shared.running)
                Button("MIDIトラックを新規作成", systemImage: "plus") { editor.newTrack(audio: false); openRoll() }
                Button("音声トラックを新規作成", systemImage: "waveform.badge.plus") { editor.newTrack(audio: true); openArrange() }
                LabeledContent("テンポ") {
                    if editor.project.tempo.count > 1 { Text("MIDIに従う（変化\(editor.project.tempo.count)か所）") }
                    else {
                        TextField("BPM", value: Binding(get: { editor.project.tempo[0].bpm }, set: { v in
                            editor.edit { $0.setTempo([TempoEvent(beat: 0, bpm: max(20, min(400, v)))]) }
                        }), format: .number.precision(.fractionLength(0...3))).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                }
                Picker("アイテムの時間基準", selection: Binding(get: { editor.project.timebase }, set: { v in editor.edit { $0.timebase = v } })) {
                    ForEach(Timebase.allCases) { Text($0.label).tag($0) }
                }
                Picker("アイテムが重なったとき", selection: Binding(get: { editor.project.overlap }, set: { v in editor.edit { $0.overlap = v } })) {
                    ForEach(Overlap.allCases) { Text($0.label).tag($0) }
                }
            }
            Section {
                ForEach(editor.project.tracks) { t in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                        VStack(alignment: .leading) {
                            Text(t.name).lineLimit(1)
                            Text(detail(t)).font(.caption)
                                .foregroundStyle(t.clip == nil && t.mode != .items && t.mode != .synth && t.sends.isEmpty ? Color.orange : Color.secondary)
                        }
                        Spacer()
                        Menu("設定") {
                            Button("トラック設定") { editing = t }
                            Button("トラックを複製", systemImage: "plus.square.on.square") { editor.duplicateTrack(t.id) }
                            if t.sings { Button("歌詞を付けて歌わせる", systemImage: "music.mic") { singing = t }.disabled(t.notes.isEmpty) }
                            if t.items.contains(where: { $0.sung != nil }) { Button("並べた音を直す", systemImage: "arrow.left.arrow.right") { fixing = t } }
                            Button("ハモリを作る") { harmony = t }
                            Button("センド（ほかのトラックへ送る）") { sending = t }
                            if t.mode != .song, t.mode != .items { Button("アイテム化") { converting = t }.disabled(t.notes.isEmpty) }
                        }.buttonStyle(.bordered)
                        if t.mode == .items { Button("配置") { editor.selected = t.id; openArrange() }.buttonStyle(.bordered) }
                        else if t.mode != .song {
                            Button("編集") { editor.selected = t.id; openRoll() }.buttonStyle(.bordered)
                        }
                    }
                }
                .onDelete { s in editor.edit { $0.tracks.remove(atOffsets: s) } }
                .onMove { a, b in editor.edit { $0.tracks.move(fromOffsets: a, toOffset: b) } }
            } header: { Text("トラック") } footer: { Text("行を長押ししてから動かすと、並べ替えられます。配置画面では、左端の≡をなぞるだけで動かせます") }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.midi, UTType(filenameExtension: "mid") ?? .midi]) { r in
            do {
                let u = try r.get()
                let ok = u.startAccessingSecurityScopedResource()
                defer { if ok { u.stopAccessingSecurityScopedResource() } }
                let s = try parseMidi(Data(contentsOf: u))
                if s.parts.isEmpty { editor.message = "音符が入っていません" } else { song = s }
            } catch { editor.message = error.localizedDescription }
        }
        .sheet(isPresented: Binding(get: { song != nil }, set: { if !$0 { song = nil } })) {
            if let song { MidiSheet(editor: editor, song: song) }
        }
        .sheet(item: $asking) { a in ListenSheet(editor: editor, job: a.job, item: a.item) }
        .sheet(item: $converting) { t in ConvertSheet(editor: editor, track: t, done: openArrange) }
        .sheet(item: $harmony) { t in HarmonySheet(editor: editor, track: t) }
        .sheet(item: $singing) { t in LyricSheet(editor: editor, id: t.id) }
        .sheet(item: $fixing) { t in SungSheet(editor: editor, id: t.id) }
        .sheet(item: $sending) { t in SendSheet(editor: editor, id: t.id) }
        .sheet(item: $editing) { t in TrackSettings(editor: editor, id: t.id) }
    }
    private func detail(_ t: Track) -> String {
        let to = t.sends.filter { !$0.mute && ($0.midi || $0.audio) }.compactMap { s in editor.track(s.to)?.name }
        let tail = to.isEmpty ? "" : " → " + to.joined(separator: "、")
        if t.mode == .items { return "アイテム\(t.items.count)個" + tail }
        if t.mode == .synth { return "シンセ：\(t.synth.tone.label)・\(t.notes.count)音" + tail }
        return clipName(t.clip) + "・" + (t.mode == .song ? "曲" : "\(t.notes.count)音") + tail
    }
    private func clipName(_ id: UUID?) -> String { editor.project.clips.first { $0.id == id }?.name ?? "素材なし" }
}

struct MidiSheet: View {
    let editor: Editor
    let song: MidiSong
    var extra: ((inout Project) -> Void)?     // 一緒に取り込むもの
    var tempo = true                          // テンポも取り込めるか
    var done: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var skip: Set<UUID> = []
    @State private var clips: [UUID: UUID] = [:]
    @State private var useTempo = true
    @State private var tones: [UUID: Synth.Tone] = [:]
    private func tone(_ p: MidiPart) -> Synth.Tone { tones[p.id] ?? Synth.guess(p.name, drum: p.isDrum) }
    var body: some View {
        NavigationStack {
            List {
                if tempo { Toggle("テンポと拍子も合わせる", isOn: $useTempo) }
                ForEach(song.parts) { part in
                    VStack(alignment: .leading) {
                        Toggle(isOn: Binding(get: { !skip.contains(part.id) }, set: { if $0 { skip.remove(part.id) } else { skip.insert(part.id) } })) {
                            Text("\(part.name)（\(part.notes.count)音\(part.isDrum ? "・ドラム" : "")）")
                        }
                        Picker("素材", selection: Binding(get: { clips[part.id] }, set: { clips[part.id] = $0 })) {
                            Text("なし（シンセで鳴らす）").tag(UUID?.none)
                            clipTags(editor.project)
                        }
                        if clips[part.id] == nil {
                            Picker("音色", selection: Binding(get: { tone(part) }, set: { tones[part.id] = $0 })) { ForEach(Synth.Tone.allCases) { Text($0.label).tag($0) } }
                        }
                    }
                }
            }
            .navigationTitle(extra == nil && tempo ? "MIDIの読み込み" : "トラックに追加").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("追加") { add(); dismiss(); done?() } }
            }
        }
    }
    private func add() {
        let new = song.parts.filter { !skip.contains($0.id) }.map { (part: MidiPart) -> Track in
            var t = Track(name: part.name, clip: clips[part.id], mode: clips[part.id] == nil ? .synth : part.isDrum ? .oneShot : .tune, notes: part.notes)
            t.synth = Synth(tone(part))
            return t
        }
        editor.edit { p in
            if tempo, useTempo { p.setTempo(song.tempo); p.meter = song.meter }
            p.tracks += new
            extra?(&p)
        }
        if let f = new.first { editor.selected = f.id }
    }
}

struct TrackSettings: View {
    let editor: Editor
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                if let t = editor.track(id) {
                    TextField("名前", text: editor.bind(id, \.name, ""))
                    if t.mode != .items {
                        Picker("素材", selection: Binding(get: { editor.track(id)?.clip }, set: { v in
                            // 素材を選んだら、その素材で鳴らす
                            editor.editTrack(id) { $0.clip = v; if v != nil, $0.mode == .synth { $0.mode = $0.synth.tone == .drums ? .oneShot : .tune } }
                        })) {
                            Text("なし").tag(UUID?.none)
                            clipTags(editor.project)
                        }
                    }
                    Picker("鳴らし方", selection: editor.bind(id, \.mode, .tune)) { ForEach(PlayMode.allCases) { Text($0.label).tag($0) } }
                    if t.mode == .song {
                        Knob(title: "開始位置のずれ（秒）", value: editor.bind(id, \.offset, 0), range: -5...5, format: "%.3f")
                    } else if t.mode == .synth {
                        SynthSection(synth: editor.bind(id, \.synth, Synth()), hear: { editor.play(editor.track(id)?.synth.tone == .drums ? 38 : 60, in: id) })
                        if t.synth.tone != .drums { Stepper("移調: \(t.transpose)半音", value: editor.bind(id, \.transpose, 0), in: -36...36) }
                        Toggle("次の音で前の音を切る", isOn: editor.bind(id, \.choke, false))
                    } else if t.mode != .items {
                        if t.mode != .oneShot {
                            Stepper("移調: \(t.transpose)半音", value: editor.bind(id, \.transpose, 0), in: -36...36)
                        }
                        if t.mode == .tune {
                            Toggle("音程の揺れを平らにする", isOn: editor.bind(id, \.flatten, true))
                            Toggle("音符の長さまで伸ばす", isOn: editor.bind(id, \.stretch, true))
                            Knob(title: "声質（フォルマント）", value: editor.bind(id, \.formant, 0), range: -12...12)
                        }
                        Toggle("次の音で前の音を切る", isOn: editor.bind(id, \.choke, false))
                        if !t.fadeOn { Knob(title: "立ち上がり（秒）", value: editor.bind(id, \.attack, 0.003), range: 0.001...0.2, format: "%.3f")
                        Knob(title: "余韻（秒）", value: editor.bind(id, \.release, 0.02), range: 0.002...0.5, format: "%.3f") }
                    }
                    if t.mode != .song {
                        Section {
                            Toggle(t.mode == .items ? "全アイテムに同じフェードを使う" : "全音符に同じフェードを使う", isOn: editor.bind(id, \.fadeOn, false))
                            if t.fadeOn {
                                FadeEditor(title: "フェードイン", rising: true, fade: editor.bind(id, \.fadeIn, Fade()))
                                FadeEditor(title: "フェードアウト", rising: false, fade: editor.bind(id, \.fadeOut, Fade()))
                                if t.mode == .items { Button("各アイテムに書き込む") { editor.bakeFades(id) } }
                            }
                        } header: { Text("トラックのフェード") } footer: {
                            if t.fadeOn, t.mode == .items { Text("オンの間は各アイテムの設定より優先します。書き込むと、あとで1つずつ直せます") }
                        }
                    }
                }
            }
            .navigationTitle("トラック設定").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完了") { dismiss() } }
        }
    }
}
