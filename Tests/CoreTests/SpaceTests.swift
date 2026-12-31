import XCTest
@testable import Core

final class SpaceTests: XCTestCase {
    func db(_ x: ArraySlice<Float>) -> Double { 10 * log10(x.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, x.count)) + 1e-18) }
    func rv(_ x: [Float], _ f: (inout Reverb) -> Void) -> ([Float], [Float]) {
        var v = Reverb(); v.on = true; f(&v); var l = x, r: [Float]? = nil; v.apply(&l, &r); return (l, r!)
    }
    func testReverbTime() {
        var x = [Float](repeating: 0, count: 4800); for i in 0..<2400 { x[i] = Float.random(in: -0.5...0.5) }
        for k in Reverb.Kind.allCases { for T in [0.6, 2.0] {
            let (l, r) = rv(x) { $0.kind = k; $0.decay = T; $0.damping = 0; $0.dry = 0; $0.wet = 100; $0.preDelay = 0; $0.early = 0 }
            XCTAssertGreaterThan(l.count, Int(T * 48000)); XCTAssertFalse(l.contains { !$0.isFinite })
            // 30dB下がるまでの時間から60dBの時間を求める
            let step = 1200, e = stride(from: 4800, to: l.count - step, by: step).map { db(l[$0..<($0 + step)]) }
            let from = e[2], hit = e.indices.first { $0 > 2 && e[$0] < from - 30 } ?? e.count
            XCTAssertEqual(Double((hit - 2) * step) / 48000 * 2, T, accuracy: T * 0.3, "\(k) \(T)")
            // 左右は似すぎず、大きさはそろう
            XCTAssertEqual(db(l[4800..<28800]), db(r[4800..<28800]), accuracy: 3)
            var c = 0.0; for i in 4800..<28800 { c += Double(l[i] * r[i]) }
            XCTAssertLessThan(abs(c / 24000 / pow(10, (db(l[4800..<28800]) + db(r[4800..<28800])) / 20)), 0.6)
        } }
    }
    func testReverbControls() {
        var x = [Float](repeating: 0, count: 48000); x[100] = 1
        let (l, _) = rv(x) { $0.preDelay = 100; $0.dry = 0; $0.wet = 100 }
        XCTAssertLessThan(l[0..<4900].map { abs($0) }.max()!, 1e-4); XCTAssertGreaterThan(l[4900..<9000].map { abs($0) }.max()!, 0.005)
        let (d, _) = rv(x) { $0.wet = 0 }; XCTAssertEqual(d[100], 1); XCTAssertEqual(d[200], 0)
        func bright(_ damp: Double) -> Double {
            let y = rv(x) { $0.damping = damp; $0.dry = 0; $0.early = 0; $0.highCut = 20000 }.0, z = Array(y[14000..<30000])
            let diff = zip(z, z.dropFirst()).map { $1 - $0 }; return db(diff[...]) - db(z[...])
        }
        XCTAssertGreaterThan(bright(0), bright(80) + 6)
        let v = tone(1) { _ in 220 }, t = Date(), (w, _) = rv(v) { $0.dry = 0; $0.wet = 100 }
        print("REVERB level", db(w[12000..<48000]) - db(v[12000...]), "PERF 3.4s in", Date().timeIntervalSince(t))
        XCTAssertEqual(db(w[12000..<48000]) - db(v[12000...]), 0, accuracy: 7)
    }
    func ch(_ x: [Float], _ f: (inout Chorus) -> Void) -> ([Float], [Float]) {
        var v = Chorus(); v.on = true; f(&v); var l = x, r: [Float]? = nil; v.apply(&l, &r); return (l, r!)
    }
    func testChorus() {
        let x = tone(2) { _ in 220 }
        for n in 1...6 {
            let (l, r) = ch(x) { $0.voices = n; $0.dry = 0; $0.wet = 100; $0.levelDepth = 0 }
            XCTAssertEqual(l.count, x.count); XCTAssertNotEqual(l, r)
            XCTAssertEqual(db(l[24000...]), db(x[24000...]), accuracy: 4.5, "\(n)")
            let c = cents(l, 57).sorted(); XCTAssertEqual(c[c.count / 2], 0, accuracy: 25)
        }
        // 1声だけなら、設定した幅で音程が揺れる
        let c = cents(ch(x) { $0.voices = 1; $0.dry = 0; $0.wet = 100; $0.depth = 60; $0.rate = 2; $0.levelDepth = 0 }.0, 57).dropFirst(20).sorted()
        print("CHORUS swing", c[c.count / 50], c[c.count * 49 / 50]); XCTAssertEqual(c[c.count * 49 / 50], 30, accuracy: 9); XCTAssertEqual(c[c.count / 50], -30, accuracy: 9)
        // 雑音に掛けても、特定の高さがごっそり消えない（1/3オクターブごと）
        let noise = (0..<96000).map { _ in Float.random(in: -0.3...0.3) }, y = ch(noise) { $0.wet = 100; $0.lowCut = 20; $0.highCut = 20000 }.0
        for f in [300.0, 600, 1200, 2400, 4800] {
            var a = noise, b = y; let q = [Biquad(.highPass, f / 1.12), Biquad.lowPass(f * 1.12)]; for k in q { k.run(&a); k.run(&b) }
            XCTAssertGreaterThan(db(b[24000...]) - db(a[24000...]), -3, "\(f)")
        }
    }
    func testMatches() {
        // 本物を測った値：4声・揺れ20%の響きは約12msに散り、左右の似方は広がり50%で0.84、100%で0。大きさは変わらない
        let noise = (0..<96000).map { _ in Float.random(in: -0.3...0.3) }
        for (w, alike) in [(0.0, 1.0), (50, 0.84), (100, 0)] {
            let (l, r) = ch(noise) { $0.voices = 4; $0.rate = 1; $0.depth = 20; $0.levelRate = 1; $0.levelDepth = 50; $0.lowCut = 20; $0.highCut = 20_000; $0.width = w; $0.wet = 100; $0.dry = 0 }
            var c = 0.0; for i in l.indices { c += Double(l[i] * r[i]) }
            XCTAssertEqual(c / 96000 / pow(10, (db(l[...]) + db(r[...])) / 20), alike, accuracy: 0.08); XCTAssertEqual(db(l[...]), db(noise[...]) - 1.4, accuracy: 0.6)      // 本物も、20kHzより上が落ちる分だけ下がる
        }
        // KarmaFX型：Wet 100の一瞬の音に対する大きさ
        var x = [Float](repeating: 0, count: 100); x[0] = 1
        var v = Reverb(); v.on = true; v.pick(.karma); v.wet = 100 / 1.27; v.dry = 0; var l = x, r: [Float]? = nil; v.apply(&l, &r)
        for (ms, want) in [(100, -40.6), (200, -44.7), (300, -49.0), (400, -53.1)] { let a = ms * 48; XCTAssertEqual((db(l[a..<(a + 960)]) + db(r![a..<(a + 960)])) / 2, want, accuracy: 1.5, "\(ms)") }
    }
    func testPeak() {
        let x = (0..<48000).map { Float(sin(Double($0) * 0.05)) * ($0 % 12000 < 1000 ? 0.9 : 0.2) }
        var l = x, r: [Float]? = x; var p = Peak(); p.on = true; p.threshold = -12; p.ceiling = -1; p.release = 40; p.apply(&l, &r)
        XCTAssertEqual(l.count, x.count); XCTAssertEqual(l, r!)
        XCTAssertLessThanOrEqual(l.map { abs($0) }.max()!, Float(pow(10, -1.0 / 20)) + 0.002)
        let g = db(l[8000..<11000]) - db(x[8000..<11000]); XCTAssertEqual(g, 11, accuracy: 0.8)      // 小さい所は12-1dB上がる
        // しきい値も天井も0dBなら、位置も形も変わらない
        var a = x, b: [Float]? = nil; p.threshold = 0; p.ceiling = 0; p.apply(&a, &b); XCTAssertNil(b)
        for i in stride(from: 0, to: 47000, by: 83) { XCTAssertEqual(a[i], x[i], accuracy: 1e-4) }
        // マスターでも遅れずに出る
        let bank = Bank(Stem(l: x)); var o: [Float] = []; mixdown([bank], [(1, 1)], fx: MasterFX(peak: p)) { c, _, n in o += UnsafeBufferPointer(start: c, count: n) }
        XCTAssertEqual(o.count, x.count); for i in stride(from: 1000, to: 47000, by: 83) { XCTAssertEqual(o[i], x[i], accuracy: 1e-3) }
    }
    func testChain() {
        var e = Effects(); e.chorus.on = true; e.reverb.on = true; e.peak.on = true; e.shock.amount = 30; e.attack = 20
        var l = tone(0.5) { _ in 220 }, r: [Float]? = nil; let n = l.count; e.apply(&l, &r)
        XCTAssertGreaterThan(l.count, n + 90000); XCTAssertEqual(l.count, r!.count); XCTAssertLessThan(l.map { abs($0) }.max()!, 1)
        var s = [Float](repeating: 0, count: 100), q: [Float]? = nil; e.apply(&s, &q); XCTAssertEqual(s.map { abs($0) }.max()!, 0)
    }
}
