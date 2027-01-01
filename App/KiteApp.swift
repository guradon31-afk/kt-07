import SwiftUI

@main struct KiteApp: App {
    @Environment(\.scenePhase) private var phase
    init() { Diary.shared.begin(); FontShelf.shared.open() }
    var body: some Scene {
        WindowGroup { ProjectList().preferredColorScheme(.dark) }
            .onChange(of: phase) { _, p in
                Front.active = p != .background
                if p == .background { Pace.shared.left(); Diary.shared.note("裏へ") } else if p == .active { Diary.shared.note("前へ") }
                if p == .active { Scribe.shared.returned(); Filmer.shared.returned() }
            }
    }
}

struct ProjectList: View {
    @State private var items: [Project] = []
    @State private var path: [UUID] = []
    @State private var naming = false
    @State private var crashed: String?
    @State private var told = false
    @State private var about = false
    @State private var doomed: Project?
    var body: some View {
        NavigationStack(path: $path) {
            List(items) { p in
                NavigationLink(value: p.id) {
                    VStack(alignment: .leading) {
                        Text(p.name)
                        Text((p.voiceOnly == true ? "音声だけ" : "動画 \(p.video.width)×\(p.video.height)") + "・\(p.tracks.count)トラック・素材\(p.clips.count)個").font(.caption).foregroundStyle(.secondary)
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
                ToolbarItem(placement: .topBarTrailing) { Button("新規", systemImage: "plus") { naming = true } }
            }
            .sheet(isPresented: $about) { LicenseView() }
            .navigationDestination(for: UUID.self) { id in
                EditorHost(id: id)
            }
            .sheet(isPresented: $naming) {
                SetupSheet(title: "新しいプロジェクト", verb: "作成") { name, only, video in
                    var p = Project(name: name.isEmpty ? "無題" : name); p.video = video; p.voiceOnly = only ? true : nil
                    try? Files.save(p); items = Files.all(); path = [p.id]
                }
            }
            .alert("素材ごと削除しますか？", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } })) {
                Button("削除", role: .destructive) {
                    if let d = doomed { try? FileManager.default.removeItem(at: Files.dir(d.id)) }
                    doomed = nil; items = Files.all()
                }
                Button("キャンセル", role: .cancel) { doomed = nil }
            }
            .onAppear { items = Files.all(); if let b = Diary.shared.broken, !told { told = true; crashed = b } }
            .sheet(isPresented: Binding(get: { crashed != nil }, set: { if !$0 { crashed = nil } })) {
                VStack(spacing: 16) {
                    Text("前回は「\(crashed ?? "")」の途中でアプリが終わりました").font(.headline).multilineTextAlignment(.center)
                    Text("耳コピは、同じ曲を選ぶと続きから再開できます。原因を調べるときは、下の記録を送ってください。曲や音声は入っていません").font(.callout).foregroundStyle(.secondary)
                    DiaryLink().buttonStyle(.borderedProminent)
                    Button("閉じる") { crashed = nil }
                }.padding().presentationDetents([.height(300)])
            }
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
    @State private var filming = false
    @State private var setting = false
    @State private var exported: URL?
    private let clock = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(spacing: 0) {
            Picker("画面", selection: $tab) {
                Text("素材").tag(0); Text("トラック").tag(1); Text("配置").tag(4); Text("ロール").tag(2); Text("ミキサー").tag(3); if editor.project.voiceOnly != true { Text("映像").tag(5) }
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
                Menu("書き出す", systemImage: "square.and.arrow.up") {
                    Button("全部をWAVで", systemImage: "waveform") { Task { exported = await editor.export() } }
                    Button(editor.range == nil ? "選んだ範囲をWAVで（範囲がありません）" : "選んだ範囲をWAVで（\(editor.rangeText)）", systemImage: "arrow.left.and.right") { let r = editor.range; Task { exported = await editor.export(range: r) } }.disabled(editor.range == nil)
                    Button("選んだ音声だけをWAVで", systemImage: "square.dashed") {
                        let i = editor.pickedItems; guard let a = i.map(\.beat).min(), let b = i.map({ $0.beat + $0.length }).max(), b > a else { return }
                        let ids = editor.picked; Task { exported = await editor.export(range: a...b, only: ids) }
                    }.disabled(editor.picked.isEmpty)
                    if editor.project.voiceOnly != true { Button("動画・GIF…", systemImage: "film") { filming = true } }
                    Divider()
                    Button("プロジェクトの設定…", systemImage: "gearshape") { setting = true }
                }
            }
        }
        .onReceive(clock) { _ in editor.tick() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in editor.lowMemory() }
        .onDisappear { editor.close() }
        .alert("お知らせ", isPresented: Binding(get: { editor.message != nil }, set: { if !$0 { editor.message = nil } })) {
            Button("OK") {}
        } message: { Text(editor.message ?? "") }
        .sheet(isPresented: $filming) { FilmSheet(editor: editor) }
        .sheet(isPresented: $setting) {
            let p = editor.project
            SetupSheet(title: "プロジェクトの設定", verb: "完了", name: p.name, only: p.voiceOnly == true, video: p.video) { name, only, video in
                editor.edit { if !name.isEmpty { $0.name = name }; $0.voiceOnly = only ? true : nil; $0.video = video }
                if only, tab == 5 { tab = 4 }
            }
        }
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
    private func nudge(_ d: Double) {
        let digits = format.split(separator: ".").last.flatMap { Int($0.prefix(1)) } ?? 1, step = pow(10, -Double(digits))
        value = max(range.lowerBound, min(range.upperBound, ((value / step).rounded() + d) * step))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title); Spacer()
                // 数字は直接打ち込める。両側のボタンは、見えている一番下の桁を1つ動かす
                NudgeButton(icon: "chevron.left", label: "\(title)を減らす") { nudge(-1) }
                NumberField(value: $value, range: range, format: format).multilineTextAlignment(.center).frame(width: 66, height: 30).background(Color(white: 0.5, opacity: 0.18), in: .rect(cornerRadius: 6))
                NudgeButton(icon: "chevron.right", label: "\(title)を増やす") { nudge(1) }
            }.font(.subheadline)
            Slider(value: $value, in: range)
        }
    }
}

extension Editor {
    func bind<T>(_ id: UUID, _ key: WritableKeyPath<Track, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { self.track(id)?[keyPath: key] ?? fallback }, set: { v in self.editTrack(id) { $0[keyPath: key] = v } })
    }
}
