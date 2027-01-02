import XCTest
@testable import Core

final class SpokenTests: XCTestCase {
    private let r = 48_000.0
    /// 鳴っている所だけ音を入れる
    private func sound(_ sec: Double, _ on: [(Double, Double)], noise: Float = 0.0005) -> [Float] {
        (0..<Int(sec * r)).map { i in let t = Double(i) / r; return on.contains { t >= $0.0 && t < $0.1 } ? Float(0.3 * sin(2 * .pi * 200 * t)) : noise * (i % 2 == 0 ? 1 : -1) }
    }
    func testJoinsWordsIntoLines() {
        let x = sound(6, [(1, 2.2), (3.5, 4.5)])
        let w = [Spoken(text: "おは", start: 1, end: 1.5), Spoken(text: " よう", start: 1.55, end: 2.2), Spoken(text: " ", start: 2.3, end: 2.4), Spoken(text: "元気？", start: 3.5, end: 4.5)]
        let l = lines(x, rate: r, w); XCTAssertEqual(l.map(\.text), ["おはよう", "元気？"])
        XCTAssertEqual(l[0].start, 0.97, accuracy: 0.03); XCTAssertEqual(l[0].end, 2.25, accuracy: 0.03); XCTAssertEqual(l[1].start, 3.47, accuracy: 0.03)
        XCTAssertEqual(lines(x, rate: r, w, most: 1).count, 3); XCTAssertTrue(lines([], rate: r, w).isEmpty); XCTAssertTrue(lines(x, rate: r, []).isEmpty)
    }
    func testEdgesMoveToTheVoice() {
        let x = sound(6, [(1, 2), (3, 4)])
        // 認識が短すぎれば広げ、長すぎれば縮める
        var l = lines(x, rate: r, [Spoken(text: "a", start: 1.15, end: 1.7), Spoken(text: "b", start: 2.7, end: 4.4)])
        XCTAssertEqual(l[0].start, 0.97, accuracy: 0.03); XCTAssertEqual(l[0].end, 2.05, accuracy: 0.03); XCTAssertEqual(l[1].start, 2.97, accuracy: 0.03); XCTAssertEqual(l[1].end, 4.05, accuracy: 0.03)
        // 声が切れ目なく続いても、隣と重ならない
        l = lines(sound(4, [(0, 4)]), rate: r, [Spoken(text: "a。", start: 0.5, end: 1.5), Spoken(text: "b", start: 1.75, end: 9)])
        XCTAssertEqual(l.count, 2); XCTAssertLessThanOrEqual(l[0].end, l[1].start + 0.011); XCTAssertEqual(l[1].end, 4, accuracy: 0.011); XCTAssertGreaterThanOrEqual(l[0].start, 0)
    }
}
