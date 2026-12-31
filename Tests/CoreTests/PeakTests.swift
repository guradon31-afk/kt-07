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
        let turn: Double = 2 * Double.pi, size = Double(x.count)
        for (i, v) in x.enumerated() {
            let t = Double(i), w: Double = 0.5 - 0.5 * cos(turn * t / size), p: Double = turn * f * t / 48000, a: Double = Double(v) * w
            c += a * cos(p); s += a * sin(p)
        }
        return (c * c + s * s).squareRoot() * 4 / Double(x.count)
    }
    func tones(_ parts: [(Double, Double)], _ n: Int) -> [Float] {
        var x = [Float](repeating: 0, count: n)
        for (f, g) in parts {
            let w: Double = 2 * Double.pi * f / 48000
            for i in 0..<n { let v: Double = g * sin(w * Double(i)); x[i] += Float(v) }
        }
        return x
    }
    func testChordKeepsLevelAndPitch() {
        let f = [220.0, 277.2, 329.6]
        let x = tones(f.map { ($0, 0.2) }, 96000)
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
            var e: Float = 0, near: Float = 0
            for i in (c - 2400)..<(c + 2400) { let v = y[i] * y[i]; e += v; if abs(i - c) <= 60 { near += v } }
            XCTAssertGreaterThan(e, 1); XCTAssertGreaterThan(near / e, 0.95)
        }
    }
    func testSidesStayInPhase() {
        let x = tones([(237, 0.4), (634, 0.2)], 48000)
        let (l, r) = run(x, 80000, side: x.map { $0 * 0.5 }, pitch: 4)
        for i in stride(from: 2000, to: 78000, by: 97) { XCTAssertEqual(l[i] * 0.5, r[i], accuracy: 0.002) }
        let (a, b) = run(x, 80000, side: x.map { -$0 })
        XCTAssertGreaterThan(a.map(abs).max()!, 0.4)
        for i in stride(from: 2000, to: 78000, by: 97) { XCTAssertEqual(a[i], -b[i], accuracy: 0.002) }
    }
    func testKeepsVowelColour() {
        // 150Hzの声に、700Hzの響き
        var parts: [(Double, Double)] = []
        for k in 1...30 { let f: Double = 150 * Double(k), d: Double = (f - 700) / 150; parts.append((f, 0.1 / (1 + d * d))) }
        let x = tones(parts, 96000)
        func centre(_ y: [Float], _ f0: Double) -> Double {
            var a = 0.0, b = 0.0
            for k in 1...12 { let f: Double = f0 * Double(k), v: Double = power(y[30000..<54000], f), p: Double = v * v; a += p * f; b += p }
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
