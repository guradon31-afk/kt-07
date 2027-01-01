import XCTest
@testable import Core
import Net

final class SolidTests: XCTestCase {
    func base(_ o: [VisualObject]) -> Project { var p = Project(name: ""); p.tempo = [TempoEvent(beat: 0, bpm: 60)]; p.video.height = 960; p.video.width = 1280; p.objects = o; return p }
    func box(_ w: Double, _ h: Double, _ t: (Double, Double, Double), _ set: (inout Solid) -> Void = { _ in }) -> VisualObject {
        var o = VisualObject(name: "", kind: .shape); o.layer = 5; o.video.flip = .none; o.video.w = w / 1280; o.video.h = h / 960; o.video.x = 0.5 - o.video.w / 2; o.video.y = 0.5 - o.video.h / 2
        (o.tiltX, o.tiltY, o.turn) = t; var s = Solid(on: true); s.tinted = true; s.color = Paint(r: 1, g: 1, b: 1); set(&s); o.video.look.solid = s; return o
    }
    /// 形を関数で決めた絵。なめらかなふちを付ける
    func art(_ n: Int, _ m: Int, _ d: (Double, Double) -> Double) -> Still {
        var p = [UInt8](repeating: 0, count: n * m * 4)
        for y in 0..<m { for x in 0..<n { let a = max(0, min(1, 0.5 - d(Double(x) + 0.5, Double(y) + 0.5))), i = (y * n + x) * 4; for c in 0..<3 { p[i + c] = UInt8([230, 90, 60][c] * a) }; p[i + 3] = UInt8(a * 255) } }
        return Still(rgba: p, stride: n * 4, n, m)
    }
    func draw(_ o: [VisualObject], _ s: Still) -> Still {
        let c = Still(1280, 960); kp_fill(c.image, 16, 128, 128); c.draw(Stage(base(o)).layers(0.5)) { _ in (s, Double(s.w), Double(s.h)) }; return c
    }
    func save(_ c: Still, _ name: String) {
        var b = [UInt8](repeating: 0, count: c.w * c.h * 4); kp_rgba(c.image, &b, Int32(c.w * 4))
        var d = Data("P6\n\(c.w) \(c.h)\n255\n".utf8); for i in 0..<(c.w * c.h) { d.append(contentsOf: b[(i * 4)..<(i * 4 + 3)]) }
        try? d.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("kite-\(name).ppm"))
    }
    func count(_ c: Still, _ hit: (Int) -> Bool) -> Int { (0..<(c.w * c.h)).filter { hit(Int(c.bytes[$0])) }.count }

    func testFieldMeasuresDistance() {
        let s = art(200, 160) { x, y in hypot(x - 100, y - 80) - 50 }, o = s.outline(0.5)!
        func at(_ x: Int, _ y: Int) -> Double { Double(o.far[(y + 2) * o.w + x + 2]) }
        XCTAssertEqual(at(100, 80), -49.3, accuracy: 0.7); XCTAssertEqual(at(170, 80), 20.5, accuracy: 0.6); XCTAssertEqual(at(150, 80), 0.5, accuracy: 0.6); XCTAssertEqual(at(140, 120), 7.3, accuracy: 0.7)
        XCTAssertTrue(s.outline(0.5) === o); XCTAssertNil(Still(20, 20).outline(0.5))
    }
    /// 正面から見ると、表の面の大きさは変わらず、厚みは見えない
    func testFrontViewIsUnchanged() {
        let s = Still(200, 100); kp_fill(s.image, 120, 128, 128)
        let c = draw([box(200, 100, (0, 0, 0)) { $0.front = true }], s), n = count(c) { $0 > 60 }
        XCTAssertEqual(n, 200 * 100, accuracy: 700)
        XCTAssertEqual(count(c) { $0 > 200 }, 0, accuracy: 30)
    }
    /// 横を向かせた箱の、表と側面の広さを、角の計算から出した広さと比べる
    func testBoxMatchesGeometry() {
        let s = Still(200, 200); kp_fill(s.image, 80, 128, 128)
        let c = draw([box(200, 200, (20, 35, 0)) { $0.depth = 120; $0.shade = 0 }], s), r = Grid3.turn(20, 35, 0), k = 1080.0 / 960
        func spot(_ x: Double, _ y: Double, _ z: Double) -> (Double, Double) { let p = r.at([x * k, y * k, z]), f = 1024 / (1024 + p[2]); return (p[0] * f / k, p[1] * f / k) }
        func area(_ p: [(Double, Double)]) -> Double { var a = 0.0; for i in 0..<p.count { let q = p[(i + 1) % p.count]; a += p[i].0 * q.1 - q.0 * p[i].1 }; return abs(a) / 2 }
        let front = [(-100.0, -100.0), (100, -100), (100, 100), (-100, 100)].map { spot($0.0, $0.1, -60) }
        // 見える側面は、向きが手前の2枚
        var walls = 0.0
        for (a, b) in [((-100.0, -100.0), (100.0, -100.0)), ((100, -100), (100, 100)), ((100, 100), (-100, 100)), ((-100, 100), (-100, -100))] {
            let q = [spot(a.0, a.1, -60), spot(b.0, b.1, -60), spot(b.0, b.1, 60), spot(a.0, a.1, 60)]; var t = 0.0; for i in 0..<4 { t += q[i].0 * q[(i + 1) % 4].1 - q[(i + 1) % 4].0 * q[i].1 }
            if t < 0 { walls += area(q) }
        }
        XCTAssertEqual(Double(count(c) { $0 > 50 && $0 < 150 }), area(front), accuracy: area(front) * 0.015); XCTAssertEqual(Double(count(c) { $0 >= 180 }), walls, accuracy: walls * 0.03); save(c, "box")
    }
    /// 1周のどの向きでも、側面が消えたり欠けたりしない。見える広さを、角を囲む形の広さと比べる
    func testWholeTurnHasNoGaps() {
        let s = Still(200, 200); kp_fill(s.image, 120, 128, 128); let k = 1080.0 / 960
        for deg in Array(stride(from: 0.0, to: 360, by: 7.5)) + [86, 87, 88, 89, 89.9, 90, 90.1, 91, 92, 93, 94, 268, 269, 270, 271] {
            let c = draw([box(200, 200, (0, deg, 0)) { $0.depth = 60; $0.shade = 0 }], s), r = Grid3.turn(0, deg, 0); var p: [(Double, Double)] = []
            for z in [-30.0, 30] { for (x, y) in [(-100.0, -100.0), (100, -100), (100, 100), (-100, 100)] { let q = r.at([x * k, y * k, z]), f = 1024 / (1024 + q[2]); p.append((q[0] * f / k, q[1] * f / k)) } }
            p.sort { $0 < $1 }; var h: [(Double, Double)] = []
            for list in [p, p.reversed()] { let from = h.count; for q in list { while h.count >= from + 2, (h[h.count - 1].0 - h[h.count - 2].0) * (q.1 - h[h.count - 2].1) - (h[h.count - 1].1 - h[h.count - 2].1) * (q.0 - h[h.count - 2].0) <= 0 { h.removeLast() }; h.append(q) }; h.removeLast() }
            var a = 0.0; for i in 0..<h.count { let q = h[(i + 1) % h.count]; a += h[i].0 * q.1 - q.0 * h[i].1 }; a = abs(a) / 2
            XCTAssertEqual(Double(count(c) { $0 > 65 }), a, accuracy: a * 0.02 + 220, "\(deg)度")
        }
        // カメラで真横へ回り込んでも同じ
        var cam = VisualObject(name: "", kind: .camera); cam.layer = 1; cam.z = -1024; cam.lens = Lens(); cam.lens!.roundY = 90
        XCTAssertGreaterThan(count(draw([cam, box(200, 200, (0, 0, 0)) { $0.depth = 60; $0.shade = 0 }], s)) { $0 > 65 }, 9000)
    }
    func testTurningArt() {
        let s = art(300, 300) { x, y in min(hypot(x - 170, y - 140) - 110, hypot(x - 90, y - 190) - 75) }; var all: [Still] = []
        for d in [80.0, 85, 88, 90, 92, 95, 100, 262, 266, 270, 274, 278] { all.append(draw([box(300, 300, (0, d, 0)) { $0.tinted = false }], s)) }
        let o = Still(1280, 960); kp_fill(o.image, 16, 128, 128)
        for (i, c) in all.enumerated() { for y in 0..<400 { for x in 0..<200 { o.bytes[((i / 6) * 440 + y) * 1280 + (i % 6) * 210 + x] = c.bytes[(280 + y) * 1280 + 540 + x] } } }; save(o, "turn")
    }
    /// 後ろから見ると裏の面が見え、絵は左右逆になる
    func testBackIsMirrored() {
        let s = Still(200, 100); kp_fill(s.image, 60, 128, 128); for y in 0..<100 { for x in 100..<200 { s.bytes[y * 200 + x] = 200 } }
        let c = draw([box(200, 100, (0, 180, 0))], s); XCTAssertEqual(Int(c.bytes[480 * 1280 + 600]), 200, accuracy: 3); XCTAssertEqual(Int(c.bytes[480 * 1280 + 680]), 60, accuracy: 3)
    }
    /// 穴の奥の壁が見え、表の面は手前のまま。線の筋が出ない
    func testRingShowsInnerWall() {
        let s = art(300, 300) { x, y in abs(hypot(x - 150, y - 150) - 95) - 35 }
        let c = draw([box(300, 300, (-25, 40, 10)) { $0.depth = 140 }], s); save(c, "ring")
        XCTAssertGreaterThan(count(c) { $0 > 150 }, 3500)
        // 絵のふちの色を使うとき、側面は絵の色を暗くしたものになる
        let d = draw([box(300, 300, (-25, 40, 10)) { $0.depth = 140; $0.tinted = false }], s); save(d, "ring2")
        XCTAssertEqual(count(d) { $0 > 130 }, 0)
    }
    func testLightFollowsDirection() {
        let s = Still(200, 200); kp_fill(s.image, 20, 128, 128)
        func side(_ x: Double) -> Int { let c = draw([box(200, 200, (0, 50, 0)) { $0.depth = 200; $0.lightX = x; $0.lightY = 0; $0.shade = 1 }], s); return (0..<1280).map { Int(c.bytes[480 * 1280 + $0]) }.max()! }
        XCTAssertGreaterThan(abs(side(-4) - side(4)), 60)
    }
    func testThicknessScalesWithObject() {
        func deep(_ k: Double) -> Double { var o = box(200, 200, (0, 50, 0)); o.keys = [KeyFrame(at: 0, part: .size, pose: Pose(scale: k))]; let l = Stage(base([o])).layers(0.5)[0], b = l.block!
            func z(_ g: [Double]) -> Double { 1 / g[8] }; return z(b.rear) - z(b.near) }
        XCTAssertEqual(deep(2), deep(1) * 2, accuracy: 2)
    }
    func testOrbit() {
        var c = VisualObject(name: "", kind: .camera); c.layer = 1; c.z = -1024; c.lens = Lens(); c.length = 4; var o = box(200, 100, (0, 0, 0)); o.length = 4
        func cam(_ x: Double, _ y: Double) -> [Double] { c.lens!.roundX = x; c.lens!.roundY = y; let s = Stage(base([c, o])), r = s.cameras[0]; return s.look(r, s.cue(r, 0.5)!, 0.5).at }
        let a = cam(0, 90); XCTAssertEqual(abs(a[0]), 1024, accuracy: 1e-6); XCTAssertEqual(a[2], 0, accuracy: 1e-6)
        let b = cam(90, 0); XCTAssertEqual(abs(b[1]), 1024, accuracy: 1e-6)
        // カメラが回るのと、ものが逆に回るのは同じ見え方
        let s = Still(200, 100); kp_fill(s.image, 120, 128, 128); for y in 0..<100 { for x in 0..<60 { s.bytes[y * 200 + x] = 220 } }
        _ = cam(0, 40); var still = c; still.lens = Lens(); var t = o; t.tiltY = -40; o.video.look.solid!.shade = 0; t.video.look.solid!.shade = 0
        let p = draw([c, o], s), q = draw([still, t], s); XCTAssertEqual((0..<(1280 * 960)).map { abs(Int(p.bytes[$0]) - Int(q.bytes[$0])) }.max()!, 0, accuracy: 3)
        c.lens = Lens(); c.film(.around); XCTAssertEqual(c.keys(.round).count, 2); XCTAssertEqual(c.pose(2).roundY, -180, accuracy: 1e-6)
    }
    func testListCopyAndFiles() throws {
        var d = VisualObject().dress; d.add(.solid); XCTAssertEqual(d.basics, [.solid]); XCTAssertTrue(d.lit(.solid)); d.look.solid!.depth = 99
        var e = VisualObject().dress; e.paste(d, replace: false); XCTAssertEqual(e.look.solid!.depth, 99); XCTAssertEqual(d.fit(.group).basics, [])
        e.set(.solid, false); XCTAssertFalse(e.look.solid!.on); XCTAssertEqual(e.basics, [.solid]); e.remove(.solid); XCTAssertEqual(e, VisualObject().dress)
        // 前の版のカメラの設定も開ける
        var p = base([]); _ = p.addCamera(0, 4); var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any], o = j["objects"] as! [[String: Any]], l = o[0]["lens"] as! [String: Any]
        l["roundX"] = nil; l["roundY"] = nil; l["fov"] = 40.0; o[0]["lens"] = l; j["objects"] = o; XCTAssertEqual(try decodeProject(JSONSerialization.data(withJSONObject: j)).objects[0].lens!.fov, 40)
    }
    func testSpeed() {
        let s = art(900, 300) { x, y in let u = x.truncatingRemainder(dividingBy: 150) - 75; return abs(hypot(u, y - 150) - 45) - 16 }, o = box(900, 300, (-20, 35, 0)) { $0.depth = 120 }; _ = draw([o], s)
        let t = Date(); for _ in 0..<5 { _ = draw([o], s) }; print("立体 1コマ", Date().timeIntervalSince(t) / 5 * 1000, "ms"); save(draw([o], s), "text")
    }
}
