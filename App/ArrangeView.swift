import SwiftUI

struct ArrangeView: View {
    let editor: Editor
    private enum Mode: Hashable { case trim, stretch, slip }
    private enum Grab { case none, slip, scroll, move, left, right, fadeIn, fadeOut, box, range, notes }
    private struct Sheet: Identifiable { let id = UUID(); let ids: Set<UUID> }
    @AppStorage("dock") private var dock = true
    @AppStorage("wideHead") private var wide = true
    @AppStorage("dockHeight") private var dockHeight = 215.0
    @State private var boxMode = false
    @State private var mode = Mode.trim      // 選択中の音声をドラッグしたときの動き
    @State private var snap = 0.25
    @State private var left = 0.0
    @State private var top = 0.0             // 縦の位置（pt）
    @State private var beatW = 30.0
    @State private var grab = Grab.none
    @State private var began: CGPoint?       // 今のドラッグの始点
    @State private var dead: CGPoint?        // 拡大に使った指。離すまで無視する
    @State private var zooming = false
    @State private var origin = (left: 0.0, top: 0.0, beatW: 0.0)
    @State private var anchor = 0.0          // 範囲指定で動かない側の拍
    @State private var target: UUID?
    @State private var draft: [UUID: Item] = [:]
    @State private var rowShift = 0
    @State private var noteShift = 0.0       // 範囲の中の音符を動かしている量（拍）
    @State private var asking: EarAsk?
    @State private var library = false
    @State private var choosing = false
    @State private var voice: VoiceDraft?
    @State private var box: CGRect?
    @State private var sheet: Sheet?
    @State private var cutting: Clip?
    @State private var spelling: Material?      // セリフや五十音に切り出すもの
    @State private var settings: Track?
    @State private var fx: Track?
    @State private var harmony: Track?
    @State private var files = false
    @State private var height = 300.0
    @State private var headFrom: Double?
    @State private var lift: Lift?           // つかんで並べ替えているトラック
    private struct Lift { var id: UUID; var from: Int; var grip: Double; var y: Double }
    @State private var dockFrom: Double?
    private let ruler = 30.0, rowH = 78.0
    private var head: Double { wide ? 128 : 46 }

    private var stretching: Bool { mode == .stretch }
    private var tracks: [Track] { editor.project.tracks }
    private var maxTop: Double { max(0, Double(tracks.count) * rowH + ruler - height + 40) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            GeometryReader { g in
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, s in draw(ctx, s) }
                    TimelineView(.animation(paused: !editor.playing)) { tl in
                        let _ = (tl.date, editor.cursor)
                        Canvas { ctx, s in
                            let x = head + (editor.project.beat(editor.player.seconds) - left) * beatW
                            if x >= head { ctx.fill(Path(CGRect(x: x, y: 0, width: 1.5, height: Double(s.height))), with: .color(.red)) }
                        }
                    }.allowsHitTesting(false)
                    panels(Double(g.size.height))
                    if let l = lift { lifted(l, Double(g.size.width)) }
                }
                .contentShape(Rectangle())
                .gesture(drag)
                .simultaneousGesture(zoom)
                .onAppear { height = Double(g.size.height) }
                .onChange(of: g.size.height) { _, h in height = Double(h); top = min(top, maxTop) }
            }
            .clipped()
            .task(id: lift?.id) {
                // 画面の端へ持っていったら、そちらへ送る
                while !Task.isCancelled, let l = lift {
                    let up = ruler + 36 - l.y, down = l.y - (height - 36)
                    if up > 0 { top = max(0, top - min(12, up / 4)) } else if down > 0 { top = min(maxTop, top + min(12, down / 4)) }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            controls
            if dock {
                grip
                MixerView(editor: editor).frame(height: CGFloat(dockHeight)).background(Color(white: 0.07))
            }
        }
        .sheet(item: $sheet) { s in ItemSheet(editor: editor, ids: s.ids) }
        .sheet(item: $asking) { a in ListenSheet(editor: editor, job: a.job, item: a.item) }
        .sheet(isPresented: $library) { LibraryView(editor: editor) }
        .sheet(isPresented: $choosing) {
            ClipPicker(editor: editor, title: "素材を選ぶ", verb: "ここに置く", stay: true) { c in
                editor.place(clip: c)
                if let i = editor.pickedItems.first { editor.seek(editor.project.seconds(i.beat + i.length)) }
            }
        }
        .fullScreenCover(item: $voice) { d in ItemVoiceEditor(editor: editor, draft: d) }
        .sheet(item: $spelling) { m in KanaSheet(editor: editor, from: m) }
        .sheet(item: $cutting) { c in ClipEditor(editor: editor, clip: c) }
        .sheet(item: $settings) { t in TrackSettings(editor: editor, id: t.id) }
        .sheet(item: $harmony) { t in HarmonySheet(editor: editor, track: t) }
        .sheet(item: $fx) { t in SoundRack(fx: editor.bind(t.id, \.fx, Effects()), title: t.name, editor: editor, track: t.id, alone: true).presentationDetents([.medium, .large]) }
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie, .audio]) { r in
            guard case .success(let u) = r else { return }
            Task { if let m = await editor.addMedia(u) { editor.place(media: m) } }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 16) {
            Button("見出しの幅", systemImage: "sidebar.left") { wide.toggle() }.foregroundStyle(wide ? Color.accentColor : Color.secondary)
            Menu {
                Section("新しいトラック") {
                    Button("音声トラック", systemImage: "waveform") { editor.newTrack(audio: true) }
                    Button("MIDIトラック（シンセ）", systemImage: "pianokeys") { editor.newTrack(audio: false) }
                }
                Section {
                    Button("素材を聞いて選ぶ", systemImage: "waveform.badge.magnifyingglass") { choosing = true }
                    Button("ライブラリから取り出す", systemImage: "books.vertical") { library = true }
                }
                Section("読み込み済みのファイル") { ForEach(editor.project.media.filter(\.hasSound)) { m in Button(m.name) { editor.place(media: m) } } }
                Button("新しいファイルを選ぶ") { files = true }
            } label: { Label("追加", systemImage: "plus").labelStyle(.titleAndIcon) }
            Spacer()
            Picker("吸着", selection: $snap) {
                Text("1小節").tag(4.0); Text("1/4").tag(1.0); Text("1/8").tag(0.5); Text("1/16").tag(0.25); Text("1/32").tag(0.125)
                Text("3連1/8").tag(1.0 / 3); Text("3連1/16").tag(1.0 / 6); Text("吸着なし").tag(0.0)
            }
            Button("囲んで選択", systemImage: "rectangle.dashed") { boxMode.toggle() }.foregroundStyle(boxMode ? Color.yellow : Color.secondary)
            Button("ミキサー", systemImage: "slider.vertical.3") { withAnimation { dock.toggle() } }.foregroundStyle(dock ? Color.accentColor : Color.secondary)
        }
        .labelStyle(.iconOnly).frame(height: 40).padding(.horizontal, 12)
    }

    /// ミキサーの高さを変えるつまみ
    private var grip: some View {
        ZStack {
            Color(white: 0.18)
            Capsule().fill(Color(white: 0.5)).frame(width: 44, height: 4)
        }
        .frame(height: 16).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { g in
            if dockFrom == nil { dockFrom = dockHeight }
            dockHeight = max(150, min(420, (dockFrom ?? 215) - Double(g.translation.height)))
        }.onEnded { _ in dockFrom = nil })
        .accessibilityLabel("ミキサーの高さ")
    }

    // MARK: トラックの見出し

    private func panels(_ h: Double) -> some View {
        ZStack(alignment: .topLeading) {
            Color(white: 0.1)
            ForEach(Array(tracks.enumerated()), id: \.element.id) { r, t in
                if y(r) < h, y(r) + rowH > ruler { panel(r, t).opacity(lift?.id == t.id ? 0.3 : 1).offset(y: CGFloat(y(r) - ruler)) }
            }
        }
        .frame(width: CGFloat(head), height: CGFloat(max(0, h - ruler)), alignment: .topLeading)
        .clipped().contentShape(Rectangle())
        .coordinateSpace(.named("heads"))
        .gesture(DragGesture(minimumDistance: 6).onChanged { g in
            if headFrom == nil { headFrom = top }
            top = max(0, min(maxTop, (headFrom ?? 0) - Double(g.translation.height)))
        }.onEnded { _ in headFrom = nil })
        .offset(y: CGFloat(ruler))
    }
    /// 持ち上げたトラックを入れるすき間（0なら一番上）
    private func gap(_ l: Lift) -> Int {
        let middle: Double = l.y - l.grip + rowH / 2, k = Int(((middle - ruler + top) / rowH).rounded())
        return k == l.from || k == l.from + 1 ? l.from : max(0, min(tracks.count, k))
    }
    @ViewBuilder private func lifted(_ l: Lift, _ width: Double) -> some View {
        if let t = editor.track(l.id) {
            let k = gap(l)
            if k != l.from { Rectangle().fill(Color.yellow).frame(width: CGFloat(width), height: 4).offset(y: CGFloat(y(k) - 2)).allowsHitTesting(false) }
            HStack(spacing: 8) { Image(systemName: "line.3.horizontal").font(.body.bold()); Text(t.name).font(.callout.bold()).lineLimit(1); Spacer() }
                .foregroundStyle(.black).padding(.horizontal, 8).frame(width: 190, height: CGFloat(rowH) - 8)
                .background(trackColor(l.from), in: .rect(cornerRadius: 8)).shadow(radius: 8)
                .offset(x: 6, y: CGFloat(l.y - l.grip + 4)).allowsHitTesting(false)
        }
    }
    private func panel(_ r: Int, _ t: Track) -> some View {
        HStack(spacing: 4) {
            VStack(spacing: 6) { Text("\(r + 1)").font(.system(size: 10).bold()); Image(systemName: "line.3.horizontal").font(.system(size: 13, weight: .bold)) }.foregroundStyle(.black)
                .frame(width: 24).frame(maxHeight: .infinity).background(trackColor(r)).contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("heads")).onChanged { g in
                    if lift == nil { lift = Lift(id: t.id, from: r, grip: Double(g.startLocation.y) + ruler - y(r), y: Double(g.location.y) + ruler); editor.selected = t.id } else { lift?.y = Double(g.location.y) + ruler }
                }.onEnded { _ in if let l = lift { let k = gap(l); lift = nil; withAnimation(.snappy(duration: 0.2)) { editor.dropTrack(l.id, gap: k) } } })
                .onTapGesture { editor.selected = t.id }
                .accessibilityLabel("トラック\(r + 1)。なぞって並べ替え")
            pressed(HStack(spacing: 4) {
            if wide {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.name).font(.caption2).lineLimit(1)
                    HStack(spacing: 4) {
                        TrackFlag(text: "M", label: "ミュート", on: t.mute, color: .red, width: 24, height: 26) { editor.editTrack(t.id) { $0.mute.toggle() } }
                        TrackFlag(text: "S", label: "ソロ", on: t.solo, color: .yellow, width: 24, height: 26) { editor.editTrack(t.id) { $0.solo.toggle() } }
                        TrackFlag(text: "FX", label: "エフェクト", on: t.fx.active, color: .green, width: 25, height: 26) { fx = t }
                    }
                    VolumeBar(value: editor.bind(t.id, \.volume, 0)).frame(width: 81, height: 18)
                }
            }
            Spacer(minLength: 0)
            Meter(level: { editor.player.meter(r) }, active: editor.playing).frame(width: 5)
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle()), t)
        }
        .frame(width: CGFloat(head) - 1, height: CGFloat(rowH) - 1)
        .background(Color(white: t.id == editor.selected ? 0.36 : 0.22))
    }
    private func pressed<C: View>(_ content: C, _ t: Track) -> some View {
        content
        .onTapGesture {
            editor.selected = t.id
            if boxMode { editor.picked.formUnion(t.items.map(\.id)) }
        }
        .contextMenu {
            Button("トラック設定", systemImage: "gearshape") { settings = t }
            Button("トラックを複製", systemImage: "plus.square.on.square") { editor.duplicateTrack(t.id) }
            Button("ハモリを作る", systemImage: "music.note.list") { harmony = t }
            Button("アイテムを全部選択", systemImage: "checkmark.circle") { editor.selected = t.id; editor.picked = Set(t.items.map(\.id)) }
            Button("上へ", systemImage: "arrow.up") { editor.moveTrack(t.id, -1) }
            Button("下へ", systemImage: "arrow.down") { editor.moveTrack(t.id, 1) }
            Button("削除", systemImage: "trash", role: .destructive) { editor.edit { $0.tracks.removeAll { $0.id == t.id } } }
        }
    }

    // MARK: 下の操作

    private var controls: some View {
        VStack(spacing: 4) {
            if !editor.picked.isEmpty { shape }
            HStack(spacing: 0) {
                act("設定", "slider.horizontal.3", !editor.picked.isEmpty) { sheet = Sheet(ids: editor.picked) }
                act("分割", "scissors") { editor.splitPicked() }
                more("切り抜き", "crop") {
                    Button("切り取る（貼り付けられます）", systemImage: "scissors") { editor.copyPicked(cut: true) }.disabled(editor.picked.isEmpty && editor.range == nil)
                    Section(editor.range == nil ? "先に上の目盛りをなぞって範囲を決めてください" : "選んだ範囲を") {
                        Button("残して、ほかを消す", systemImage: "crop") { editor.carve(.keep) }
                        Button("消す", systemImage: "eraser") { editor.carve(.erase) }
                        Button("新しいトラックへ移す", systemImage: "arrow.turn.down.right") { editor.carve(.move) }
                        Button("新しいトラックへ写す", systemImage: "plus.square.on.square") { editor.carve(.copy) }
                    }.disabled(editor.range == nil)
                    Section("素材にする") {
                        Button("今すぐ素材にする", systemImage: "waveform.badge.plus") { Task { await editor.quickClips() } }
                        Button("波形を見ながら切り出す", systemImage: "waveform.path") { cutting = editor.clipFromItem() }
                        Button("セリフごとに切り出す", systemImage: "text.bubble") { Task { spelling = await editor.material(lines: true) } }
                        Button("五十音に切り抜く", systemImage: "character.book.closed.ja") { Task { spelling = await editor.material(lines: false) } }
                    }
                    Button("選んだものの長さを範囲にする", systemImage: "arrow.left.and.right") { editor.rangeFromPicked() }
                }
                act("声の加工", "waveform.and.mic", editor.picked.count == 1) { if let id = editor.picked.first { Task { voice = await editor.voiceDraft(id) } } }
                more("フェード", "line.diagonal") {
                    Button("フェードアウトを消す", systemImage: "speaker.wave.3") { let p = editor.picked; editor.edit { $0.cutFades(p, head: false, tail: true) } }
                    Button("フェードインを消す", systemImage: "speaker.wave.3") { let p = editor.picked; editor.edit { $0.cutFades(p, head: true, tail: false) } }
                    Button("両方消す", systemImage: "xmark") { let p = editor.picked; editor.edit { $0.cutFades(p, head: true, tail: true) } }
                    Button("最初の状態に戻す", systemImage: "arrow.uturn.backward") { let p = editor.picked; editor.edit { $0.resetFades(p) } }
                }.disabled(editor.picked.isEmpty)
                act("コピー", "doc.on.doc", !editor.picked.isEmpty || editor.range != nil) { editor.copyPicked() }
                more("エフェクト", "fx") {
                    Button("エフェクトをコピー", systemImage: "doc.on.doc") { if let f = editor.pickedItems.first?.fx, !f.rack().isEmpty { Recipes.shared.sound = f } else { editor.message = "選んだ音声にはエフェクトがありません" } }
                    Section(Recipes.shared.sound.map { "コピー中：" + $0.summary } ?? "まだコピーしていません") {
                        Button("貼り付け（今のものに足す）", systemImage: "plus") { editor.pasteSound(editor.picked, replace: false) }
                        Button("貼り付け（入れ替える）", systemImage: "arrow.triangle.2.circlepath") { editor.pasteSound(editor.picked, replace: true) }
                    }.disabled(Recipes.shared.sound == nil)
                    Button("エフェクトを全部外す", systemImage: "xmark", role: .destructive) { editor.editItems(editor.picked) { $0.fx = nil } }
                }.disabled(editor.picked.isEmpty)
                act("貼り付け", "doc.on.clipboard", ClipBoard.shared.item != nil) { editor.paste() }
                act("複製", "plus.square.on.square", !editor.picked.isEmpty) { editor.duplicatePicked() }
                act("削除", "trash", !editor.picked.isEmpty) { editor.deletePicked() }
                more("調べる", "ear") {
                    Button("耳コピする", systemImage: "ear") { asking = EarAsk(job: .notes, item: editor.picked.first) }
                    Button("BPMを測る", systemImage: "metronome") { asking = EarAsk(job: .tempo, item: editor.picked.first) }
                }
                act("解除", "xmark", !editor.picked.isEmpty || editor.range != nil) { editor.picked = []; editor.setRange(nil) }
            }
            Text(hint).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.vertical, 4).padding(.horizontal, 4)
    }
    /// 選択中の音声のピッチ・伸縮・範囲
    private var shape: some View {
        let items = editor.pickedItems, one = items.count == 1 ? items.first : nil
        return HStack(spacing: 5) {
            Picker("ドラッグの動き", selection: $mode) { Text("範囲").tag(Mode.trim); Text("伸縮").tag(Mode.stretch); Text("中身").tag(Mode.slip) }
                .pickerStyle(.segmented).frame(width: 138)
            Spacer(minLength: 0)
            if mode == .slip { slipBar(items) } else { pitchBar(items, one) }
        }.padding(.horizontal, 6)
    }
    /// 鳴り始めの位置（素材の先頭から何ミリ秒か）
    @ViewBuilder private func slipBar(_ items: [Item]) -> some View {
        let first = items.first?.take.offset ?? 0, same = items.allSatisfy { abs($0.take.offset - first) < 0.0005 }
        slip("-10", -0.01); slip("-1", -0.001)
        Menu {
            Button("全部を素材の先頭から鳴らす") { editor.alignPicked(0) }
            Button("全部を先頭のアイテムと同じ位置にそろえる") { editor.alignPicked(first) }
            Button("100ms後ろへ") { editor.slipPicked(0.1) }
            Button("100ms前へ") { editor.slipPicked(-0.1) }
        } label: {
            Text(same ? String(format: "%.0fms", first * 1000) : "ばらばら")
                .font(.caption.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).frame(width: 58, height: 30)
        }
        slip("+1", 0.001); slip("+10", 0.01)
    }
    private func slip(_ s: String, _ d: Double) -> some View {
        Button { editor.slipPicked(d) } label: {
            Text(s).font(.caption.bold()).monospacedDigit().frame(width: 34, height: 30).background(Color(white: 0.25), in: .rect(cornerRadius: 5))
        }.buttonStyle(.plain).accessibilityLabel("鳴り始めを\(s)ミリ秒")
    }
    @ViewBuilder private func pitchBar(_ items: [Item], _ one: Item?) -> some View {
            step("-12", -12); step("-1", -1)
            Menu {
                Button("+0.1半音") { editor.pitchPicked(0.1) }
                Button("-0.1半音") { editor.pitchPicked(-0.1) }
                Picker("ピッチの方式", selection: Binding(get: { items.first?.take.method ?? .voice }, set: { m in editor.editItems(editor.picked) { $0.take.method = m } })) {
                    ForEach(PitchMethod.allCases) { Text($0.label).tag($0) }
                }.pickerStyle(.menu)
                Picker("引き伸ばしの方式", selection: Binding(get: { items.first?.take.stretch ?? .auto }, set: { m in editor.editItems(editor.picked) { $0.take.stretch = m } })) {
                    ForEach(StretchMode.allCases) { Text($0.label).tag($0) }
                }.pickerStyle(.menu)
                if let one { Button("0に戻す") { editor.pitchPicked(-one.take.pitch) } }
            } label: {
                Text(one.map { String(format: "%+g", ($0.take.pitch * 100).rounded() / 100) } ?? "音程")
                    .font(.caption.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).frame(width: 40, height: 30)
            }
            step("+1", 1); step("+12", 12)
            Spacer(minLength: 0)
            Menu {
                Button("削った範囲を戻す") { editor.restorePicked(wholeFile: false) }
                Button("元のファイル全体に戻す") { editor.restorePicked(wholeFile: true) }
                Button("伸縮を戻す（等速）") { editor.resetSpeedPicked() }
                if items.contains(where: { $0.keep != nil }) { Button("声の加工をやめて元に戻す") { editor.unvoicePicked() } }
            } label: { Label("復元", systemImage: "arrow.left.and.right").labelStyle(.titleOnly).font(.caption.bold()).frame(width: 44, height: 30) }
    }
    private func step(_ s: String, _ d: Double) -> some View {
        Button { editor.pitchPicked(d) } label: {
            Text(s).font(.caption.bold()).monospacedDigit().frame(width: 36, height: 30).background(Color(white: 0.25), in: .rect(cornerRadius: 5))
        }.buttonStyle(.plain).accessibilityLabel("ピッチ\(s)半音")
    }
    private func act(_ title: String, _ icon: String, _ on: Bool = true, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17)).frame(height: 20)
                Text(title).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.disabled(!on)
    }
    private func more<C: View>(_ title: String, _ icon: String, @ViewBuilder _ items: () -> C) -> some View {
        Menu { items() } label: {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 17)).frame(height: 20)
                Text(title).font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.7)
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }
    }
    private var hint: String {
        if editor.picked.isEmpty, editor.range != nil, editor.track(editor.selected)?.sings == true { return "範囲の中の音符は、なぞるとまとめて動きます。「切り抜き」で残す・消す・別トラックへ" }
        if boxMode { return "囲んで選択、タップで追加・解除。右上の点線で元に戻る" }
        if !editor.picked.isEmpty { return "\(editor.picked.count)個選択中：" + (mode == .slip ? "ドラッグで、位置はそのまま中の音だけをずらす" : "そのままドラッグで移動、両端で\(stretching ? "伸縮" : "範囲")、上の角でフェード") }
        if let c = ClipBoard.shared.item { return "コピー中：\(c.count)個。トラックを選んで赤い線を合わせ、「貼り付け」" }
        return "音声をタップして選ぶとドラッグで動かせます。左端の≡をなぞるとトラックの並べ替え"
    }

    // MARK: 座標

    private func x(_ beat: Double) -> Double { head + (beat - left) * beatW }
    private func y(_ row: Int) -> Double { ruler + Double(row) * rowH - top }
    private func rowAt(_ p: CGPoint) -> Int? {
        let r = Int(((Double(p.y) - ruler + top) / rowH).rounded(.down))
        return tracks.indices.contains(r) ? r : nil
    }
    private func rect(_ i: Item, _ row: Int) -> CGRect { CGRect(x: x(i.beat), y: y(row) + 2, width: max(3, i.length * beatW), height: rowH - 4) }
    private func hit(_ p: CGPoint) -> Item? {
        guard Double(p.x) > head, let r = rowAt(p) else { return nil }
        return tracks[r].items.sorted { $0.beat < $1.beat }.last { rect($0, r).insetBy(dx: -4, dy: 0).contains(p) }
    }
    private func snapped(_ b: Double) -> Double { snap > 0 ? (b / snap).rounded() * snap : b }

    // MARK: 操作

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0).onChanged { g in
            if zooming { dead = g.startLocation }
            if dead == g.startLocation { return }
            if began != g.startLocation {
                began = g.startLocation; origin = (left, top, beatW); draft = [:]; box = nil; rowShift = 0
                begin(g.startLocation)
            }
            let dx = Double(g.translation.width), dy = Double(g.translation.height)
            switch grab {
            case .none: break
            case .scroll:
                left = max(0, origin.left - dx / beatW)
                top = max(0, min(maxTop, origin.top - dy))
            case .box:
                let a = g.startLocation, b = g.location
                box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            case .range:
                if abs(dx) < 6 { return }
                let b = max(0, snapped(beatAt(g.location)))
                if abs(b - anchor) > 1e-6 { editor.setRange(min(anchor, b)...max(anchor, b)) }
            case .notes: noteShift = abs(dx) > 4 ? snapped(dx / beatW) : 0
            default: if hypot(dx, dy) > 4 { change(dx, dy) }
            }
        }.onEnded { g in
            defer { began = nil; dead = nil; grab = .none; draft = [:]; box = nil; rowShift = 0; noteShift = 0 }
            if zooming || dead == g.startLocation { return }
            if hypot(Double(g.translation.width), Double(g.translation.height)) < 6 { tap(g.location); return }
            if grab == .box, let b = box {
                for (r, t) in tracks.enumerated() { for i in t.items where rect(i, r).intersects(b) { editor.picked.insert(i.id) } }
            } else if grab == .notes, let r = editor.range, let id = editor.selected {
                let d = max(-r.lowerBound, noteShift)
                if d != 0 { editor.edit { $0.moveNotes(id, r, by: d) }; editor.setRange((r.lowerBound + d)...(r.upperBound + d)) }
            } else if !draft.isEmpty { commit() }
        }
    }
    private func beatAt(_ p: CGPoint) -> Double { left + (Double(p.x) - head) / beatW }
    private func tap(_ p: CGPoint) {
        if Double(p.y) < ruler {
            if Double(p.x) > head { editor.seek(editor.project.seconds(max(0, beatAt(p)))) }
            return
        }
        if let r = rowAt(p) { editor.selected = tracks[r].id }
        if let i = hit(p) {
            if boxMode { if editor.picked.contains(i.id) { editor.picked.remove(i.id) } else { editor.picked.insert(i.id) } }
            else { editor.picked = [i.id] }
        } else if !boxMode {
            // 空いた所のタップは、選択を外して再生位置を動かす
            editor.picked = []
            editor.seek(editor.project.seconds(max(0, snapped(beatAt(p)))))
        }
    }
    private func begin(_ p: CGPoint) {
        grab = .none; target = nil
        if Double(p.y) < ruler {
            grab = .range
            anchor = max(0, snapped(beatAt(p)))
            if let r = editor.range {       // 端をつかんだら、その端だけ動かす
                if abs(x(r.lowerBound) - Double(p.x)) < 16 { anchor = r.upperBound }
                else if abs(x(r.upperBound) - Double(p.x)) < 16 { anchor = r.lowerBound }
            }
            return
        }
        if boxMode { grab = .box; return }
        // 範囲の中にある、選択中のトラックの音符はまとめて動かす
        if let row = rowAt(p), Double(p.x) > head, tracks[row].id == editor.selected, tracks[row].sings, let r = editor.range, r.contains(beatAt(p)) { grab = .notes; return }
        // 選択済みの音声の上なら編集、それ以外は画面を動かす
        guard let i = hit(p), let row = rowAt(p), editor.picked.contains(i.id) else { grab = .scroll; return }
        editor.selected = tracks[row].id
        if i.lock { return }
        target = i.id; grab = .move
        if mode == .slip { grab = .slip; return }
        let r = rect(i, row), px = Double(p.x), l = Double(r.minX), w = Double(r.width)
        if w < 40 { return }                // 細いものは移動を優先
        if Double(p.y) < Double(r.minY) + 24 {
            // 上の角：今のフェードの端、または角の近く
            let sec = editor.project.seconds(i.beat + i.length) - editor.project.seconds(i.beat)
            let a = l + i.fadeIn.length / sec * w, b = l + w - i.fadeOut.length / sec * w
            let near = min(22, w * 0.25)
            if abs(px - a) < near || abs(px - b) < near { grab = abs(px - a) <= abs(px - b) ? .fadeIn : .fadeOut; return }
        }
        let edge = min(16, w * 0.2)
        if px < l + edge { grab = .left } else if px > l + w - edge { grab = .right }
    }
    private func change(_ dx: Double, _ dy: Double) {
        let p = editor.project, d = dx / beatW
        let all = editor.pickedItems.filter { !$0.lock }
        guard let main = all.first(where: { $0.id == target }) else { return }
        var out: [UUID: Item] = [:]
        switch grab {
        case .move:
            // スナップオフセットの位置をグリッドに合わせる
            let mark = p.beat(p.seconds(main.beat) + main.snapOffset) - main.beat
            var move = abs(dx) > 4 ? snapped(main.beat + mark + d) - main.beat - mark : 0
            move = max(move, -(all.map(\.beat).min() ?? 0))
            for var i in all { i.beat += move; out[i.id] = i }
            let want = Int((dy / rowH).rounded())
            let rows = tracks.indices.filter { r in tracks[r].items.contains { out[$0.id] != nil } }
            rowShift = rows.allSatisfy { tracks.indices.contains($0 + want) && tracks[$0 + want].mode == .items } ? want : 0
        case .slip:
            // 指と一緒に波形が動く。どの音も素材の中で同じ秒数だけずれる
            let sec = dx / max(1, main.length * beatW) * (p.seconds(main.beat + main.length) - p.seconds(main.beat))
            for i in all { out[i.id] = p.slipped(i, by: -sec * main.take.speed) }
        case .left:
            let to = snapped(main.beat + d) - main.beat
            for i in all {
                out[i.id] = stretching ? p.stretched(i, start: i.beat + to) : p.trimmedStart(i, to: max(p.limits(i).start, i.beat + to))
            }
        case .right:
            let to = snapped(main.beat + main.length + d) - main.beat - main.length
            for var i in all {
                if stretching { out[i.id] = p.stretched(i, end: i.beat + i.length + to); continue }
                i.length = max(0.01, min(p.limits(i).end - i.beat, i.length + to)); out[i.id] = i
            }
        case .fadeIn, .fadeOut:
            for var i in all {
                let len = p.seconds(i.beat + i.length) - p.seconds(i.beat)
                let s = p.seconds(main.beat + main.length) - p.seconds(main.beat)
                let sec = dx / max(1, main.length * beatW) * s
                if grab == .fadeIn { i.fadeIn.length = max(0, min(len, main.fadeIn.length + sec)) }
                else { i.fadeOut.length = max(0, min(len, main.fadeOut.length - sec)) }
                out[i.id] = i
            }
        default: break
        }
        draft = out
    }
    private func commit() {
        let d = draft, shift = rowShift
        editor.edit { p in
            var moved: [(Int, Item)] = []
            for t in p.tracks.indices {
                if shift != 0 {
                    for i in p.tracks[t].items { if let n = d[i.id] { moved.append((t + shift, n)) } }
                    p.tracks[t].items.removeAll { d[$0.id] != nil }
                } else {
                    for i in p.tracks[t].items.indices { if let n = d[p.tracks[t].items[i].id] { p.tracks[t].items[i] = n } }
                }
            }
            for (t, i) in moved where p.tracks.indices.contains(t) { p.tracks[t].items.append(i) }
        }
    }
    private var zoom: some Gesture {
        MagnifyGesture().onChanged { g in
            if !zooming { zooming = true; dead = began; grab = .none; draft = [:]; box = nil; rowShift = 0; noteShift = 0; origin = (left, top, beatW) }
            let px = max(0, Double(g.startLocation.x) - head), at = origin.left + px / origin.beatW
            beatW = max(2, min(1200, origin.beatW * Double(g.magnification)))
            left = max(0, at - px / beatW)
        }.onEnded { _ in zooming = false }
    }

    // MARK: 描画

    private func draw(_ ctx: GraphicsContext, _ s: CGSize) {
        let w = Double(s.width), h = Double(s.height), last = left + (w - head) / beatW
        var body = ctx
        body.clip(to: Path(CGRect(x: head, y: ruler, width: w - head, height: h - ruler)))
        for (r, t) in tracks.enumerated() where y(r) < h && y(r) + rowH > ruler {
            body.fill(Path(CGRect(x: head, y: y(r), width: w, height: rowH - 1)), with: .color(Color(white: t.id == editor.selected ? 0.2 : 0.14)))
        }
        let bars = editor.project.bars(until: last)
        if snap > 0, snap * beatW > 9 {
            var b = floor(left / snap) * snap
            while b < last { body.fill(Path(CGRect(x: x(b), y: ruler, width: 0.5, height: h)), with: .color(Color(white: 0.3))); b += snap }
        }
        for b in bars where b >= left && beatW > 6 { body.fill(Path(CGRect(x: x(b), y: ruler, width: 1, height: h)), with: .color(Color(white: 0.45))) }

        // ドラッグ中の内容を反映した形で描く
        var shown = editor.project
        if !draft.isEmpty {
            var moved: [(Int, Item)] = []
            for t in shown.tracks.indices {
                for i in shown.tracks[t].items { if let n = draft[i.id] { moved.append((t + rowShift, n)) } }
                shown.tracks[t].items.removeAll { draft[$0.id] != nil }
            }
            for (t, i) in moved where shown.tracks.indices.contains(t) { shown.tracks[t].items.append(i) }
        }
        for (r, t) in shown.tracks.enumerated() where y(r) < h && y(r) + rowH > ruler {
            if t.mode == .items {
                for p in shown.placed(t) where x(p.item.beat) < w && x(p.item.beat + p.item.length) > head { item(body, p, r, w) }
            } else {
                notes(body, t, r, w)
            }
        }
        if let box { body.stroke(Path(box), with: .color(.yellow), lineWidth: 1) }

        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: ruler)), with: .color(Color(white: 0.2)))
        if let r = editor.range {
            let a = max(head, x(r.lowerBound)), b = min(w, x(r.upperBound))
            if b > a {
                body.fill(Path(CGRect(x: a, y: ruler, width: b - a, height: h)), with: .color(.white.opacity(0.1)))
                ctx.fill(Path(CGRect(x: a, y: 0, width: b - a, height: ruler)), with: .color((editor.looping ? Color.green : Color.blue).opacity(0.45)))
                for e in [a, b] { ctx.fill(Path(CGRect(x: e - 1, y: 0, width: 2, height: ruler)), with: .color(.white)) }
            }
        }
        var free = -100.0
        for (i, b) in bars.enumerated() where b >= left {
            if x(b) - free < 30 { continue }
            free = x(b)
            ctx.draw(Text("\(i + 1)").font(.caption2), at: CGPoint(x: x(b) + 3, y: ruler / 2), anchor: .leading)
        }
        if tracks.isEmpty { ctx.draw(Text("左上の「追加」から音声を置けます").foregroundStyle(.secondary), at: CGPoint(x: w / 2, y: h / 2)) }
    }

    private func notes(_ ctx: GraphicsContext, _ t: Track, _ row: Int, _ w: Double) {
        if t.mode == .song {
            ctx.draw(Text("曲をそのまま流すトラック").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: head + 8, y: y(row) + rowH / 2), anchor: .leading)
            return
        }
        guard let lo = t.notes.map(\.pitch).min(), let hi = t.notes.map(\.pitch).max() else { return }
        let step = (rowH - 14) / Double(max(12, hi - lo + 1))
        let moving = noteShift != 0 && t.id == editor.selected ? editor.range : nil
        for n in t.notes where x(n.beat) < w && x(n.beat + n.length) > head {
            let d = moving.map { n.beat < $0.upperBound && n.beat + n.length > $0.lowerBound } == true ? noteShift : 0
            let r = CGRect(x: x(n.beat + d), y: y(row) + 6 + Double(hi - n.pitch) * step, width: max(1, n.length * beatW - 1), height: max(1.5, step))
            ctx.fill(Path(r), with: .color(.cyan.opacity(0.7)))
        }
    }

    private func item(_ ctx: GraphicsContext, _ p: Placed, _ row: Int, _ w: Double) {
        let i = p.item, on = editor.picked.contains(i.id)
        guard p.length > 0 else { return }
        let end = editor.project.beat(p.start + p.length)
        let r = CGRect(x: x(i.beat), y: y(row) + 2, width: max(2, (end - i.beat) * beatW), height: rowH - 4)
        ctx.fill(Path(r), with: .color(i.mute ? Color(white: 0.3) : i.isEmpty ? Color(white: 0.38) : Color(red: 0.55, green: 0.62, blue: 0.6)))
        let pxs = Double(r.width) / p.length          // 1秒あたりの幅
        if on, !stretching, !i.isEmpty, !i.loop {
            // 削って隠れている部分を薄く見せる
            let full = editor.project.restored(i), a = editor.project.seconds(full.beat)
            let len = editor.project.seconds(full.beat + full.length) - a
            let q = CGRect(x: x(full.beat), y: Double(r.minY), width: full.length * beatW, height: Double(r.height))
            if len > p.length + 0.01, q.width > r.width + 2 {
                var ghost = ctx
                ghost.opacity = 0.3
                ghost.clip(to: Path(r), options: .inverse)
                ghost.fill(Path(q), with: .color(Color(red: 0.55, green: 0.62, blue: 0.6)))
                wave(ghost, Placed(item: full, start: a, length: len, fadeIn: Fade(length: 0), fadeOut: Fade(length: 0)), q, Double(q.width) / len, w)
            }
        }
        if !i.isEmpty { wave(ctx, p, r, pxs, w) }
        for (f, rising) in [(p.fadeIn, true), (p.fadeOut, false)] where f.length * pxs > 1.5 {
            let fw = f.length * pxs
            let q = CGRect(x: rising ? Double(r.minX) : Double(r.maxX) - fw, y: Double(r.minY), width: fw, height: Double(r.height))
            ctx.fill(fadePath(f, in: q, rising: rising, closed: true), with: .color(.black.opacity(0.3)))
            ctx.stroke(fadePath(f, in: q, rising: rising), with: .color(Color(red: 0.75, green: 0.05, blue: 0.15)), lineWidth: 1.5)
        }
        ctx.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(on ? .orange : .black), lineWidth: on ? 2 : 0.8)
        if r.width > 34 {
            var inner = ctx
            inner.clip(to: Path(r))
            let pitch = i.take.pitch == 0 ? "" : String(format: " %+g", i.take.pitch)
            let rate = abs(i.take.rate - 1) < 0.0005 ? "" : String(format: " ×%.2f", i.take.rate)
            let mark = (i.lock ? "🔒" : "") + (i.keep != nil ? "🎤" : "") + (i.sung?.weak == true ? "⚠️" : "")
            let name = mark + (i.isEmpty ? "空" : "") + (i.isEmpty && i.sung == nil ? "" : i.take.name) + pitch + rate
            inner.draw(Text(name).font(.system(size: 10)).foregroundStyle(.white), at: CGPoint(x: max(Double(r.minX), head) + 4, y: Double(r.minY) + 8), anchor: .leading)
        }
    }

    private func wave(_ ctx: GraphicsContext, _ p: Placed, _ r: CGRect, _ pxs: Double, _ w: Double) {
        let t = p.item.take
        guard let g = editor.project.region(t), let peaks = editor.peaks[g.media] else { return }
        let gain = pow(10, (t.volume + p.item.volume) / 20), mid = Double(r.midY), half = Double(r.height) / 2 - 2
        let from = max(0, Int(head - Double(r.minX))), to = min(Int(r.width), Int(w - Double(r.minX)))
        guard from < to else { return }
        let per = t.speed / pxs                        // 1pt分のソース秒数
        let count = max(1, min(4000, Int(per * 1000)))
        var path = Path()
        for px in from..<to {
            var q = t.offset + Double(px) * per
            if p.item.loop { q = q.truncatingRemainder(dividingBy: g.length); if q < 0 { q += g.length } }
            if q < 0 || q >= g.length { continue }
            let at = Int((g.start + (t.reverse ? g.length - q - per : q)) * 1000)
            var v: Float = 0
            for k in stride(from: max(0, at), to: min(peaks.count, at + count), by: max(1, count / 24)) { v = max(v, peaks[k]) }
            let f = fadeGain(Double(px) / pxs, p.length, p.fadeIn, p.fadeOut)
            let a = max(0.5, min(1, Double(v) * gain * f) * half)
            path.addRect(CGRect(x: Double(r.minX) + Double(px), y: mid - a, width: 1, height: a * 2))
        }
        ctx.fill(path, with: .color(Color(white: 0.12)))
    }
}
