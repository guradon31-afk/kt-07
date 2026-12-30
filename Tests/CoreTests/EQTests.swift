import XCTest
@testable import Core

final class EQTests: XCTestCase {
    private func tone(_ f: Double, _ n: Int = 48000) -> [Float] { (0..<n).map { Float(0.1 * sin(2 * .pi * f * Double($0) / sampleRate)) } }
    private func level(_ x: [Float]) -> Double { let t = x[(x.count / 2)...]; return 10 * log10(t.reduce(0.0) { $0 + Double($1 * $1) } / Double(t.count)) }
    func testCurveMatchesSound() {
        var e = EQ(bands: Band.Kind.allCases.enumerated().map { Band(kind: $1, freq: [500, 120, 7000, 60, 15000, 2500, 900][$0], gain: 5, width: 1.2) }); e.bands[6].on = false; e.gain = -2
        for f in [100.0, 500, 1000, 5000, 12000] {
            let x = tone(f); var y = x, r: [Float]?; e.apply(&y, &r); XCTAssertEqual(level(y) - level(x), e.curve([f])[0], accuracy: 0.05, "\(f)")
        }
        XCTAssertFalse(EQ().works); XCTAssertEqual(Set(EQ().curve([20, 1000, 20000])), [0]); XCTAssertEqual(Band(kind: .band, freq: 1000, gain: 6).filter.db(at: 1000), 6, accuracy: 1e-9)
        for w in [0.05, 1, 4] { for k in Band.Kind.allCases { for f in [20.0, 20000] { XCTAssertTrue(Band(kind: k, freq: f, gain: 24, width: w).filter.db(at: 1000).isFinite) } } }
    }
    func testOldValues() throws {
        // 前の版の保存ファイルを開いても、同じ音になる
        var p = Project(name: "a"); var t = Track(name: "t", mode: .items); t.items = [Item(beat: 0, length: 1)]; t.items[0].fx = Effects(); p.tracks = [t]
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any], ts = j["tracks"] as! [[String: Any]]
        func age(_ f: Any?) -> [String: Any] { var f = f as! [String: Any]; f["eq"] = nil; f["lowCut"] = 90.0; f["low"] = 4.0; f["mid"] = -3.0; f["midFreq"] = 1200.0; f["high"] = 5.0; return f }
        ts[0]["fx"] = age(ts[0]["fx"]); var i = ts[0]["items"] as! [[String: Any]]; i[0]["fx"] = age(i[0]["fx"]); ts[0]["items"] = i; j["tracks"] = ts
        let q = try decodeProject(JSONSerialization.data(withJSONObject: j)), e = q.tracks[0].fx.eq; XCTAssertEqual(e, q.tracks[0].items[0].fx?.eq)
        let old = [Biquad(.highPass, 90), Biquad(.lowShelf, 150, db: 4), Biquad(.peak, 1200, db: -3, q: 1), Biquad(.highShelf, 6000, db: 5)]
        for f in [30.0, 90, 150, 400, 1200, 3000, 6000, 15000] { XCTAssertEqual(e.curve([f])[0], old.reduce(0) { $0 + $1.db(at: f) }, accuracy: 1e-6) }
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(q)), q); XCTAssertNil(EQ(old: ["low": 0.0])); XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)).tracks[0].fx, Effects())
    }
    func testSpectrum() {
        let s = Spectrum(), k = Double(341) / 8192 * sampleRate, d = s.decibels(tone(k, 8192), at: [k, k * 2, 60]); XCTAssertEqual(d[0], -20, accuracy: 0.1); XCTAssertLessThan(d[1], -80); XCTAssertLessThan(d[2], -80)
        XCTAssertEqual(s.decibels([], at: [100]), [-160])
        let hz = (0..<160).map { 20 * pow(1000, Double($0) / 159) }, w = s.decibels(tone(9000, 8192), at: hz); XCTAssertEqual(w.max()!, -20, accuracy: 1.6); XCTAssertEqual(hz[w.indices.max { w[$0] < w[$1] }!], 9000, accuracy: 300)
    }
    func testMaster() throws {
        // 再生用の処理は、まとめて計算したときと同じ音になる
        var e = EQ(); e.bands[1].gain = 6; e.bands[4].gain = -4; e.gain = 1.5; e.bands.append(Band(kind: .highPass, freq: 80, width: EQ.round))
        let x = (0..<48000).map { _ in Float.random(in: -0.1...0.1) }; var a = x, b: [Float]? = x; e.apply(&a, &b)
        func run(_ u: EQUnit, _ x: [Float]) -> [Float] {
            var l = x, r = x, at = 0
            while at < x.count { let n = min(441, x.count - at); l.withUnsafeMutableBufferPointer { p in r.withUnsafeMutableBufferPointer { q in u.process(p.baseAddress! + at, q.baseAddress! + at, n) } }; at += n }
            XCTAssertEqual(l, r); return l
        }
        let gap: Float = zip(run(EQUnit(e), x), a).map { abs($0 - $1) }.max()!; XCTAssertLessThan(gap, 1e-5); XCTAssertEqual(run(EQUnit(), x), x)
        // 鳴らしている途中で大きく変えても、音が飛ばない
        let s = tone(200), u = EQUnit(), one = run(u, s); var h = EQ(); h.bands[1] = Band(freq: 200, gain: 24, width: 0.3); u.set(h); let two = run(u, s); u.set(EQ()); let three = run(u, s), all = one + two + three
        let jump: Float = zip(all.dropFirst(), all).map { abs($0 - $1) }.max()!, most: Float = 0.0503; XCTAssertLessThan(jump, most); XCTAssertEqual(level(two) - level(s), 24, accuracy: 0.1); XCTAssertEqual(level(three), level(s), accuracy: 0.01)
        // 前の版の並びでは最初に入る
        XCTAssertEqual(FX.tidy([.shock, .ott, .peak, .max], FX.master), [.eq, .shock, .ott, .peak, .max])
        var p = Project(name: "a"); p.eq = e; XCTAssertEqual(p.masterFX.eq, e); XCTAssertTrue(p.masterFX.isOn); XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]; j["eq"] = nil; XCTAssertEqual(try decodeProject(JSONSerialization.data(withJSONObject: j)).eq, EQ())
        var o: [Float] = []; mixdown([Bank(Stem(l: s))], [(1, 1)], fx: MasterFX(eq: { var q = EQ(); q.gain = -6; return q }())) { c, _, n in o += UnsafeBufferPointer(start: c, count: n) }; XCTAssertEqual(level(o) - level(s), -6, accuracy: 0.1)
    }
    func testParts() {
        func c(_ i: Int, _ f: Double) -> Double { EQ(bands: EQ.parts[i].bands).curve([f])[0] }
        XCTAssertEqual(EQ.parts.count, 9); for p in EQ.parts { XCTAssertTrue(EQ(bands: p.bands).works); XCTAssertLessThan(EQ(bands: p.bands).curve([30, 100, 500, 1000, 5000, 15000]).max()!, 3.5, p.name) }
        XCTAssertEqual(c(0, 894), -5, accuracy: 0.05); XCTAssertEqual(c(0, 60), 0, accuracy: 0.3); XCTAssertEqual(c(0, 12000), 0, accuracy: 0.3); XCTAssertEqual(c(1, 89), -6, accuracy: 0.4)
        XCTAssertEqual(c(2, 270), -3, accuracy: 0.1); XCTAssertLessThan(c(2, 100), -30); XCTAssertEqual(c(2, 1000), 0, accuracy: 0.2); XCTAssertLessThan(c(8, 200), -28)
        XCTAssertEqual(c(5, 100), 0, accuracy: 0.2); XCTAssertLessThan(c(5, 15000), -12)
    }
}
