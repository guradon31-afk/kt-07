import XCTest
@testable import Core
import Net

final class FilterTests: XCTestCase {
    /// 明るい四角を1つ置いた、黒い絵
    func sample(_ w: Int = 320, _ h: Int = 180) -> Still {
        let s = Still(w, h); kp_fill(s.image, 16, 128, 128)
        for y in 70..<110 { for x in 140..<180 { s.bytes[y * w + x] = 235 } }
        return s
    }
    func run(_ f: [Filter], age: Double = 0.2, rest: Double = 1) -> (Still, Double, Double) {
        sample().filtered(f, box: [0, 0, 320, 180], unit: 1, limit: 700, age: age, rest: rest)
    }
    func testEveryKindRuns() {
        for k in Filter.Kind.allCases {
            XCTAssertEqual(Filter.Kind.groups.flatMap(\.1).filter { $0 == k }.count, 1)
            XCTAssertLessThanOrEqual(k.controls.count, 10)
            for p in 0..<max(1, k.picks.count) { for g in [false, true] {
                var f = Filter(k); f.pick = p; f.flag = g
                let (o, x, y) = run([f])
                XCTAssertTrue(o.w > 0 && o.h > 0 && o.w <= 702 && o.h <= 702, k.rawValue)
                XCTAssertTrue(x.isFinite && y.isFinite)
                // つまみの両端でも止まらない
                for e in [k.controls.map(\.low), k.controls.map(\.high)] where g && p == 0 { f.values = e; _ = run([f]) }
            } }
        }
    }
    func testGlowSpreadsAndKeepsPlace() {
        let (o, x, y) = run([Filter(.glow)])
        XCTAssertGreaterThan(x, 0)
        func v(_ a: Int, _ b: Int) -> Int { Int(o.bytes[(b + Int(y)) * o.w + a + Int(x)]) }
        XCTAssertGreaterThan(v(160, 90), 230); XCTAssertGreaterThan(v(134, 90), 40); XCTAssertLessThan(v(40, 90), 20)
        XCTAssertGreaterThan(v(134, 90), v(126, 90))
    }
    func testIdentityKeepsPicture() {
        var f = Filter(.blur); f.values = [0, 0, 0]
        let s = sample(), (o, x, y) = run([f])
        XCTAssertEqual(x, 0); XCTAssertEqual(y, 0)
        for i in stride(from: 0, to: 320 * 180, by: 7) { XCTAssertEqual(Int(o.bytes[i]), Int(s.bytes[i]), accuracy: 1) }
    }
    func testDrawStaysInPlace() {
        // ずれない効果なら、画面に置いたときの位置も変わらない
        var l = Layer(track: UUID(), media: UUID(), time: 0, video: TrackVideo()); let s = sample()
        func draw() -> Still { let c = Still(640, 360); kp_fill(c.image, 16, 128, 128); c.draw([l], threads: 1) { _ in (s, 320, 180) }; return c }
        let a = draw(); var f = Filter(.diffuse); f.values = [0, 20]; l.video.look.filters = [f]; let b = draw()
        var worst = 0; for y in 4..<356 { for x in 4..<636 { worst = max(worst, abs(Int(a.bytes[y * 640 + x]) - Int(b.bytes[y * 640 + x]))) } }
        XCTAssertLessThanOrEqual(worst, 3)
    }
    func testValuesChangeOverTime() {
        var f = Filter(.blur); f.ends = [25, 0, 60]
        XCTAssertEqual(f.at(0).values[0], 5); XCTAssertEqual(f.at(0.5).values[0], 15); XCTAssertEqual(f.at(1).values, [25, 0, 60])
        XCTAssertFalse(Filter(.blur).moves); XCTAssertTrue(Filter(.raster).moves)
    }
    func testWipeOpensAndCloses() {
        func lit(_ a: Double, _ r: Double) -> Int { let o = run([Filter(.wipe)], age: a, rest: r).0; return (0..<(o.w * o.h)).reduce(0) { $0 + (o.clear![$1] > 128 ? 1 : 0) } }
        XCTAssertLessThan(lit(0, 9), lit(0.2, 9)); XCTAssertLessThan(lit(0.2, 9), lit(1, 9)); XCTAssertEqual(lit(1, 9), 320 * 180); XCTAssertLessThan(lit(5, 0.05), 320 * 60)
    }
    func testOldFilesStillOpen() throws {
        let d = try JSONEncoder().encode(Look()); XCTAssertFalse(String(decoding: d, as: UTF8.self).contains("filters"))
        var k = Look(); k.filters = [Filter(.ripple)]
        XCTAssertEqual(try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(k)), k); XCTAssertTrue(k.opens); XCTAssertNil(try JSONDecoder().decode(Look.self, from: d).filters)
    }
}
