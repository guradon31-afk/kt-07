import SwiftUI

/// 小さい画面で映像を作って見せる。計算は裏で行い、間に合わないコマは飛ばす
@MainActor
final class Projector {
    let layer = CALayer()
    private var stage: Stage?
    private var reel: Reel?
    private let queue = DispatchQueue(label: "projector", qos: .userInitiated)
    private var busy = false, again = false, shown = -1.0
    private var media: [Media] = []
    private var job: Task<Void, Never>?
    private final class Memory: @unchecked Sendable { var last: [UUID: (UUID, (Picture, Double, Double))] = [:] }
    private let memory = Memory()

    init() { layer.contentsGravity = .resizeAspect; layer.backgroundColor = UIColor.black.cgColor }

    func update(_ p: Project, _ dir: URL) {
        job?.cancel()
        job = Task {
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return }
            guard let s = try? await Task.detachedValue({ Stage(p) }), !Task.isCancelled else { return }
            if reel == nil || media != p.media {
                let r = reel ?? Reel(limitMB: max(60, min(200, MediaIO.freeMemory / 6)), fps: 30)
                await r.open(p.media, in: dir)
                reel = r; media = p.media
            }
            stage = s; shown = -1
        }
    }
    func tick(_ t: Double, playing: Bool) {
        guard let stage, let reel, t != shown else { return }
        if busy { return }
        busy = true; shown = t
        let s = stage.settings, k = 640 / Double(max(s.width, s.height)), w = Int(Double(s.width) * k), h = Int(Double(s.height) * k), memory = memory
        queue.async { [weak self] in
            let c = Picture(w, h), cw = Double(c.w), ch = Double(c.h), list = stage.layers(t + 1 / 60)
            c.fill(s)
            c.draw(list, threads: 2) { l in
                if let f = reel.frame(l, cw, ch, wait: !playing) { memory.last[l.track] = (l.media, f); return f }
                guard let m = memory.last[l.track], m.0 == l.media else { return nil }
                return m.1
            }
            if playing { for d in [0.3, 0.7, 1.1] { for l in stage.layers(t + d) { reel.prepare(l, cw, ch) } } }
            var d = Data(count: c.w * c.h * 4)
            d.withUnsafeMutableBytes { p in if let a = p.bindMemory(to: UInt8.self).baseAddress { kp_rgba(c.image, a, Int32(c.w * 4)) } }
            let img = CGDataProvider(data: d as CFData).flatMap {
                CGImage(width: c.w, height: c.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: c.w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true); self.layer.contents = img; CATransaction.commit()
                self.busy = false
            }
        }
    }
    func purge() { reel?.purge(); let m = memory; queue.async { m.last = [:] } }
}

private struct ProjectorView: UIViewRepresentable {
    let editor: Editor
    let projector: Projector
    final class Box: UIView {
        var link: CADisplayLink?, beat: (() -> Void)?
        weak var screen: CALayer?
        override func layoutSubviews() { super.layoutSubviews(); screen?.frame = bounds }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            link?.invalidate(); link = nil
            guard window != nil else { return }
            let l = CADisplayLink(target: self, selector: #selector(step))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            l.add(to: .main, forMode: .common); link = l
        }
        @objc func step() { beat?() }
    }
    func makeUIView(context: Context) -> Box {
        let b = Box(); b.layer.addSublayer(projector.layer); b.screen = projector.layer
        b.beat = { [weak editor, weak projector] in guard let editor, let projector else { return }; projector.tick(editor.player.seconds, playing: editor.playing) }
        return b
    }
    func updateUIView(_ v: Box, context: Context) {}
    static func dismantleUIView(_ v: Box, coordinator: ()) { v.link?.invalidate(); v.link = nil }
}

struct VideoView: View {
    let editor: Editor
    @State private var projector = Projector()
    @State private var picked: UUID?
    @State private var detail: Pick?
    @State private var output = false
    @State private var hold: TrackVideo?         // 動かし始めたときの形
    private struct Pick: Identifiable { var id: UUID }
    private var film: [Track] { editor.project.tracks.filter { editor.project.hasFilm($0) } }

    var body: some View {
        let list = film, s = editor.project.video
        VStack(spacing: 0) {
            screen(CGFloat(s.width) / CGFloat(max(1, s.height)))
            HStack {
                Menu("画面分割", systemImage: "rectangle.split.2x2") {
                    Button("映すトラックを等分して並べる") { editor.edit { $0.tile(list.filter(\.video.on).map(\.id)) } }
                    Button("全部を全画面に戻す") { each(list) { $0.x = 0; $0.y = 0; $0.w = 1; $0.h = 1; $0.clip = false } }
                }.disabled(list.isEmpty)
                Spacer()
                Button("動画の設定・書き出し", systemImage: "film") { output = true }
            }.font(.subheadline).padding(.horizontal).padding(.vertical, 8)
            List {
                if list.isEmpty {
                    ContentUnavailableView("映像のあるトラックがありません", systemImage: "film", description: Text("「素材」で動画から切り出した素材を、「トラック」で割り当てると、音符に合わせてここに映ります"))
                }
                ForEach(list) { t in row(t) }
            }.listStyle(.plain)
        }
        .onAppear { projector.update(editor.project, editor.dir) }
        .onChange(of: editor.project) { _, p in projector.update(p, editor.dir) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in projector.purge() }
        .sheet(item: $detail) { p in
            TrackVideoSheet(editor: editor, id: p.id)
                .presentationDetents([.fraction(0.5), .large]).presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.5)))
        }
        .sheet(isPresented: $output) { FilmSheet(editor: editor) }
    }
    private func each(_ l: [Track], _ f: (inout TrackVideo) -> Void) {
        let ids = Set(l.map(\.id))
        editor.edit { p in for i in p.tracks.indices where ids.contains(p.tracks[i].id) { f(&p.tracks[i].video) } }
    }
    private func row(_ t: Track) -> some View {
        HStack(spacing: 12) {
            Button(t.video.on ? "映っている" : "隠している", systemImage: t.video.on ? "eye" : "eye.slash") { editor.editTrack(t.id) { $0.video.on.toggle() } }
                .labelStyle(.iconOnly).foregroundStyle(t.video.on ? Color.accentColor : Color.secondary).buttonStyle(.borderless)
            VStack(alignment: .leading) {
                Text(t.name).lineLimit(1)
                Text(t.video.flip.label + (t.video.motion.on ? "・動きあり" : "") + (t.mute && !t.video.evenMuted ? "・ミュート中なので映りません" : "")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("設定", systemImage: "slider.horizontal.3") { picked = t.id; detail = Pick(id: t.id) }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture { picked = picked == t.id ? nil : t.id }
        .listRowBackground(picked == t.id ? Color.accentColor.opacity(0.18) : Color.clear)
    }

    private func screen(_ ratio: CGFloat) -> some View {
        ProjectorView(editor: editor, projector: projector)
            .aspectRatio(ratio, contentMode: .fit)
            .overlay { GeometryReader { g in frame(g.size) } }
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: 300)
            .background(Color.black)
            .accessibilityLabel("映像のプレビュー")
    }
    /// 選んだトラックの枠。中をなぞると移動、右下の丸で大きさ
    @ViewBuilder private func frame(_ size: CGSize) -> some View {
        if let id = picked, let t = editor.track(id), editor.project.hasFilm(t) {
            let v = t.video, w = v.w * size.width, h = v.h * size.height
            Rectangle().strokeBorder(Color.yellow, lineWidth: 2).contentShape(Rectangle())
                .frame(width: max(24, w), height: max(24, h))
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(Color.yellow).frame(width: 18, height: 18).padding(13).contentShape(Rectangle())
                        .gesture(DragGesture(coordinateSpace: .global).onChanged { d in
                            let o = hold ?? v; hold = o
                            // 縦横の比は保つ
                            let k = max(0.05, max((o.w * size.width + d.translation.width) / (o.w * size.width), (o.h * size.height + d.translation.height) / (o.h * size.height)) )
                            editor.editTrack(id) { $0.video.w = min(3, max(0.03, o.w * k)); $0.video.h = min(3, max(0.03, o.h * k)) }
                        }.onEnded { _ in hold = nil })
                        .accessibilityLabel("大きさを変える")
                }
                .position(x: (v.x + v.w / 2) * size.width, y: (v.y + v.h / 2) * size.height)
                .gesture(DragGesture(coordinateSpace: .global).onChanged { d in
                    let o = hold ?? v; hold = o
                    editor.editTrack(id) {
                        $0.video.x = snap(o.x + d.translation.width / size.width, o.w)
                        $0.video.y = snap(o.y + d.translation.height / size.height, o.h)
                    }
                }.onEnded { _ in hold = nil })
        }
    }
    /// 画面の端と中央に吸い付く
    private func snap(_ p: Double, _ w: Double) -> Double {
        for c in [0, 1 - w, (1 - w) / 2] where abs(p - c) < 0.015 { return c }
        return max(-w + 0.02, min(0.98, p))
    }
}

struct TrackVideoSheet: View {
    let editor: Editor
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    private func bind<T>(_ k: WritableKeyPath<TrackVideo, T>) -> Binding<T> {
        let key = (\Track.video).appending(path: k)
        return editor.bind(id, key, TrackVideo()[keyPath: k])
    }
    var body: some View {
        let v = editor.track(id)?.video ?? TrackVideo()
        NavigationStack {
            Form {
                Section("音が鳴るたびに") {
                    Picker("反転", selection: bind(\.flip)) { ForEach(Flip.allCases) { Text($0.label).tag($0) } }
                    Picker("音と音の間", selection: bind(\.gap)) { ForEach(Gap.allCases) { Text($0.label).tag($0) } }
                }
                motion(v)
                Section("位置と大きさ") {
                    HStack {
                        Button("全画面") { editor.editTrack(id) { $0.video.x = 0; $0.video.y = 0; $0.video.w = 1; $0.video.h = 1 } }
                        Spacer()
                        Button("中央に") { editor.editTrack(id) { $0.video.x = (1 - $0.video.w) / 2; $0.video.y = (1 - $0.video.h) / 2 } }
                    }.buttonStyle(.bordered)
                    Knob(title: "横の位置", value: bind(\.x), range: -1...1, format: "%.3f")
                    Knob(title: "縦の位置", value: bind(\.y), range: -1...1, format: "%.3f")
                    Knob(title: "枠の幅", value: bind(\.w), range: 0.03...2, format: "%.3f")
                    Knob(title: "枠の高さ", value: bind(\.h), range: 0.03...2, format: "%.3f")
                    Toggle("枠いっぱいに広げる（はみ出しは切る）", isOn: bind(\.fill))
                    Toggle("動いても枠の外へ出さない", isOn: bind(\.clip))
                    Stepper("重なり順：\(v.order)（大きいほど手前）", value: bind(\.order), in: -50...50)
                }
                Section("枠の中の映像") {
                    Knob(title: "寄り（倍）", value: bind(\.zoom), range: 0.2...5, format: "%.2f")
                    Knob(title: "左右の位置", value: bind(\.panX), range: -1...1, format: "%.2f")
                    Knob(title: "上下の位置", value: bind(\.panY), range: -1...1, format: "%.2f")
                    Knob(title: "不透明度", value: bind(\.opacity), range: 0...1, format: "%.2f")
                }
                Section {
                    Knob(title: "映像だけずらす（秒）", value: bind(\.shift), range: -0.3...0.3, format: "%.3f")
                    Toggle("ミュート中でも映す", isOn: bind(\.evenMuted))
                    Button("反転と動きを、ほかの映像トラックにもコピー") {
                        editor.edit { p in for i in p.tracks.indices where p.tracks[i].id != id { p.tracks[i].video.flip = v.flip; p.tracks[i].video.gap = v.gap; p.tracks[i].video.motion = v.motion } }
                    }
                }
            }
            .navigationTitle(editor.track(id)?.name ?? "").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完了") { dismiss() } }
        }
    }
    @ViewBuilder private func motion(_ v: TrackVideo) -> some View {
        Section {
            Toggle("動きを付ける", isOn: bind(\.motion.on))
            Menu("よく使う動きから選ぶ") {
                ForEach(Motion.presets, id: \.0) { p in Button(p.0) { editor.editTrack(id) { $0.video.motion = p.1 } } }
            }
            if v.motion.on {
                Knob(title: "かける時間（秒）", value: bind(\.motion.seconds), range: 0.03...2, format: "%.2f")
                Knob(title: "大きさ（倍）", value: bind(\.motion.scale), range: 0.05...3, format: "%.2f")
                Knob(title: "横のずれ", value: bind(\.motion.x), range: -2...2, format: "%.2f")
                Knob(title: "縦のずれ", value: bind(\.motion.y), range: -2...2, format: "%.2f")
                Knob(title: "回転（度）", value: bind(\.motion.turn), range: -360...360, format: "%.0f")
                Knob(title: "不透明度", value: bind(\.motion.opacity), range: 0...1, format: "%.2f")
                Picker("イージング", selection: bind(\.motion.ease.kind)) { ForEach(EaseKind.allCases) { Text($0.label).tag($0) } }
                if v.motion.ease.kind != .linear, v.motion.ease.kind != .curve {
                    Picker("向き", selection: bind(\.motion.ease.side)) { ForEach(EaseSide.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
                }
                EaseGraph(ease: bind(\.motion.ease)).frame(height: 190)
            }
        } header: { Text("出だしの動き") } footer: { if v.motion.on { Text("音が鳴った瞬間はこの状態で映り、決めた時間をかけて元の位置に戻ります") } }
    }
}

/// 緩急のグラフ。「自分で描く」のときは2つの点をなぞって形を変える
private struct EaseGraph: View {
    @Binding var ease: Ease
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 40, h = g.size.height * 0.6, x0 = 20.0, y0 = g.size.height * 0.8
            let at = { (x: Double, y: Double) in CGPoint(x: x0 + x * w, y: y0 - y * h) }
            Path { p in p.addRect(CGRect(x: x0, y: y0 - h, width: w, height: h)) }.stroke(Color.secondary.opacity(0.4))
            Path { p in for i in 0...100 { let t = Double(i) / 100, q = at(t, ease.at(t)); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } } }.stroke(Color.accentColor, lineWidth: 3)
            if ease.kind == .curve {
                Path { p in p.move(to: at(0, 0)); p.addLine(to: at(ease.x1, ease.y1)); p.move(to: at(1, 1)); p.addLine(to: at(ease.x2, ease.y2)) }.stroke(Color.yellow)
                dot(at(ease.x1, ease.y1)) { q in ease.x1 = max(0, min(1, (q.x - x0) / w)); ease.y1 = max(-0.6, min(1.6, (y0 - q.y) / h)) }
                dot(at(ease.x2, ease.y2)) { q in ease.x2 = max(0, min(1, (q.x - x0) / w)); ease.y2 = max(-0.6, min(1.6, (y0 - q.y) / h)) }
            }
        }.coordinateSpace(name: "graph")
    }
    private func dot(_ p: CGPoint, _ move: @escaping (CGPoint) -> Void) -> some View {
        Circle().fill(Color.yellow).frame(width: 20, height: 20).padding(12).contentShape(Rectangle()).position(p)
            .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("graph")).onChanged { move($0.location) })
    }
}

/// 画面の大きさと書き出しの設定
struct FilmSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    private let work = Filmer.shared
    private static let sizes = [(1920, 1080), (1280, 720), (1440, 1080), (960, 720), (1080, 1920), (1080, 1080), (2560, 1440)]
    private func bind<T>(_ k: WritableKeyPath<VideoSettings, T>) -> Binding<T> {
        Binding(get: { editor.project.video[keyPath: k] }, set: { v in editor.edit { $0.video[keyPath: k] = v } })
    }
    var body: some View {
        let s = editor.project.video
        NavigationStack {
            Form {
                if work.running { progress }
                else {
                    if let u = work.result, work.project == editor.project.id {
                        Section { Label("書き出しが終わりました", systemImage: "checkmark.circle.fill").foregroundStyle(.green); ShareLink("保存・共有", item: u) } footer: { Text("「ファイル」アプリのKiteの「exports」にも入っています") }
                    }
                    picture(s)
                    press(s)
                    Section {
                        Button("MP4を書き出す") { work.start(editor) }.frame(maxWidth: .infinity).disabled(!editor.project.tracks.contains { editor.project.hasFilm($0) })
                    } footer: { Text("この画面を閉じても、ほかのアプリに切り替えても続きます") }
                }
            }
            .navigationTitle("動画の設定・書き出し").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { dismiss() } }
            .alert("お知らせ", isPresented: Binding(get: { work.error != nil }, set: { if !$0 { work.error = nil } })) { Button("OK") {} } message: { Text(work.error ?? "") }
        }
    }
    private var progress: some View {
        Section {
            Text(work.paused ? "一時停止中" : work.stage)
            ProgressView(value: work.done)
            HStack { Text("\(Int(work.done * 100))%"); Spacer(); if work.speed > 0 { Text(String(format: "毎秒%.1fコマ", work.speed)) } }.font(.caption).foregroundStyle(.secondary)
            if work.paused { Button("続きから再開") { work.resume() } }
            Button("中止", role: .destructive) { work.cancel() }
        } footer: { Text("この画面を閉じても、ほかのアプリに切り替えても続きます。アプリ一覧からKiteを消すと止まります") }
    }
    private func picture(_ s: VideoSettings) -> some View {
        Section("画面") {
            Picker("大きさ", selection: Binding(get: { "\(s.width)×\(s.height)" }, set: { v in
                if let z = Self.sizes.first(where: { "\($0.0)×\($0.1)" == v }) { editor.edit { $0.video.width = z.0; $0.video.height = z.1 } }
            })) { ForEach(Self.sizes.map { "\($0.0)×\($0.1)" }, id: \.self) { Text($0) } }
            Picker("コマ数（毎秒）", selection: bind(\.fps)) { ForEach([24, 30, 60], id: \.self) { Text("\($0)").tag($0) } }
            ColorPicker("背景の色", selection: Binding(get: { Color(red: s.red, green: s.green, blue: s.blue) }, set: { c in
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
                editor.edit { $0.video.red = min(1, max(0, r)); $0.video.green = min(1, max(0, g)); $0.video.blue = min(1, max(0, b)) }
            }), supportsOpacity: false)
        }
    }
    @ViewBuilder private func press(_ s: VideoSettings) -> some View {
        let c = s.encoding
        Section {
            Picker("方式", selection: bind(\.encoding.x264)) { Text("x264").tag(true); Text("標準（速い）").tag(false) }.pickerStyle(.segmented)
            Picker("モード", selection: bind(\.encoding.mode)) { ForEach(Encoding.Mode.allCases) { if c.x264 || $0 != .twoPass { Text($0.label).tag($0) } } }
            if c.mode == .quality { Knob(title: "CRF（小さいほど高画質）", value: bind(\.encoding.crf), range: 0...40, format: "%.1f") }
            else { LabeledContent("映像 kbps") { number(\.encoding.bitrate, 100...100_000) } }
            if c.x264 {
                Picker("プリセット（下ほど遅くて高圧縮）", selection: bind(\.encoding.preset)) { ForEach(Encoding.presets, id: \.self) { Text($0) } }
                Picker("tune", selection: bind(\.encoding.tune)) { ForEach(Encoding.tunes, id: \.self) { Text($0) } }
                Picker("プロファイル", selection: bind(\.encoding.profile)) { ForEach(Encoding.profiles, id: \.self) { Text($0) } }
            }
            Picker("音声 AAC kbps", selection: bind(\.encoding.audio)) { ForEach([128, 192, 256, 320], id: \.self) { Text("\($0)").tag($0) } }
        } header: { Text("圧縮") } footer: { Text(c.x264 ? "CPUで計算するので、長い動画は時間がかかり、本体も熱くなります" : "iPhoneの圧縮回路を使います。速い代わりに、同じ容量ならx264より画質が落ちます") }
        if c.x264 {
            Section {
                Stepper("キーフレーム間隔：\(c.keyint)", value: bind(\.encoding.keyint), in: 10...600, step: 10)
                Stepper("Bフレーム：\(c.bframes)", value: bind(\.encoding.bframes), in: 0...16)
                Stepper("参照フレーム：\(c.ref == 0 ? "プリセットのまま" : "\(c.ref)")", value: bind(\.encoding.ref), in: 0...16)
                TextField("追加コマンド（例: --aq-mode 3 --psy-rd 0.4,0）", text: bind(\.encoding.extra), axis: .vertical)
                    .font(.callout.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: c.extra) { _, v in
                        // 自動で全角の線に変わるのを戻す
                        let f = v.replacingOccurrences(of: "—", with: "--").replacingOccurrences(of: "–", with: "--"); if f != v { editor.edit { $0.video.encoding.extra = f } }
                    }
            } header: { Text("x264の詳しい設定") }
        }
    }
    private func number(_ k: WritableKeyPath<VideoSettings, Int>, _ r: ClosedRange<Int>) -> some View {
        TextField("", value: Binding(get: { editor.project.video[keyPath: k] }, set: { v in editor.edit { $0.video[keyPath: k] = max(r.lowerBound, min(r.upperBound, v)) } }), format: .number.grouping(.never))
            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
    }
}
