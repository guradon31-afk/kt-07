import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { f in
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let to = dir.appendingPathComponent(f.file.lastPathComponent)
            try FileManager.default.copyItem(at: f.file, to: to)
            return PickedMovie(url: to)
        }
    }
}

struct ClipsView: View {
    let editor: Editor
    @State private var photo: PhotosPickerItem?
    @State private var files = false
    @State private var editing: Clip?
    @State private var extracting: Media?
    @State private var spelling: Media?
    var body: some View {
        List {
            Section("読み込む") {
                PhotosPicker("写真から動画を選ぶ", selection: $photo, matching: .videos)
                Button("ファイルから動画・音声を選ぶ") { files = true }
            }
            Section("元の動画・音声") {
                ForEach(editor.project.media.filter(\.hasSound)) { m in
                    HStack {
                        Image(systemName: m.hasVideo ? "film" : "music.note")
                        Text(m.name).lineLimit(1)
                        Spacer()
                        Menu {
                            Button("ボーカル抽出（声と伴奏に分ける）", systemImage: "waveform.path.ecg") { extracting = m }
                            Button("五十音に切り抜く", systemImage: "character.book.closed.ja") { spelling = m }
                        } label: { Image(systemName: "wand.and.stars") }.accessibilityLabel("素材作りの道具")
                        Button("切り出す") {
                            editing = Clip(name: "素材\(editor.project.clips.count + 1)", media: m.id, start: 0, vowel: 0, end: min(1, m.duration))
                        }.buttonStyle(.bordered)
                    }
                }
            }
            Section("切り出した素材") {
                let unknown = editor.project.clips.filter { $0.raw == nil && $0.unheard }
                if !unknown.isEmpty { Button("音程が未検出の素材をまとめて検出（\(unknown.count)個）", systemImage: "waveform.badge.magnifyingglass") { Task { await editor.hearClips(unknown.map(\.id)) } }.disabled(editor.busy) }
                ForEach(editor.project.clips) { c in
                    Button { editing = c } label: {
                        HStack {
                            Text(c.name); if c.edit != nil { Image(systemName: "wand.and.stars").foregroundStyle(.yellow).font(.caption) }; Spacer()
                            Text(String(format: "%@  %.2f秒", noteName(Int(c.root.rounded())), c.end - c.start)).foregroundStyle(.secondary)
                        }
                    }.foregroundStyle(.primary)
                    .swipeActions(edge: .leading) {
                        Button("複製") { editor.edit { p in
                            guard let i = p.clips.firstIndex(where: { $0.id == c.id }) else { return }
                            var n = c; n.id = UUID(); n.name = c.name + " 複製"; p.clips.insert(n, at: i + 1)
                        } }.tint(.blue)
                    }
                }
                .onDelete { s in
                    editor.edit { p in
                        let ids = s.map { p.clips[$0].id }
                        p.clips.remove(atOffsets: s)
                        for i in p.tracks.indices { if let c = p.tracks[i].clip, ids.contains(c) { p.tracks[i].clip = nil } }
                        for t in p.tracks.indices { for i in p.tracks[t].items.indices { for k in p.tracks[t].items[i].takes.indices {
                            if let c = p.tracks[t].items[i].takes[k].clip, ids.contains(c) { p.tracks[t].items[i].takes[k].clip = nil }
                        } } }
                    }
                }
            }
        }
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie, .audio]) { r in
            if case .success(let u) = r { Task { _ = await editor.addMedia(u) } }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task {
                do {
                    guard let m = try await item.loadTransferable(type: PickedMovie.self) else { return }
                    await editor.addMedia(m.url)
                    try? FileManager.default.removeItem(at: m.url.deletingLastPathComponent())
                } catch { editor.message = "動画を取り出せませんでした: \(error.localizedDescription)" }
            }
        }
        .sheet(item: $extracting) { m in ExtractSheet(editor: editor, media: m) }
        .sheet(item: $spelling) { m in KanaSheet(editor: editor, media: m) }
        .sheet(item: $editing) { c in ClipEditor(editor: editor, clip: c) }
    }
}

struct ClipEditor: View {
    let editor: Editor
    @State var clip: Clip
    @State private var ownRoot: Bool             // 音程を手で決めた（または検出済みで保存した）
    @State private var ownVowel: Bool
    @State private var heard: String?            // 検出を終えた範囲
    init(editor: Editor, clip: Clip) {
        self.editor = editor
        let c = clip.unbaked, known = !c.unheard
        _clip = State(initialValue: c); _ownRoot = State(initialValue: known); _ownVowel = State(initialValue: known)
    }
    @Environment(\.dismiss) private var dismiss
    @State private var shaping = false
    @State private var peaks: [Float] = []
    @State private var left = 0.0
    @State private var span = 5.0
    @State private var grabbed: Int?
    @State private var base = (left: 0.0, span: 0.0)
    @State private var moving = false
    @State private var zooming = false
    @State private var image: UIImage?
    @State private var working = false
    @State private var note = 60
    @State private var error: String?

    private var media: Media? { editor.project.media.first { $0.id == clip.media } }
    private var url: URL? { media.map { editor.dir.appendingPathComponent($0.file) } }
    private var total: Double { media?.duration ?? 1 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let image { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180) }
                    GeometryReader { g in wave(g.size) }
                        .frame(height: 150)
                    Text("緑=始まり　黄=伸ばし始め　赤=終わり。線の近くをドラッグで調整、離れた所で横移動、2本指で拡大")
                        .font(.caption).foregroundStyle(.secondary)
                    nudge("始まり", \.start, .green)
                    nudge("伸ばし始め", \.vowel, .yellow)
                    nudge("終わり", \.end, .red)
                    HStack {
                        Button("元の音を聞く") { play(nil) }
                        Button("検出し直す") { ownRoot = false; ownVowel = false; heard = nil; Task { await detect() } }.buttonStyle(.borderedProminent)
                        if working { ProgressView() }
                    }.buttonStyle(.bordered)
                    Knob(title: "元の音程（\(noteName(Int(clip.root.rounded())))）", value: Binding(get: { clip.root }, set: { clip.root = $0; ownRoot = true }), range: 24...96, format: "%.2f")
                    Text(ownRoot ? "手で決めた音程、または保存済みの音程です" : "音程は自動で検出しています。範囲を変えると検出し直します").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Stepper("試す音: \(noteName(note))", value: $note, in: 24...96)
                        Button("鳴らす") { play(note) }.buttonStyle(.bordered)
                    }
                    Button { shaping = true } label: {
                        Label(clip.edit == nil ? "声を加工する（長さ・音程・音量）" : "声の加工を続ける", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).disabled(clip.end - clip.start > 30)
                    if clip.end - clip.start > 30 { Text("加工できるのは30秒までです").font(.caption).foregroundStyle(.secondary) }
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                    TextField("素材の名前", text: $clip.name).textFieldStyle(.roundedBorder)
                }.padding()
            }
            .navigationTitle("切り出し").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        working = true
                        Task { if await editor.saveClip(clip) { dismiss() } else { error = editor.message; editor.message = nil }; working = false }
                    }.disabled(working)
                }
            }
            .interactiveDismissDisabled()
            .fullScreenCover(isPresented: $shaping) { if let url { VoiceEditor(editor: editor, url: url, clip: $clip) } }
            .task {
                span = min(total, max(2, (clip.end - clip.start) * 2))
                left = clamp(clip.start - span * 0.2)
                if let p = editor.peaks[clip.media] { peaks = p; return }
                guard let url else { return }
                do { peaks = try await MediaIO.peaks(url, duration: total) } catch { self.error = error.localizedDescription }
            }
            .task(id: "\(clip.start) \(clip.end)") {
                try? await Task.sleep(for: .milliseconds(350))
                if !Task.isCancelled { await detect() }
            }
            .task(id: clip.start) {
                guard let url, media?.hasVideo == true else { return }
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return }
                if let f = await MediaIO.frame(url, at: clip.start) { image = f }
            }
        }
    }

    private func clamp(_ v: Double) -> Double { max(0, min(max(0, total - span), v)) }

    private func set(_ which: Int, _ v: Double) {
        let gap = 0.01
        switch which {
        case 0: clip.start = max(0, min(v, clip.end - gap)); clip.vowel = max(clip.vowel, clip.start)
        case 1: ownVowel = true; clip.vowel = max(clip.start, min(v, clip.end - gap))
        default: clip.end = min(total, max(v, clip.start + gap)); clip.vowel = min(clip.vowel, clip.end - gap)
        }
    }

    private func nudge(_ title: String, _ key: KeyPath<Clip, Double>, _ color: Color) -> some View {
        let which = key == \Clip.start ? 0 : key == \Clip.vowel ? 1 : 2
        return HStack {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(title); Spacer()
            Text(String(format: "%.3f秒", clip[keyPath: key])).monospacedDigit()
            Stepper(title, onIncrement: { set(which, clip[keyPath: key] + 0.005) },
                    onDecrement: { set(which, clip[keyPath: key] - 0.005) }).labelsHidden()
        }
    }

    private func wave(_ size: CGSize) -> some View {
        let width = Double(size.width)
        return Canvas { ctx, s in draw(ctx, s) }
            .background(Color(white: 0.1))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { g in
                if zooming { return }
                if !moving {
                    moving = true; base = (left, span)
                    let px = Double(g.startLocation.x)
                    let ds: [Double] = [clip.start, clip.vowel, clip.end].map { (t: Double) -> Double in abs((t - left) / span * width - px) }
                    let k = ds.indices.min { ds[$0] < ds[$1] }!
                    grabbed = ds[k] < 28 ? k : nil
                }
                if let k = grabbed { set(k, left + Double(g.location.x) / width * span) }
                else { left = clamp(base.left - Double(g.translation.width) / width * span) }
            }.onEnded { _ in moving = false; grabbed = nil })
            .simultaneousGesture(MagnifyGesture().onChanged { g in
                if !zooming { zooming = true; base = (left, span) }
                let ax = Double(g.startAnchor.x)
                let mid = base.left + base.span * ax
                span = max(0.05, min(total, base.span / Double(g.magnification)))
                left = clamp(mid - span * ax)
            }.onEnded { _ in zooming = false })
    }

    private func draw(_ ctx: GraphicsContext, _ s: CGSize) {
        func x(_ t: Double) -> CGFloat { CGFloat((t - left) / span * Double(s.width)) }
        ctx.fill(Path(CGRect(x: x(clip.start), y: 0, width: x(clip.end) - x(clip.start), height: s.height)), with: .color(.blue.opacity(0.25)))
        var path = Path()
        if !peaks.isEmpty {
            for px in 0..<Int(s.width) {
                let step = span / Double(s.width) * 1000
                let a = Int(left * 1000 + Double(px) * step), b = Int(left * 1000 + Double(px + 1) * step)
                guard a >= 0, a < peaks.count else { continue }
                // 広く表示しているときは間引いて最大値を取る
                let hi = min(peaks.count, max(a + 1, b))
                var v: Float = 0
                for k in stride(from: a, to: hi, by: max(1, (hi - a) / 64)) { v = max(v, peaks[k]) }
                let h = max(1, CGFloat(min(1, v)) * s.height)
                path.addRect(CGRect(x: CGFloat(px), y: (s.height - h) / 2, width: 1, height: h))
            }
        }
        ctx.fill(path, with: .color(.white.opacity(0.8)))
        for (t, c) in [(clip.start, Color.green), (clip.vowel, .yellow), (clip.end, .red)] {
            ctx.fill(Path(CGRect(x: x(t) - 1, y: 0, width: 2, height: s.height)), with: .color(c))
        }
    }

    private func detect() async {
        guard let url, !(ownRoot && ownVowel) else { return }
        // 長い範囲は、先頭の30秒だけを調べる
        let c = clip, key = "\(c.start) \(c.end)", end = min(c.end, c.start + 30)
        guard heard != key else { return }
        working = true; error = nil
        defer { working = false }
        do {
            let a = try await Task.detachedValue { analyze(try await MediaIO.decode(url, from: c.start, to: end).mono) }
            guard clip.start == c.start, clip.end == c.end else { return }
            heard = key
            guard let root = a.root else { error = "はっきりした音程が見つかりません。声が伸びている所を含めるか、「元の音程」を手で合わせてください"; return }
            if !ownRoot { clip.root = root; note = max(24, min(96, Int(root.rounded()))) }
            if !ownVowel { clip.vowel = min(c.end - 0.01, c.start + a.vowel) }
        } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }

    private func play(_ pitch: Int?) {
        guard let url else { return }
        let c = clip; working = true; error = nil
        Task {
            defer { working = false }
            do {
                let x = try await Task.detachedValue { () async throws -> [Float] in
                    let s = try await MediaIO.decode(url, from: c.start, to: c.end)
                    guard let pitch else { return s.mono }
                    var m = s.mono, vowel = c.vowel - c.start, center = c.root
                    if let e = c.edit?.fitted(start: c.start, end: c.end), !e.isPlain {
                        let t = detectPitch(m), f = e.fill ? t.filled() : t
                        m = render(e, Stereo(l: m, r: nil), Voice(m, vowelSeconds: 0, root: c.root, pitch: f)).l
                        vowel = e.toOutput(vowel); center = root(e, f.f0) ?? center
                    }
                    let v = Voice(m, vowelSeconds: vowel, root: center)
                    return v.tuned(pitch: Double(pitch), length: max(m.count, 24_000), flatten: true, stretch: true, formant: 0)
                }
                try editor.player.preview(x)
            } catch { self.error = error.localizedDescription }
        }
    }
}
