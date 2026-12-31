import XCTest
@testable import Core
import Stretch

final class PeakTests: XCTestCase {
    func run(_ l: [Float], _ n: Int, side r: [Float]? = nil, pitch: Double = 0, formant: Double = 0, keep: Bool = false) -> ([Float], [Float]) {
        var a = [Float](repeating: 0, count: n), b = a
        ks_peak(l, r ?? l, Int32(l.count), &a, &b, Int32(n), 48000, Float(pow(2, pitch / 12)), Float(pow(2, formant / 12)), keep ? 1 : 0)
        return (a, b)
    }
    func power(_ x: ArraySlice<Float>, _ f: Double) -> Double {
        var c = 0.0, s = 0.0
        for (i, v) in x.enumerated() { let w = 0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(x.count)), p = 2 * .pi * f * Double(i) / 48000; c += Double(v) * w * cos(p); s += Double(v) * w * sin(p) }
        return (c * c + s * s).squareRoot() * 4 / Double(x.count)
    }
    func testChordKeepsLevelAndPitch() {
        let f = [220.0, 277.2, 329.6]
        let x = (0..<96000).map { i in Float(f.reduce(0) { $0 + 0.2 * sin(2 * .pi * $1 * Double(i) / 48000) }) }
        for (rate, pitch) in [(0.5, 0.0), (0.15, 0), (2, 0), (1, 7), (1, -12), (0.7, 3)] {
            let n = Int(96000 / rate), y = run(x, n, pitch: pitch).0
            for v in f { XCTAssertEqual(power(y[(n / 4)..<(n / 4 + 24000)], v * pow(2, pitch / 12)), 0.2, accuracy: 0.02, "\(rate) \(pitch)") }
        }
    }
    func testClickStaysSharp() {
        var x = [Float](repeating: 0, count: 48000)
        for c in [12000, 30000] { for i in 0..<6 { x[c + i] = i % 2 == 0 ? 0.8 : -0.8 } }
        let y = run(x, 96000).0
        for c in [24000, 60000] {
            let e = y[(c - 2400)..<(c + 2400)].reduce(0) { $0 + $1 * $1 }, near = y[(c - 60)..<(c + 60)].reduce(0) { $0 + $1 * $1 }
            XCTAssertGreaterThan(e, 1); XCTAssertGreaterThan(near / e, 0.95)
        }
    }
    func testSidesStayInPhase() {
        let x = (0..<48000).map { Float(0.4 * sin(Double($0) * 0.031) + 0.2 * sin(Double($0) * 0.083)) }
        let (l, r) = run(x, 80000, side: x.map { $0 * 0.5 }, pitch: 4)
        for i in stride(from: 2000, to: 78000, by: 97) { XCTAssertEqual(l[i] * 0.5, r[i], accuracy: 0.002) }
        let (a, b) = run(x, 80000, side: x.map { -$0 })
        XCTAssertGreaterThan(a.map(abs).max()!, 0.4)
        for i in stride(from: 2000, to: 78000, by: 97) { XCTAssertEqual(a[i], -b[i], accuracy: 0.002) }
    }
    func testKeepsVowelColour() {
        // 150Hzの声に、700Hzの響き
        let x = (0..<96000).map { i in Float((1...30).reduce(0.0) { s, k in let f = 150 * Double(k); return s + 0.1 / (1 + pow((f - 700) / 150, 2)) * sin(2 * .pi * f * Double(i) / 48000) }) }
        func centre(_ y: [Float], _ f0: Double) -> Double {
            var a = 0.0, b = 0.0
            for k in 1...12 { let p = pow(power(y[30000..<54000], f0 * Double(k)), 2); a += p * f0 * Double(k); b += p }
            return a / b
        }
        let up = pow(2, 5.0 / 12), was = centre(x, 150)
        XCTAssertEqual(centre(run(x, 96000, pitch: 5, keep: true).0, 150 * up), was, accuracy: was * 0.1)
        XCTAssertEqual(centre(run(x, 96000, pitch: 5).0, 150 * up), was * up, accuracy: was * 0.1)
        XCTAssertEqual(centre(run(x, 96000, formant: 5).0, 150), was * up, accuracy: was * 0.12)
    }
    func testTinyAndSilent() {
        for n in [1, 5, 300, 3000] { let y = run([Float](repeating: 0.3, count: n), n * 3, pitch: 5).0; XCTAssertTrue(y.allSatisfy { $0.isFinite && abs($0) < 1 }) }
        XCTAssertEqual(run([Float](repeating: 0, count: 20000), 40000, pitch: -3).0.map(abs).max(), 0)
    }
}
