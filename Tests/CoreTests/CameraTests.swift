import XCTest
@testable import Core
import Net

final class CameraTests: XCTestCase {
    /// 長さの単位が1画素になる大きさ。手本（480×360）とは、中央の同じ範囲が重なる
    func base(_ o: [VisualObject]) -> Project { var p = Project(name: ""); p.tempo = [TempoEvent(beat: 0, bpm: 60)]; p.video.width = 1440; p.video.height = 1080; p.objects = o; return p }
    func box(_ x: Double = 0, _ y: Double = 0, _ z: Double = 0, zoom: Double = 1, _ t: (Double, Double, Double) = (0, 0, 0), layer: Int = 5) -> VisualObject {
        var o = VisualObject(name: "", kind: .shape); o.layer = layer; o.video.flip = .none; o.video.w = 160 * zoom / 1440; o.video.h = 100 * zoom / 1080
        o.video.x = 0.5 + x / 1440 - o.video.w / 2; o.video.y = 0.5 + y / 1080 - o.video.h / 2; o.z = z; (o.tiltX, o.tiltY, o.turn) = t; return o
    }
    func group(_ x: Double = 0, _ y: Double = 0, _ z: Double = 0, zoom: Double = 1, _ t: (Double, Double, Double) = (0, 0, 0), layer: Int = 2, nested: Bool = false) -> VisualObject {
        var o = box(x, y, z, t, layer: layer); o.kind = .group; o.group = Crew(nested: nested); o.video.w = zoom; o.video.h = zoom; o.video.x = 0.5 + x / 1440 - zoom / 2; o.video.y = 0.5 + y / 1080 - zoom / 2; return o
    }
    func camera(_ x: Double = 0, _ y: Double = 0, _ z: Double = -1024, roll: Double = 0, _ l: Lens = Lens()) -> VisualObject {
        var o = VisualObject(name: "", kind: .camera); o.layer = 1; o.video.x = x / 1440; o.video.y = y / 1080; o.z = z; o.turn = roll; o.lens = l; return o
    }
    /// 中央を原点とした、4つの角の位置
    func corners(_ all: [VisualObject], line: UInt = #line) -> [(Double, Double)] {
        let p = base(all), o = all.last!; guard let q = p.outline(o, at: 0.5) else { XCTFail("立体になっていない", line: line); return [] }
        return q.points.map { (($0.x - 0.5) * 1440, ($0.y - 0.5) * 1080) }
    }
    func draw(_ all: [VisualObject]) -> Still {
        let c = Still(1440, 1080), s = Still(160, 100); kp_fill(c.image, 16, 128, 128)
        for y in 0..<100 { for x in 0..<160 { s.bytes[y * 160 + x] = [60, 110, 170, 235][(x >= 80 ? 1 : 0) + (y >= 50 ? 2 : 0)] } }
        memset(s.bytes + 16000, 128, 8000)
        c.draw(Stage(base(all)).layers(0.5)) { _ in (s, 160, 100) }; return c
    }
    /// 手本を動かして測った絵から求めた、角の位置と比べる
    func testMatchesMeasuredCorners() {
        for (name, all, want) in Self.cases(self) {
            // カメラがないときの奥行きは、手本と違って画面の中央へ向かう。標準のカメラで見たときと同じにしてある
            let root = all.first!, k = root.kind == .camera ? 0 : 1 - depth(root.z), v = root.video, sx = (v.x + v.w / 2 - 0.5) * 1440 * k, sy = (v.y + v.h / 2 - 0.5) * 1080 * k, e = name == "組組" ? 2.4 : 0.9
            for (a, b) in zip(corners(all), want) { XCTAssertEqual(a.0 + sx, b.0, accuracy: e, name); XCTAssertEqual(a.1 + sy, b.1, accuracy: e, name) }
        }
    }
    func testUntouchedWithoutCamera() {
        // 標準のカメラは、カメラがないときと同じ絵になる
        let o = box(50, 20, 300), a = draw([o]), b = draw([camera(), o]); var worst = 0
        for i in 0..<(1440 * 1080) { worst = max(worst, abs(Int(a.bytes[i]) - Int(b.bytes[i]))) }
        XCTAssertNil(Stage(base([o])).layers(0.5)[0].lens); XCTAssertLessThan(worst, 60)
        XCTAssertEqual(Int(b.bytes[540 * 1440 + 740]), Int(a.bytes[540 * 1440 + 740]), accuracy: 2)
    }
    func testNearIsInFront() {
        let a = box(0, 0, 200, layer: 5), b = box(0, 0, -200, layer: 4); var l = Lens()
        XCTAssertEqual(Stage(base([camera(l), a, b])).layers(0.5).map(\.track), [a.id, b.id])
        l.near = false; XCTAssertEqual(Stage(base([camera(l), a, b])).layers(0.5).map(\.track), [b.id, a.id])
        var c = a; c.flat = true; let s = Stage(base([camera(), c, b])).layers(0.5)
        XCTAssertNil(s.first { $0.track == a.id }!.lens); XCTAssertNotNil(s.first { $0.track == b.id }!.lens)
        var n = Lens(); n.count = 3; XCTAssertEqual(Stage(base([camera(n), b, a])).layers(0.5).map { $0.lens != nil }.filter { $0 }.count, 1)
    }
    func camera(_ l: Lens) -> VisualObject { camera(0, 0, -1024, l) }
    func testDepthBlurMatchesMeasuredWidth() {
        // ぼけ30、奥行き300：絵の中で、境目から左右11.6画素まで混ざる
        let c = draw([camera(Lens(haze: 30)), box(0, 0, 300)]), f = 1024.0 / 1324, y = Int(540 - 25 * f) * 1440; func at(_ u: Double) -> Double { Double(c.bytes[y + Int(720 + u * f)]) }
        XCTAssertEqual(at(-16), 60, accuracy: 2); XCTAssertEqual(at(-6), 72, accuracy: 4); XCTAssertEqual(at(0), 85, accuracy: 3); XCTAssertEqual(at(6), 98, accuracy: 4); XCTAssertEqual(at(16), 110, accuracy: 2)
    }
    func testBehindCameraIsHidden() {
        let c = draw([camera(), box(0, 0, -1500)]); XCTAssertEqual(Set((0..<(1440 * 1080)).map { c.bytes[$0] }), [16])
        // 真後ろへ突き抜ける大きな床でも落ちない
        _ = draw([camera(0, -100, -300), box(0, 200, 0, zoom: 40, (90, 0, 0))])
    }
    func testKeysShotsAndBlur() {
        var o = camera(); o.length = 2; o.film(.orbit); XCTAssertEqual(o.keys.count, 2); XCTAssertTrue(Shot.allCases.allSatisfy { var c = camera(); c.film($0); return c.keys.last!.pose == Pose() })
        var b = box(); b.length = 2; b.video.look.smear = Smear(on: true)
        let l = Stage(base([o, b])).layers(0.3)[0]; XCTAssertGreaterThan(l.path.count, 4); XCTAssertNotEqual(l.path[0].lens!, l.path.last!.lens!)
        o.setSpot(1, base([]).video) { $0.aimZ = 50; $0.x += 10 }; XCTAssertEqual(o.lens!.aimZ, 50); XCTAssertEqual(o.keys(.move).count, 3)
        o.addKey(0, .aim); o.addKey(2, .aim); o.keys[o.keys.lastIndex { $0.part == .aim }!].pose.aimX = 100; XCTAssertEqual(o.pose(1).aimX, 50, accuracy: 0.01)
        let n = o.keys(.aim).last!.id; o.removeKey(o.keys(.aim)[0].id); o.removeKey(n); XCTAssertEqual(o.lens!.aimX, 100)
    }
    func testOldFilesAndRoom() throws {
        var p = base([box(layer: 1)]); p.objects[0].tiltX = 0; let id = p.addCamera(0, 4); XCTAssertEqual(p.objects[0].layer, 2); XCTAssertEqual(p.objects.last!.id, id)
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)).objects, p.objects)
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any], o = j["objects"] as! [[String: Any]]; for i in o.indices { o[i]["tiltX"] = nil; o[i]["tiltY"] = nil }; j["objects"] = o
        XCTAssertEqual(try decodeProject(JSONSerialization.data(withJSONObject: j)).objects[0], p.objects[0])
    }
    static func cases(_ t: CameraTests) -> [(String, [VisualObject], [(Double, Double)])] {
        var out: [(String, [VisualObject], [(Double, Double)])] = []
        out.append(("X40", [t.box(0, 0, 0, zoom: 1.0, (40, 0, 0))], [(-82.6, -39.7), (82.6, -39.7), (77.6, 37.1), (-77.5, 37.2)]))
        out.append(("Y40", [t.box(0, 0, 0, zoom: 1.0, (0, 40, 0))], [(-58.4, -47.6), (64.5, -52.6), (64.5, 52.6), (-58.4, 47.6)]))
        out.append(("XYZ", [t.box(0, 0, 0, zoom: 1.0, (30, 40, 50))], [(-10.6, -88.3), (71.1, 56.1), (9.7, 82.4), (-66.7, -52.3)]))
        out.append(("置XYZ", [t.box(60, -40, 300, zoom: 1.5, (30, 40, 50))], [(47.7, -143.0), (143.1, 25.5), (71.1, 54.9), (-16.8, -100.3)]))
        out.append(("手前", [t.box(0, 0, -400, zoom: 1.0, (20, -60, 0))], [(-75.6, -44.1), (60.9, -107.7), (58.1, 34.1), (-71.2, 126.1)]))
        out.append(("組XYZ", [t.group(0, 0, 0, zoom: 1.0, (30, 40, 50), layer: 2, nested: false), t.box(40, 20, 0, zoom: 1.0, (0, 0, 0))], [(-2.3, -45.0), (78.2, 97.1), (17.1, 120.1), (-58.1, -12.5)]))
        out.append(("組全", [t.group(20, -30, 200, zoom: 1.2, (30, 40, 50), layer: 2, nested: false), t.box(40, 20, 50, zoom: 1.0, (20, -30, 10))], [(23.5, -55.5), (141.5, 30.0), (89.2, 31.4), (-21.8, -47.0)]))
        out.append(("組組", [t.group(20, 0, 0, zoom: 1.0, (10, 30, 0), layer: 2, nested: false), t.group(0, 30, 0, zoom: 1.0, (30, 0, 20), layer: 3, nested: true), t.box(40, 20, 0, zoom: 1.0, (20, 0, 0))], [(-22.3, 6.8), (128.5, 64.7), (127.8, 105.2), (-10.3, 50.6)]))
        out.append(("CX", [t.camera(300, 0, -1024, roll: 0, Lens()), t.box(0, 0, 0, zoom: 1.0, (0, 0, 0))], [(-72.2, -47.0), (75.3, -49.0), (75.3, 49.0), (-72.2, 47.0)]))
        out.append(("CY", [t.camera(0, 300, -1024, roll: 0, Lens()), t.box(0, 0, 0, zoom: 1.0, (0, 0, 0))], [(-75.8, -45.3), (75.8, -45.3), (77.8, 46.8), (-77.8, 46.7)]))
        out.append(("C目X", [t.camera(0, 0, -1024, roll: 0, Lens(aimX: 150)), t.box(0, 0, 0, zoom: 1.0, (0, 0, 0))], [(-233.1, -51.0), (-69.0, -50.0), (-69.2, 49.9), (-232.8, 51.2)]))
        out.append(("C目Z", [t.camera(200, 0, -1024, roll: 0, Lens(aimZ: 400)), t.box(0, 0, 0, zoom: 1.0, (0, 0, 0))], [(-131.1, -48.6), (23.4, -49.7), (23.4, 49.7), (-131.1, 48.6)]))
        out.append(("C傾X", [t.camera(300, 200, -1024, roll: 30, Lens()), t.box(0, 0, 0, zoom: 1.0, (0, 0, 0))], [(-40.1, -71.0), (89.4, -7.5), (42.8, 75.3), (-86.4, 7.3)]))
        out.append(("C物", [t.camera(300, -200, -700, roll: 15, Lens(aimX: 20, aimY: 10)), t.box(50, 30, 200, zoom: 1.0, (30, 40, 50))], [(115.3, -87.3), (153.5, 87.5), (111.4, 77.8), (76.2, -80.9)]))
        out.append(("C目層", [t.camera(200, 0, -1024, roll: 0, Lens(target: 5)), t.box(100, 50, 100, zoom: 1.0, (0, 0, 0))], [(-71.9, -45.4), (72.8, -45.4), (72.6, 45.8), (-71.6, 44.6)]))
        return out
    }

    // MARK: タイル表示

    func tile(_ set: (inout Filter) -> Void) -> Still {
        var o = box(), f = Filter(.spread); set(&f); o.video.look.filters = [f]; return draw([o])
    }
    func at(_ c: Still, _ x: Int, _ y: Int) -> Int { Int(c.bytes[(540 + y) * 1440 + 720 + x]) }
    func testTileRepeats() {
        let a = tile { $0.values[4] = 500; $0.values[5] = 500 }        // 500%なので、左右に400画素まで
        for (x, y, v) in [(-40, -25, 60), (40, -25, 110), (-40, 25, 170), (40, 25, 235), (120, -25, 60), (200, -25, 110), (-120, 25, 235), (40, 75, 110), (395, 25, 235), (410, 25, 16), (0, 260, 16)] where x != 0 || y > 0 { XCTAssertEqual(at(a, x, y), v, accuracy: 3, "\(x),\(y)") }
        let m = tile { $0.flag = true }
        for (x, y, v) in [(40, -25, 110), (120, -25, 110), (200, -25, 60), (40, 75, 235), (40, 125, 110)] { XCTAssertEqual(at(m, x, y), v, accuracy: 3, "鏡 \(x),\(y)") }
        let s = tile { $0.values[0] = 80; $0.values[6] = 50 }
        XCTAssertEqual(at(s, 40, -25), 60, accuracy: 3); XCTAssertEqual(at(s, 40, 75), 110, accuracy: 3)
        let h = tile { $0.values[2] = 50; $0.values[3] = 50 }; XCTAssertEqual(at(h, 20, -12), 110, accuracy: 3); XCTAssertEqual(at(h, 60, -12), 60, accuracy: 3)
        XCTAssertEqual(at(tile { $0.values[7] = 160 }, 40, -25), 60, accuracy: 3)      // 0.5秒で80画素流れる
    }
    func testTileFillsWholeScreenWhenZoomedOut() {
        // 画面いっぱいの絵を1/4に縮めても、端まで埋まる
        var o = box(); o.video.x = 0; o.video.y = 0; o.video.w = 1; o.video.h = 1; var f = Filter(.spread); f.flag = true; o.video.look.filters = [f]
        o.keys = [KeyFrame(at: 0, part: .size, pose: Pose(scale: 0.25)), KeyFrame(at: 0, part: .turn, pose: Pose(turn: 30))]
        let c = draw([o]); for (x, y) in [(-715, -535), (715, -535), (-715, 535), (715, 535), (0, 0)] { XCTAssertGreaterThan(at(c, x, y), 50) }
        // カメラで斜めに見ても敷き詰まる
        o.keys = []; let d = draw([camera(400, 0, -900), o]); XCTAssertGreaterThan(at(d, 715, 0), 50); XCTAssertGreaterThan(at(d, -715, 0), 50)
    }
}
