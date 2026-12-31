import SwiftUI
import CoreText
import Compression
import UniformTypeIdentifiers

/// 自分で入れたフォント。どのプロジェクトからも使える
@MainActor @Observable final class FontShelf {
    static let shared = FontShelf()
    struct File: Identifiable { var url: URL; var faces: [Face]; var id: URL { url } }
    struct Face: Identifiable, Hashable, Sendable { var id: String; var label: String }
    private(set) var files: [File] = []

    nonisolated static var dir: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("fonts") }
    nonisolated static let kinds = ["ttf", "otf", "ttc", "otc"]
    /// フォントが増減した回数。描いておいた文字を作り直す合図に使う
    nonisolated static var stamp: Int { gate.withLock { count } }
    nonisolated private static let gate = NSLock()
    nonisolated(unsafe) private static var count = 0
    nonisolated private static func bump() { gate.withLock { count += 1 } }

    /// 起動したときに、入れてあるフォントを使えるようにする
    func open() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        let all = (try? FileManager.default.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: nil)) ?? []
        for u in all where Self.kinds.contains(u.pathExtension.lowercased()) && !files.contains(where: { $0.url.lastPathComponent == u.lastPathComponent }) {
            let f = Self.faces(u)
            guard !f.isEmpty, Self.enable(u) else { continue }
            files.append(File(url: u, faces: f))
        }
        sort(); Self.bump()
    }
    private func sort() { files.sort { ($0.faces.first?.label ?? "").localizedStandardCompare($1.faces.first?.label ?? "") == .orderedAscending } }
    func has(_ id: String) -> Bool { files.contains { $0.faces.contains { $0.id == id } } }

    nonisolated private static func enable(_ u: URL) -> Bool { CTFontManagerRegisterFontsForURL(u as CFURL, .process, nil) }
    nonisolated private static func faces(_ u: URL) -> [Face] {
        let list = CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor] ?? []
        var out: [Face] = []
        for d in list {
            guard let id = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute) as? String, !out.contains(where: { $0.id == id }) else { continue }
            let label = CTFontDescriptorCopyLocalizedAttribute(d, kCTFontDisplayNameAttribute, nil) as? String
            out.append(Face(id: id, label: label ?? id))
        }
        return out
    }

    /// 選んだファイルを入れる。zipは中のフォントを全部入れる。戻り値は新しく入った書体と、伝えること
    func add(_ urls: [URL]) async -> (faces: [Face], note: String?) {
        var new: [Face] = [], notes: [String] = []
        for u in urls {
            do {
                let tmp = try await Task.detachedValue { try Self.unpack(u) }
                defer { try? FileManager.default.removeItem(at: tmp) }
                let found = ((try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent < $1.lastPathComponent }
                if found.isEmpty { notes.append("「\(u.lastPathComponent)」にフォント（ttf・otf・ttc）が入っていません") }
                for f in found {
                    let faces = Self.faces(f)
                    guard let first = faces.first else { notes.append("「\(u.lastPathComponent)」に、フォントとして読めないファイルがあります"); continue }
                    if faces.allSatisfy({ has($0.id) }) { notes.append("「\(first.label)」はもう入っています"); continue }
                    let name = first.id.replacingOccurrences(of: "/", with: "-"), ext = f.pathExtension.lowercased()
                    var to = Self.dir.appendingPathComponent("\(name).\(ext)"), k = 2
                    while FileManager.default.fileExists(atPath: to.path) { to = Self.dir.appendingPathComponent("\(name) \(k).\(ext)"); k += 1 }
                    try FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
                    try FileManager.default.moveItem(at: f, to: to)
                    guard Self.enable(to) else { try? FileManager.default.removeItem(at: to); notes.append("「\(first.label)」は、同じ名前のフォントがiPhoneにあるか、壊れていて使えません"); continue }
                    files.append(File(url: to, faces: faces)); new += faces
                }
            } catch { notes.append("「\(u.lastPathComponent)」：\(error.localizedDescription)") }
        }
        sort(); Self.bump()
        return (new, notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }
    func remove(_ f: File) {
        CTFontManagerUnregisterFontsForURL(f.url as CFURL, .process, nil)
        try? FileManager.default.removeItem(at: f.url)
        files.removeAll { $0.id == f.id }; Self.bump()
    }

    /// フォントだけを作業用の場所に取り出す
    nonisolated private static func unpack(_ u: URL) throws -> URL {
        let scoped = u.startAccessingSecurityScopedResource()
        defer { if scoped { u.stopAccessingSecurityScopedResource() } }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fonts-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        do {
            let ext = u.pathExtension.lowercased()
            if kinds.contains(ext) { try FileManager.default.copyItem(at: u, to: tmp.appendingPathComponent("0.\(ext)")); return tmp }
            guard ext == "zip" else { throw AppError("使えるのは ttf・otf・ttc と、それが入ったzipです") }
            let d = try Data(contentsOf: u, options: .mappedIfSafe)
            var k = 0
            for e in ZipEntry.list(d) {
                let kind = (e.name as NSString).pathExtension.lowercased(), base = (e.name as NSString).lastPathComponent
                // Macで作ったzipには、同じ名前の付属ファイルが混ざる
                guard kinds.contains(kind), !base.hasPrefix("._"), e.size <= 200_000_000 else { continue }
                guard let b = body(e, d) else { throw AppError("zipの中身を読めません") }
                try b.write(to: tmp.appendingPathComponent(String(format: "%04d.%@", k, kind))); k += 1
            }
            return tmp
        } catch { try? FileManager.default.removeItem(at: tmp); throw error }
    }
    nonisolated private static func body(_ e: ZipEntry, _ d: Data) -> Data? {
        let a = d.startIndex + e.body.lowerBound, src = d[a..<(a + e.body.count)]
        if !e.packed { return Data(src) }
        var out = Data(count: e.size)
        let n: Int = out.withUnsafeMutableBytes { o in
            src.withUnsafeBytes { s in
                guard let to = o.bindMemory(to: UInt8.self).baseAddress, let from = s.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(to, e.size, from, s.count, nil, COMPRESSION_ZLIB)
            }
        }
        return n == e.size ? out : nil
    }

    /// そのフォントに入っていない文字
    nonisolated static func missing(_ text: String, in id: String) -> String {
        guard let f = UIFont(name: id, size: 20) else { return "" }
        var seen = Set<Character>(), out = ""
        for c in text where !c.isWhitespace && seen.insert(c).inserted {
            let u = Array(String(c).utf16); var g = [CGGlyph](repeating: 0, count: u.count)
            if !CTFontGetGlyphsForCharacters(f as CTFont, u, &g, u.count) { out.append(c) }
        }
        return out
    }
    nonisolated static func label(_ id: String) -> String {
        guard let f = UIFont(name: id, size: 20) else { return id }
        return CTFontCopyLocalizedName(f as CTFont, kCTFontFullNameKey, nil) as String? ?? id
    }
}

/// 書体を選ぶ画面。どれも、今の文字で見本を出す
struct FontPicker: View {
    let now: () -> Caption          // 開いたまま選び直しても、印が追いつくように毎回読む
    let pick: (Typeface, String?) -> Void
    @State private var shelf = FontShelf.shared
    @State private var picking = false
    @State private var busy = false
    @State private var note: String?
    @State private var doomed: FontShelf.File?
    @State private var find = ""
    @State private var system: [FontShelf.Face] = []
    private var caption: Caption { now() }
    private var sample: String {
        let t = caption.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return t.trimmingCharacters(in: .whitespaces).isEmpty ? "あア亜Aa1" : String(t.prefix(24))
    }
    private func hit(_ f: FontShelf.Face) -> Bool { find.isEmpty || f.label.localizedCaseInsensitiveContains(find) || f.id.localizedCaseInsensitiveContains(find) }
    var body: some View {
        List {
            if find.isEmpty {
                Section {
                    Button { picking = true } label: { Label(busy ? "入れています…" : "フォントを入れる…", systemImage: "plus") }.disabled(busy)
                } footer: { Text("ttf・otf・ttc と、それが入ったzipをそのまま選べます。まとめて選ぶこともできます") }
            }
            let mine = shelf.files.filter { $0.faces.contains(where: hit) }
            if !mine.isEmpty {
                Section {
                    ForEach(mine) { f in
                        ForEach(f.faces.filter(hit)) { x in
                            row(x).swipeActions { Button("削除", role: .destructive) { doomed = f }.tint(.red) }
                        }
                    }
                } header: { Text("入れたフォント") } footer: { Text("左にスワイプで削除できます") }
            }
            if find.isEmpty {
                Section("標準") {
                    ForEach(Typeface.allCases) { t in
                        line(t.label, Lettering.font(t, 24), on: caption.font == nil && caption.face == t, lack: "") { pick(t, nil) }
                    }
                }
            }
            Section("iPhoneに入っているフォント") { ForEach(system.filter(hit)) { row($0) } }
        }
        .searchable(text: $find, prompt: "フォント名")
        .navigationTitle("書体").navigationBarTitleDisplayMode(.inline)
        .onAppear { if system.isEmpty { system = Self.installed(shelf) } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.font, .zip] + FontShelf.kinds.compactMap { UTType(filenameExtension: $0) }, allowsMultipleSelection: true) { r in
            switch r {
            case .success(let u):
                busy = true
                Task {
                    let got = await shelf.add(u); busy = false; note = got.note
                    if let f = got.faces.first { pick(caption.face, f.id) }       // 入れたらすぐ使う
                }
            case .failure(let e): note = e.localizedDescription
            }
        }
        .alert("お知らせ", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("OK") {} } message: { Text(note ?? "") }
        .alert("フォントを削除しますか？", isPresented: Binding(get: { doomed != nil }, set: { if !$0 { doomed = nil } })) {
            Button("削除", role: .destructive) { if let d = doomed { shelf.remove(d) }; doomed = nil }
            Button("キャンセル", role: .cancel) { doomed = nil }
        } message: { Text("このフォントを使っている文字は、どのプロジェクトでも標準の書体で表示されます" + ((doomed?.faces.count ?? 0) > 1 ? "。同じファイルの\(doomed?.faces.count ?? 0)書体がまとめて消えます" : "")) }
    }
    private func row(_ f: FontShelf.Face) -> some View {
        line(f.label, UIFont(name: f.id, size: 24) ?? .systemFont(ofSize: 24), on: caption.font == f.id, lack: FontShelf.missing(sample, in: f.id)) { pick(caption.face, f.id) }
    }
    private func line(_ label: String, _ font: UIFont, on: Bool, lack: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    Text(sample).font(Font(font as CTFont)).lineLimit(1).foregroundStyle(Color.primary)
                    if !lack.isEmpty { Text("入っていない文字：\(String(lack.prefix(12)))").font(.caption2).foregroundStyle(.orange) }
                }
                Spacer()
                if on { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    /// 日本語が入っているものを先に並べる
    private static func installed(_ shelf: FontShelf) -> [FontShelf.Face] {
        var ja: [FontShelf.Face] = [], other: [FontShelf.Face] = []
        for family in UIFont.familyNames.sorted() {
            for id in UIFont.fontNames(forFamilyName: family) where !shelf.has(id) {
                let f = FontShelf.Face(id: id, label: FontShelf.label(id))
                if FontShelf.missing("あア", in: id).isEmpty { ja.append(f) } else { other.append(f) }
            }
        }
        return ja + other
    }
}
