import XCTest
@testable import Core

final class ScopeTests: XCTestCase {
    private func tone(_ hz: Double, _ amp: Double = 0.1) -> (Double, Double) -> [Float] { { off, n in (0..<Int((n * 44100).rounded())).map { Float(amp * sin(2 * .pi * hz * (off + Double($0) / 44100))) } } }
    private func ink(_ s: Still) -> [[Int]] { (0..<s.h).map { y in (0..<s.w).map { Int(s.clear![y * s.w + $0]) } } }
    private func draw(_ s: Scope, _ get: (Double, Double) -> [Float]) -> [[Int]] { ink(s.paint(400, 200, wide: 400, tall: 200, color: Paint(r: 1, g: 1, b: 1), get: get)) }
    private func heights(_ a: [[Int]]) -> [Double] { (0..<a[0].count).map { x in a.reduce(0.0) { $0 + Double($1[x]) / 255 } } }

    /// 本物で測った山の位置（幅400のとき）
    func testBarsSitWhereMeasured() {
        var s = Scope(); s.use(.hills)
        for (hz, at) in [(200.0, 108.0), (1000, 210), (3000, 279.5), (5000, 311.5), (10000, 352.5)] {
            let h = heights(draw(s, tone(hz))), top = h.max()!, mid = h.indices.filter { h[$0] > top - 1 }
            XCTAssertEqual(Double(mid.first! + mid.last!) / 2, at, accuracy: 5, "\(hz)")
        }
        // 大きさは音の大きさに、音量はその高さに比例する
        let a = heights(draw(s, tone(1722.65625))).max()!, b = heights(draw(s, tone(1722.65625, 0.05))).max()!; s.gain = 0.5
        XCTAssertEqual(a / 200, 148.0 / 360, accuracy: 0.05); XCTAssertEqual(b / 200, 71.0 / 360, accuracy: 0.03); XCTAssertEqual(heights(draw(s, tone(1722.65625))).max()!, a / 2, accuracy: 1)
        XCTAssertEqual(heights(draw(s) { _, n in [Float](repeating: 0, count: Int(n * 44100)) }).max()!, 0)
    }
    func testLineFollowsSound() {
        var s = Scope(); s.thick = 1
        var a = draw(s, tone(100, 0.5)); XCTAssertEqual(a[149][110], 255); XCTAssertEqual(a[72][399], 255, accuracy: 60); XCTAssertEqual(a[100][0], 255)
        a = draw(s) { _, n in [Float](repeating: 0.25, count: Int(n * 44100)) }; XCTAssertEqual(heights(a), [Double](repeating: 1, count: 400)); XCTAssertEqual(a[125][200], 255)
        s.thick = 5; XCTAssertEqual(heights(draw(s) { _, n in [Float](repeating: 0, count: Int(n * 44100)) })[9], 5, accuracy: 0.01)
        XCTAssertEqual(draw(s) { _, _ in [] }.joined().max(), 0)
    }
    func testPresetsAndGaps() {
        for p in Scope.Preset.allCases { var s = Scope(); s.gain = 2; s.use(p); XCTAssertEqual(s.preset, p); XCTAssertEqual(s.gain, 2); XCTAssertGreaterThan(draw(s, tone(440, 0.3)).joined().filter { $0 > 0 }.count, 50) }
        var s = Scope(); s.use(.sticks); let a = draw(s, tone(1000, 0.3)), h = heights(a); XCTAssertEqual(h.filter { $0 > 0 }.count, 120, accuracy: 30)
        for x in 0..<400 { for y in 0..<100 { XCTAssertEqual(a[y][x], a[199 - y][x], accuracy: 1) } }
        // 落ち方をゆっくりにすると、止まった後も棒が残る
        s.use(.hills); let stop: (Double, Double) -> [Float] = { off, n in off < -0.001 ? self.tone(1000, 0.3)(off, n) : [Float](repeating: 0, count: Int((n * 44100).rounded())) }
        XCTAssertEqual(heights(draw(s, stop)).max()!, 0); s.hold = 0.8; XCTAssertGreaterThan(heights(draw(s, stop)).max()!, 50)
    }
    func testHallPicksSound() {
        var p = Project(name: "a"); p.tracks = [Track(name: "a"), Track(name: "b")]; p.tracks[1].volume = -20; let f = UUID()
        func bank(_ v: Float) -> Bank { Bank(Stem(l: [Float](repeating: v, count: 48000))) }
        let h = Hall(p, [p.tracks[0].id: bank(0.5), p.tracks[1].id: bank(0.5)], files: [f: bank(0.2)], stamp: 1); var s = Scope()
        func at(_ t: Double, age: Double = 0) -> Float { h.hear(s, f, clock: t, age: age, 0, 0.01)[200] }
        XCTAssertEqual(at(0.5), 0.55 * p.masterGain, accuracy: 0.001); XCTAssertEqual(at(2), 0); XCTAssertEqual(h.hear(s, f, clock: -0.005, age: 0, 0, 0.01).filter { $0 != 0 }.count, 220, accuracy: 2); XCTAssertEqual(at(-3), 0)
        s.source = .track; XCTAssertEqual(at(0.5), 0); s.track = p.tracks[1].id; XCTAssertEqual(at(0.5), 0.05, accuracy: 0.001)
        s.source = .file; XCTAssertEqual(at(9, age: 0.5), 0.2, accuracy: 0.001); s.shift = 0.6; XCTAssertEqual(at(9, age: 0.5), 0)
    }
    func testStageCarriesTheClock() throws {
        var o = VisualObject(name: "w", kind: .wave, length: 4); o.beat = 2; o.scope = Scope(); var p = Project(name: "a"); p.objects = [o]
        let s = p.seconds(2), l = try XCTUnwrap(Stage(p).layers(s + 0.25).first); XCTAssertEqual(try XCTUnwrap(l.clock), s + 0.25, accuracy: 1e-9); XCTAssertEqual(l.lived, 0.25, accuracy: 1e-9)
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)).objects, [o]); XCTAssertTrue(p.scoped.isEmpty)
        var z = Scope(); z.use(.hills); z.hold = 1; z.gain = 3; let d = Date(); for _ in 0..<20 { _ = z.paint(1024, 324, wide: 1536, tall: 324, color: Paint(r: 1, g: 1, b: 1), get: tone(440)) }; print("山 \(Date().timeIntervalSince(d) * 50)ms")
    }
}
