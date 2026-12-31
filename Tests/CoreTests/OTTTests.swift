import XCTest
@testable import Core

final class OTTTests: XCTestCase {
    func db(_ x: ArraySlice<Float>) -> Double { 10 * log10(x.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, x.count)) + 1e-18) }
    func sine(_ f: Double, _ level: Double) -> [Float] { let a = pow(10, level / 20) * 2.squareRoot(); return (0..<96000).map { Float(sin(2 * .pi * f * Double($0) / sampleRate) * a) } }
    func run(_ x: [Float], _ f: (inout OTT) -> Void = { _ in }) -> [Float] { var o = OTT(); o.on = true; f(&o); var l = x, r: [Float]? = nil; o.apply(&l, &r); return l }
    /// 入れた大きさに対する、出てきた大きさ（RMSのdB）
    func out(_ f: Double, _ level: Double, _ e: (inout OTT) -> Void = { _ in }) -> Double { db(run(sine(f, level), e)[60000...]) }

    func testCurve() {
        for f in [50.0, 600, 9000] {
            let loud = out(f, -10), mid = out(f, -25), soft = out(f, -55)
            print("OTT", f, "Hz  -10→", loud, " -25→", mid, " -55→", soft)
            XCTAssertLessThan(loud - mid, 3.5)                  // 大きい音どうしの差（15dB）はほぼ消える（50Hzは中音側へも漏れる）
            XCTAssertGreaterThan(soft, -42); XCTAssertLessThan(mid - soft, 18)      // 小さい音も近くまで上がる（元の差は30dB）
        }
        // 本物の出力（470Hzの正弦波。山の高さで-60〜0dB）と、1dB以内で合うか
        for (level, all, half) in [(-60.0, 20.8, 11.7), (-48, 12.8, 7.2), (-36, 11.2, 5.6), (-24, 1.9, 1.5), (-12, -9.2, -4.4), (0, -20.0, -10.3)] {
            XCTAssertEqual(out(470, level - 3.01) - level + 3.01, all, accuracy: 1, "\(level)"); XCTAssertEqual(out(470, level - 3.01) { $0.depth = 50 } - level + 3.01, half, accuracy: 1, "\(level)")
        }
        XCTAssertEqual(out(600, -10) { $0.up = 0; $0.low = -60; $0.high = -60 } - out(600, -10) { $0.up = 0; $0.low = -60; $0.high = -60; $0.mid = -6 }, 6, accuracy: 0.3)
        XCTAssertGreaterThan(out(600, -10) { $0.down = 0 }, -4); XCTAssertLessThan(out(600, -60) { $0.up = 0 }, -48)
    }
    func testMixAndTime() {
        let x = sine(600, -20)
        XCTAssertEqual(run(x) { $0.depth = 0 }, x); XCTAssertEqual(run(x) { $0.on = false }, x)
        for f in [60.0, 88.3, 130, 1800, 2500, 3500] {      // 帯域の境目で音がやせない
            let y = run(sine(f, -20)) { $0.up = 0; $0.down = 0; $0.low = -13.7; $0.mid = -9.3; $0.high = -13.71 }
            XCTAssertEqual(db(y[60000...]), -20, accuracy: 0.6, "\(f)")
        }
        // Timeを上げると、つぶれるまでが遅くなる
        func settle(_ t: Double) -> Int { let y = run(sine(600, -6)) { $0.time = t }; let end = db(y[90000...]); return stride(from: 0, to: 90000, by: 96).first { db(y[$0..<($0 + 480)]) < end + 2 } ?? 90000 }
        XCTAssertGreaterThan(settle(800), settle(100) * 2); XCTAssertEqual(run([Float](repeating: 0, count: 999)).map { abs($0) }.max()!, 0)
        let gone = run([Float](repeating: 0, count: 48000).map { _ in Float.random(in: -1e-5...1e-5) }); XCTAssertLessThan(db(gone[24000...]), -80)     // 無音のノイズは上げすぎない
        XCTAssertEqual(out(600, -10) { $0.output = -6 }, out(600, -10) - 6, accuracy: 0.05)
    }
    func testOrderAndMaster() {
        var e = Effects(); e.ott.on = true; e.ott.depth = 30; e.reverb.on = true; e.shock.amount = 80
        let x = tone(0.5) { _ in 220 }
        func go(_ f: Bool) -> [Float] { e.order = f ? FX.voice : FX.standard; var l = x, r: [Float]? = nil; e.apply(&l, &r); return l }
        let a = go(false), b = go(true)
        XCTAssertEqual(a.count, b.count); XCTAssertNotEqual(a, b)
        var o = OTT(); o.on = true; let bank = Bank(Stem(l: x)); var y: [Float] = []
        mixdown([bank], [(1, 1)], fx: MasterFX(ott: o)) { p, _, n in y += UnsafeBufferPointer(start: p, count: n) }
        var l = x, r: [Float]? = nil; o.apply(&l, &r)
        for i in stride(from: 12000, to: 23000, by: 71) where abs(l[i]) < 0.9 { XCTAssertEqual(y[i], l[i], accuracy: 0.05) }
    }
}
