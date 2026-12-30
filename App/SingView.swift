import SwiftUI

extension Editor {
    /// 1文字の素材のうち、まだ強さを測っていないものを測る
    func weigh(_ note: @escaping (Double) -> Void = { _ in }) async {
        let list = project.clips.filter { $0.kana != nil && $0.vocal == nil }
        guard !list.isEmpty else { return }
        var found: [UUID: Vocal] = [:]
        for (n, c) in list.enumerated() {
            if Task.isCancelled { break }
            note(Double(n) / Double(list.count))
            guard let m = project.media.first(where: { $0.id == c.media }) else { found[c.id] = Vocal(); continue }
            let url = dir.appendingPathComponent(m.file), a = c.start, b = min(c.end, c.start + 3), v = c.vowel - c.start
            found[c.id] = (try? await Task.detachedValue { weighVoice(try await MediaIO.decode(url, from: a, to: b).mono, vowel: v) }) ?? Vocal()
        }
        edit { p in for i in p.clips.indices { if let v = found[p.clips[i].id], p.clips[i].vocal == nil { p.clips[i].vocal = v } } }
    }
    func voiceTrack(_ id: UUID) -> Track? { project.tracks.first { $0.voiceOf == id } }

    /// 歌詞のとおりに素材を並べる。作ったトラックと、素材のなかった文字を返す
    func sing(_ id: UUID, _ o: SingOptions, remake: Bool) -> (UUID, [String])? {
        guard let t = track(id) else { return nil }
        let (new, missing) = project.singing(t, o, old: remake ? voiceTrack(id) : nil)
        guard !new.items.isEmpty else { return nil }
        edit { p in
            if let i = p.tracks.firstIndex(where: { $0.id == new.id }) { p.tracks[i] = new }
            else if let i = p.tracks.firstIndex(where: { $0.id == id }) { p.tracks[i].mute = true; p.tracks.insert(new, at: i + 1) }
        }
        selected = new.id; picked = []
        return (new.id, missing)
    }
    func swap(_ ids: Set<UUID>, to c: Clip) { let p = project; editItems(ids) { if !$0.lock { $0 = p.swapped($0, to: c) } } }

    /// そのアイテムの少し前から少し後までを鳴らす。計算中なら、終わるのを待つ
    func hear(_ i: Item) {
        hush()
        if playing { toggle() }
        hearing = Task {
            try? await Task.sleep(for: .milliseconds(200))
            for _ in 0..<100 where busy { try? await Task.sleep(for: .milliseconds(80)); if Task.isCancelled { return } }
            guard !Task.isCancelled, let now = item(i.id) else { return }
            let a = project.seconds(now.beat), b = project.seconds(now.beat + now.length)
            seek(max(0, a - 0.5))
            if !playing { toggle() }
            while playing, player.seconds < b + 0.4, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            if playing, !Task.isCancelled { toggle() }
        }
    }
    /// 素材だけを元の高さで鳴らす
    func hear(_ c: Clip, toggle: Bool = false) {
        guard let m = project.media.first(where: { $0.id == c.media }) else { return }
        let url = dir.appendingPathComponent(m.file); listen(c.id, toggle: toggle) { try await MediaIO.decode(url, from: c.start, to: c.end).mono }
    }
    /// 元の動画・音声の頭から30秒
    func hear(_ m: Media) { let url = dir.appendingPathComponent(m.file), e = min(30, m.duration); listen(m.id, toggle: true) { try await MediaIO.decode(url, from: 0, to: e).mono } }
    /// 試し聞きを止める
    func hush() { hearing?.cancel(); player.stopPreview(); sounding = nil; soundFrom = nil }
    /// どれを鳴らしているかを覚えながら鳴らす。toggle なら、鳴っているものをもう一度押すと止まる
    func listen(_ key: UUID, toggle stop: Bool = true, _ get: @escaping @Sendable () async throws -> [Float]) {
        let same = sounding == key; hush(); if stop, same { return }
        if playing { toggle() }
        sounding = key
        hearing = Task {
            guard let x = try? await Task.detachedValue(get), !Task.isCancelled else { if !Task.isCancelled { sounding = nil }; return }
            do { try player.preview(x) } catch { sounding = nil; message = error.localizedDescription; return }
            soundFor = Double(x.count) / sampleRate; soundFrom = Date()
            try? await Task.sleep(for: .seconds(soundFor + 0.05))
            if !Task.isCancelled { sounding = nil; soundFrom = nil }
        }
    }
}

/// 押すと鳴り、鳴っている間は進み具合の輪と停止の印になるボタン
struct HearButton: View {
    let editor: Editor
    let key: UUID
    var size = 30.0
    let act: () -> Void
    var body: some View {
        let on = editor.sounding == key
        Button(action: act) {
            ZStack {
                Circle().fill(on ? Color.accentColor : Color(white: 0.28))
                if on {
                    TimelineView(.animation) { t in
                        let p = editor.soundFrom.map { t.date.timeIntervalSince($0) / max(0.05, editor.soundFor) } ?? 0
                        Circle().trim(from: 0, to: min(1, max(0, p))).stroke(.white, lineWidth: 3).rotationEffect(.degrees(-90)).padding(1.5)
                    }
                }
                Image(systemName: on ? "stop.fill" : "play.fill").font(.system(size: size * 0.42)).foregroundStyle(.white)
            }.frame(width: size, height: size).contentShape(Circle().inset(by: -6))
        }.buttonStyle(.plain).accessibilityLabel(on ? "止める" : "聞く")
    }
}

private struct PowerBar: View {
    let value: Double
    let weak: Bool
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.12))
            Capsule().fill(weak ? Color.orange : Color.green).frame(width: CGFloat(max(3, min(100, value) / 100 * 54)))
        }.frame(width: 54, height: 6).accessibilityLabel("強さ\(Int(value))")
    }
}

/// 選んだ音符だけに歌詞を入れる
struct RangeLyricSheet: View {
    let editor: Editor
    let id: UUID
    let notes: Set<UUID>
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var full = false
    @FocusState private var typing: Bool
    @AppStorage("sing.stop") private var stopTakes = false
    var body: some View {
        let t = editor.track(id) ?? Track(name: ""), room = t.melody(notes).count
        var trial = t
        let extra = trial.setLyrics(text, stopTakesNote: stopTakes, only: notes), cells = room + extra
        NavigationStack {
            Form {
                Section {
                    TextField("例：さくら", text: $text, axis: .vertical).lineLimit(2...6).autocorrectionDisabled().focused($typing)
                    LabeledContent("文字と音符の数") { Text("\(cells)文字 / \(room)音符").foregroundStyle(extra == 0 ? Color.green : Color.orange) }
                    Toggle("「っ」にも音符を1つ使う", isOn: $stopTakes)
                } footer: {
                    Text(extra > 0 ? "\(extra)文字多いので、最後の\(extra)文字は入りません" : extra < 0 ? "音符が\(-extra)個余ります。余った音符の歌詞は空になります" : "選んだ音符にちょうど入ります")
                }
                Section {
                    Button("選んだ音符に入れる") { editor.editTrack(id) { $0.setLyrics(text, stopTakesNote: stopTakes, only: notes) }; dismiss() }
                    Button("選んだ音符の歌詞を消す", role: .destructive) { editor.editTrack(id) { $0.setLyrics("", only: notes) }; dismiss() }
                } footer: { Text("選んでいない音符の歌詞はそのまま残ります。伸ばす所は「ー」、歌わない音符は「・」です") }
                Section { Button("この歌詞で声を並べる画面を開く", systemImage: "music.mic") { full = true } }
            }
            .navigationTitle("選んだ音符の歌詞").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .onAppear { text = t.lyrics(notes); typing = true }
            .sheet(isPresented: $full) { LyricSheet(editor: editor, id: id) }
        }
    }
}

/// MIDIトラックに歌詞を付けて、切り抜いた声を並べる
struct LyricSheet: View {
    let editor: Editor
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var asked: String?
    @State private var progress: Double?
    @State private var fixing: Fix?
    @State private var asNew = false
    @State private var folder: String?
    @AppStorage("sing.stop") private var stopTakes = false
    @AppStorage("sing.rotate") private var rotate = false
    @AppStorage("sing.early") private var early = true
    @AppStorage("sing.level") private var level = true
    @AppStorage("sing.near") private var near = true
    private struct Fix: Identifiable { var id: UUID }

    var body: some View {
        let t = editor.track(id) ?? Track(name: ""), notes = t.melody.count, cells = count(text)
        NavigationStack {
            Form {
                if notes == 0 { Section { Text("このトラックには音符がありません").foregroundStyle(.secondary) } }
                Section {
                    TextField("例：さいたさいた　さくらがさいた", text: $text, axis: .vertical).lineLimit(3...10).autocorrectionDisabled()
                    LabeledContent("文字と音符の数") { Text("\(cells)文字 / \(notes)音符").foregroundStyle(cells == notes ? Color.green : Color.orange) }
                    Toggle("「っ」にも音符を1つ使う", isOn: $stopTakes)
                    Button("この歌詞を音符に割り当てる") { assign() }.disabled(cells == 0 || notes == 0)
                    NavigationLink { LyricList(editor: editor, id: id) } label: { LabeledContent("音符ごとに直す", value: "\(t.notes.filter { $0.lyric != nil }.count)音に歌詞あり") }
                } header: { Text("歌詞（ひらがな）") } footer: {
                    Text(kanji ? "漢字と記号は読み飛ばします。ひらがなで入力してください" : "1文字が1音符です。伸ばす所は「ー」、歌わない音符は「・」。「わ」と読む「は」は「わ」と書きます。同時に鳴る音符は、一番高い音だけに付きます")
                }
                stock(t)
                Section("並べ方") {
                    let homes = editor.project.shelves.filter { $0.folder != nil && $0.clips.contains { $0.kana != nil } }
                    if !homes.isEmpty { Picker("使う素材", selection: $folder) { Text("全部").tag(String?.none); ForEach(homes) { h in Text(h.folder ?? "").tag(h.folder) } } }
                    Picker("同じ文字が何度も出るとき", selection: $rotate) { Text("いつも一番強い音").tag(false); Text("強い順に使い回す").tag(true) }
                    Toggle("母音を拍に合わせる（子音は少し前に出す）", isOn: $early)
                    Toggle("声の大きさをそろえる", isOn: $level)
                    Toggle("ない文字は、近い音で代用する", isOn: $near)
                }
                Section {
                    if let p = progress { HStack { ProgressView(value: p); Text("声の強さを調べています").font(.caption) } }
                    let old = editor.voiceTrack(id)
                    Button(old == nil ? "歌詞のとおりに並べる" : "並べ直す（手で選んだ音は残す）", systemImage: "music.mic") { run(remake: old != nil) }.disabled(!ready(t))
                    if let old {
                        Button("別のトラックに新しく並べる") { asNew = true }.disabled(!ready(t))
                        Button("並べた音を直す", systemImage: "arrow.left.arrow.right") { fixing = Fix(id: old.id) }
                    }
                } footer: { Text("もとのMIDIトラックはミュートになります。動画から切り抜いた声なら、映像も一緒に並びます") }
            }
            .navigationTitle("\(t.name)の歌詞").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .onAppear { text = t.lyrics() }
            .sheet(item: $fixing) { f in SungSheet(editor: editor, id: f.id) }
            .alert("歌詞", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } })) { Button("OK") {} } message: { Text(asked ?? "") }
            .confirmationDialog("今のトラックは残して、別のトラックを作りますか？", isPresented: $asNew, titleVisibility: .visible) { Button("作る") { run(remake: false) } }
        }
    }
    private var kanji: Bool { text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }
    private func count(_ s: String) -> Int {
        var n = 0
        for k in Lyric.split(s) where k != Lyric.stop || stopTakes || n == 0 { n += 1 }
        return n
    }
    private func ready(_ t: Track) -> Bool { progress == nil && t.notes.contains { $0.lyric != nil } && editor.project.clips.contains { $0.kana != nil } }
    private func assign() {
        var extra = 0
        editor.editTrack(id) { extra = $0.setLyrics(text, stopTakesNote: stopTakes) }
        if extra > 0 { asked = "音符より\(extra)文字多いため、最後の\(extra)文字は入っていません。1つの音符に2文字入れたい所は「音符ごとに直す」で「さい」のように続けて書けます" }
        else if extra < 0 { asked = "音符が\(-extra)個余りました。伸ばす所に「ー」を入れるか、「音符ごとに直す」でずらしてください" }
    }
    @ViewBuilder private func stock(_ t: Track) -> some View {
        let mine = editor.project.clips.filter { $0.kana != nil && (folder == nil || $0.folder == folder) }, have = Set(mine.compactMap { $0.kana }.map(Lyric.sound)), total = mine.count
        let want = Set(t.notes.flatMap { Lyric.split($0.lyric ?? "") }.filter { ![Lyric.hold, Lyric.stop, Lyric.rest].contains($0) }.map(Lyric.sound))
        let lack = want.subtracting(have).sorted()
        Section {
            LabeledContent("使える1文字の素材", value: "\(total)個")
            if !lack.isEmpty { Text("素材がない文字：" + lack.joined(separator: "、")).foregroundStyle(.orange) }
        } header: { Text("素材") } footer: {
            Text(total == 0 ? "「素材」タブの杖のボタン →「五十音に切り抜く」で、先に声を切り抜いてください" : "名前が「か」「か2」のような1文字の素材を使います。文字が違っていたら、素材の名前を直してください")
        }
    }
    private func run(remake: Bool) {
        progress = 0
        Task {
            await editor.weigh { progress = $0 }
            progress = nil
            guard let (new, _) = editor.sing(id, SingOptions(folder: folder, rotate: rotate, early: early, level: level, substitute: near), remake: remake) else { asked = "並べる歌詞がありません。先に歌詞を割り当ててください"; return }
            fixing = Fix(id: new)
        }
    }
}

/// 音符ごとの歌詞。ずれた所から後ろをまとめてずらせる
private struct LyricList: View {
    let editor: Editor
    let id: UUID
    var body: some View {
        let t = editor.track(id) ?? Track(name: ""), m = t.melody.filter { t.notes.indices.contains($0) }
        List {
            Section {
                ForEach(Array(m.enumerated()), id: \.element) { n, i in
                    let a = t.notes[i]
                    HStack {
                        Text("\(n + 1)").font(.caption2).monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
                        LyricCell(value: a.lyric ?? "") { v in editor.editTrack(id) { t in if let k = t.notes.firstIndex(where: { $0.id == a.id }) { t.notes[k].lyric = v } } }
                        Text(noteName(a.pitch + t.transpose)).font(.caption).foregroundStyle(.secondary)
                        Text(String(format: "%.1f秒", editor.project.seconds(a.beat))).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .swipeActions(edge: .leading) { Button("ここを空ける") { editor.editTrack(id) { $0.shiftLyrics(n, later: true) } }.tint(.blue) }
                    .swipeActions(edge: .trailing) { Button("詰める") { editor.editTrack(id) { $0.shiftLyrics(n, later: false) } }.tint(.orange) }
                }
            } footer: { Text("右へ払うと、そこから後ろの歌詞が1つずつ後ろへずれます。左へ払うと、その文字を消して前へ詰めます") }
        }
        .navigationTitle("音符ごとの歌詞").navigationBarTitleDisplayMode(.inline)
    }
}
struct LyricCell: View {
    let value: String
    let set: (String?) -> Void
    @State private var text = ""
    @FocusState private var on: Bool
    var body: some View {
        TextField("なし", text: $text).focused($on).autocorrectionDisabled().submitLabel(.done).font(.headline)
            .onAppear { text = value }
            .onChange(of: value) { _, v in if !on { text = v } }
            .onChange(of: on) { _, now in
                if now { return }
                let s = Lyric.split(text).joined(); text = s
                if s != value { set(s.isEmpty ? nil : s) }
            }
    }
}

/// 並べた音の一覧。弱い所を選び直す
struct SungSheet: View {
    let editor: Editor
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var weakOnly = false
    @State private var path: [UUID] = []
    var body: some View {
        let t = editor.track(id), all = (t?.items ?? []).filter { $0.sung != nil }.sorted { $0.beat < $1.beat }, weak = all.filter { $0.sung!.weak }
        let list = weakOnly ? weak : all, power = editor.project.strengths()
        NavigationStack(path: $path) {
            List {
                Section {
                    Picker("表示", selection: $weakOnly) { Text("全部（\(all.count)）").tag(false); Text("弱い所だけ（\(weak.count)）").tag(true) }.pickerStyle(.segmented)
                } footer: { Text(weak.isEmpty ? "弱い所はありません。気になる音をタップすると選び直せます" : "オレンジは、声が弱い・近い音で代用した・素材がない所です。タップして選び直してください") }
                Section {
                    ForEach(list) { i in row(i, power) }
                }
            }
            .navigationTitle("並べた音を直す").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(editor.playing ? "停止" : "全部聞く", systemImage: editor.playing ? "stop.fill" : "play.fill") { if !editor.playing, let f = all.first { editor.seek(max(0, editor.project.seconds(f.beat) - 0.3)) }; editor.toggle() }.labelStyle(.titleAndIcon) }
                ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } }
            }
            .navigationDestination(for: UUID.self) { x in SwapView(editor: editor, track: id, first: x, weakOnly: weakOnly) }
        }
        .task { await editor.weigh() }
        .onDisappear { editor.player.stopPreview() }
    }
    private func row(_ i: Item, _ power: [UUID: Double]) -> some View {
        let g = i.sung!, c = editor.project.clips.first { $0.id == (i.keep?.before ?? i.take).clip }
        return HStack(spacing: 12) {
            Button("聞く", systemImage: "play.circle.fill") { editor.hear(i) }.labelStyle(.iconOnly).font(.title2).buttonStyle(.borderless)
            Text(g.hold ? "ー" : g.kana).font(.title3.bold()).foregroundStyle(g.weak ? Color.orange : Color.primary).frame(width: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text((c.map { "素材「\($0.name)」" } ?? "素材なし") + (i.keep != nil ? "・加工済み" : "")).font(.callout)
                HStack(spacing: 6) { PowerBar(value: c.flatMap { power[$0.id] } ?? 0, weak: g.weak); Text(noteName(Int(g.pitch.rounded()))).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer()
            if g.hand { Image(systemName: "hand.point.up.left.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("手で選んだ音") }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle()).onTapGesture { path.append(i.id) }
    }
}

/// 1つの音を、ほかの素材と入れ替える
struct SwapView: View {
    let editor: Editor
    let track: UUID
    let first: UUID
    var weakOnly = false
    @State private var now: UUID?
    @State private var cutting: Clip?
    @State private var choosing = false
    @State private var voice: VoiceDraft?
    @State private var order: [UUID] = []         // 直している間に並びが変わらないよう、開いたときの順を覚える
    private var id: UUID { now ?? first }
    private var spot: Int? { order.firstIndex(of: id) }
    var body: some View {
        let p = editor.project, i = editor.item(id), g = i?.sung, power = p.strengths()
        let list = g.map { p.candidates($0.kana, power) } ?? [], same = list.filter { $0.far == 0 }, near = list.filter { $0.far > 0 }
        List {
            if let i, let g {
                Section {
                    HStack {
                        Text(g.hold ? "ー（\(g.kana)）" : g.kana).font(.largeTitle.bold()).foregroundStyle(g.weak ? Color.orange : Color.primary)
                        Spacer()
                        Button("前後と一緒に聞く", systemImage: "play.fill") { editor.hear(i) }.buttonStyle(.borderedProminent)
                    }
                    if !i.isEmpty { Button(i.keep == nil ? "この音の声を加工する" : "声の加工を続ける", systemImage: "waveform.and.mic") { Task { voice = await editor.voiceDraft(i.id) } } }
                    if let c = p.clips.first(where: { $0.id == (i.keep?.before ?? i.take).clip }) {
                        Button("今の素材「\(c.name)」の切り出しを直す", systemImage: "scissors") { cutting = c }
                        Button("この歌の「\(g.kana)」を全部この音にする") {
                            let all = (editor.track(track)?.items ?? []).filter { $0.sung?.kana == g.kana && $0.sung?.hold == g.hold }.map(\.id); editor.swap(Set(all), to: c)
                        }
                    }
                }
                Section(same.isEmpty ? "同じ文字の素材はありません" : "同じ文字（強い順）") { ForEach(same) { c in row(c, i) } }
                if !near.isEmpty { Section("近い音") { ForEach(near.prefix(20)) { c in row(c, i) } } }
                Section {
                    Button("ほかの素材から選ぶ") { choosing = true }
                }
            } else { Text("この音は、もうありません") }
        }
        .navigationTitle(spot.map { "\($0 + 1) / \(order.count)" } ?? "入れ替え").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button("前の音", systemImage: "chevron.left") { step(-1) }.disabled((spot ?? 0) == 0)
                Spacer()
                Text(weakOnly ? "弱い所を順に直す" : "順に直す").font(.caption)
                Spacer()
                Button("次の音", systemImage: "chevron.right") { step(1) }.disabled(spot.map { $0 >= order.count - 1 } ?? true)
            }
        }
        .onAppear {
            if order.isEmpty { order = (editor.track(track)?.items ?? []).filter { $0.sung != nil && (!weakOnly || $0.sung!.weak || $0.id == first) }.sorted { $0.beat < $1.beat }.map(\.id) }
        }
        .task { await editor.weigh() }
        .sheet(isPresented: $choosing) { ClipPicker(editor: editor, title: "素材を選ぶ", verb: "これにする") { choose($0) } }
        .fullScreenCover(item: $voice) { d in ItemVoiceEditor(editor: editor, draft: d) }
        .sheet(item: $cutting, onDismiss: { Task { await editor.weigh() } }) { c in ClipEditor(editor: editor, clip: c) }
    }
    private func step(_ d: Int) { guard let s = spot, order.indices.contains(s + d) else { return }; now = order[s + d]; if let i = editor.item(id) { editor.hear(i) } }
    private func choose(_ c: Clip) { editor.swap([id], to: c); if let i = editor.item(id) { editor.hear(i) } }
    private func row(_ c: Project.Candidate, _ i: Item) -> some View {
        let on = i.take.clip == c.clip.id
        return HStack(spacing: 12) {
            Button("素材だけ聞く", systemImage: "speaker.wave.2") { editor.hear(c.clip) }.labelStyle(.iconOnly).buttonStyle(.borderless)
            Text(c.clip.name).font(.headline)
            PowerBar(value: c.strength, weak: c.strength < Project.weakLine)
            Text("\(Int(c.strength))").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            if on { Image(systemName: "checkmark").foregroundStyle(.green) }
        }
        .contentShape(Rectangle()).onTapGesture { choose(c.clip) }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
