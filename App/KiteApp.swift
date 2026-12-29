import SwiftUI

@main struct KiteApp: App {
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup { ProjectList().preferredColorScheme(.dark) }
            .onChange(of: phase) { _, p in
                Front.active = p != .background
                if p == .active { Scribe.shared.returned(); Filmer.shared.returned() }
            }
    }
}

struct ProjectList: View {
    @State private var items: [Project] = []
    @State private var path: [UUID] = []
    @State private var naming = false
    @State private var about = false
    @State private var name = ""
    @State private var doomed: Project?
    var body: some View {
        NavigationStack(path: $path) {
            List(items) { p in
                NavigationLink(value: p.id) {
                    VStack(alignment: .leading) {
                        Text(p.name)
                        Text("\(p.tracks.count)トラック・素材\(p.clips.count)個").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .swipeActions { Button("削除", role: .destructive) { doomed = p } }
            }
            .overlay {
                if items.isEmpty { ContentUnavailableView("まだ何もありません", systemImage: "waveform", description: Text("右上の＋で新しく作ります")) }
            }
            .navigationTitle("プロジェクト")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("ライセンス", systemImage: "info.circle") { about = true } }
                ToolbarItem(placement: .topBarTrailing) { Button("新規", systemImage: "plus") { name = ""; naming = true } }
            }
            .sheet(isPresented: $about) { LicenseView() }
            .navigationDestination(for: UUID.self) { id in
                EditorHost(id: id)
            }
            .alert("新しいプロジェクト", isPresented: $naming) {
                TextField("名前", text: $name)
                Button("作成") {
                    let p = Project(name: name.isEmpty ? "無題" : name)
                    try? Files.save(p); items = Files.all(); path = [p.id]
                }
                Button("キャンセル", role: .cancel) {}
            }
            .alert("素材ごと削除しますか？", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } })) {
                Button("削除", role: .destructive) {
                    if let d = doomed { try? FileManager.default.removeItem(at: Files.dir(d.id)) }
                    doomed = nil; items = Files.all()
                }
                Button("キャンセル", role: .cancel) { doomed = nil }
            }
            .onAppear { items = Files.all() }
        }
    }
}

/// 開いている間、Editorを1つだけ持ち続ける
struct EditorHost: View {
    let id: UUID
    @State private var editor: Editor?
    var body: some View {
        if let editor { EditorView(editor: editor) }
        else {
            ProgressView().onAppear {
                if let p = Files.all().first(where: { $0.id == id }) { editor = Editor(p) }
            }
        }
    }
}

struct EditorView: View {
    let editor: Editor
    @State private var tab = 0
    @State private var exported: URL?
    private let clock = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 0) {
            Picker("画面", selection: $tab) {
                Text("素材").tag(0); Text("トラック").tag(1); Text("配置").tag(4); Text("ロール").tag(2); Text("ミキサー").tag(3); Text("映像").tag(5)
            }
            .pickerStyle(.segmented).padding(8)
            Group {
                switch tab {
                case 0: ClipsView(editor: editor)
                case 1: TracksView(editor: editor, openRoll: { tab = 2 }, openArrange: { tab = 4 })
                case 2: RollView(editor: editor)
                case 4: ArrangeView(editor: editor)
                case 5: VideoView(editor: editor)
                default: MixerView(editor: editor)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            transport
        }
        .navigationTitle(editor.project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("取り消す", systemImage: "arrow.uturn.backward") { editor.undo() }.disabled(!editor.canUndo)
                Button("やり直す", systemImage: "arrow.uturn.forward") { editor.redo() }.disabled(!editor.canRedo)
                Button("書き出す", systemImage: "square.and.arrow.up") { Task { exported = await editor.export() } }
            }
        }
        .onReceive(clock) { _ in editor.tick() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in editor.lowMemory() }
        .onDisappear { editor.close() }
        .alert("お知らせ", isPresented: Binding(get: { editor.message != nil }, set: { if !$0 { editor.message = nil } })) {
            Button("OK") {}
        } message: { Text(editor.message ?? "") }
        .sheet(isPresented: Binding(get: { exported != nil }, set: { if !$0 { exported = nil } })) {
            VStack(spacing: 20) {
                Text("WAVを書き出しました").font(.headline)
                if let u = exported { ShareLink("保存・共有", item: u).buttonStyle(.borderedProminent) }
            }.presentationDetents([.height(200)])
        }
    }
    private var transport: some View {
        HStack(spacing: 20) {
            Button("先頭へ", systemImage: "backward.end.fill") { editor.seek(0) }
            Button(editor.playing ? "停止" : "再生", systemImage: editor.playing ? "stop.fill" : "play.fill") { editor.toggle() }
                .font(.title)
            Button("ループ", systemImage: "repeat") { editor.toggleLoop() }
                .foregroundStyle(editor.looping ? Color.green : Color.secondary)
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                let s = editor.player.seconds
                Text(String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))).monospacedDigit()
            }
            Spacer()
            if editor.busy { ProgressView() }
            TimelineView(.periodic(from: .now, by: 2)) { tl in
                let _ = tl.date
                let low = MediaIO.freeMemory < 400
                Text("\(MediaIO.usedMemory)MB").font(.caption2).monospacedDigit()
                    .foregroundStyle(low ? Color.orange : Color.secondary)
                    .accessibilityLabel("使用メモリ \(MediaIO.usedMemory)メガバイト")
            }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal).padding(.vertical, 10)
        .background(.bar)
    }
}

struct Knob: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format = "%.1f"
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text(title); Spacer(); Text(String(format: format, value)).monospacedDigit().foregroundStyle(.secondary) }.font(.subheadline)
            Slider(value: $value, in: range)
        }
    }
}

extension Editor {
    func bind<T>(_ id: UUID, _ key: WritableKeyPath<Track, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { self.track(id)?[keyPath: key] ?? fallback }, set: { v in self.editTrack(id) { $0[keyPath: key] = v } })
    }
}
