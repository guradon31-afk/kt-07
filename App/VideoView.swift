import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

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
    private final class Memory: @unchecked Sendable { var last: [UUID: (UUID, (Still, Double, Double))] = [:] }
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
            let c = Still(w, h), cw = Double(c.w), ch = Double(c.h), list = stage.layers(t + 1 / 60)
            c.fill(s)
            c.draw(list, threads: 2) { l in
                if let f = reel.frame(l, cw, ch, wait: !playing) { memory.last[l.track] = (l.media, f); return f }
                guard let m = memory.last[l.track], m.0 == l.media else { return nil }
                return m.1
            }
            if playing { for d in [0.3, 0.7, 1.1] { for l in stage.layers(t + d) { reel.prepare(l, cw, ch) } } }
            let img = Drawing.image(c)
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
    @State private var mode = 0                  // 0:レイヤー 1:トラックの映像
    @State private var picked: UUID?
    @State private var detail: Pick?
    @State private var output = false
    @State private var photo: PhotosPickerItem?
    @State private var photos = false
    @State private var files = false
    @State private var shot: URL?
    @State private var hold: TrackVideo?         // 動かし始めたときの形
    @State private var held: VisualObject?
    private struct Pick: Identifiable { var id: UUID; var track: Bool }
    private var film: [Track] { editor.project.tracks.filter { editor.project.hasFilm($0) } }

    var body: some View {
        let s = editor.project.video
        VStack(spacing: 0) {
            screen(CGFloat(s.width) / CGFloat(max(1, s.height)))
            bar
            Picker("表示", selection: $mode) { Text("レイヤー").tag(0); Text("トラックの映像").tag(1) }
                .pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 6)
            if mode == 0 {
                tools
                LayerTimeline(editor: editor, picked: $picked, open: { detail = Pick(id: $0, track: false) })
            } else { tracks }
        }
        .onAppear { projector.update(editor.project, editor.dir) }
        .onChange(of: editor.project) { _, p in projector.update(p, editor.dir) }
        .onChange(of: mode) { _, _ in picked = nil }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in projector.purge() }
        .sheet(item: $detail) { p in
            Group { if p.track { TrackVideoSheet(editor: editor, id: p.id) } else { ObjectSheet(editor: editor, id: p.id) } }
                .presentationDetents([.fraction(0.5), .large]).presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.5)))
        }
        .sheet(isPresented: $output) { FilmSheet(editor: editor) }
        .sheet(isPresented: Binding(get: { shot != nil }, set: { if !$0 { shot = nil } })) {
            VStack(spacing: 16) {
                if let u = shot {
                    AsyncImage(url: u) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }.frame(maxHeight: 220)
                    ShareLink("保存・共有", item: u).buttonStyle(.borderedProminent)
                    Text("「ファイル」アプリのKiteの「exports」にも入っています").font(.caption).foregroundStyle(.secondary)
                }
            }.padding().presentationDetents([.height(380)])
        }
        .photosPicker(isPresented: $photos, selection: $photo, matching: .any(of: [.videos, .images]))
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task {
                do {
                    if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                        guard let m = try await item.loadTransferable(type: PickedMovie.self) else { return }
                        await add(m.url); try? FileManager.default.removeItem(at: m.url.deletingLastPathComponent())
                    } else if let d = try await item.loadTransferable(type: Data.self) {
                        let ext = item.supportedContentTypes.compactMap(\.preferredFilenameExtension).first ?? "png"
                        let u = FileManager.default.temporaryDirectory.appendingPathComponent("画像.\(ext)")
                        try d.write(to: u); await add(u); try? FileManager.default.removeItem(at: u)
                    }
                } catch { editor.message = "取り出せませんでした: \(error.localizedDescription)" }
            }
        }
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie, .image]) { r in if case .success(let u) = r { Task { await add(u) } } }
    }
    private func add(_ u: URL) async {
        guard let m = await editor.addMedia(u) else { return }
        guard m.hasVideo || m.still else { editor.message = "映像が入っていません"; return }
        picked = await editor.put(m)
    }

    private var bar: some View {
        HStack(spacing: 18) {
            Menu("追加", systemImage: "plus.circle.fill") {
                Button("写真から動画・画像", systemImage: "photo") { mode = 0; photos = true }
                Button("ファイルから動画・画像", systemImage: "folder") { mode = 0; files = true }
                let old = editor.project.media.filter { $0.hasVideo || $0.still }
                if !old.isEmpty { Menu("読み込み済みから", systemImage: "tray.full") { ForEach(old) { m in Button(m.name, systemImage: m.still ? "photo" : "film") { mode = 0; Task { picked = await editor.put(m) } } } } }
                Button("文字", systemImage: "textformat") {
                    mode = 0
                    var o = VisualObject(name: "文字", kind: .text); o.video.fill = false; o.video.flip = .none; Drawing.wrap(&o, editor.project.video)
                    o.video.x = (1 - o.video.w) / 2; o.video.y = (1 - o.video.h) / 2
                    let id = editor.put(o, seconds: 3); picked = id; detail = Pick(id: id, track: false)
                }
                Button("図形", systemImage: "square.on.circle") {
                    mode = 0
                    var o = VisualObject(name: "図形", kind: .shape); let s = editor.project.video
                    o.video.flip = .none; o.video.h = 0.4; o.video.w = 0.4 * Double(s.height) / Double(s.width); o.video.x = (1 - o.video.w) / 2; o.video.y = 0.3
                    picked = editor.put(o, seconds: 3)
                }
            }
            Spacer()
            Menu("コマを保存", systemImage: "camera") {
                Button("今のコマをPNGで保存") { save(true) }
                Button("今のコマをJPEGで保存") { save(false) }
            }
            Button("書き出し", systemImage: "film") { output = true }
        }.font(.subheadline).padding(.horizontal).padding(.vertical, 8)
    }
    private func save(_ png: Bool) {
        let p = editor.project, d = editor.dir, t = editor.player.seconds + 1 / 60
        if editor.playing { editor.toggle() }
        Task { do { shot = try await Task.detachedValue { try await Drawing.snapshot(p, d, at: t, png: png) } } catch { editor.message = error.localizedDescription } }
    }
    private var tools: some View {
        let o = editor.object(picked)
        return HStack(spacing: 22) {
            Button("設定", systemImage: "slider.horizontal.3") { if let o { detail = Pick(id: o.id, track: false) } }
            Button("分割", systemImage: "scissors") {
                guard let o else { return }
                let b = editor.project.beat(editor.player.seconds)
                guard let (l, r) = editor.project.split(o, at: b) else { editor.message = "赤い線を、選んだものの上に置いてください"; return }
                editor.edit { p in if let i = p.objects.firstIndex(where: { $0.id == o.id }) { p.objects[i] = l; p.objects.append(r) } }
                picked = r.id
            }
            Button("複製", systemImage: "plus.square.on.square") {
                guard var n = o else { return }
                n.id = UUID(); n.beat += n.length; n.layer = editor.project.objects.contains { $0.layer == n.layer && $0.beat < n.beat + n.length - 1e-6 && $0.beat + $0.length > n.beat + 1e-6 } ? editor.project.freeLayer(n.beat, n.beat + n.length) : n.layer
                editor.edit { $0.objects.append(n) }; picked = n.id
            }
            Button("削除", systemImage: "trash") { editor.edit { $0.objects.removeAll { $0.id == picked } }; picked = nil }
            Spacer()
            Text(o.map { $0.kind == .text ? $0.caption.text : $0.name } ?? "選択なし").font(.caption).lineLimit(1).foregroundStyle(.secondary)
        }
        .labelStyle(.iconOnly).disabled(o == nil).padding(.horizontal).padding(.vertical, 6)
    }

    // MARK: トラックの映像

    private var tracks: some View {
        let list = film
        return VStack(spacing: 0) {
            Menu("画面分割", systemImage: "rectangle.split.2x2") {
                Button("映すトラックを等分して並べる") { editor.edit { $0.tile(list.filter(\.video.on).map(\.id)) } }
                Button("全部を全画面に戻す") { each(list) { $0.x = 0; $0.y = 0; $0.w = 1; $0.h = 1; $0.clip = false } }
            }.font(.subheadline).disabled(list.isEmpty).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 6)
            List {
                if list.isEmpty {
                    ContentUnavailableView("映像のあるトラックがありません", systemImage: "film", description: Text("動画から切り出した素材をトラックに割り当てると、音符に合わせて映ります。音と関係なく作るときは「レイヤー」を使ってください"))
                }
                ForEach(list) { t in row(t) }
            }.listStyle(.plain)
        }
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
            Button("設定", systemImage: "slider.horizontal.3") { picked = t.id; detail = Pick(id: t.id, track: true) }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
        .contentShape(Rectangle())
        .onTapGesture { picked = picked == t.id ? nil : t.id }
        .listRowBackground(picked == t.id ? Color.accentColor.opacity(0.18) : Color.clear)
    }

    // MARK: プレビュー

    private func screen(_ ratio: CGFloat) -> some View {
        ProjectorView(editor: editor, projector: projector)
            .aspectRatio(ratio, contentMode: .fit)
            .overlay { GeometryReader { g in frame(g.size) } }
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: 280)
            .background(Color.black)
            .accessibilityLabel("映像のプレビュー")
    }
    private var shape: TrackVideo? {
        if mode == 0 { return editor.object(picked)?.video }
        guard let t = editor.track(picked), editor.project.hasFilm(t) else { return nil }
        return t.video
    }
    private func move(_ x: Double, _ y: Double) {
        guard let id = picked else { return }
        if mode == 0 { editor.editObject(id) { $0.video.x = x; $0.video.y = y } } else { editor.editTrack(id) { $0.video.x = x; $0.video.y = y } }
    }
    private func grow(_ k: Double, _ size: CGSize) {
        guard let id = picked else { return }
        if mode == 0 {
            guard let o = held else { return }
            // 左上を止めて大きさを変える
            let k = max(0.02, min(4 / max(o.video.w, o.video.h), k))
            editor.edit { p in if let i = p.objects.firstIndex(where: { $0.id == id }) { var n = o; n.resize(k); p.objects[i].video.w = n.video.w; p.objects[i].video.h = n.video.h; p.objects[i].caption.size = n.caption.size } }
        } else if let o = hold { editor.editTrack(id) { $0.video.w = min(3, max(0.03, o.w * k)); $0.video.h = min(3, max(0.03, o.h * k)) } }
    }
    /// 選んだものの枠。中をなぞると移動、右下の丸で大きさ
    @ViewBuilder private func frame(_ size: CGSize) -> some View {
        if let v = shape {
            let w = v.w * size.width, h = v.h * size.height
            Rectangle().strokeBorder(Color.yellow, lineWidth: 2).contentShape(Rectangle())
                .frame(width: max(24, w), height: max(24, h))
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(Color.yellow).frame(width: 18, height: 18).padding(13).contentShape(Rectangle())
                        .gesture(DragGesture(coordinateSpace: .global).onChanged { d in
                            let o = hold ?? v; hold = o; if held == nil { held = editor.object(picked) }
                            let a = (o.w * size.width + d.translation.width) / max(1, o.w * size.width), b = (o.h * size.height + d.translation.height) / max(1, o.h * size.height)
                            grow(max(a, b), size)
                        }.onEnded { _ in hold = nil; held = nil })
                        .accessibilityLabel("大きさを変える")
                }
                .position(x: (v.x + v.w / 2) * size.width, y: (v.y + v.h / 2) * size.height)
                .gesture(DragGesture(coordinateSpace: .global).onChanged { d in
                    let o = hold ?? v; hold = o
                    move(snap(o.x + d.translation.width / size.width, o.w), snap(o.y + d.translation.height / size.height, o.h))
                }.onEnded { _ in hold = nil })
        }
    }
    /// 画面の端と中央に吸い付く
    private func snap(_ p: Double, _ w: Double) -> Double {
        for c in [0, 1 - w, (1 - w) / 2] where abs(p - c) < 0.015 { return c }
        return max(-w + 0.02, min(0.98, p))
    }
}

/// レイヤーと時間の表。選んだものは、なぞって動かし、両端で長さを変える
private struct LayerTimeline: View {
    let editor: Editor
    @Binding var picked: UUID?
    let open: (UUID) -> Void
    @State private var scale = 24.0              // 1拍の幅
    @State private var pinch: Double?
    @State private var grid = 0.25
    @State private var start: VisualObject?
    private let high: CGFloat = 40
    private var layers: Int { max(5, (editor.project.objects.map(\.layer).max() ?? 0) + 1) }

    var body: some View {
        let p = editor.project, end = max(p.objects.map { $0.beat + $0.length }.max() ?? 0, p.beat(editor.length)) + 32
        GeometryReader { g in
            VStack(spacing: 0) {
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            Color.clear.frame(width: 26, height: 24)
                            ForEach(1...layers, id: \.self) { l in Text("\(l)").font(.caption2).foregroundStyle(.secondary).frame(width: 26, height: high) }
                        }
                        ScrollViewReader { r in
                            ScrollView(.horizontal) { table(end) }
                                .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
                                    guard editor.playing else { return }
                                    // 赤い線が画面の外へ出そうになったら、次のページへ送る
                                    let wide = max(80, Double(g.size.width) - 60), k = Int(editor.project.beat(editor.player.seconds) * scale / wide)
                                    if k != page { page = k; withAnimation { r.scrollTo("p\(k)", anchor: .leading) } }
                                }
                        }
                    }
                }
                HStack(spacing: 14) {
                    Button("縮小", systemImage: "minus.magnifyingglass") { scale = max(4, scale / 1.4) }
                    Button("拡大", systemImage: "plus.magnifyingglass") { scale = min(200, scale * 1.4) }
                    Spacer()
                    Picker("吸着", selection: $grid) { Text("1拍に吸着").tag(1.0); Text("1/2拍").tag(0.5); Text("1/4拍").tag(0.25); Text("1/8拍").tag(0.125); Text("吸着なし").tag(0.0) }.labelsHidden()
                }.labelStyle(.iconOnly).font(.subheadline).padding(.horizontal).padding(.vertical, 4)
            }
            .overlay {
                if p.objects.isEmpty {
                    Text("「追加」から、動画・画像・文字・図形を置けます").font(.callout).foregroundStyle(.secondary).padding().allowsHitTesting(false)
                }
            }
        }
    }
    @State private var page = 0

    private func table(_ end: Double) -> some View {
        let p = editor.project, w = end * scale, n = layers
        return ZStack(alignment: .topLeading) {
            Canvas { c, size in
                for l in 0..<n where l % 2 == 0 { c.fill(Path(CGRect(x: 0, y: 24 + CGFloat(l) * high, width: size.width, height: high)), with: .color(.white.opacity(0.05))) }
                let bars = p.bars(until: end), skip = max(1, Int((36 / max(1, scale * 4)).rounded(.up)))
                for (i, b) in bars.enumerated() where i % skip == 0 {
                    c.stroke(Path { q in q.move(to: CGPoint(x: b * scale, y: 0)); q.addLine(to: CGPoint(x: b * scale, y: size.height)) }, with: .color(.white.opacity(0.18)))
                    c.draw(Text("\(i + 1)").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: b * scale + 4, y: 12), anchor: .leading)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { q in picked = nil; editor.seek(p.seconds(max(0, q.x / scale))) }
            // ページ送りの目印
            marks(w)
            ForEach(p.objects) { o in block(o) }
            TimelineView(.periodic(from: .now, by: 1 / 30)) { _ in
                Rectangle().fill(Color.red).frame(width: 2).offset(x: editor.project.beat(editor.player.seconds) * scale - 1)
            }.allowsHitTesting(false)
        }
        .frame(width: w, height: 24 + CGFloat(n) * high)
        .simultaneousGesture(MagnifyGesture().onChanged { v in let b = pinch ?? scale; pinch = b; scale = max(4, min(200, b * v.magnification)) }.onEnded { _ in pinch = nil })
    }
    private func marks(_ w: Double) -> some View {
        let wide = max(80, Double(UIScreen.main.bounds.width) - 60)
        return HStack(spacing: 0) { ForEach(0..<max(1, Int(w / wide) + 1), id: \.self) { k in Color.clear.frame(width: wide, height: 1).id("p\(k)") } }.allowsHitTesting(false)
    }

    private func color(_ k: ObjectKind) -> Color { switch k { case .movie: return .blue; case .image: return .green; case .text: return .orange; case .shape: return .purple } }
    private func icon(_ k: ObjectKind) -> String { switch k { case .movie: return "film"; case .image: return "photo"; case .text: return "textformat"; case .shape: return "square.on.circle" } }
    private func near(_ b: Double) -> Double { grid > 0 ? (b / grid).rounded() * grid : b }

    @ViewBuilder private func block(_ o: VisualObject) -> some View {
        let on = picked == o.id, w = max(10, o.length * scale)
        let body = RoundedRectangle(cornerRadius: 6).fill(color(o.kind).opacity(o.hidden ? 0.2 : 0.55))
            .overlay(alignment: .leading) { Label(o.kind == .text ? o.caption.text : o.name, systemImage: icon(o.kind)).font(.caption2).lineLimit(1).padding(.leading, on ? 18 : 6) }
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Color.yellow : Color.white.opacity(0.3), lineWidth: on ? 2 : 1) }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .frame(width: w, height: high - 4)
        Group {
            if on {
                body
                    .onTapGesture { open(o.id) }
                    .highPriorityGesture(DragGesture(minimumDistance: 4, coordinateSpace: .global).onChanged { d in
                        let s = start ?? o; start = s
                        editor.editObject(o.id) { $0.beat = max(0, near(s.beat + d.translation.width / scale)); $0.layer = max(1, min(100, s.layer + Int((d.translation.height / high).rounded()))) }
                    }.onEnded { _ in start = nil })
                    .overlay(alignment: .leading) { handle { s, d in
                        let b = max(0, min(s.beat + s.length - 0.05, near(s.beat + d))), p = editor.project
                        editor.editObject(o.id) {
                            $0.beat = b; $0.length = s.beat + s.length - b
                            // 映像の中身は動かさない
                            let off = s.offset + (p.seconds(b) - p.seconds(s.beat)) * s.speed
                            if s.kind == .movie { $0.offset = max(0, off) }
                        }
                    } }
                    .overlay(alignment: .trailing) { handle { s, d in editor.editObject(o.id) { $0.length = max(0.05, near(s.beat + s.length + d) - s.beat) } } }
            } else { body.onTapGesture { picked = o.id } }
        }
        .offset(x: o.beat * scale, y: 26 + CGFloat(o.layer - 1) * high)
        .accessibilityLabel("レイヤー\(o.layer) \(o.name)")
    }
    private func handle(_ move: @escaping (VisualObject, Double) -> Void) -> some View {
        Capsule().fill(Color.yellow).frame(width: 5, height: 22).padding(.horizontal, 6).frame(maxHeight: .infinity).contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { d in
                guard let s = start ?? editor.object(picked) else { return }
                start = s; move(s, d.translation.width / scale)
            }.onEnded { _ in start = nil })
    }
}

/// レイヤーに置いたものの設定
struct ObjectSheet: View {
    let editor: Editor
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    private func bind<T>(_ k: WritableKeyPath<VisualObject, T>) -> Binding<T> {
        Binding(get: { (editor.object(id) ?? VisualObject())[keyPath: k] }, set: { v in editor.editObject(id) { $0[keyPath: k] = v } })
    }
    private func paint(_ k: WritableKeyPath<VisualObject, Paint>) -> Binding<Color> {
        Binding(get: { let c = (editor.object(id) ?? VisualObject())[keyPath: k]; return Color(red: c.r, green: c.g, blue: c.b) }, set: { v in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(v).getRed(&r, green: &g, blue: &b, alpha: &a)
            let c = Paint(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b))); editor.editObject(id) { $0[keyPath: k] = c }
        })
    }
    var body: some View {
        let o = editor.object(id) ?? VisualObject()
        NavigationStack {
            Form {
                switch o.kind {
                case .text: words
                case .shape: Section("図形") { Picker("形", selection: bind(\.figure)) { ForEach(Figure.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented); ColorPicker("色", selection: paint(\.color), supportsOpacity: false) }
                case .movie: film(o)
                case .image: EmptyView()
                }
                place(o)
                MotionSection(title: "出だしの動き", note: "現れた瞬間はこの状態で、決めた時間をかけて元の位置に戻ります", motion: bind(\.video.motion))
                travel(o)
                MotionSection(title: "消えるときの動き", note: "終わりの手前から、決めた時間をかけてこの状態になって消えます", motion: bind(\.leave))
                Section {
                    Toggle("隠す", isOn: bind(\.hidden))
                    Button("削除", role: .destructive) { dismiss(); editor.edit { $0.objects.removeAll { $0.id == id } } }
                }
            }
            .navigationTitle(o.kind == .text ? "文字" : o.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完了") { dismiss() } }
        }
    }
    private var words: some View {
        Section("文字") {
            TextField("文字", text: bind(\.caption.text), axis: .vertical).lineLimit(1...6)
            Picker("書体", selection: bind(\.caption.face)) { ForEach(Typeface.allCases) { Text($0.label).tag($0) } }
            Knob(title: "大きさ", value: bind(\.caption.size), range: 0.02...0.8, format: "%.3f")
            Knob(title: "字の間隔", value: bind(\.caption.spacing), range: -0.2...1, format: "%.2f")
            ColorPicker("文字の色", selection: paint(\.caption.color), supportsOpacity: false)
            ColorPicker("縁の色", selection: paint(\.caption.edge), supportsOpacity: false)
            Knob(title: "縁の太さ", value: bind(\.caption.width), range: 0...0.4, format: "%.2f")
        }
    }
    private func film(_ o: VisualObject) -> some View {
        let m = editor.project.media.first { $0.id == o.media }
        return Section("動画") {
            Knob(title: "動画の開始位置（秒）", value: bind(\.offset), range: 0...max(0.1, m?.duration ?? 1), format: "%.2f")
            Knob(title: "速さ（倍）", value: bind(\.speed), range: 0.1...4, format: "%.2f")
            Toggle("逆再生", isOn: bind(\.reverse))
            Toggle("ループ", isOn: bind(\.loop))
            if m?.silent == false {
                Toggle("動画の音も鳴らす", isOn: bind(\.sound))
                if o.sound { Knob(title: "音量（dB）", value: bind(\.volume), range: -40...12) }
            }
        }
    }
    @ViewBuilder private func place(_ o: VisualObject) -> some View {
        Section("位置と大きさ") {
            HStack {
                Button("中央に") { editor.editObject(id) { $0.video.x = (1 - $0.video.w) / 2; $0.video.y = (1 - $0.video.h) / 2 } }
                Spacer()
                if o.kind != .text { Button("全画面") { editor.editObject(id) { $0.video.x = 0; $0.video.y = 0; $0.video.w = 1; $0.video.h = 1; $0.video.fill = true } } }
            }.buttonStyle(.bordered)
            Knob(title: "横の位置", value: bind(\.video.x), range: -1...1, format: "%.3f")
            Knob(title: "縦の位置", value: bind(\.video.y), range: -1...1, format: "%.3f")
            if o.kind != .text {
                Knob(title: "枠の幅", value: bind(\.video.w), range: 0.01...3, format: "%.3f")
                Knob(title: "枠の高さ", value: bind(\.video.h), range: 0.01...3, format: "%.3f")
            }
            Knob(title: "回転（度）", value: bind(\.turn), range: -180...180, format: "%.0f")
            Knob(title: "不透明度", value: bind(\.video.opacity), range: 0...1, format: "%.2f")
            Toggle("左右反転", isOn: bind(\.flipX)); Toggle("上下反転", isOn: bind(\.flipY))
            Stepper("レイヤー：\(o.layer)（大きいほど手前）", value: bind(\.layer), in: 1...100)
        }
        if o.kind == .movie || o.kind == .image {
            Section("枠の中の映像") {
                Toggle("枠いっぱいに広げる（はみ出しは切る）", isOn: bind(\.video.fill))
                Knob(title: "寄り（倍）", value: bind(\.video.zoom), range: 0.2...5, format: "%.2f")
                Knob(title: "左右の位置", value: bind(\.video.panX), range: -1...1, format: "%.2f")
                Knob(title: "上下の位置", value: bind(\.video.panY), range: -1...1, format: "%.2f")
            }
        }
    }
    @ViewBuilder private func travel(_ o: VisualObject) -> some View {
        Section {
            Toggle("始まりから終わりまで動かす", isOn: bind(\.travel.on))
            if o.travel.on {
                Knob(title: "横へ動く量", value: bind(\.travel.x), range: -2...2, format: "%.2f")
                Knob(title: "縦へ動く量", value: bind(\.travel.y), range: -2...2, format: "%.2f")
                Knob(title: "終わりの大きさ（倍）", value: bind(\.travel.scale), range: 0.05...5, format: "%.2f")
                Knob(title: "終わりまでの回転（度）", value: bind(\.travel.turn), range: -1080...1080, format: "%.0f")
                Knob(title: "終わりの不透明度", value: bind(\.travel.opacity), range: 0...1, format: "%.2f")
                EasePicker(ease: bind(\.travel.ease))
            }
        } header: { Text("移動") } footer: { if o.travel.on { Text("動きの途中で向きを変えたいときは、「分割」してからそれぞれに設定します") } }
    }
}

private struct EasePicker: View {
    @Binding var ease: Ease
    var body: some View {
        Picker("イージング", selection: $ease.kind) { ForEach(EaseKind.allCases) { Text($0.label).tag($0) } }
        if ease.kind != .linear, ease.kind != .curve {
            Picker("向き", selection: $ease.side) { ForEach(EaseSide.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
        }
        EaseGraph(ease: $ease).frame(height: 190)
    }
}
private struct MotionSection: View {
    let title: String
    let note: String
    @Binding var motion: Motion
    var body: some View {
        Section {
            Toggle("動きを付ける", isOn: $motion.on)
            Menu("よく使う動きから選ぶ") { ForEach(Motion.presets, id: \.0) { p in Button(p.0) { motion = p.1 } } }
            if motion.on {
                Knob(title: "かける時間（秒）", value: $motion.seconds, range: 0.03...2, format: "%.2f")
                Knob(title: "大きさ（倍）", value: $motion.scale, range: 0.05...3, format: "%.2f")
                Knob(title: "横のずれ", value: $motion.x, range: -2...2, format: "%.2f")
                Knob(title: "縦のずれ", value: $motion.y, range: -2...2, format: "%.2f")
                Knob(title: "回転（度）", value: $motion.turn, range: -360...360, format: "%.0f")
                Knob(title: "不透明度", value: $motion.opacity, range: 0...1, format: "%.2f")
                EasePicker(ease: $motion.ease)
            }
        } header: { Text(title) } footer: { if motion.on { Text(note) } }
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
                MotionSection(title: "出だしの動き", note: "音が鳴った瞬間はこの状態で映り、決めた時間をかけて元の位置に戻ります", motion: bind(\.motion))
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
                        Button("MP4を書き出す") { work.start(editor) }.frame(maxWidth: .infinity).disabled(editor.project.objects.isEmpty && !editor.project.tracks.contains { editor.project.hasFilm($0) })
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
            if let s = work.stopped { Text(s).font(.caption).foregroundStyle(.orange) }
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
