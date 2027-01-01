import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// 3Dモデルの取り込み
enum Sculpt {
    static var types: [UTType] { [.data, .folder] }
    private static let pictures: Set<String> = ["png", "jpg", "jpeg", "tga", "bmp", "gif", "tif", "tiff", "webp", "heic"]
    private static func wanted(_ name: String) -> Bool { let e = (name as NSString).pathExtension.lowercased(); return MeshData.kinds.contains(e) || pictures.contains(e) || e == "mtl" || e == "bin" }

    /// 選ばれたファイル・フォルダ・zipからモデルを読み、1つずつのファイルにまとめて保存する
    static func add(_ urls: [URL], to dir: URL) throws -> (media: [Media], note: String?) {
        var side: [String: Data] = [:], found: [(name: String, data: Data, box: Bool)] = [], total = 0
        func take(_ name: String, box: Bool, _ size: Int, _ read: () throws -> Data) throws {
            let base = (name as NSString).lastPathComponent; guard wanted(base), !base.hasPrefix("._"), !name.contains("__MACOSX") else { return }
            total += size; guard total <= 500_000_000 else { throw AppError("ファイルが大きすぎます。合わせて500MBまでにしてください") }
            let d = try read()
            if MeshData.kinds.contains((base as NSString).pathExtension.lowercased()) { found.append((base, d, box)) } else if side[base.lowercased()] == nil { side[base.lowercased()] = d }
        }
        for u in urls {
            let scoped = u.startAccessingSecurityScopedResource(); defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            func weight(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }
            if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let all = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]); var n = 0
                while let f = all?.nextObject() as? URL {
                    n += 1; guard n <= 5000 else { throw AppError("フォルダの中のファイルが多すぎます。モデルの入ったフォルダだけを選んでください") }
                    if (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { try take(f.path, box: true, weight(f)) { try Data(contentsOf: f) } }
                }
            } else if u.pathExtension.lowercased() == "zip" {
                let d = try Data(contentsOf: u, options: .mappedIfSafe)
                for e in ZipEntry.list(d) { try take(e.name, box: true, e.size) { guard let b = FontShelf.body(e, d) else { throw AppError("zipの中身を読めません") }; return b } }
            } else { try take(u.lastPathComponent, box: false, weight(u)) { try Data(contentsOf: u) } }
        }
        // まとめて配られているものには、同じモデルが別の形式でも入っていることがある。1つの形式だけを使う
        if let best = ["glb", "gltf", "obj", "stl"].first(where: { k in found.contains { $0.box && $0.name.lowercased().hasSuffix("." + k) } }) { found.removeAll { $0.box && !$0.name.lowercased().hasSuffix("." + best) } }
        guard !found.isEmpty else { throw AppError("3Dモデルが見つかりません。読めるのは obj・glb・gltf・stl と、それが入ったフォルダやzipです") }
        guard found.count <= 12 else { throw AppError("モデルが\(found.count)個あります。一度に読めるのは12個までです") }
        var out: [Media] = [], notes: [String] = []
        do {
            for f in found {
                let m = try MeshData.read(f.name, f.data, side: side), file = UUID().uuidString + ".kmesh"
                let blind = m.images.filter { CGImageSourceCreateWithData($0 as CFData, nil).map { CGImageSourceGetCount($0) == 0 } ?? true }.count
                if !m.missing.isEmpty { notes.append("「\(f.name)」の \(Set(m.missing).sorted().prefix(5).joined(separator: "・")) が見つかりません。一緒に選ぶか、フォルダごと選ぶと色や模様が付きます") }
                if blind > 0 { notes.append("「\(f.name)」の画像のうち\(blind)枚は、読めない形式でした") }
                try m.pack().write(to: dir.appendingPathComponent(file), options: .atomic)
                out.append(Media(name: (f.name as NSString).deletingPathExtension, file: file, duration: 0, hasVideo: false, still: true, silent: true))
            }
        } catch { for m in out { try? FileManager.default.removeItem(at: dir.appendingPathComponent(m.file)) }; throw error }
        return (out, notes.isEmpty ? nil : notes.joined(separator: "\n"))
    }

    static func open(_ u: URL) -> Mesh? {
        guard let d = try? Data(contentsOf: u, options: .mappedIfSafe), let m = try? MeshData(packed: d) else { return nil }
        return Mesh(m, decode: pixels)
    }
    /// 長い辺を2048までにして開く
    private static func pixels(_ d: Data) -> (px: [UInt8], w: Int, h: Int)? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil),
              let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let w = i.width, h = i.height; var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { b -> Bool in
            guard let c = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        guard ok else { return nil }
        px.withUnsafeMutableBufferPointer { b in
            for k in stride(from: 0, to: b.count, by: 4) { let a = Int(b[k + 3]); if a > 0, a < 255 { for c in 0..<3 { b[k + c] = UInt8(min(255, (Int(b[k + c]) * 255 + a / 2) / a)) } } }
        }
        return (px, w, h)
    }
}

/// 3Dモデルの設定
struct SculptSection: View {
    let editor: Editor
    let id: UUID
    private var o: VisualObject { editor.object(id) ?? VisualObject() }
    private func bind<T>(_ k: WritableKeyPath<Statue, T>) -> Binding<T> {
        Binding(get: { (editor.object(id)?.statue ?? Statue())[keyPath: k] }, set: { v in editor.editObject(id) { var s = $0.statue ?? Statue(); s[keyPath: k] = v; $0.statue = s } })
    }
    private func own(_ k: WritableKeyPath<VisualObject, Double>) -> Binding<Double> {
        Binding(get: { o[keyPath: k] }, set: { v in editor.editObject(id) { $0[keyPath: k] = v } })
    }
    private var size: Binding<Double> {
        Binding(get: { let s = editor.project.video; return min(o.video.w * Double(s.width), o.video.h * Double(s.height)) / Double(min(s.width, s.height)) }, set: { v in
            let now = size.wrappedValue; guard now > 0, v > 0 else { return }
            editor.editObject(id) { $0.resize(v / now) }
        })
    }
    private var color: Binding<Color> {
        Binding(get: { let c = (o.statue ?? Statue()).color; return Color(red: c.r, green: c.g, blue: c.b) }, set: { v in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(v).getRed(&r, green: &g, blue: &b, alpha: &a)
            bind(\.color).wrappedValue = Paint(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b)))
        })
    }
    /// 始めから終わりまでで1周する。つなげても途切れない
    private func spin(_ p: Pose) {
        editor.editObject(id) { o in
            o.keys.removeAll { $0.part == .tilt }; let e = Ease(kind: .linear)
            o.keys += [KeyFrame(at: 0, part: .tilt, pose: Pose(), ease: e), KeyFrame(at: o.length, part: .tilt, pose: p, ease: e)]; o.keys.sort { $0.at < $1.at }
        }
    }
    var body: some View {
        Section {
            Knob(title: "大きさ", value: size, range: 0.05...4, format: "%.2f")
            Knob(title: "縦に倒す（X軸）", value: own(\.tiltX), range: -180...180, format: "%.0f")
            Knob(title: "横を向かせる（Y軸）", value: own(\.tiltY), range: -180...180, format: "%.0f")
            Knob(title: "傾ける（Z軸）", value: own(\.turn), range: -180...180, format: "%.0f")
            Button("横にくるくる回す（1周）", systemImage: "rotate.3d") { spin(Pose(tiltY: 360)) }
            Button("縦にくるくる回す（1周）", systemImage: "arrow.up.and.down") { spin(Pose(tiltX: 360)) }
            if o.tilts || o.turn != 0 { Button("正面に戻す", systemImage: "arrow.uturn.backward") { editor.editObject(id) { $0.keys.removeAll { $0.part == .tilt || $0.part == .turn }; $0.tiltX = 0; $0.tiltY = 0; $0.turn = 0 } } }
            Toggle("寝ているモデルを起こす", isOn: bind(\.zUp))
        } header: { Text("大きさと向き") } footer: { Text("時間で動かすには「動き」でキーを打ちます（向きは「立体回転」）。カメラ制御でも映せます") }
        Section("光と色") {
            Knob(title: "明るさの差（0で光なし）", value: bind(\.shade), range: 0...1, format: "%.2f")
            Knob(title: "光の向き（左右）", value: bind(\.lightX), range: -3...3, format: "%.2f")
            Knob(title: "光の向き（上下）", value: bind(\.lightY), range: -3...3, format: "%.2f")
            Knob(title: "つや", value: bind(\.gloss), range: 0...1, format: "%.2f")
            Toggle("決めた色で塗る", isOn: bind(\.tinted))
            if o.statue?.tinted == true {
                ColorPicker("色", selection: color, supportsOpacity: false)
                Knob(title: "塗る濃さ", value: bind(\.mix), range: 0...1, format: "%.2f")
            }
        }
    }
}
