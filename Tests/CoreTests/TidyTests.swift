import XCTest
@testable import Core

final class TidyTests: XCTestCase {
    private func run(_ how: Tidy, _ cents: [Double], _ s: Int, _ scale: [Bool] = [], range: ClosedRange<Int>? = nil) -> [Double] {
        var e = VoiceEdit(start: 0, end: Double(cents.count - 1) * VoiceEdit.step)
        e.tidy(how, cents.map { $0 > 0 ? hz($0 / 100) : 0 }, strength: s, scale: scale, in: range)
        return e.pitch.map { Double($0) * 100 }
    }
    private let step = [Double](repeating: 6000, count: 200) + [Double](repeating: 6400, count: 200)

    func testFollow() {         // 測った値（強さごとの段差のあと）
        for (s, want) in [(5, [6096.0, 6169, 6224, 6267, 6299]), (10, [6033, 6063, 6091, 6116, 6140]), (20, [6004, 6008, 6012, 6015, 6019])] {
            let y = run(.follow, step, s); for i in 0..<5 { XCTAssertEqual(y[200 + i], want[i], accuracy: 1.2, "\(s)") }
        }
    }
    func testSteady() {
        var x = [Double](repeating: 6000, count: 400); x[200] = 7000
        let y = run(.steady, x, 10), z = run(.steady, x, 4)
        XCTAssertEqual(y[200], 6050, accuracy: 0.6); XCTAssertEqual(y[190], 6025, accuracy: 0.6); XCTAssertEqual(y[180], 6000, accuracy: 0.1)
        XCTAssertEqual(z[200], 6125, accuracy: 0.6); XCTAssertEqual(z[193], 6016, accuracy: 0.6)
        XCTAssertEqual(run(.steady, (0..<400).map { 5700 + Double($0) * 0.75 }, 10)[0], 5705, accuracy: 0.6)
    }
    func testTune() {           // 中心だけがそろい、ビブラートは残る
        let v = (0..<400).map { 6030 + 50 * sin(2 * .pi * 5 * Double($0) / 200) }, y = run(.tune, v, 1)
        let mid = Array(y[100..<300]); XCTAssertEqual(mid.reduce(0, +) / 200, 6000, accuracy: 3); XCTAssertGreaterThan(mid.max()! - mid.min()!, 90)
        for (c, want) in [(6049.0, 6000.0), (6051, 6100), (6080, 6100)] { XCTAssertEqual(run(.tune, [Double](repeating: c, count: 150), 1)[70], want, accuracy: 0.1) }
    }
    func testCroak() {
        let y = run(.croak, step, 1)
        for (i, c) in [(200, 6000.0), (201, 6100), (205, 6200), (211, 6300), (224, 6400)] { XCTAssertEqual(y[i], c, "\(i)"); if i > 200 { XCTAssertEqual(y[i - 1], c - 100, "\(i)") } }
        let g = [0, 2, 4, 6, 7, 9, 11], major = (0..<12).map { g.contains($0) }, z = run(.croak, step, 1, major)
        XCTAssertEqual(z[202], 6000); XCTAssertEqual(z[203], 6200); XCTAssertEqual(z[215], 6200); XCTAssertEqual(z[216], 6400)
        // 強くすると、長く続く音の変わり目が揺れる。階段の外には出ない
        let slope = (0..<1600).map { 5700 + Double($0) * 0.75 }, a = run(.croak, slope, 1), b = run(.croak, slope, 10)
        XCTAssertGreaterThan(zip(a, b).filter { $0 != $1 }.count, 100); XCTAssertTrue(b.allSatisfy { $0.truncatingRemainder(dividingBy: 100) == 0 })
        XCTAssertEqual(b, run(.croak, slope, 10))
    }
    func testGapsAndRange() {   // 音程のない所には触らず、範囲の外も変えない
        let x = [Double](repeating: 6030, count: 100) + [Double](repeating: 0, count: 20) + [Double](repeating: 6230, count: 100)
        let y = run(.tune, x, 1, range: 0...150)
        XCTAssertEqual(y[50], 6000, accuracy: 0.1); XCTAssertEqual(y[110], 0); XCTAssertEqual(y[140], 6200, accuracy: 0.1); XCTAssertEqual(y[160], 0)
        for how in Tidy.allCases { _ = run(how, [Double](repeating: 0, count: 30), 5); _ = run(how, [6000], 5) }
    }
}
