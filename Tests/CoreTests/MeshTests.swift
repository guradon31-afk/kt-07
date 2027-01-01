import XCTest
@testable import Core
import Net

final class MeshTests: XCTestCase {
    private let cube = """
    mtllib box.mtl
    v -1 -1 -1
    v 1 -1 -1
    v 1 1 -1
    v -1 1 -1
    v -1 -1 1
    v 1 -1 1
    v 1 1 1
    v -1 1 1
    vt 0 0
    vt 1 0
    vt 1 1
    vt 0 1
    usemtl front side
    f 5/1 6/2 7/3 8/4
    usemtl other
    f 1/1 4/2 3/3 2/4
    f 1 2 6 5
    f -5//  -6 -2 -1
    f 1 5 8 4
    f 2 3 7 6
    """
    private let paint = "newmtl front side\nKd 1 0 0\nnewmtl other\nKd 0 0 1\n"
    private func box(_ side: [String: Data]? = nil) throws -> MeshData { try MeshData.read("Box.OBJ", Data(cube.utf8), side: side ?? ["box.mtl": Data(paint.utf8)]) }
    private func rgba(_ s: Still) -> [UInt8] { var b = [UInt8](repeating: 0, count: s.w * s.h * 4); kp_rgba(s.image, &b, Int32(s.w * 4)); return b }
    /// 画面に置いて描く。何もない所は黒
    private func shot(_ p: Project, _ m: Mesh, _ t: Double = 0.5, _ w: Int = 640, _ h: Int = 360) -> (px: [UInt8], box: [Int], count: Int) {
        let c = Still(w, h); kp_fill(c.image, 16, 128, 128); c.draw(Stage(p).layers(t)) { l in l.stand.map { (m.draw($0, w, h), Double(w), Double(h)) } }
        let b = rgba(c); var e = [w, h, -1, -1], n = 0
        for y in 0..<h { for x in 0..<w where Int(b[(y * w + x) * 4]) + Int(b[(y * w + x) * 4 + 1]) + Int(b[(y * w + x) * 4 + 2]) > 60 { e = [min(e[0], x), min(e[1], y), max(e[2], x), max(e[3], y)]; n += 1 } }
        return (b, e, n)
    }
    private func scene(_ edit: (inout VisualObject) -> Void = { _ in }) -> Project {
        var o = VisualObject(name: "m", kind: .model, length: 4); o.media = UUID(); o.statue = Statue(shade: 0, gloss: 0); o.video.flip = .none
        o.video.h = 0.5; o.video.w = 0.5 * 9 / 16; o.video.x = (1 - o.video.w) / 2; o.video.y = 0.25; edit(&o)
        var p = Project(name: "a"); p.objects = [o]; return p
    }
    private func open(_ d: MeshData) throws -> Mesh { try XCTUnwrap(Mesh(d) { _ in (px: [0, 255, 0, 255, 255, 255, 0, 255, 255, 0, 255, 255, 0, 255, 255, 255], w: 2, h: 2) }) }

    func testReadsObjWithPaint() throws {
        let m = try box(); XCTAssertEqual(m.faces, 12); XCTAssertEqual(m.skins.count, 2); XCTAssertEqual(m.skins[0].color, [1, 0, 0, 1]); XCTAssertTrue(m.missing.isEmpty)
        XCTAssertEqual(m.points.max()!, 0.5, accuracy: 1e-6); XCTAssertEqual(m.points.min()!, -0.5, accuracy: 1e-6)
        // 立方体の角は丸めない
        for f in 0..<m.faces { let n = m.normals[(Int(m.index[f * 3]) * 3)..<(Int(m.index[f * 3]) * 3 + 3)].map { abs($0) }; XCTAssertEqual(n.max()!, 1, accuracy: 1e-5) }
        XCTAssertEqual(try box([:]).missing, ["box.mtl"])
        let r = try MeshData(packed: m.pack()); XCTAssertEqual(r.points, m.points); XCTAssertEqual(r.normals, m.normals); XCTAssertEqual(r.index, m.index); XCTAssertEqual(r.skins, m.skins); XCTAssertEqual(r.skin, m.skin)
        for n in [0, 5, 20, 200, try m.pack().count - 1] { XCTAssertThrowsError(try MeshData(packed: m.pack().prefix(n))) }
        XCTAssertThrowsError(try MeshData.read("a.obj", Data("hello\nf 1 2 3\n".utf8), side: [:])); XCTAssertThrowsError(try MeshData.read("a.fbx", Data(), side: [:]))
    }
    func testPictureNames() throws {
        let mtl = "newmtl front side\nmap_Kd -s 1 1 1 C:\\work\\my wall.PNG\nnewmtl other\nmap_Kd none.png\n"
        let m = try box(["box.mtl": Data(mtl.utf8), "my wall.png": Data([1, 2, 3])])
        XCTAssertEqual(m.images, [Data([1, 2, 3])]); XCTAssertEqual(m.skins[0].image, 0); XCTAssertEqual(m.missing, ["none.png"]); XCTAssertEqual(try MeshData(packed: m.pack()).images, m.images)
        // 絵の左上が、正面の左上に来る
        let s = shot(scene(), try open(m)); func at(_ x: Int, _ y: Int) -> [Bool] { (0..<3).map { s.px[(y * 640 + x) * 4 + $0] > 128 } }
        XCTAssertEqual(at(270, 130), [false, true, false]); XCTAssertEqual(at(370, 130), [true, true, false]); XCTAssertEqual(at(270, 230), [true, false, true]); XCTAssertEqual(at(370, 230), [false, true, true])
    }
    func testPlacement() throws {
        let m = try open(box()); var s = shot(scene(), m)
        // 枠180画素。前の面は奥行きの半分だけ手前にあるので、その分だけ大きい
        let big = 180 * 1024 / (1024 - 270.0)
        XCTAssertEqual(Double(s.box[2] - s.box[0] + 1), big, accuracy: 3); XCTAssertEqual(Double(s.box[3] - s.box[1] + 1), big, accuracy: 3); XCTAssertEqual(s.box[0] + s.box[2], 639, accuracy: 2)
        XCTAssertGreaterThan(s.px[(180 * 640 + 320) * 4], 200); XCTAssertLessThan(s.px[(180 * 640 + 320) * 4 + 2], 60)
        // 裏を向けると青
        s = shot(scene { $0.tiltY = 180 }, m); XCTAssertGreaterThan(s.px[(180 * 640 + 320) * 4 + 2], 200); XCTAssertLessThan(s.px[(180 * 640 + 320) * 4], 60)
        // 奥へ・横へ・回す
        XCTAssertLessThan(shot(scene { $0.z = 2000 }, m).count, s.count / 4)
        let r = shot(scene { $0.video.x += 0.25 }, m); XCTAssertEqual(Double(r.box[0] + r.box[2]) / 2, 480, accuracy: 30)
        let d = shot(scene { $0.turn = 45 }, m); XCTAssertEqual(Double(d.box[2] - d.box[0]), big * 2.0.squareRoot(), accuracy: 5)
        // 途切れずに回り、どの向きでも消えない
        var last = 0; for a in stride(from: 0.0, through: 360, by: 7.5) { let n = shot(scene { $0.tiltY = a; $0.tiltX = a / 3 }, m).count; XCTAssertGreaterThan(n, 25_000); if last > 0 { XCTAssertLessThan(abs(n - last), 9000) }; last = n }
    }
    func testKeysAndCamera() throws {
        let m = try open(box())
        var p = scene { let e = Ease(kind: .linear); $0.keys = [KeyFrame(at: 0, part: .tilt, pose: Pose(), ease: e), KeyFrame(at: 4, part: .tilt, pose: Pose(tiltY: 360), ease: e)] }
        let mid = shot(p, m, Stage(p).length / 2).px[(180 * 640 + 320) * 4 + 2]; XCTAssertGreaterThan(mid, 200)
        // 何もしていないカメラで映しても、カメラなしと同じ
        p = scene { $0.tiltY = 30; $0.tiltX = 20 }; let a = shot(p, m); _ = p.addCamera(0, 4); let b = shot(p, m)
        XCTAssertEqual(a.box, b.box); XCTAssertEqual(a.count, b.count, accuracy: 60)
        // 真後ろへ回り込むと裏が見える。通り抜けても落ちない
        p = scene(); _ = p.addCamera(0, 4); let i = p.objects.firstIndex { $0.kind == .camera }!; p.objects[i].lens!.roundY = 180; let c = shot(p, m)
        XCTAssertGreaterThan(c.px[(180 * 640 + 320) * 4 + 2], 200)
        p.objects[i].lens!.roundY = 0; for z in stride(from: -600.0, through: 600, by: 75) { p.objects[i].z = z; _ = shot(p, m) }
        // 枠は向きによらず出る
        XCTAssertNil(scene { $0.tiltY = 90 }.outline(scene { $0.tiltY = 90 }.objects[0], at: 0.5)); XCTAssertNotNil(p.outline(p.objects.first { $0.kind == .model }!, at: 0.5))
    }
    func testLightAndTint() throws {
        let m = try open(box()); func mean(_ s: (px: [UInt8], box: [Int], count: Int)) -> Int { Int(s.px[(180 * 640 + 320) * 4]) }
        let flat = mean(shot(scene(), m)), lit = mean(shot(scene { $0.statue = Statue(shade: 1, lightX: 3, lightY: 0, gloss: 0) }, m)); XCTAssertLessThan(lit, flat * 2 / 3)
        let t = shot(scene { $0.statue = Statue(shade: 0, gloss: 0, tinted: true, color: Paint(r: 0, g: 1, b: 0)) }, m); XCTAssertGreaterThan(t.px[(180 * 640 + 320) * 4 + 1], 200)
        let half = shot(scene { $0.video.opacity = 0.5 }, m); XCTAssertEqual(mean(half), flat / 2, accuracy: 12)
    }
    func testPicture() throws {
        var t = "", n = 60; for i in 0..<n { for k in 0..<n { let a = Double(i) / Double(n) * 2 * .pi, b = Double(k) / Double(n) * 2 * .pi, r = 1 + 0.4 * cos(b); t += "v \(r * cos(a)) \(r * sin(a)) \(0.4 * sin(b)) 1 \(0.5 + 0.5 * cos(a)) 0.3\n" } }
        for i in 0..<n { for k in 0..<n { let j = (i + 1) % n, q = (k + 1) % n; t += "f \(i * n + k + 1) \(i * n + q + 1) \(j * n + q + 1) \(j * n + k + 1)\n" } }; n = 0
        let ring = try open(MeshData.read("r.obj", Data(t.utf8), side: [:])), cube = try open(box()); var v = [UInt8](); 
        for (m, x, y) in [(ring, -35.0, 30.0), (cube, -25.0, 35.0)] { let s = shot(scene { $0.statue = Statue(); $0.tiltX = x; $0.tiltY = y; $0.video.w *= 1.4; $0.video.h *= 1.4; $0.video.x = (1 - $0.video.w) / 2; $0.video.y = (1 - $0.video.h) / 2 }, m); XCTAssertGreaterThan(s.count, 20_000); v += s.px }
        var d = Data("P6\n640 720\n255\n".utf8); for i in 0..<(640 * 720) { d.append(contentsOf: v[(i * 4)..<(i * 4 + 3)]) }; try d.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("kite-mesh.ppm"))
    }
    func testStl() throws {
        var d = Data(count: 80); func put<T>(_ v: T) { withUnsafeBytes(of: v) { d.append(contentsOf: $0) } }
        put(UInt32(1)); for v: Float in [0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 2] { put(v) }; put(UInt16(0))
        let m = try MeshData.read("a.stl", d, side: [:]); XCTAssertEqual(m.faces, 1); XCTAssertEqual(m.points[7], 0.5, accuracy: 1e-6)       // Zが上になる
        let t = "solid a\nfacet normal 0 0 1\nouter loop\nvertex 0 0 0\nvertex 1 0 0\nvertex 0 0 2\nendloop\nendfacet\nendsolid"
        XCTAssertEqual(try MeshData.read("a.stl", Data(t.utf8), side: [:]).points, m.points); XCTAssertThrowsError(try MeshData.read("a.stl", Data("solid".utf8), side: [:]))
    }
    func testGlb() throws {
        // 三角形1枚。番号は16ビット、部品の置き方で2倍にして90度回す
        var bin = Data(); for v: Float in [0, 0, 0, 1, 0, 0, 0, 2, 0] { withUnsafeBytes(of: v) { bin.append(contentsOf: $0) } }; for v: UInt16 in [0, 1, 2, 0] { withUnsafeBytes(of: v) { bin.append(contentsOf: $0) } }
        func text(_ uri: String) -> String { """
        {"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"children":[1],"scale":[2,2,2]},{"mesh":0,"rotation":[0,0,0.70710678,0.70710678]}],
        "meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0}]}],"materials":[{"pbrMetallicRoughness":{"baseColorFactor":[1,0.2140411,0,0.5]},"alphaMode":"BLEND"}],
        "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"}],
        "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":6}],"buffers":[{"byteLength":44\(uri)}]}
        """ }
        func check(_ m: MeshData) { XCTAssertEqual(m.faces, 1); XCTAssertEqual(m.skins[0].mode, 2); XCTAssertEqual(m.skins[0].color[1], 0.5, accuracy: 0.01); for (a, b) in zip(m.points, [0.5, -0.25, 0, 0.5, 0.25, 0, -0.5, -0.25, 0] as [Float]) { XCTAssertEqual(a, b, accuracy: 1e-5) } }
        check(try MeshData.read("a.gltf", Data(text(",\"uri\":\"sub/a%20b.bin\"").utf8), side: ["a b.bin": bin])); check(try MeshData.read("a.gltf", Data(text(",\"uri\":\"data:application/octet-stream;base64,\(bin.base64EncodedString())\"").utf8), side: [:]))
        XCTAssertThrowsError(try MeshData.read("a.gltf", Data(text(",\"uri\":\"x.bin\"").utf8), side: [:]))
        var j = Data(text("").utf8); while j.count % 4 != 0 { j.append(32) }; var g = Data("glTF".utf8); func put(_ v: Int) { withUnsafeBytes(of: UInt32(v)) { g.append(contentsOf: $0) } }
        put(2); put(28 + j.count + bin.count); put(j.count); g.append(Data("JSON".utf8)); g.append(j); put(bin.count); g.append(Data([0x42, 0x49, 0x4e, 0])); g.append(bin); check(try MeshData.read("a.glb", g, side: [:]))
        for n in stride(from: 0, to: g.count, by: 37) { _ = try? MeshData.read("a.glb", g.prefix(n), side: [:]) }
    }
    func testKeepsOldFilesAndSpeed() throws {
        let p = scene(); XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)).objects, p.objects)
        // 球を約10万面で
        var t = "", n = 224; for i in 0...n { for k in 0..<n { let a = Double(i) / Double(n) * .pi, b = Double(k) / Double(n) * 2 * .pi; t += "v \(sin(a) * cos(b)) \(cos(a)) \(sin(a) * sin(b))\n" } }
        for i in 0..<n { for k in 0..<n { let q = (k + 1) % n; t += "f \(i * n + k + 1) \(i * n + q + 1) \((i + 1) * n + q + 1) \((i + 1) * n + k + 1)\n" } }; n = 0
        var s = Date(); let d = try MeshData.read("ball.obj", Data(t.utf8), side: [:]), read = Date().timeIntervalSince(s), m = try open(d); let l = Stage(p).layers(0.5)[0].stand!
        s = Date(); for _ in 0..<10 { _ = m.draw(l, 1280, 720, threads: 2) }; print("読み込み \(read)秒 1コマ \(Date().timeIntervalSince(s) * 100)ms \(d.faces)面 \(ProcessInfo.processInfo.activeProcessorCount)コア")
    }
}
