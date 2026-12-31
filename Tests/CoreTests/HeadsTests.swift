import XCTest
@testable import Core

final class HeadsTests: XCTestCase {
    private func sine(_ f: Double, _ n: Int) -> [Float] { (0..<n).map { Float(sin(2 * .pi * f * Double($0) / sampleRate) * 0.5) } }
    private func rms(_ x: ArraySlice<Float>) -> Double { (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count))).squareRoot() }

    func testSameWhenUnchanged() {
        let x = sine(440, 24000)
        XCTAssertEqual(windowed(x, ratio: 1, rate: 1, window: 2400, fade: 1200, 24000), x)
    }
    func testClickPlaces() {        // 粒の真ん中が元の時刻に来て、sinの重みになる
        var x = [Float](repeating: 0, count: 24000); x[1500] = 1
        let y = sift(x, speed: 0.5, fade: 2304, 48000), hit = y.indices.filter { abs(y[$0]) > 1e-4 }
        XCTAssertEqual(hit, [1500, 2652, 3804, 4956])
        for (i, w) in zip(hit, [0.5211, 0.9720, 0.8535, 0.2350]) { XCTAssertEqual(Double(y[i]), w, accuracy: 0.001) }
    }
    func testWindowPlaces() {
        var x = [Float](repeating: 0, count: 24000); x[1500] = 1
        let y = windowed(x, ratio: 1, rate: 0.5, window: 2400, fade: 1200, 48000)
        for (i, w) in [(1502, 0.375), (2702, 0.875), (3902, 0.625), (5102, 0.125)] { XCTAssertEqual(Double(y[i]), w, accuracy: 0.001) }
    }
    func testPitchMoves() {
        for ratio in [0.7, 1.5] {
            let x = sine(440, 48000), y = sifted(x, ratio: ratio, rate: 1, fade: 2304, 48000)
            XCTAssertEqual(y.count, 48000)
            var up = 0; for i in 12001..<36000 where y[i - 1] < 0 && y[i] >= 0 { up += 1 }
            XCTAssertEqual(Double(up) * 2, 440 * ratio, accuracy: 440 * ratio * 0.03)
        }
    }
    func testResampleKeepsHighs() {     // 高い音を保ち、折り返しは出さない
        let hi = resample(sine(15000, 48000), 0.8, 48000)
        XCTAssertEqual(rms(hi[4000..<40000]), 0.5 / 2.squareRoot(), accuracy: 0.004)
        let gone = resample(sine(18000, 48000), 1.5, 32000)
        XCTAssertLessThan(rms(gone[4000..<28000]), 0.004)
    }
    func testVoiceKeepsLevel() {        // 音程を変えても音量が変わらない
        var x = [Float](repeating: 0, count: 48000)
        for h in 1...14 { let a = exp(-pow((200 * Double(h) - 900) / 500, 2)) * 0.2; for i in x.indices { x[i] += Float(a * sin(2 * .pi * 200 * Double(h) * Double(i) / sampleRate)) } }
        let v = Voice(x, vowelSeconds: 0, root: midi(200))
        for ratio in [0.75, 1.335, 1.6] {
            let y = v.shifted(x, 48000, ratio: ratio, rate: 1, flat: nil, formant: 0)
            XCTAssertEqual(20 * log10(rms(y[6000..<42000]) / rms(x[6000..<42000])), 0, accuracy: 0.4, "\(ratio)")
        }
    }
}
