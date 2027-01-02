import SwiftUI

/// プロジェクトをまたいで使う素材の置き場。中身はプロジェクトと同じ形で持つ
@MainActor @Observable
final class Shelf {
    static let shared = Shelf()
    private(set) var book: Project
    @ObservationIgnored let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("library")
    private var index: URL { dir.appendingPathComponent("library.json") }

    private init() {
        book = Project(name: "library")
        if let d = try? Data(contentsOf: dir.appendingPathComponent("library.json")), let p = try? decodeProject(d) { book = p }
    }
    private func write(_ p: Project) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(p).write(to: index, options: .atomic); book = p
    }
    /// 同じ端末の中の写しなので、容量はほとんど増えない
    private func copy(_ list: [Media], _ from: URL, _ to: URL) throws {
        try FileManager.default.createDirectory(at: to, withIntermediateDirectories: true)
        for m in list where !FileManager.default.fileExists(atPath: to.appendingPathComponent(m.file).path) { try FileManager.default.copyItem(at: from.appendingPathComponent(m.file), to: to.appendingPathComponent(m.file)) }
    }
    /// 素材をライブラリに入れる。前に入れたものは新しい内容に替える
    func save(_ ids: Set<UUID>, from editor: Editor) throws -> Int {
        let p = editor.project
        try copy(p.sources(of: p.clips.filter { ids.contains($0.id) }), editor.dir, dir)
        var b = book; let n = b.absorb(ids, from: p, replace: true); try write(b); return n
    }
    /// ライブラリの素材をプロジェクトに入れる
    func take(_ ids: Set<UUID>, into editor: Editor) throws -> Int {
        try copy(book.sources(of: book.clips.filter { ids.contains($0.id) }), dir, editor.dir)
        var n = 0; let b = book; editor.edit { n = $0.absorb(ids, from: b, replace: false) }; return n
    }
    func remove(_ ids: Set<UUID>) throws {
        var b = book; b.removeClips(ids); let old = b.media; b.pruneMedia(); try write(b)
        let keep = Set(b.media.map(\.file)); for m in old where !keep.contains(m.file) { try? FileManager.default.removeItem(at: dir.appendingPathComponent(m.file)) }
    }
    func file(_ ids: Set<UUID>, in folder: String?) throws { var b = book; b.file(ids, in: folder); try write(b) }
}

/// フォルダごとに分けた、素材を選ぶ項目
@MainActor @ViewBuilder func clipTags(_ p: Project) -> some View {
    ForEach(p.shelves) { s in Section(s.folder ?? "素材") { ForEach(s.clips) { c in Text(c.name).tag(UUID?.some(c.id)) } } }
}

struct LibraryView: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    private let shelf = Shelf.shared
    @State private var find = ""
    @State private var chosen: Set<UUID> = []
    @State private var note: String?
    @State private var doomed: Set<UUID> = []
    @State private var renaming: String?
    @State private var name = ""
    @State private var opened: Set<String> = []
    @State private var extracting: Material?
    @State private var spelling: Material?

    var body: some View {
        let have = Set(editor.project.clips.map(\.id))
        let list = shelf.book.shelves.map { s in Shelved(folder: s.folder, clips: find.isEmpty ? s.clips : s.clips.filter { $0.name.localizedStandardContains(find) || (s.folder ?? "").localizedStandardContains(find) }) }.filter { !$0.clips.isEmpty }
        NavigationStack {
            List {
                if shelf.book.clips.isEmpty { ContentUnavailableView("ライブラリは空です", systemImage: "books.vertical", description: Text("「素材」タブで、フォルダや素材を長押しして「ライブラリに保存」を選ぶと、ほかのプロジェクトでも使えるようになります")) }
                ForEach(list) { s in folder(s, have) }
            }
            .searchable(text: $find, prompt: "素材やフォルダを探す")
            .navigationTitle("ライブラリ").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { editor.hush(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(chosen.isEmpty ? "入れる" : "\(chosen.count)個を入れる") { take(chosen) }.disabled(chosen.isEmpty) }
            }
            .sheet(item: $extracting) { m in ExtractSheet(editor: editor, from: m) }
            .sheet(item: $spelling) { m in KanaSheet(editor: editor, from: m) }
            .alert("ライブラリ", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("OK") {} } message: { Text(note ?? "") }
            .alert("フォルダの名前", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("名前", text: $name)
                Button("変更") { if let r = renaming { attempt { try shelf.file(Set(shelf.book.clips.filter { $0.folder == r }.map(\.id)), in: name) } } }
                Button("キャンセル", role: .cancel) {}
            }
            .confirmationDialog("ライブラリから\(doomed.count)個を削除しますか？", isPresented: Binding(get: { !doomed.isEmpty }, set: { if !$0 { doomed = [] } }), titleVisibility: .visible) {
                Button("削除", role: .destructive) { let d = doomed; chosen.subtract(d); attempt { try shelf.remove(d) } }
            } message: { Text("すでにプロジェクトに入れた素材は、そのまま残ります") }
        }
    }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { note = "できませんでした: \(error.localizedDescription)" } }
    private func take(_ ids: Set<UUID>) {
        attempt { let n = try shelf.take(ids, into: editor); note = n == 0 ? "もう全部このプロジェクトに入っています" : "\(n)個を入れました" + (n < ids.count ? "（\(ids.count - n)個はもう入っています）" : ""); chosen = [] }
    }
    private func folder(_ s: Shelved, _ have: Set<UUID>) -> some View {
        let ids = Set(s.clips.map(\.id)), key = s.folder ?? ""
        return DisclosureGroup(isExpanded: Binding(get: { !find.isEmpty || s.folder == nil || opened.contains(key) }, set: { if $0 { opened.insert(key) } else { opened.remove(key) } })) {
            ForEach(s.clips) { c in row(c, have.contains(c.id)) }
        } label: {
            HStack {
                Label(s.folder ?? "フォルダなし", systemImage: s.folder == nil ? "tray" : "folder.fill"); Text("\(s.clips.count)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Button("全部をこのプロジェクトに入れる", systemImage: "square.and.arrow.down") { take(ids) }
                    Button("全部選ぶ", systemImage: "checkmark.circle") { chosen.formUnion(ids) }
                    if let f = s.folder { Button("名前を変える", systemImage: "pencil") { name = f; renaming = f } }
                    Button("全部削除", systemImage: "trash", role: .destructive) { doomed = ids }
                } label: { Image(systemName: "ellipsis.circle") }.buttonStyle(.borderless)
            }
        }
    }
    private func row(_ c: Clip, _ here: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: chosen.contains(c.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(chosen.contains(c.id) ? Color.accentColor : Color.secondary)
            Text(c.name)
            if here { Text("入っています").font(.caption2).foregroundStyle(.secondary) }
            Spacer()
            Text(String(format: "%@ %.2f秒", noteName(Int(c.root.rounded())), c.end - c.start)).font(.caption).foregroundStyle(.secondary)
            ToolMenu { extracting = bring(c) } spell: { spelling = bring(c) }
            HearButton(editor: editor, key: c.id) { play(c) }
        }
        .contentShape(Rectangle())
        .onTapGesture { if chosen.remove(c.id) == nil { chosen.insert(c.id) } }
        .swipeActions { Button("削除", role: .destructive) { doomed = [c.id] } }
    }
    private func play(_ c: Clip) {
        guard let m = shelf.book.media.first(where: { $0.id == c.media }) else { return }
        let u = shelf.dir.appendingPathComponent(m.file), a = c.start, b = min(c.end, c.start + 10)
        editor.listen(c.id) { try await MediaIO.decode(u, from: a, to: b).mono }
    }
    /// 道具にかけるため、このプロジェクトに入れてから渡す
    private func bring(_ c: Clip) -> Material? {
        editor.hush(); attempt { _ = try shelf.take([c.id], into: editor) }
        guard let k = editor.project.clips.first(where: { $0.id == c.id }), let m = editor.project.media.first(where: { $0.id == k.media }) else { return nil }
        return Material(media: m, clip: k)
    }
}

/// 分ける・切り抜く道具のメニュー
struct ToolMenu: View {
    let extract: () -> Void
    let spell: () -> Void
    var body: some View {
        Menu {
            Button("ボーカル除去・抽出（vocalとinstに分ける）", systemImage: "waveform.path.ecg", action: extract)
            Button("セリフごと・五十音に切り出す", systemImage: "character.book.closed.ja", action: spell)
        } label: { Image(systemName: "wand.and.stars").frame(width: 30, height: 30) }.buttonStyle(.borderless).accessibilityLabel("素材作りの道具")
    }
}

/// 素材の一覧で、名前を聞いたり消す前に確かめたりするための状態。確認の画面は一覧全体に1つだけ付ける
@MainActor @Observable final class ClipDesk {
    var opened: Set<String> = []
    var asking: Set<UUID> = []
    var title = ""
    var name = ""
    var doomed: Set<UUID> = []
}
struct ClipDeskAlerts: ViewModifier {
    let editor: Editor
    @Bindable var desk: ClipDesk
    func body(content: Content) -> some View {
        content
            .alert(desk.title, isPresented: Binding(get: { !desk.asking.isEmpty }, set: { if !$0 { desk.asking = [] } })) {
                TextField("名前", text: $desk.name)
                Button("決定") { let ids = desk.asking, n = desk.name.trimmingCharacters(in: .whitespaces); editor.edit { $0.file(ids, in: n) }; desk.opened.insert(n) }
                Button("キャンセル", role: .cancel) {}
            }
            .confirmationDialog("\(desk.doomed.count)個の素材を削除しますか？", isPresented: Binding(get: { !desk.doomed.isEmpty }, set: { if !$0 { desk.doomed = [] } }), titleVisibility: .visible) {
                Button("削除", role: .destructive) { let d = desk.doomed; editor.edit { $0.removeClips(d) } }
            } message: { Text("トラックで使っている所は空になります") }
    }
}

/// 「素材」タブの、切り出した素材の一覧
struct ClipShelves: View {
    let editor: Editor
    let desk: ClipDesk
    let edit: (Clip) -> Void
    let extract: (Material) -> Void
    let spell: (Material) -> Void
    private func material(_ c: Clip) -> Material? { editor.project.media.first { $0.id == c.media }.map { Material(media: $0, clip: c) } }

    var body: some View {
        let p = editor.project, loose = p.clips.filter { $0.folder == nil && $0.kana != nil }
        Section {
            if loose.count >= 5 { Button("1文字の素材をフォルダにまとめる（\(loose.count)個）", systemImage: "folder.badge.plus") { ask("五十音のフォルダ名", Set(loose.map(\.id)), "五十音") } }
            ForEach(p.shelves) { s in
                if let f = s.folder {
                    DisclosureGroup(isExpanded: Binding(get: { desk.opened.contains(f) }, set: { if $0 { desk.opened.insert(f) } else { desk.opened.remove(f) } })) { rows(s.clips) } label: { head(f, s.clips) }
                } else { rows(s.clips) }
            }
        } header: { Text("切り出した素材") } footer: { if !p.clips.isEmpty { Text("長押しすると、フォルダに移したり、ライブラリに保存したりできます") } }
    }
    private func ask(_ t: String, _ ids: Set<UUID>, _ n: String) { desk.name = n; desk.title = t; desk.asking = ids }
    private func store(_ ids: Set<UUID>) {
        do { editor.message = "\(try Shelf.shared.save(ids, from: editor))個をライブラリに保存しました" } catch { editor.message = "ライブラリに保存できませんでした: \(error.localizedDescription)" }
    }
    private func head(_ f: String, _ list: [Clip]) -> some View {
        let ids = Set(list.map(\.id))
        return HStack {
            Label(f, systemImage: "folder.fill"); Text("\(list.count)").font(.caption).foregroundStyle(.secondary); Spacer()
            Menu {
                Button("ライブラリに保存", systemImage: "books.vertical") { store(ids) }
                Button("名前を変える", systemImage: "pencil") { ask("フォルダの名前", ids, f) }
                Button("フォルダから出す", systemImage: "tray.and.arrow.up") { editor.edit { $0.file(ids, in: nil) } }
                Button("素材ごと削除", systemImage: "trash", role: .destructive) { desk.doomed = ids }
            } label: { Image(systemName: "ellipsis.circle") }.buttonStyle(.borderless)
        }
    }
    private func rows(_ list: [Clip]) -> some View {
        ForEach(list) { c in
            HStack {
                Button { edit(c) } label: {
                    HStack {
                        Text(c.name); if c.edit != nil { Image(systemName: "wand.and.stars").foregroundStyle(.yellow).font(.caption) }; Spacer()
                        Text(String(format: "%@  %.2f秒", noteName(Int(c.root.rounded())), c.end - c.start)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                ToolMenu { if let m = material(c) { extract(m) } } spell: { if let m = material(c) { spell(m) } }
                HearButton(editor: editor, key: c.id) { editor.hear(c, toggle: true) }
            }
            .contextMenu {
                Button("ライブラリに保存", systemImage: "books.vertical") { store([c.id]) }
                Menu("フォルダに移す", systemImage: "folder") {
                    ForEach(editor.project.folders.filter { $0 != c.folder }, id: \.self) { f in Button(f) { editor.edit { $0.file([c.id], in: f) } } }
                    if c.folder != nil { Button("フォルダから出す") { editor.edit { $0.file([c.id], in: nil) } } }
                    Button("新しいフォルダ", systemImage: "folder.badge.plus") { ask("新しいフォルダの名前", [c.id], "") }
                }
                Button("複製", systemImage: "plus.square.on.square") { duplicate(c) }
                Button("削除", systemImage: "trash", role: .destructive) { desk.doomed = [c.id] }
            }
            .swipeActions(edge: .leading) { Button("複製") { duplicate(c) }.tint(.blue) }
        }
        .onDelete { s in let ids = Set(s.map { list[$0].id }); editor.edit { $0.removeClips(ids) } }
    }
    private func duplicate(_ c: Clip) {
        editor.edit { p in
            guard let i = p.clips.firstIndex(where: { $0.id == c.id }) else { return }
            var n = c; n.id = UUID(); n.name = c.name + " 複製"; p.clips.insert(n, at: i + 1)
        }
    }
}
