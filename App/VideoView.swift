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
    private var past: (Project, Stage)?
    private var fine = 480.0, cost = 0.0            // 再生中の細かさと、1コマにかかった時間
    private var made = -1, rate = 0
    private final class Memory: @unchecked Sendable { var last: [UUID: (UUID, (Still, Double, Double))] = [:] }
    private let memory = Memory()
    private(set) var waves = false; private var heard = 0

    init() { layer.contentsGravity = .resizeAspect; layer.backgroundColor = UIColor.black.cgColor }

    func update(_ p: Project, _ dir: URL, proxies: Int) {
        job?.cancel()
        job = Task {
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { return }
            let last = past
            guard let s = try? await Task.detachedValue({ Stage(p, last: last) }), !Task.isCancelled else { return }
            past = (p, s); waves = p.objects.contains { $0.kind == .wave && !$0.hidden }
            if reel == nil || media != p.shownMedia || made != proxies || rate != p.video.fps {
                let r = rate == p.video.fps ? reel ?? make(p.video.fps) : make(p.video.fps)
                await r.open(p.shownMedia, in: dir, proxy: true)
                reel = r; media = p.shownMedia; made = proxies; rate = p.video.fps
            }
            stage = s; shown = -1
        }
    }
    private func make(_ fps: Int) -> Reel { Reel(limitMB: max(60, min(200, MediaIO.freeMemory / 6)), fps: fps) }
    func tick(_ t: Double, playing: Bool, hall: Hall? = nil) {
        if let hall, hall.stamp != heard { heard = hall.stamp; shown = -1 }       // 音ができたら描き直す
        guard let stage, let reel, t != shown else { return }
        if busy { return }
        busy = true; shown = t
        let s = stage.settings, k = (playing ? fine : 854) / Double(max(s.width, s.height)), w = Int(Double(s.width) * k), h = Int(Double(s.height) * k), memory = memory
        queue.async { [weak self] in
            let began = CACurrentMediaTime(); reel.hall = hall
            let c = Still(w, h), cw = Double(c.w), ch = Double(c.h), list = stage.layers(t + 0.5 / Double(max(1, s.fps)), smears: playing ? 10 : 32)
            c.back(s)
            c.draw(list, threads: 2) { l in
                if let f = reel.frame(l, cw, ch, wait: !playing) { memory.last[l.track] = (l.media, f); return f }
                guard let m = memory.last[l.track], m.0 == l.media else { return nil }
                return m.1
            }
            if playing { for d in [0.3, 0.7, 1.1] { for l in stage.layers(t + d, smears: 2) { reel.prepare(l, cw, ch) } } }
            let img = Drawing.image(c)
            DispatchQueue.main.async {
                guard let self else { return }
                CATransaction.begin(); CATransaction.setDisableActions(true); self.layer.contents = img; CATransaction.commit()
                self.busy = false
                guard playing else { return }
                // 間に合わないときは粗く、余裕があれば細かくする
                self.cost = self.cost * 0.9 + (CACurrentMediaTime() - began) * 0.1
                if self.cost > 0.028, self.fine > 320 { self.fine -= 80; self.cost = 0.018 } else if self.cost < 0.008, self.fine < 640 { self.fine += 80; self.cost = 0.014 }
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
        b.beat = { [weak editor, weak projector] in guard let editor, let projector else { return }; projector.tick(editor.player.seconds, playing: editor.playing, hall: projector.waves ? editor.hall : nil) }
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
    @State private var spread: UUID?             // 効果の貼り付け先を選ぶ画面
    @State private var photo: PhotosPickerItem?
    @State private var photos = false
    @State private var files = false
    @State private var models = false
    @State private var shot: URL?
    @State private var hold: TrackVideo?         // 動かし始めたときの形
    @State private var held: VisualObject?
    @State private var pad = false               // 数字で直す画面を出しているか
    @State private var follow = 0
    @State private var far = false               // 引いて、画面の外まで見る
    @State private var knot: (UUID, Spot)?       // なぞっているキーと、動かし始めの場所
    private struct Pick: Identifiable { var id: UUID; var track: Bool; var page = Page.main }
    private var film: [Track] { editor.project.tracks.filter { editor.project.hasFilm($0) } }

    /// 選んだものが消えたら、数字の画面も閉じて一覧に戻す
    private var padded: Bool { pad && mode == 0 && editor.object(picked).map { $0.kind != .cross } == true }

    var body: some View {
        let s = editor.project.video
        VStack(spacing: 0) {
            screen(CGFloat(s.width) / CGFloat(max(1, s.height)))
            if !padded {
                JogBar(editor: editor) { follow += 1 }
                bar
            }
            if mode == 0 {
                tools
                if padded, let o = editor.object(picked) { SpotPad(editor: editor, id: o.id).id(o.id) } else { LayerTimeline(editor: editor, picked: $picked, follow: follow, open: { detail = Pick(id: $0, track: false) }) }
            } else { tracks }
        }
        .onAppear { projector.update(editor.project, editor.dir, proxies: editor.proxies); editor.openTapes(); editor.makeProxies() }
        .onChange(of: editor.proxies) { _, n in projector.update(editor.project, editor.dir, proxies: n) }
        .onChange(of: editor.project.media) { _, _ in editor.makeProxies() }
        .onChange(of: editor.project) { _, p in projector.update(p, editor.dir, proxies: editor.proxies); editor.openTapes() }
        .onChange(of: mode) { _, _ in picked = nil }
        .onChange(of: padded) { _, on in if !on { pad = false } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in projector.purge() }
        .sheet(item: $detail) { p in
            Group { if p.track { TrackVideoSheet(editor: editor, id: p.id, page: p.page) } else { ObjectSheet(editor: editor, id: p.id, page: p.page) } }
                .presentationDetents([.fraction(0.5), .large]).presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.5)))
        }
        .sheet(isPresented: $output) { FilmSheet(editor: editor) }
        .sheet(isPresented: Binding(get: { spread != nil }, set: { if !$0 { spread = nil } })) { NavigationStack { SpreadView(editor: editor, skip: spread) } }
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
        .background(Color.clear.fileImporter(isPresented: $models, allowedContentTypes: Sculpt.types, allowsMultipleSelection: true) { r in if case .success(let u) = r { Task { if let id = await editor.addModels(u) { picked = id; if editor.message == nil { detail = Pick(id: id, track: false) } } } } })
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie, .image]) { r in if case .success(let u) = r { Task { await add(u) } } }
    }
    private func add(_ u: URL) async {
        guard let m = await editor.addMedia(u) else { return }
        guard m.hasVideo || m.still else { editor.message = "映像が入っていません"; return }
        picked = await editor.put(m)
    }

    private var bar: some View {
        HStack(spacing: 18) {
            Menu {
                Button("写真から動画・画像", systemImage: "photo") { mode = 0; photos = true }
                Button("ファイルから動画・画像", systemImage: "folder") { mode = 0; files = true }
                let old = editor.project.media.filter { ($0.hasVideo || $0.still) && !$0.made }
                if !old.isEmpty { Menu("読み込み済みから", systemImage: "tray.full") { ForEach(old) { m in Button(m.name, systemImage: m.solid ? "cube" : m.still ? "photo" : "film") { mode = 0; Task { picked = await editor.put(m) } } } } }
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
                Button("音声波形", systemImage: "waveform") { mode = 0; let id = editor.putWave(); picked = id; detail = Pick(id: id, track: false) }
                Button("3Dモデル（obj・glb・stl）", systemImage: "cube") { mode = 0; models = true }
                Button("グループ制御", systemImage: "square.stack.3d.up") { mode = 0; let id = editor.putGroup(); picked = id; detail = Pick(id: id, track: false) }
                Button("カメラ制御", systemImage: "video") { mode = 0; let id = editor.putCamera(); picked = id; detail = Pick(id: id, track: false) }
                Menu("トランジション", systemImage: "arrow.right.and.line.vertical.and.arrow.left") {
                    ForEach(Cross.Kind.allCases) { k in Button(k.label) { mode = 0; picked = editor.putCross(k) } }
                }
            } label: { Label("追加", systemImage: "plus.circle.fill").labelStyle(.titleAndIcon).fixedSize() }
            Picker("表示", selection: $mode) { Text("レイヤー").tag(0); Text("トラック").tag(1) }.pickerStyle(.segmented)
            Menu("範囲", systemImage: "arrow.left.and.right.square") {
                Button("始まりを赤い線に", systemImage: "arrow.right.to.line") { editor.markRange(start: true) }
                Button("終わりを赤い線に", systemImage: "arrow.left.to.line") { editor.markRange(start: false) }
                if let o = editor.object(picked) { Button("選んだものの長さにする", systemImage: "arrow.left.and.right") { editor.setRange(o.beat...(o.beat + o.length)) } }
                if editor.range != nil { Button("範囲を解除", systemImage: "xmark") { editor.setRange(nil) } }
                Section("最終フレーム" + (editor.project.video.last.map { "：\($0)コマ目" } ?? "：自動")) {
                    Button("今のコマを最終フレームにする", systemImage: "flag.checkered") { let n = editor.frame + 1; editor.edit { $0.video.last = n } }
                    if editor.project.video.last != nil { Button("自動に戻す", systemImage: "arrow.uturn.backward") { editor.edit { $0.video.last = nil } } }
                }
            }.foregroundStyle(editor.range == nil ? Color.accentColor : Color.orange)
            Menu("コマを保存", systemImage: "camera") {
                Button("今のコマをPNGで保存") { save(true) }
                Button("今のコマをJPEGで保存") { save(false) }
            }
            Button("書き出し", systemImage: "square.and.arrow.up.on.square") { output = true }
        }.labelStyle(.iconOnly).font(.body).padding(.horizontal).padding(.vertical, 5)
    }
    private func save(_ png: Bool) {
        let p = editor.project, d = editor.dir, t = editor.player.seconds + 0.5 / Double(max(1, editor.project.video.fps))
        if editor.playing { editor.toggle() }
        let h = editor.hall
        Task { do { shot = try await Task.detachedValue { try await Drawing.snapshot(p, d, at: t, png: png, hall: h) } } catch { editor.message = error.localizedDescription } }
    }
    private var tools: some View {
        Group {
            if let o = editor.object(picked) { ScrollView(.horizontal) { deck(o).padding(.horizontal, 10) }.scrollIndicators(.hidden) }
            else { Text(editor.project.objects.isEmpty ? " " : "置いたものをタップすると、ここに道具が出ます").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity) }
        }.frame(height: 46)
    }
    private func deck(_ o: VisualObject) -> some View {
        let cross = o.kind == .cross, cam = o.kind == .camera, n = cross || cam ? 0 : o.dress.count
        return HStack(spacing: 2) {
            if !cross { Button { pad.toggle() } label: { Tool(title: pad ? "一覧へ" : "数字で移動", icon: pad ? "checkmark" : "move.3d", on: pad) } }
            Button { detail = Pick(id: o.id, track: false) } label: { Tool(title: "設定", icon: "slider.horizontal.3") }
            if !cross, !cam {
                Button { detail = Pick(id: o.id, track: false, page: .effects) } label: { Tool(title: n == 0 ? "効果" : "効果 \(n)", icon: "sparkles", on: n > 0) }
                Menu { DressMenu(editor: editor, ids: [o.id]) { spread = o.id } } label: { Tool(title: "効果コピー", icon: "doc.on.clipboard") }
            }
            if !cross {
                Menu { ForEach(Part.fit(o.kind)) { q in Button(q.label) { editor.pose(o.id, q) } } } label: { Tool(title: "キー追加", icon: "diamond") }
                Button { split(o) } label: { Tool(title: "分割", icon: "scissors") }
            }
            Button { double(o) } label: { Tool(title: "複製", icon: "plus.square.on.square") }
            Button { editor.edit { $0.objects.removeAll { $0.id == o.id } }; picked = nil } label: { Tool(title: "削除", icon: "trash") }
        }.buttonStyle(.plain)
    }
    private func split(_ o: VisualObject) {
        let b = editor.project.beat(editor.player.seconds)
        guard let (l, r) = editor.project.split(o, at: b) else { editor.message = "赤い線を、選んだものの上に置いてください"; return }
        editor.edit { p in if let i = p.objects.firstIndex(where: { $0.id == o.id }) { p.objects[i] = l; p.objects.append(r) } }
        picked = r.id
    }
    private func double(_ o: VisualObject) {
        var n = o; n.id = UUID(); n.beat += n.length
        let end = n.beat + n.length, full = editor.project.objects.contains { $0.layer == n.layer && $0.beat < end - 1e-6 && $0.beat + $0.length > n.beat + 1e-6 }
        if full { n.layer = editor.project.freeLayer(n.beat, end) }
        editor.edit { $0.objects.append(n) }; picked = n.id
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
            .overlay { if away { Rectangle().strokeBorder(Color.white.opacity(0.5), lineWidth: 2) } }
            .overlay { GeometryReader { g in ZStack { route(g.size); frame(g.size); knots(g.size) }.frame(width: g.size.width, height: g.size.height).modifier(Held(hull: hull, size: g.size)) } }
            .scaleEffect(near)
            .frame(maxWidth: .infinity, maxHeight: 280)
            .background(Color(white: away ? 0.1 : 0))
            .clipped()
            .overlay(alignment: .topLeading) {
                if mode == 0, let o = editor.object(picked), o.kind != .cross {
                    Button { withAnimation(.easeOut(duration: 0.2)) { far.toggle() } } label: {
                        Image(systemName: far ? "plus.magnifyingglass" : "minus.magnifyingglass").frame(width: 36, height: 36).background(.black.opacity(0.55), in: .rect(cornerRadius: 8))
                    }.padding(6).accessibilityLabel(far ? "元の大きさで見る" : "画面の外まで見る")
                }
            }
            .overlay(alignment: .bottomTrailing) { if editor.proxying { HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("軽い映像を準備中").font(.caption2) }.padding(5).background(.black.opacity(0.6), in: .capsule).padding(6).allowsHitTesting(false) } }
            .accessibilityLabel("映像のプレビュー")
    }
    /// プレビューの表示倍率。引いて見ると、画面の外にはみ出した枠や道も見える
    private var near: CGFloat { away ? 0.5 : 1 }
    private var away: Bool { far && mode == 0 && editor.object(picked).map { $0.kind != .cross } == true }

    /// 選んだものを動かしているグループの分。枠や道にも同じ変化をかけて、見えている場所に重ねる
    private var hull: Hull? {
        let _ = editor.cursor
        guard mode == 0, let o = editor.object(picked), o.kind != .camera, quad == nil else { return nil }
        return editor.project.hull(o, at: editor.player.seconds)
    }
    /// 立体に置いたものの、見えている4つの角
    private var quad: (points: [(x: Double, y: Double)], scale: Double)? {
        let _ = editor.cursor
        guard mode == 0, let o = editor.object(picked) else { return nil }
        return editor.project.outline(o, at: editor.player.seconds)
    }
    /// 指の動きを、グループの中での動きに直す
    private func inner(_ d: CGSize) -> CGSize {
        if let q = quad { let k = CGFloat(1 / max(0.02, q.scale)); return CGSize(width: d.width * k, height: d.height * k) }
        guard let h = hull else { return d }
        let a = -h.turn * .pi / 180, k = 1 / max(0.01, h.scale), x = Double(d.width), y = Double(d.height)
        let u: Double = (x * cos(a) - y * sin(a)) * k, v: Double = (x * sin(a) + y * cos(a)) * k
        return CGSize(width: h.flipX ? -u : u, height: h.flipY ? -v : v)
    }
    /// キーの間を中心が通る道と、キーごとの場所。丸はなぞって動かせる
    @ViewBuilder private func route(_ size: CGSize) -> some View {
        let _ = editor.cursor
        if mode == 0, let o = editor.object(picked), o.kind != .camera, quad == nil {
            let path = o.trail()
            if !path.isEmpty {
                let now = editor.project.beat(editor.player.seconds) - o.beat, here = spot(o.center(now), size)
                let line = Path { p in p.addLines(path.map { spot($0, size) }) }
                // 明るい映像でも暗い映像でも見えるように、黒い縁を付ける
                line.stroke(Color.black.opacity(0.6), style: StrokeStyle(lineWidth: 5 / near, lineCap: .round)).allowsHitTesting(false)
                line.stroke(Color.cyan, style: StrokeStyle(lineWidth: 2.5 / near, lineCap: .round, dash: [7 / near, 6 / near])).allowsHitTesting(false)
                ForEach(o.keys(.move)) { k in ghost(o.shown(k.at), size) }
                if !editor.playing {
                    ZStack { Circle().stroke(Color.red, lineWidth: 2.5 / near).frame(width: 18 / near, height: 18 / near); Circle().fill(Color.red).frame(width: 5 / near, height: 5 / near) }.position(here).allowsHitTesting(false)
                }
            }
        }
    }
    /// キーの丸。枠より手前に置く
    @ViewBuilder private func knots(_ size: CGSize) -> some View {
        let _ = editor.cursor
        if mode == 0, !editor.playing, let o = editor.object(picked), o.kind != .camera, quad == nil, !o.trail().isEmpty {
            let here = spot(o.center(editor.project.beat(editor.player.seconds) - o.beat), size)
            ForEach(o.keys(.move)) { k in
                let q = spot(o.center(k.at), size)
                // 今の場所と重なる丸は、枠の移動を邪魔しないよう出さない
                if knot?.0 == k.id || hypot(q.x - here.x, q.y - here.y) > 16 / near {
                    Circle().fill(Color.cyan).overlay { Circle().stroke(Color.black, lineWidth: 1.5 / near) }.frame(width: 15 / near, height: 15 / near)
                        .padding(12 / near).contentShape(Circle()).position(q)
                        .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { d in drag(o, k, inner(d.translation), size) }.onEnded { _ in knot = nil })
                        .accessibilityLabel("キーの場所")
                }
            }
        }
    }
    private func drag(_ o: VisualObject, _ k: KeyFrame, _ d: CGSize, _ size: CGSize) {
        let s = editor.project.video, a = knot?.0 == k.id ? knot!.1 : o.spot(k.at, s)
        knot = (k.id, a)
        let f: Double = depth(a.z) * Double(near)
        let kx: Double = Double(s.width) / Double(size.width) / f, ky: Double = Double(s.height) / Double(size.height) / f
        let x: Double = Double(d.width) * kx, y: Double = Double(d.height) * ky
        editor.editObject(o.id) { $0.setSpot(k.at, s) { $0.x = (a.x + x).rounded(); $0.y = (a.y + y).rounded() } }
    }
    private func spot(_ q: (x: Double, y: Double), _ size: CGSize) -> CGPoint { CGPoint(x: q.x * Double(size.width), y: q.y * Double(size.height)) }
    /// そのキーの時刻に占める範囲
    private func ghost(_ v: TrackVideo, _ size: CGSize) -> some View {
        let w = v.w * Double(size.width), h = v.h * Double(size.height), c = spot((v.x + v.w / 2, v.y + v.h / 2), size)
        return Rectangle().stroke(Color.cyan.opacity(0.55), style: StrokeStyle(lineWidth: 1.2 / near, dash: [4 / near, 4 / near]))
            .frame(width: max(2, w), height: max(2, h)).position(c).allowsHitTesting(false)
    }
    private var shape: TrackVideo? {
        if mode == 0, let k = editor.object(picked)?.kind, k == .cross || k == .camera { return nil }
        if mode == 0 { return editor.object(picked).map { $0.shown(editor.project.beat(editor.player.seconds) - $0.beat) } }
        guard let t = editor.track(picked), editor.project.hasFilm(t) else { return nil }
        return t.video
    }
    private func move(_ x: Double, _ y: Double) {
        guard let id = picked else { return }
        if mode == 0 {
            guard let o = editor.object(id) else { return }
            if let v = shape {
                let f = depth(o.spot(editor.project.beat(editor.player.seconds) - o.beat, editor.project.video).z), dx = (x - v.x) / f, dy = (y - v.y) / f
                if !o.has(.move) { editor.editObject(id) { $0.video.x += dx; $0.video.y += dy } } else { editor.pose(id, .move) { $0.x += dx; $0.y += dy } }
            }
        } else { editor.editTrack(id) { $0.video.x = x; $0.video.y = y } }
    }
    private func grow(_ k: Double, _ size: CGSize) {
        guard let id = picked else { return }
        if mode == 0 {
            guard let o = held else { return }
            if o.has(.size) {
                let was = o.pose(editor.project.beat(editor.player.seconds) - o.beat).scale
                editor.pose(id, .size) { $0.scale = max(0.01, min(20, was * k)) }
                return
            }
            // 左上を止めて大きさを変える
            let k = max(0.02, min(4 / max(o.video.w, o.video.h), k))
            if o.kind == .group { editor.edit { p in if let i = p.objects.firstIndex(where: { $0.id == id }) { var n = o; n.resize(k); p.objects[i].video = n.video } }; return }
            editor.edit { p in if let i = p.objects.firstIndex(where: { $0.id == id }) { var n = o; n.resize(k); p.objects[i].video.w = n.video.w; p.objects[i].video.h = n.video.h; p.objects[i].caption.size = n.caption.size } }
        } else if let o = hold { editor.editTrack(id) { $0.video.w = min(3, max(0.03, o.w * k)); $0.video.h = min(3, max(0.03, o.h * k)) } }
    }
    /// 選んだものの枠。中をなぞると移動、右下の丸で大きさ
    @ViewBuilder private func frame(_ size: CGSize) -> some View {
        let _ = editor.cursor            // 再生位置を動かしたら描き直す
        if let q = quad, let v = shape, !editor.playing {
            let p = q.points.map { spot($0, size) }, mark = Path { b in b.addLines(p); b.closeSubpath() }
            mark.fill(Color.white.opacity(0.001)).contentShape(mark)
                .gesture(DragGesture(coordinateSpace: .global).onChanged { d in
                    let o = hold ?? v, t = inner(d.translation); hold = o
                    let dx: Double = Double(t.width) / Double(near * size.width), dy: Double = Double(t.height) / Double(near * size.height)
                    move(o.x + dx, o.y + dy)
                }.onEnded { _ in hold = nil })
            mark.stroke(Color.yellow, lineWidth: 2).allowsHitTesting(false)
        } else if let v = shape, !(editor.playing && editor.object(picked)?.keys.isEmpty == false) {
            let w = v.w * size.width, h = v.h * size.height
            Rectangle().strokeBorder(Color.yellow, lineWidth: 2).contentShape(Rectangle())
                .frame(width: max(24, w), height: max(24, h))
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(Color.yellow).frame(width: 18, height: 18).padding(13).contentShape(Rectangle())
                        .gesture(DragGesture(coordinateSpace: .global).onChanged { d in
                            let o = hold ?? v; hold = o; if held == nil { held = editor.object(picked) }
                            let ow: Double = o.w * Double(size.width), oh: Double = o.h * Double(size.height), z = Double(near), t = inner(d.translation)
                            let a: Double = (ow + Double(t.width) / z) / max(1, ow), b: Double = (oh + Double(t.height) / z) / max(1, oh)
                            grow(max(a, b), size)
                        }.onEnded { _ in hold = nil; held = nil })
                        .accessibilityLabel("大きさを変える")
                }
                .position(x: (v.x + v.w / 2) * size.width, y: (v.y + v.h / 2) * size.height)
                .gesture(DragGesture(coordinateSpace: .global).onChanged { d in
                    let o = hold ?? v, t = inner(d.translation); hold = o
                    let dx: Double = Double(t.width) / Double(near * size.width), dy: Double = Double(t.height) / Double(near * size.height)
                    move(snap(o.x + dx, o.w), snap(o.y + dy, o.h))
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
    let follow: Int                              // コマ送りをするたびに増える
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
                                .contentMargins(.horizontal, 12, for: .scrollContent)
                                .onScrollGeometryChange(for: Double.self) { Double($0.contentOffset.x) } action: { _, n in eye.left = n }
                                .onChange(of: follow) { _, _ in show(r, Double(g.size.width) - 26) }
                                .onChange(of: editor.cursor) { _, _ in if editor.player.seconds == 0 { page = 0; r.scrollTo("p0", anchor: .leading) } }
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
    @State private var eye = Eye()
    private final class Eye { var left = 0.0 }          // 今見えている左端。描き直しを起こさないように持つ
    /// 赤い線が画面の外にあるときだけ、見える所まで送る
    private func show(_ r: ScrollViewProxy, _ width: Double) {
        let x = editor.project.beat(editor.player.seconds) * scale
        if x >= eye.left - 12, x <= eye.left + width - 16 { return }
        page = Int(x / max(80, Double(UIScreen.main.bounds.width) - 60))
        r.scrollTo("p\(page)", anchor: .leading)
    }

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
                if let r = editor.range {
                    let a = CGFloat(r.lowerBound * scale), b = CGFloat(r.upperBound * scale)
                    c.fill(Path(CGRect(x: a, y: 0, width: b - a, height: size.height)), with: .color(.orange.opacity(0.12)))
                    c.fill(Path(CGRect(x: a, y: 0, width: b - a, height: 24)), with: .color(.orange.opacity(0.35)))
                }
            }
            .overlay(alignment: .topLeading) {
                // 最終フレームの印。これより後ろは書き出さない
                if let n = p.video.last {
                    let x = CGFloat(p.beat(Double(n) / Double(max(1, p.video.fps))) * scale)
                    if x < w { Rectangle().fill(.black.opacity(0.45)).overlay(alignment: .leading) { Rectangle().fill(Color.green).frame(width: 2) }.frame(width: max(2, w - x)).offset(x: x).allowsHitTesting(false) }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { q in picked = nil; scrub(Double(q.x)) }
            // ページ送りの目印
            marks(w)
            ForEach(p.objects) { o in block(o) }
            TimelineView(.periodic(from: .now, by: 1 / 30)) { _ in
                Rectangle().fill(Color.red).frame(width: 2).overlay(alignment: .top) { Capsule().fill(Color.red).frame(width: 12, height: 14) }
                    .offset(x: editor.project.beat(editor.player.seconds) * scale - 1)
            }.allowsHitTesting(false)
            // 目盛りの上は、なぞると赤い線が付いてくる
            Color.clear.frame(width: w, height: 24).contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { d in if editor.playing { editor.toggle() }; scrub(Double(d.location.x)) })
                .accessibilityLabel("時間の目盛り")
        }
        .frame(width: w, height: 24 + CGFloat(n) * high, alignment: .topLeading)
        .simultaneousGesture(MagnifyGesture().onChanged { v in let b = pinch ?? scale; pinch = b; scale = max(4, min(200, b * v.magnification)) }.onEnded { _ in pinch = nil })
    }
    /// 表の横位置へ赤い線を動かす。コマの頭にそろえ、左端の近くは1コマ目にする
    private func scrub(_ x: Double) {
        if x < 8 { editor.seek(0); return }
        let p = editor.project
        editor.go(p.frame(x / scale))
    }
    private func marks(_ w: Double) -> some View {
        let wide = max(80, Double(UIScreen.main.bounds.width) - 60)
        // 表の幅を超えると中身がずれるので、最後の1つは余りの幅にする
        let count = max(1, Int((w / wide).rounded(.up)))
        return HStack(spacing: 0) { ForEach(0..<count, id: \.self) { k in Color.clear.frame(width: max(0, min(wide, w - Double(k) * wide)), height: 1).id("p\(k)") } }.allowsHitTesting(false)
    }

    private func color(_ k: ObjectKind) -> Color { switch k { case .movie: return .blue; case .image: return .green; case .text: return .orange; case .shape: return .purple; case .cross: return .pink; case .group: return .teal; case .camera: return .red; case .model: return .indigo; case .wave: return .mint } }
    private func icon(_ k: ObjectKind) -> String { switch k { case .movie: return "film"; case .image: return "photo"; case .text: return "textformat"; case .shape: return "square.on.circle"; case .cross: return "arrow.right.and.line.vertical.and.arrow.left"; case .group: return "square.stack.3d.up"; case .camera: return "video"; case .model: return "cube"; case .wave: return "waveform" } }
    private func near(_ b: Double) -> Double { grid > 0 ? (b / grid).rounded() * grid : b }

    @ViewBuilder private func block(_ o: VisualObject) -> some View {
        let on = picked == o.id, w = max(10, o.length * scale)
        let body = RoundedRectangle(cornerRadius: 6).fill(color(o.kind).opacity(o.hidden ? 0.2 : 0.55))
            .overlay { if o.kind == .movie, let m = o.media, let k = editor.peaks[m] { WaveStrip(peaks: k, width: w, offset: o.offset, span: (editor.project.seconds(o.beat + o.length) - editor.project.seconds(o.beat)) * o.speed, total: editor.project.media.first { $0.id == m }?.duration ?? 0, reverse: o.reverse, loop: o.loop, dim: !o.sound).equatable() } }
            .overlay(alignment: .leading) { if o.kind == .cross { Rectangle().fill(.white).frame(width: 2).offset(x: o.cross.cut * w - 1) } }
            .overlay(alignment: .bottomLeading) { ForEach(o.keys) { k in Image(systemName: "diamond.fill").font(.system(size: 9)).foregroundStyle(.yellow).offset(x: k.at * scale - 5, y: -1) } }
            .overlay(alignment: .leading) { Label(o.kind == .text ? o.caption.text : o.name, systemImage: icon(o.kind)).font(.caption2).lineLimit(1).padding(.leading, on ? 18 : 6) }
            .overlay(alignment: .topTrailing) { if o.kind != .cross, o.kind != .camera, w > 40, o.dress.count > 0 { Image(systemName: "sparkles").font(.system(size: 9)).padding(.top, 3).padding(.trailing, on ? 18 : 4) } }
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
                            $0.keys = s.keys.map { var k = $0; k.at -= b - s.beat; return k }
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

/// 置いた動画の音の波形
private struct WaveStrip: View, Equatable {
    let peaks: [Float], width: Double, offset: Double, span: Double, total: Double, reverse: Bool, loop: Bool, dim: Bool
    var body: some View {
        Canvas { c, s in
            // 長いものは間引いて描く
            let n = max(1, min(1600, Int(width))), step = Double(s.width) / Double(n), sec = span / Double(n)
            var path = Path()
            for i in 0..<n {
                var t = offset + Double(i) * sec
                if loop, total > 0 { t = t.truncatingRemainder(dividingBy: total); if t < 0 { t += total } }
                if t < 0 || t >= total { continue }
                if reverse { t = total - t - sec }
                let a = max(0, Int(t * 1000)), b = min(peaks.count, max(a + 1, Int((t + sec) * 1000)))
                if a >= b { continue }
                var v: Float = 0
                for k in stride(from: a, to: b, by: max(1, (b - a) / 24)) { v = max(v, peaks[k]) }
                let h = max(0.5, Double(min(1, v)) * Double(s.height) * 0.95)
                path.addRect(CGRect(x: Double(i) * step, y: (Double(s.height) - h) / 2, width: max(0.7, step), height: h))
            }
            c.fill(path, with: .color(.white.opacity(dim ? 0.12 : 0.45)))
        }.allowsHitTesting(false)
    }
}

/// 設定画面のページ
enum Page: Hashable { case main, place, move, effects }

/// レイヤーに置いたものの設定
struct ObjectSheet: View {
    let editor: Editor
    let id: UUID
    @State var page = Page.main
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
                if o.kind == .cross { CrossSection(editor: editor, id: id); rest }
                else {
                    switch shown(o) {
                    case .main: inside(o); rest
                    case .place: place(o); if o.kind == .image { rest }
                    case .move:
                        KeySection(editor: editor, id: id)
                        if o.kind != .camera { Section {
                            NavigationLink { BasicSheet(basic: .enter, dress: bind(\.dress)) } label: { LabeledContent("出だしの動き", value: o.video.motion.on ? "あり" : "なし") }
                            NavigationLink { BasicSheet(basic: .leave, dress: bind(\.dress)) } label: { LabeledContent("消えるときの動き", value: o.leave.on ? "あり" : "なし") }
                        } }
                    case .effects: DressSection(editor: editor, id: id, dress: bind(\.dress), group: o.kind == .group)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) { if o.kind != .cross { pages(o) } }
            .navigationTitle(o.kind == .text ? "文字" : o.name).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完了") { dismiss() } }
        }
    }
    /// 画像には最初のページがない
    private func shown(_ o: VisualObject) -> Page { page == .main && o.kind == .image ? Page.place : page }
    private func pages(_ o: VisualObject) -> some View {
        let n = o.dress.count, first = o.kind == .text ? "文字" : o.kind == .shape ? "図形" : o.kind == .movie ? "動画" : o.kind == .model ? "モデル" : o.kind == .wave ? "波形" : "基本"
        return Picker("ページ", selection: Binding(get: { shown(o) }, set: { page = $0 })) {
            if o.kind != .image { Text(first).tag(Page.main) }
            if o.kind != .group, o.kind != .camera { Text("位置").tag(Page.place) }
            Text("動き").tag(Page.move)
            if o.kind != .camera { Text(n == 0 ? "効果" : "効果 \(n)").tag(Page.effects) }
        }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8).background(.bar)
    }
    @ViewBuilder private func inside(_ o: VisualObject) -> some View {
        switch o.kind {
        case .text: words
        case .shape: Section("図形") { Picker("形", selection: bind(\.figure)) { ForEach(Figure.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented); ColorPicker("色", selection: paint(\.color), supportsOpacity: false) }
        case .movie: film(o)
        case .group: GroupSection(editor: editor, id: id)
        case .camera: CameraSection(editor: editor, id: id)
        case .model: SculptSection(editor: editor, id: id)
        case .wave: ScopeSection(editor: editor, id: id)
        case .image, .cross: EmptyView()
        }
    }
    private var rest: some View {
        Section {
            Toggle("隠す", isOn: bind(\.hidden))
            Button("削除", role: .destructive) { dismiss(); editor.edit { $0.objects.removeAll { $0.id == id } } }
        }
    }
    private var pace: some View {
        Menu("拍に合わせる") {
            ForEach([(0.125, "1/8拍"), (0.25, "1/4拍"), (1.0 / 3, "1/3拍"), (0.5, "1/2拍"), (1, "1拍")], id: \.0) { b, name in
                Button("1文字を\(name)ごとに") { let p = editor.project; editor.editObject(id) { $0.caption.typing.each = p.seconds($0.beat + b) - p.seconds($0.beat) } }
            }
            Button("最後の文字が終わりで出きるように") {
                let p = editor.project
                editor.editObject(id) { o in
                    let n = o.caption.letters.count; guard n > 1 else { return }
                    let one = o.caption.typing.total(1), long = p.seconds(o.beat + o.length) - p.seconds(o.beat)
                    o.caption.typing.each = max(0.005, (long - one) / Double(n - 1))
                }
            }
        }
    }
    @ViewBuilder private var words: some View {
        Section("文字") {
            TextField("文字", text: bind(\.caption.text), axis: .vertical).lineLimit(1...6)
            let c = (editor.object(id) ?? VisualObject()).caption
            NavigationLink {
                FontPicker(now: { (editor.object(id) ?? VisualObject()).caption }) { face, font in editor.editObject(id) { $0.caption.face = face; $0.caption.font = font } }
            } label: { LabeledContent("書体", value: c.font.map { FontShelf.label($0) } ?? c.face.label) }
            if let f = c.font {
                if UIFont(name: f, size: 20) == nil { Text("このフォントは今入っていないので、\(c.face.label)で表示しています").font(.caption).foregroundStyle(.orange) }
                else { let lack = FontShelf.missing(c.text, in: f); if !lack.isEmpty { Text("このフォントに入っていない文字：\(String(lack.prefix(20)))（別の書体で表示されます）").font(.caption).foregroundStyle(.orange) } }
            }
            Toggle("縦書き", isOn: Binding(get: { c.tall }, set: { v in editor.editObject(id) { $0.caption.tall = v; if v, $0.caption.lineup == .center { $0.caption.lineup = .left } else if !v, $0.caption.lineup == .left { $0.caption.lineup = .center } } }))
            Picker("そろえ方", selection: bind(\.caption.lineup)) {
                ForEach(Lineup.allCases) { if c.tall { Text($0 == .left ? "上" : $0 == .center ? "中央" : "下").tag($0) } else { Image(systemName: $0.icon).tag($0) } }
            }.pickerStyle(.segmented)
            Knob(title: "大きさ", value: bind(\.caption.size), range: 0.02...0.8, format: "%.3f")
            Knob(title: "字の間隔", value: bind(\.caption.spacing), range: -0.2...1, format: "%.2f")
            Knob(title: "行の間", value: bind(\.caption.leading), range: 0...2, format: "%.2f")
            ColorPicker("文字の色", selection: paint(\.caption.color), supportsOpacity: false)
        }
        let c = (editor.object(id) ?? VisualObject()).caption
        Section("縁") {
            ColorPicker("縁の色", selection: paint(\.caption.edge), supportsOpacity: false)
            Knob(title: "縁の太さ", value: bind(\.caption.width), range: 0...0.4, format: "%.2f")
            Toggle("外側にもう1本", isOn: bind(\.caption.rim.on))
            if c.rim.on {
                ColorPicker("外側の縁の色", selection: paint(\.caption.rim.color), supportsOpacity: false)
                Knob(title: "外側の縁の太さ", value: bind(\.caption.rim.width), range: 0...0.4, format: "%.2f")
            }
        }
        Section("影") {
            Toggle("影をつける", isOn: bind(\.caption.shade.on))
            if c.shade.on {
                ColorPicker("影の色", selection: paint(\.caption.shade.color), supportsOpacity: false)
                Knob(title: "影の濃さ", value: bind(\.caption.shade.opacity), range: 0...1, format: "%.2f")
                Knob(title: "影の横のずれ", value: bind(\.caption.shade.x), range: -0.5...0.5, format: "%.2f")
                Knob(title: "影の縦のずれ", value: bind(\.caption.shade.y), range: -0.5...0.5, format: "%.2f")
                Knob(title: "影のぼかし", value: bind(\.caption.shade.blur), range: 0...0.5, format: "%.2f")
            }
        }
        Section {
            Toggle("1文字ずつ出す", isOn: bind(\.caption.typing.on))
            if c.typing.on {
                Picker("出し方", selection: bind(\.caption.typing.style)) { ForEach(Typing.Style.allCases) { Text($0.label).tag($0) } }
                Knob(title: "次の文字まで（秒）", value: bind(\.caption.typing.each), range: 0.005...1, format: "%.3f")
                if c.typing.style != .cut { Knob(title: "1文字が出きるまで（秒）", value: bind(\.caption.typing.fade), range: 0.02...1, format: "%.2f") }
                pace
            }
        } footer: { if c.typing.on { Text(String(format: "全部出るまで %.2f秒（%d文字）", c.typing.total(c.letters.count), c.letters.count)) } }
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
                if o.sound {
                    Knob(title: "音量（dB）", value: bind(\.volume), range: -40...12)
                    NavigationLink { SoundRack(fx: Binding(get: { editor.item(id)?.fx ?? Effects() }, set: { v in editor.editItems([id]) { $0.fx = v } }), title: "音のエフェクト", editor: editor, scope: editor.project.tracks.first { $0.items.contains { $0.id == id } }.map { EQScope(editor: editor, track: $0.id) }) } label: { LabeledContent("音のエフェクト（FX）", value: editor.item(id)?.fx?.active == true ? "使用中" : "なし") }
                    Text("この音は「配置」画面の「映像レイヤー\(o.layer)の音」にも出ていて、どちらで動かしても連動します").font(.caption).foregroundStyle(.secondary)
                }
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
            if o.kind != .text, o.kind != .model {
                Knob(title: "枠の幅", value: bind(\.video.w), range: 0.01...3, format: "%.3f")
                Knob(title: "枠の高さ", value: bind(\.video.h), range: 0.01...3, format: "%.3f")
            }
            Knob(title: "回転（度）", value: bind(\.turn), range: -180...180, format: "%.0f")
            Knob(title: "奥行き（大きいほど遠い）", value: bind(\.z), range: -1000...4000, format: "%.0f")
            Knob(title: "X軸回転（手前・奥へ倒す）", value: bind(\.tiltX), range: -180...180, format: "%.0f")
            Knob(title: "Y軸回転（横を向かせる）", value: bind(\.tiltY), range: -180...180, format: "%.0f")
            if o.kind != .model {
                Knob(title: "X傾斜（度）", value: bind(\.skewX), range: -85...85)
                Knob(title: "Y傾斜（度）", value: bind(\.skewY), range: -85...85)
            }
            Knob(title: "不透明度", value: bind(\.video.opacity), range: 0...1, format: "%.2f")
            Toggle("左右反転", isOn: bind(\.flipX)); Toggle("上下反転", isOn: bind(\.flipY))
            Stepper("レイヤー：\(o.layer)（大きいほど手前）", value: bind(\.layer), in: 1...100)
            if editor.project.objects.contains(where: { $0.kind == .camera }) { Toggle("カメラに映さない（画面に貼り付けたまま）", isOn: Binding(get: { o.flat == true }, set: { v in editor.editObject(id) { $0.flat = v ? true : nil } })) }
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
}

/// 場面の切り替えの設定
private struct CrossSection: View {
    let editor: Editor
    let id: UUID
    private func bind<T>(_ k: WritableKeyPath<Cross, T>) -> Binding<T> {
        Binding(get: { (editor.object(id)?.cross ?? Cross())[keyPath: k] }, set: { v in editor.editObject(id) { $0.cross[keyPath: k] = v; $0.name = $0.cross.kind.label } })
    }
    private var length: Binding<Double> {
        Binding(get: { editor.object(id).map { o in editor.project.seconds(o.beat + o.length) - editor.project.seconds(o.beat) } ?? 1 }, set: { v in
            // 切り替わる瞬間を動かさずに、長さを変える
            let p = editor.project; guard let o = editor.object(id) else { return }
            let a = p.seconds(o.beat), at = a + (p.seconds(o.beat + o.length) - a) * o.cross.cut
            let s = p.beat(max(0, at - v * o.cross.cut)), e = p.beat(at + v * (1 - o.cross.cut))
            editor.editObject(id) { $0.beat = s; $0.length = max(0.05, e - s) }
        })
    }
    var body: some View {
        let c = editor.object(id)?.cross ?? Cross()
        Section {
            Picker("種類", selection: bind(\.kind)) { ForEach(Cross.Kind.allCases) { Text($0.label).tag($0) } }
            Knob(title: "長さ（秒）", value: length, range: 0.1...6, format: "%.2f")
            Knob(title: "強さ", value: bind(\.power), range: 0.1...3, format: "%.2f")
            Knob(title: c.kind == .glitch ? "色ずれ" : c.kind == .rush ? "ブラーと色ずれ" : "ブラー", value: bind(\.blur), range: 0...3, format: "%.2f")
            if c.kind != .glitch {
                Knob(title: c.kind == .rush ? "色の破片の多さ" : "切り替わった直後の暗さ", value: bind(\.dim), range: 0...3, format: "%.2f")
                Toggle("向きを逆にする", isOn: bind(\.back))
                if c.kind == .rush { Toggle("切り替わった後、一瞬だけ前の映像に戻る", isOn: Binding(get: { c.flash != false }, set: { bind(\.flash).wrappedValue = $0 })) }
            }
        } header: { Text("トランジション") } footer: { Text(c.kind.note) }
        Section {
            Button("切り替わる位置を、一番近い映像の切れ目に合わせる", systemImage: "scope") { editor.snapCross(id) }
            Knob(title: "切り替わる位置（0〜1）", value: bind(\.cut), range: 0.05...0.95, format: "%.2f")
            if c.kind != .glitch {
                Knob(title: "中心の横", value: bind(\.x), range: 0...1, format: "%.2f")
                Knob(title: "中心の縦", value: bind(\.y), range: 0...1, format: "%.2f")
            }
            Stepper("レイヤー：\(editor.object(id)?.layer ?? 1)", value: Binding(get: { editor.object(id)?.layer ?? 1 }, set: { v in editor.editObject(id) { $0.layer = v } }), in: 1...100)
        } footer: { Text("白い線が切り替わる瞬間です。これより下のレイヤーと、トラックの映像にまとめてかかります。上のレイヤーにはかかりません") }
    }
}

/// キーフレーム。時刻ごとの状態を決めて、間をなめらかにつなぐ
private struct KeySection: View {
    let editor: Editor
    let id: UUID
    private var o: VisualObject { editor.object(id) ?? VisualObject() }
    private var now: Double { let _ = editor.cursor; return max(0, min(o.length, editor.project.beat(editor.player.seconds) - o.beat)) }
    @State private var part = Part.move
    private func bind(_ k: WritableKeyPath<Pose, Double>) -> Binding<Double> {
        Binding(get: { o.pose(now)[keyPath: k] }, set: { v in editor.pose(id, part) { $0[keyPath: k] = v } })
    }
    /// 画面に対する割合を、長さの単位で見せる
    private func across(_ k: WritableKeyPath<Pose, Double>, tall: Bool) -> Binding<Double> {
        let s = editor.project.video, n = tall ? s.tall : s.tall * Double(s.width) / Double(max(1, s.height)), b = bind(k)
        return Binding(get: { b.wrappedValue * n }, set: { b.wrappedValue = $0 / n })
    }
    private func go(_ b: Double) { editor.seek(editor.project.seconds(o.beat + b)) }
    var body: some View {
        let keys = o.keys(part), t = now, here = keys.first { abs($0.at - t) < 0.02 }, before = keys.lastIndex { $0.at <= t + 0.02 }
        Section {
            Picker("項目", selection: $part) { ForEach(Part.fit(o.kind)) { q in Text(o.has(q) ? "\(q.label)（キー\(o.keys(q).count)個）" : q.label).tag(q) } }
            HStack {
                Button("前へ", systemImage: "chevron.left") { if let k = keys.last(where: { $0.at < t - 0.02 }) { go(k.at) } }.disabled(!keys.contains { $0.at < t - 0.02 })
                Spacer()
                if let h = here { Button("ここのキーを消す", systemImage: "diamond.fill") { editor.editObject(id) { $0.removeKey(h.id) } }.tint(.yellow) }
                else { Button("ここにキーを追加", systemImage: "diamond") { editor.pose(id, part) } }
                Spacer()
                Button("次へ", systemImage: "chevron.right") { if let k = keys.first(where: { $0.at > t + 0.02 }) { go(k.at) } }.disabled(!keys.contains { $0.at > t + 0.02 })
            }.buttonStyle(.bordered).font(.callout)
            HStack {
                Button("先頭へ") { go(0) }; Spacer(); Text(String(format: "先頭から%.2f拍", t)).font(.caption).monospacedDigit().foregroundStyle(.secondary); Spacer(); Button("終わりへ") { go(o.length) }
            }.buttonStyle(.borderless)
            if !keys.isEmpty {
                values
                Button("「\(part.label)」のキーを全部消す", role: .destructive) { editor.editObject(id) { $0.clearKeys(part, at: t) } }
            }
        } header: { Text("キーフレーム") } footer: {
            Text(keys.isEmpty ? "項目ごとに別々に動かせます。動かしたい時刻に赤い線を置いて、キーを追加します" : "赤い線の位置の「\(part.label)」です。値を変えると、この項目だけにキーができます")
        }
        if let b = before, b < keys.count - 1 {
            Section("「\(part.label)」の、次のキーまでの動き方") {
                EasePicker(ease: Binding(get: { let q = o.keys(part); return q.indices.contains(b) ? q[b].ease : Ease() }, set: { v in editor.ease(id, part, b, v) }))
                Button("「\(part.label)」の全部のキーに使う") { editor.ease(id, part, nil, keys[b].ease) }
            }
        }
    }
    @ViewBuilder private var values: some View {
        switch part {
        case .all: EmptyView()
        case .tilt:
            Knob(title: "X軸回転（度）", value: bind(\.tiltX), range: -720...720, format: "%.0f")
            Knob(title: "Y軸回転（度）", value: bind(\.tiltY), range: -720...720, format: "%.0f")
        case .aim:
            Knob(title: "見る点の横", value: bind(\.aimX), range: -4000...4000, format: "%.0f")
            Knob(title: "見る点の縦", value: bind(\.aimY), range: -4000...4000, format: "%.0f")
            Knob(title: "見る点の奥行き", value: bind(\.aimZ), range: -4000...4000, format: "%.0f")
        case .round:
            Knob(title: "左右に回り込む（度）", value: bind(\.roundY), range: -1080...1080, format: "%.0f")
            Knob(title: "上下に回り込む（度）", value: bind(\.roundX), range: -360...360, format: "%.0f")
        case .lens:
            Knob(title: "視野角（度）の増減", value: bind(\.fov), range: -170...170, format: "%.0f")
            Knob(title: "深度ぼけの増減", value: bind(\.haze), range: -100...100, format: "%.0f")
        case .move where o.kind == .camera:
            Knob(title: "横への移動", value: across(\.x, tall: false), range: -6000...6000, format: "%.0f")
            Knob(title: "縦への移動", value: across(\.y, tall: true), range: -6000...6000, format: "%.0f")
            Knob(title: "前後の移動（大きいほど近づく）", value: bind(\.z), range: -9000...4000, format: "%.0f")
        case .move:
            Knob(title: "横の位置", value: bind(\.x), range: -2...2, format: "%.3f")
            Knob(title: "縦の位置", value: bind(\.y), range: -2...2, format: "%.3f")
            Knob(title: "奥行き", value: bind(\.z), range: -1000...4000, format: "%.0f")
        case .size:
            Knob(title: "拡大率（倍）", value: bind(\.scale), range: 0.01...8, format: "%.2f")
            if o.kind != .group { Knob(title: "横だけの伸び（倍）", value: bind(\.wide), range: 0.05...5, format: "%.2f") }
        case .turn: Knob(title: "回転（度）", value: bind(\.turn), range: -1080...1080, format: "%.0f")
        case .skew:
            Knob(title: "X傾斜（度）", value: bind(\.skewX), range: -85...85)
            Knob(title: "Y傾斜（度）", value: bind(\.skewY), range: -85...85)
        case .clear: Knob(title: "不透明度", value: bind(\.opacity), range: 0...1, format: "%.2f")
        case .frame:
            Knob(title: "枠の中の寄り（倍）", value: bind(\.zoom), range: 0.2...8, format: "%.2f")
            Knob(title: "枠の中の左右", value: bind(\.panX), range: -1...1, format: "%.2f")
            Knob(title: "枠の中の上下", value: bind(\.panY), range: -1...1, format: "%.2f")
        case .blur: Knob(title: "ぼかし", value: bind(\.blur), range: 0...0.15, format: "%.3f")
        }
    }
}

struct EasePicker: View {
    @Binding var ease: Ease
    var body: some View {
        Picker("イージング", selection: $ease.kind) { ForEach(EaseKind.allCases) { Text($0.label).tag($0) } }
        if ease.kind != .linear, ease.kind != .curve {
            Picker("向き", selection: $ease.side) { ForEach(EaseSide.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
        }
        EaseGraph(ease: $ease).frame(height: 190)
    }
}
struct MotionSection: View {
    let title: String
    let note: String
    @Binding var motion: Motion
    var body: some View {
        Section {
            Menu("よく使う動きから選ぶ") { ForEach(Motion.presets, id: \.0) { p in Button(p.0) { motion = p.1; motion.on = true } } }
            Group {
                Knob(title: "かける時間（秒）", value: $motion.seconds, range: 0.03...2, format: "%.2f")
                Knob(title: "大きさ（倍）", value: $motion.scale, range: 0.05...3, format: "%.2f")
                Knob(title: "横のずれ", value: $motion.x, range: -2...2, format: "%.2f")
                Knob(title: "縦のずれ", value: $motion.y, range: -2...2, format: "%.2f")
                Knob(title: "回転（度）", value: $motion.turn, range: -360...360, format: "%.0f")
                Knob(title: "不透明度", value: $motion.opacity, range: 0...1, format: "%.2f")
                EasePicker(ease: $motion.ease)
            }
        } header: { Text(title) } footer: { Text(note) }
    }
}

struct TrackVideoSheet: View {
    let editor: Editor
    let id: UUID
    @State var page = Page.main
    @Environment(\.dismiss) private var dismiss
    private func bind<T>(_ k: WritableKeyPath<TrackVideo, T>) -> Binding<T> {
        let key = (\Track.video).appending(path: k)
        return editor.bind(id, key, TrackVideo()[keyPath: k])
    }
    var body: some View {
        let v = editor.track(id)?.video ?? TrackVideo()
        NavigationStack {
            Form {
                switch page {
                case .effects, .move: DressSection(editor: editor, id: id, dress: bind(\.dress), group: false)
                case .place: place(v)
                case .main: sound(v)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                Picker("ページ", selection: $page) { Text("鳴り方").tag(Page.main); Text("位置").tag(Page.place); Text(v.dress.count == 0 ? "効果" : "効果 \(v.dress.count)").tag(Page.effects) }
                    .pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8).background(.bar)
            }
            .navigationTitle(editor.track(id)?.name ?? "").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完了") { dismiss() } }
        }
    }
    @ViewBuilder private func sound(_ v: TrackVideo) -> some View {
        Section("音が鳴るたびに") {
            Picker("反転", selection: bind(\.flip)) { ForEach(Flip.allCases) { Text($0.label).tag($0) } }
            Picker("音と音の間", selection: bind(\.gap)) { ForEach(Gap.allCases) { Text($0.label).tag($0) } }
            NavigationLink { BasicSheet(basic: .enter, dress: bind(\.dress)) } label: { LabeledContent("鳴った瞬間の動き", value: v.motion.on ? "あり" : "なし") }
        }
        Section {
            Knob(title: "映像だけずらす（秒）", value: bind(\.shift), range: -0.3...0.3, format: "%.3f")
            Toggle("ミュート中でも映す", isOn: bind(\.evenMuted))
            Button("反転と動きを、ほかの映像トラックにもコピー") {
                editor.edit { p in for i in p.tracks.indices where p.tracks[i].id != id { p.tracks[i].video.flip = v.flip; p.tracks[i].video.gap = v.gap; p.tracks[i].video.motion = v.motion } }
            }
        }
    }
    @ViewBuilder private func place(_ v: TrackVideo) -> some View {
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
    }
}

/// 緩急のグラフ。「自分で描く」のときは2つの点をなぞって形を変える
struct EaseGraph: View {
    @Binding var ease: Ease
    var now: Double?                // 今の進み具合
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 40, h = g.size.height * 0.6, x0 = 20.0, y0 = g.size.height * 0.8
            let at = { (x: Double, y: Double) in CGPoint(x: x0 + x * w, y: y0 - y * h) }
            Path { p in p.addRect(CGRect(x: x0, y: y0 - h, width: w, height: h)) }.stroke(Color.secondary.opacity(0.4))
            Path { p in for i in 0...100 { let t = Double(i) / 100, q = at(t, ease.at(t)); if i == 0 { p.move(to: q) } else { p.addLine(to: q) } } }.stroke(Color.accentColor, lineWidth: 3)
            if let t = now {
                Path { p in p.move(to: at(t, -0.1)); p.addLine(to: at(t, 1.1)) }.stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                Circle().fill(Color.red).frame(width: 10, height: 10).position(at(t, ease.at(t)))
            }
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
private struct FrameField: View {
    @Binding var value: Int
    @State private var text = ""
    @FocusState private var typing: Bool
    var body: some View {
        TextField("コマ", text: $text).keyboardType(.numberPad).multilineTextAlignment(.trailing).monospacedDigit().focused($typing).frame(width: 64)
            .onAppear { text = String(value) }
            .onChange(of: text) { _, t in if typing, let n = Int(t), n > 0 { value = n } }
            .onChange(of: value) { _, v in if !typing { text = String(v) } }
            .onChange(of: typing) { _, on in if !on { text = String(value) } }
    }
}
struct FilmSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    private let work = Filmer.shared
    @State private var part = true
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
                    Section {
                        Picker("形式", selection: Binding(get: { s.format }, set: { v in editor.edit { $0.video.output = v; if v == .alpha { $0.video.clear = true } } })) { ForEach(Output.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
                    } header: { Text("書き出す形") } footer: { Text(about(s)) }
                    NavigationLink { Form { FrameForm(video: bind(\.self)) }.navigationTitle("画面の大きさと背景") } label: { LabeledContent("画面", value: "\(s.width)×\(s.height)・毎秒\(s.fps)コマ" + (s.clear == true ? "・透明" : "")) }
                    if s.format == .mp4 { press(s) } else if s.format == .gif { gif(s) }
                    else { Section { Picker("音声 AAC kbps", selection: bind(\.encoding.audio)) { ForEach([128, 192, 256, 320], id: \.self) { Text("\($0)").tag($0) } } }.disabled(s.format == .prores) }
                    ending(s)
                    Section {
                        QuietToggle()
                        if editor.range != nil { Picker("書き出すところ", selection: $part) { Text("全部").tag(false); Text("選んだ範囲（\(editor.rangeText)）").tag(true) } }
                        Button(part && editor.range != nil ? "範囲だけを\(s.format.label)に書き出す" : "\(s.format.label)を書き出す") { work.start(editor, range: part ? editor.range : nil) }.frame(maxWidth: .infinity).disabled(editor.project.objects.isEmpty && !editor.project.tracks.contains { editor.project.hasFilm($0) })
                    } footer: { Text("この画面を閉じても、ほかのアプリに切り替えても続きます。一部だけ書き出すときは、映像画面の「範囲」か、配置画面の目盛りで範囲を決めてください") }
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
    /// どこで終わるか
    private func ending(_ s: VideoSettings) -> some View {
        let fps = Double(max(1, s.fps)), auto = VideoSettings.frames(editor.length, s.fps), n = s.last ?? auto, ranged = part && editor.range != nil
        func put(_ v: Int?) { editor.edit { $0.video.last = v.map { max(1, min(200_000, $0)) } } }
        return Section {
            Picker("終わり方", selection: Binding(get: { s.last != nil }, set: { put($0 ? auto : nil) })) { Text("自動").tag(false); Text("コマを決める").tag(true) }.pickerStyle(.segmented)
            if s.last != nil {
                Stepper(value: Binding(get: { n }, set: { put($0) }), in: 1...200_000) {
                    HStack { Text("最終フレーム"); Spacer(); FrameField(value: Binding(get: { n }, set: { put($0) })); Text("コマ目") }
                }
                Button("赤い線のコマ（\(editor.frame + 1)コマ目）にする") { put(editor.frame + 1) }
                if let k = editor.project.lastKey { Button("最後のキーの直前（\(k)コマ目）にする") { put(k) } }
            }
        } header: { Text("最終フレーム") } footer: {
            Text(ranged ? "今は範囲が選ばれているので、そちらの終わりが優先されます" : s.last == nil ? "映像と音の、遅い方の終わりまで書き出します（GIFは映像の終わりまで）" : String(format: "%d コマ目まで、%.2f秒の長さになります。1周する動きをくり返すGIFは「最後のキーの直前」にすると、止まらずにつながります", n, Double(n) / fps))
        }.disabled(ranged)
    }
    private func about(_ s: VideoSettings) -> String {
        switch s.format {
        case .mp4: return s.clear == true ? "MP4は透明を保存できないので、背景の色で塗ります。透明のまま使うなら、透過MOV・ProRes・GIFを選んでください" : "どこでも再生できる、ふつうの動画です"
        case .alpha: return "透明を保てる小さめの動画です（HEVC）。iPhoneやMacのアプリ向けで、Windowsのソフトでは透けないことがあります"
        case .prores: return "透明を保てる高画質の動画です（4444）。Windowsの編集ソフトに渡すときはこちら。容量はとても大きくなります"
        case .gif: return "音は入りません。" + (s.clear == true ? "透明になるのは完全に透ける所だけで、半透明の光やぼかしは境目がはっきり切れます" : "背景を抜くには、「画面」で背景を透明にしてください")
        }
    }
    private func gif(_ s: VideoSettings) -> some View {
        let g = s.gif ?? GifShape(), z = s.small
        func set<T>(_ k: WritableKeyPath<GifShape, T>) -> Binding<T> { Binding(get: { (editor.project.video.gif ?? GifShape())[keyPath: k] }, set: { v in editor.edit { var n = $0.video.gif ?? GifShape(); n[keyPath: k] = v; $0.video.gif = n } }) }
        return Section {
            Picker("横幅", selection: set(\.width)) { ForEach([240, 320, 480, 640, 800, 1080, 1920], id: \.self) { Text("\($0)").tag($0) } }
            Picker("コマ数（毎秒）", selection: set(\.fps)) { ForEach(GifShape.rates, id: \.self) { Text("\($0)").tag($0) } }
            Toggle("色の境目を細かい点でなじませる", isOn: set(\.dither))
            Toggle("くり返し再生する", isOn: set(\.loop))
        } header: { Text("GIF") } footer: { Text("できあがりは\(z.width)×\(z.height)。横幅とコマ数を下げるほど、容量が小さくなります" + (g.fps == 50 ? "。50コマは、遅く再生されるアプリもあります" : "")) }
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
