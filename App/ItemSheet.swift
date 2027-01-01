import SwiftUI

/// 選択したアイテムのプロパティ。複数選んでいれば全部に同じ変更を加える
struct ItemSheet: View {
    let editor: Editor
    let ids: Set<UUID>
    @Environment(\.dismiss) private var dismiss
    @State private var unit = 0
    @State private var files = false
    @State private var choosing = false
    @State private var renaming = false
    @State private var newName = ""

    private var items: [Item] { editor.project.tracks.flatMap(\.items).filter { ids.contains($0.id) } }

    private func bind<T>(_ key: WritableKeyPath<Item, T>, _ first: Item) -> Binding<T> {
        Binding(get: { (items.first ?? first)[keyPath: key] }, set: { v in editor.editItems(ids) { $0[keyPath: key] = v } })
    }
    private var project: Project { editor.project }

    var body: some View {
        NavigationStack {
            Form {
                if let i = items.first {
                    if let g = i.sung, let t = project.tracks.first(where: { $0.items.contains { $0.id == i.id } }) {
                        Section { NavigationLink { SwapView(editor: editor, track: t.id, first: i.id) } label: { Label("歌詞「\(g.kana)」の音を入れ替える", systemImage: "arrow.left.arrow.right") } }
                    }
                    source(i)
                    place(i)
                    fades(i)
                    Section("エフェクト") {
                        NavigationLink { SoundRack(fx: Binding(get: { items.first?.fx ?? Effects() }, set: { v in editor.editItems(ids) { $0.fx = v } }), title: "このアイテムのエフェクト", editor: editor, scope: project.tracks.first { $0.items.contains { $0.id == i.id } }.map { EQScope(editor: editor, track: $0.id) }) } label: { LabeledContent("FX", value: i.fx?.active == true ? "使用中" : "なし") }
                    }
                    options(i)
                    takes(i)
                    take(i)
                    pitch(i)
                    section(i)
                } else { Text("アイテムがありません") }
            }
            .navigationTitle(items.count > 1 ? "\(items.count)個のアイテム" : "アイテムのプロパティ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完了") { dismiss() } }
            .sheet(isPresented: $choosing) { ClipPicker(editor: editor, title: "素材を選ぶ", verb: "これにする") { assign(clip: $0, media: nil) } }
            .fileImporter(isPresented: $files, allowedContentTypes: [.movie, .audio]) { r in
                guard case .success(let u) = r else { return }
                Task { if let m = await editor.addMedia(u) { assign(clip: nil, media: m) } }
            }
            .alert("名前の変更", isPresented: $renaming) {
                TextField("名前", text: $newName)
                Button("変更") {
                    let t = items.first?.take
                    editor.edit { p in
                        if let k = p.clips.firstIndex(where: { $0.id == t?.clip }) { p.clips[k].name = newName }
                        else if let k = p.media.firstIndex(where: { $0.id == t?.media }) { p.media[k].name = newName }
                    }
                }
                Button("キャンセル", role: .cancel) {}
            }
        }
    }

    private func assign(clip: Clip?, media: Media?) {
        let p = editor.project
        editor.editItems(ids) { i in
            // 歌詞から並べた音は、高さと位置を保って替える
            if i.sung != nil, let clip { i = p.swapped(i, to: clip); return }
            i.take.clip = clip?.id; i.take.media = media?.id
            i.take.name = clip?.name ?? media?.name ?? ""
            if clip == nil { i.take.method = .peak; i.take.flatten = false } else if [.peak, .music].contains(i.take.method) { i.take.method = .voice }
        }
    }

    // MARK: ソース

    private func source(_ i: Item) -> some View {
        let t = i.take
        let clip = project.clips.first { $0.id == t.clip }, media = project.media.first { $0.id == t.media }
        return Section("テイクのメディアソース") {
            LabeledContent("今のソース", value: clip?.name ?? media?.name ?? "空のアイテム")
            if let r = project.region(t) { LabeledContent("長さ", value: String(format: "%.3f秒", r.length)) }
            Button("切り出した素材から選ぶ") { choosing = true }
                .disabled(project.clips.isEmpty)
            Menu("読み込み済みのファイルから選ぶ") { ForEach(project.media.filter(\.hasSound)) { m in Button(m.name) { assign(clip: nil, media: m) } } }
                .disabled(project.media.isEmpty)
            Button("新しいファイルを選ぶ") { files = true }
            if clip != nil || media != nil {
                Button("ソースの名前を変える") { newName = clip?.name ?? media?.name ?? ""; renaming = true }
            }
        }
    }

    // MARK: 位置

    /// 複数選択のときは、先頭と同じだけ全部をずらす
    private func shift(to b: Double, _ first: Item) {
        guard let now = items.first?.beat else { return }
        let low = items.map(\.beat).min() ?? 0, d = max(-low, b - now)
        editor.editItems(ids) { $0.beat += d }
    }
    private func place(_ i: Item) -> some View {
        let p = project
        return Section("位置と長さ") {
            Picker("単位", selection: $unit) { Text("時間").tag(0); Text("拍").tag(1); Text("時分秒F").tag(2) }.pickerStyle(.segmented)
            if unit == 1 {
                NumberRow(title: "位置（拍）", value: Binding(get: { i.beat }, set: { shift(to: $0, i) }), step: 0.25, range: 0...100_000)
                NumberRow(title: "長さ（拍）", value: bind(\.length, i), step: 0.25, range: 0.001...100_000)
            } else {
                let start = Binding(get: { p.seconds(i.beat) }, set: { shift(to: p.beat($0), i) })
                let length = Binding(get: { p.seconds(i.beat + i.length) - p.seconds(i.beat) }, set: { v in
                    editor.editItems(ids) { $0.length = p.beat(p.seconds($0.beat) + v) - $0.beat }
                })
                if unit == 0 {
                    NumberRow(title: "位置（秒）", value: start, step: 0.01, range: 0...100_000)
                    NumberRow(title: "長さ（秒）", value: length, step: 0.01, range: 0.001...100_000)
                } else {
                    TimecodeRow(title: "位置", value: start, low: 0)
                    TimecodeRow(title: "長さ", value: length, low: 1.0 / 30)
                }
            }
            HStack {
                Text("微調整")
                Spacer()
                ForEach([-10.0, -1, 1, 10], id: \.self) { ms in
                    Button(String(format: "%+.0f", ms)) { shift(to: p.beat(max(0, p.seconds(i.beat) + ms / 1000)), i) }.buttonStyle(.bordered)
                }
                Text("ms").foregroundStyle(.secondary)
            }
            NumberRow(title: "スナップオフセット（秒）", value: bind(\.snapOffset, i), step: 0.005, range: 0...60)
        }
    }

    private func fades(_ i: Item) -> some View {
        let over = project.tracks.contains { $0.fadeOn && $0.items.contains { ids.contains($0.id) } }
        return Section {
            FadeEditor(title: "フェードイン", rising: true, fade: bind(\.fadeIn, i))
            FadeEditor(title: "フェードアウト", rising: false, fade: bind(\.fadeOut, i))
            Toggle("自動フェードを使わない", isOn: bind(\.noAutoFade, i))
        } header: { Text("フェード") } footer: {
            if over { Text("今はトラックのフェードが優先されています。トラック設定で切り替えられます") }
        }
    }

    private func options(_ i: Item) -> some View {
        Section("アイテム") {
            NumberRow(title: "アイテム音量（dB）", value: bind(\.volume, i), step: 0.5, range: -60...24, digits: 2)
            Picker("時間基準", selection: bind(\.timebase, i)) {
                Text("プロジェクトの設定").tag(Timebase?.none)
                ForEach(Timebase.allCases) { Text($0.label).tag(Timebase?.some($0)) }
            }
            Picker("重なったときの動作", selection: bind(\.overlap, i)) {
                Text("プロジェクトの設定").tag(Overlap?.none)
                ForEach(Overlap.allCases) { Text($0.label).tag(Overlap?.some($0)) }
            }
            Toggle("ソースをループ", isOn: bind(\.loop, i))
            Toggle("ミュート", isOn: bind(\.mute, i))
            Toggle("ロック", isOn: bind(\.lock, i))
        }
    }

    // MARK: テイク

    private func takes(_ i: Item) -> some View {
        Section("テイク") {
            Picker("アクティブなテイク", selection: bind(\.active, i)) {
                ForEach(i.takes.indices, id: \.self) { k in Text("\(k + 1): " + (i.takes[k].name.isEmpty ? "名前なし" : i.takes[k].name)).tag(k) }
            }
            Toggle("全テイクを再生", isOn: bind(\.playAll, i))
            Button("今のテイクを複製して追加") {
                editor.editItems(ids) { i in var t = i.take; t.id = UUID(); i.takes.append(t); i.active = i.takes.count - 1 }
            }
            if i.takes.count > 1 {
                Button("今のテイクを削除", role: .destructive) {
                    editor.editItems(ids) { i in
                        guard i.takes.count > 1 else { return }
                        i.takes.remove(at: min(i.active, i.takes.count - 1)); i.active = max(0, i.active - 1)
                    }
                }
            }
        }
    }
    private func take(_ i: Item) -> some View {
        Section("テイクのプロパティ") {
            TextField("テイク名", text: bind(\.take.name, i))
            NumberRow(title: "ソース内開始位置（秒）", value: bind(\.take.offset, i), step: 0.005)
            NumberRow(title: "再生速度", value: bind(\.take.rate, i), step: 0.05, range: 0.05...20, digits: 6)
            Toggle("再生速度を変えてもピッチを維持", isOn: bind(\.take.keepPitch, i))
            if i.take.keepPitch, i.take.method != .tape {
                Picker("引き伸ばしの方式", selection: bind(\.take.stretch, i)) { ForEach(StretchMode.allCases) { Text($0.label).tag($0) } }
                Text(i.take.stretch.note).font(.caption).foregroundStyle(.secondary)
            }
            Knob(title: "音量（dB）", value: bind(\.take.volume, i), range: -48...24)
            Knob(title: "パン", value: bind(\.take.pan, i), range: -1...1, format: "%.2f")
            HStack {
                Button("ノーマライズ") { Task { await editor.normalize(ids) } }
                Spacer()
                Button("音量とパンを戻す") { editor.editItems(ids) { $0.take.volume = 0; $0.take.pan = 0 } }
            }.buttonStyle(.bordered)
            Picker("チャンネル", selection: bind(\.take.channels, i)) { ForEach(ChannelMode.allCases) { Text($0.label).tag($0) } }
            Toggle("位相反転", isOn: bind(\.take.invert, i))
            Toggle("逆再生", isOn: bind(\.take.reverse, i))
        }
    }
    private func pitch(_ i: Item) -> some View {
        Section {
            NumberRow(title: "ピッチ調整（半音）", value: Binding(get: { i.take.pitch }, set: { v in
                // 音符から作ったアイテムは互いの音程差を保つ
                let d = v - i.take.pitch
                editor.editItems(ids) { $0.take.pitch = max(-60, min(60, $0.take.pitch + d)) }
            }), step: 1, range: -60...60, digits: 2)
            Picker("ピッチ操作モード", selection: bind(\.take.method, i)) { ForEach(PitchMethod.allCases) { Text($0.label).tag($0) } }
            if i.take.method.solo {
                Toggle("音程の揺れを平らにする", isOn: bind(\.take.flatten, i))
            }
            if [.peak, .music, .band, .fine].contains(i.take.method) { Toggle("声質を保つ", isOn: bind(\.take.keepFormant, i)) }
            if i.take.method == .window || i.take.stretch == .grain {
                NumberRow(title: "窓の長さ（ms）", value: bind(\.take.window, i), step: 5, range: 3...300, digits: 1)
                NumberRow(title: "つなぎの長さ（ms）", value: bind(\.take.windowFade, i), step: 1, range: 1...150, digits: 1)
            }
            if i.take.method == .sift {
                NumberRow(title: "粒のつなぎ（ms）", value: Binding(get: { i.take.grain ?? 48 }, set: { v in editor.editItems(ids) { $0.take.grain = v } }), step: 4, range: 4...500, digits: 1)
                NumberRow(title: "ばらつき（%）", value: Binding(get: { i.take.scatter ?? 0 }, set: { v in editor.editItems(ids) { $0.take.scatter = v } }), step: 5, range: 0...100, digits: 0)
            }
            if i.take.method.solo || [.peak, .music].contains(i.take.method) || i.take.method == .fine {
                Knob(title: "声質（フォルマント）", value: bind(\.take.formant, i), range: -12...12)
            }
        } header: { Text("ピッチ") } footer: {
            Text(i.take.method.note + (items.count > 1 ? "。ピッチは全部が同じだけ上下します" : ""))
        }
    }
    private func section(_ i: Item) -> some View {
        Section("セクション") {
            Toggle("ソースの一部だけを使う", isOn: bind(\.take.section, i))
            if i.take.section {
                NumberRow(title: "始まり（秒）", value: bind(\.take.sectionStart, i), step: 0.01, range: 0...100_000)
                NumberRow(title: "長さ（秒）", value: bind(\.take.sectionLength, i), step: 0.01, range: 0.005...100_000)
                NumberRow(title: "つなぎ目のフェード（ms）", value: Binding(get: { i.take.sectionFade * 1000 }, set: { v in
                    editor.editItems(ids) { $0.take.sectionFade = v / 1000 }
                }), step: 1, range: 0...1000, digits: 1)
            }
        }
    }
}

/// 時:分:秒:フレーム（30fps）での入力
struct TimecodeRow: View {
    let title: String
    @Binding var value: Double
    let low: Double
    @State private var text = ""
    @FocusState private var focused: Bool
    private var shown: String {
        let f = Int((value * 30).rounded())
        return String(format: "%d:%02d:%02d:%02d", f / 108_000, f / 1800 % 60, f / 30 % 60, f % 30)
    }
    private func commit() {
        let n = text.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        if (1...4).contains(n.count), !n.contains(nil) {
            let v = [Int](repeating: 0, count: 4 - n.count) + n.compactMap { $0 }
            let sec = Double(v[0] * 3600 + v[1] * 60 + v[2]) + Double(v[3]) / 30
            value = max(low, sec)
        }
        text = shown
    }
    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $text).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).monospacedDigit()
                .focused($focused).onSubmit(commit)
                .onChange(of: focused) { _, on in if !on { commit() } }
                .onChange(of: value) { _, _ in if !focused { text = shown } }
                .onAppear { text = shown }
        }
    }
}

/// MIDIトラックをアイテムに変える
struct ConvertSheet: View {
    let editor: Editor
    let track: Track
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var o = NoteSplit()
    @State private var preview = 0
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("分け方", selection: $o.drum) { Text("メロディ・和音").tag(false); Text("ドラム").tag(true) }.pickerStyle(.segmented)
                    LabeledContent("できるトラック", value: "\(preview)本・\(track.notes.count)アイテム")
                } footer: { Text(o.drum ? "音程ごとに1トラックへ分けます。ピッチは全部0です" : "和音は重ならないように別のトラックへ分けます") }
                Section {
                    Picker("素材", selection: $o.clip) {
                        Text("空のアイテム（あとで選ぶ）").tag(UUID?.none)
                        clipTags(editor.project)
                    }
                    if !o.drum {
                        NumberRow(title: "ピッチ0の音（\(noteName(Int(o.base.rounded())))）", value: $o.base, step: 1, range: 0...127, digits: 2)
                        Picker("ピッチ操作モード", selection: $o.method) { ForEach(PitchMethod.allCases) { Text($0.label).tag($0) } }
                        if o.method.solo { Toggle("音程の揺れを平らにする", isOn: $o.flatten) }
                    }
                    Toggle("音の強さを音量に使う", isOn: $o.velocity)
                    Toggle("短い素材を音符の長さまで伸ばす", isOn: $o.fit)
                    if o.fit {
                        Picker("引き伸ばしの方式", selection: $o.stretch) { ForEach(StretchMode.allCases) { Text($0.label).tag($0) } }
                    } else { Toggle("短い素材をループする", isOn: $o.loop) }
                } footer: { if !o.drum { Text("素材を選ぶと、検出済みの元の音程が自動で入ります") } }
                Section("フェード") {
                    FadeEditor(title: "フェードイン", rising: true, fade: $o.fadeIn)
                    FadeEditor(title: "フェードアウト", rising: false, fade: $o.fadeOut)
                }
            }
            .navigationTitle("MIDIをアイテム化").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("変換") { editor.toItems(track, o); dismiss(); done() } }
            }
            .onAppear { o.clip = track.clip; o.drum = track.mode == .oneShot || (track.mode == .synth && track.synth.tone == .drums); o.flatten = track.flatten; o.fit = track.stretch && track.mode == .tune; base(); count() }
            .onChange(of: o.clip) { _, _ in base() }
            .onChange(of: o.fit) { _, on in if on { o.loop = false } }
            .onChange(of: o.drum) { _, _ in count() }
        }
    }
    private func base() { o.base = editor.project.clips.first { $0.id == o.clip }?.root ?? 60 }
    private func count() { preview = itemTracks(from: track, o).count }
}
