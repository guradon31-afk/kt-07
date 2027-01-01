import XCTest
@testable import Core
import Net

final class GroupTests: XCTestCase {
    /// 480×360、1拍1秒の土台
    func base() -> Project { var p = Project(name: ""); p.tempo = [TempoEvent(beat: 0, bpm: 60)]; p.video.width = 480; p.video.height = 360; p.video.fps = 30; return p }
    /// 中央から画素で測った位置に置いた図形
    func box(_ w: Double, _ h: Double, _ x: Double, _ y: Double, _ turn: Double = 0, layer: Int = 3) -> VisualObject {
        var o = VisualObject(name: "図形", kind: .shape); o.layer = layer; o.beat = 0; o.length = 4; o.turn = turn; o.video.flip = .none
        o.video.w = w / 480; o.video.h = h / 360; o.video.x = 0.5 + x / 480 - o.video.w / 2; o.video.y = 0.5 + y / 360 - o.video.h / 2
        return o
    }
    func group(_ x: Double = 0, _ y: Double = 0, _ zoom: Double = 1, _ turn: Double = 0, layer: Int = 1, count: Int = 0, nested: Bool = false) -> VisualObject {
        var o = box(480 * zoom, 360 * zoom, x, y, turn, layer: layer); o.kind = .group; o.group = Crew(count: count, nested: nested); return o
    }
    func seen(_ all: [VisualObject], _ t: Double = 1) -> [(x: Double, y: Double, turn: Double, scale: Double)] {
        var p = base(); p.objects = all
        return Stage(p).layers(t).map { l in let v = l.video; return ((v.x + v.w / 2 + l.dx * v.w - 0.5) * 480, (v.y + v.h / 2 + l.dy * v.h - 0.5) * 360, l.turn, l.scale) }
    }
    func check(_ a: (x: Double, y: Double, turn: Double, scale: Double), _ x: Double, _ y: Double, _ turn: Double, _ scale: Double, line: UInt = #line) {
        XCTAssertEqual(a.x, x, accuracy: 0.7, line: line); XCTAssertEqual(a.y, y, accuracy: 0.7, line: line); XCTAssertEqual(a.turn, turn, accuracy: 0.2, line: line); XCTAssertEqual(a.scale, scale, accuracy: 0.01, line: line)
    }
    /// 手本を実際に動かして測った位置と比べる
    func testMatchesMeasuredPositions() {
        let o = box(60, 30, 80, -30, 10)
        check(seen([o])[0], 80.1, -30, 10, 1)
        check(seen([group(50, 20), o])[0], 130.1, -10, 10, 1)
        check(seen([group(0, 0, 0.5), o])[0], 40.1, -15.1, 10, 0.5)
        check(seen([group(0, 0, 1, 30), o])[0], 84.6, 14.1, 40, 1)
        check(seen([group(50, 20, 1.5, 30), o])[0], 176.7, 41.1, 40, 1.5)
        check(seen([group(50, 20, 1.5, 30), group(-30, -60, 0.8, -20, layer: 2), o])[0], 21.9, -104.3, -10, 0.8)
        check(seen([group(50, 20, 1.5, 30), group(-30, -60, 0.8, -20, layer: 2, nested: true), o])[0], 157, -99.3, 20, 1.2)
    }
    func testReachesOnlyChosenLayers() {
        let a = seen([group(50, count: 1), box(30, 30, 0, -60, layer: 2), box(30, 30, 0, 60, layer: 3)])
        XCTAssertEqual(a.map { $0.x.rounded() }, [50, 0])
        let b = seen([group(50, count: 2), group(0, -80, layer: 2, count: 1, nested: true), box(30, 30, -100, 0, layer: 3), box(30, 30, 100, 0, layer: 4)])
        XCTAssertEqual(b.map { $0.x.rounded() }, [-50, 100]); XCTAssertEqual(b.map { $0.y.rounded() }, [-80, 0])
        XCTAssertEqual(seen([box(30, 30, 0, 0, layer: 1), group(50, layer: 2)])[0].x, 0, accuracy: 0.01)
    }
    func testFlipMirrorsEverything() {
        var g = group(10, 0, 1, 20); g.flipX = true
        let a = seen([g, box(60, 30, 80, -30, 10)])[0], t = 20 * Double.pi / 180
        check(a, 10 + -80 * cos(t) + 30 * sin(t), -80 * sin(t) - 30 * cos(t), 10, 1)
    }
    func testFadesAndAddsFilters() {
        var g = group(); g.video.opacity = 0.5; g.video.look.filters = [Filter(.blur)]
        var o = box(60, 30, 0, 0); o.video.look.filters = [Filter(.glow)]
        var p = base(); p.objects = [g, o]; let l = Stage(p).layers(1)[0]
        XCTAssertEqual(l.opacity, 0.5); XCTAssertEqual(l.video.look.chain.map(\.kind), [.glow, .blur])
    }
    func testAddGroupMakesRoom() {
        var p = base(); p.objects = [box(30, 30, 0, 0, layer: 1), box(30, 30, 0, 0, layer: 2)]
        let id = p.addGroup(0, 4)
        XCTAssertEqual(p.objects.map(\.layer), [2, 3, 1]); XCTAssertEqual(p.objects.last?.id, id)
        XCTAssertEqual(Stage(p).layers(1).count, 2)
        XCTAssertEqual(p.hull(p.objects[0], at: 1), Hull())
    }

    /// 1コマに20画素ずつ動く四角を描いて、明るさの並びを見る
    func line(_ s: Smear?, frame: Double, byGroup: Bool = false) -> [Int] {
        func move(_ o: inout VisualObject) { o.keys = [KeyFrame(at: 0, part: .move), KeyFrame(at: 1, part: .move)]; o.keys[1].pose.x = 600 / 480 }
        var p = base(), o = box(40, 40, byGroup ? 0 : -120, 0), g = group(-120); o.video.look.smear = s
        if byGroup { move(&g); p.objects = [g, o] } else { move(&o); p.objects = [o] }
        let c = Still(480, 360), white = Still(64, 64); kp_fill(c.image, 16, 128, 128); kp_fill(white.image, 235, 128, 128)
        c.draw(Stage(p).layers(frame / 30), threads: 1) { _ in (white, 64, 64) }
        return (0..<480).map { (Int(c.bytes[180 * 480 + $0]) - 16) * 255 / 219 }
    }
    func testSmearMatchesMeasuredTail() {
        // 手本の明るさ（間隔1、6コマ目）: 位置220から260が今の四角
        let a = line(Smear(on: true), frame: 6)
        for (x, v) in [(200, 17), (206, 44), (210, 80), (214, 142), (225, 253), (241, 238), (247, 195), (252, 148), (256, 66)] { XCTAssertEqual(a[x], v, accuracy: 16, "\(x)") }
        XCTAssertLessThan(a[170], 3); XCTAssertEqual(a[262], 0)
        // 間隔3
        let b = line(Smear(on: true, span: 3), frame: 6)
        for (x, v) in [(160, 12), (180, 30), (196, 70)] { XCTAssertEqual(b[x], v, accuracy: 9, "\(x)") }
        // グループの動きでも同じ
        XCTAssertEqual(line(Smear(on: true), frame: 6, byGroup: true), a)
    }
    func testSmearStartsCleanAndKeepsGhost() {
        XCTAssertEqual(line(Smear(on: true), frame: 0), line(nil, frame: 0))
        let g = line(Smear(on: true, span: 5, ghost: true), frame: 6)
        XCTAssertGreaterThan(g[222...257].min()!, 250); XCTAssertGreaterThan(g[178], 25)
    }
    func testNoMotionCostsNothing() {
        var p = base(), o = box(40, 40, 0, 0); o.video.look.smear = Smear(on: true); p.objects = [o]
        XCTAssertTrue(Stage(p).layers(1)[0].path.isEmpty)
    }
    func testOldFilesStillOpen() throws {
        let d = try JSONEncoder().encode(box(1, 1, 0, 0)); XCTAssertFalse(String(decoding: d, as: UTF8.self).contains("group\"")); XCTAssertNil(try JSONDecoder().decode(VisualObject.self, from: d).group)
        let g = group(1, 2, 1, 3); XCTAssertEqual(try JSONDecoder().decode(VisualObject.self, from: JSONEncoder().encode(g)), g)
    }
}
