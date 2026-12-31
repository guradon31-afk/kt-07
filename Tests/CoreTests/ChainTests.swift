import XCTest
@testable import Core

final class ChainTests: XCTestCase {
    func db(_ x: ArraySlice<Float>) -> Double { 10 * log10(x.reduce(0) { $0 + Double($1 * $1) } / Double(max(1, x.count)) + 1e-18) }
    func lm(_ x: [Float], _ f: (inout LoudMax) -> Void = { _ in }) -> [Float] { var m = LoudMax(); m.on = true; m.output = 0; f(&m); var l = x, r: [Float]? = x; m.apply(&l, &r); XCTAssertEqual(l, r!); XCTAssertEqual(l.count, x.count); return l }
    func top(_ x: [Float]) -> Float { x.map { abs($0) }.max() ?? 0 }

    func testLoudMax() {
        let song = (0..<96000).map { (i: Int) -> Float in
            let t = Double(i) / 48000, a = sin(2 * .pi * 90 * t) * 0.4, b = sin(2 * .pi * 1700 * t) * 0.2, g = i % 24000 < 3000 ? 1.4 : 0.5
            return Float((a + b) * g)
        }
        for th in [-3.0, -12, -30] { for out in [0.0, -1] {
            let y = lm(song) { $0.threshold = th; $0.output = out }
            XCTAssertLessThanOrEqual(top(y), Float(pow(10, out / 20)) + 1e-6); if th < -3 { XCTAssertGreaterThan(db(y[...]), db(song[...]) + 1) }
        } }
        XCTAssertGreaterThan(db(lm(song) { $0.threshold = -12 }[...]), db(lm(song) { $0.threshold = -3 }[...]) + 1)      // 本物と同じく、大きな音のあとはゆっくり戻る
        // しきい値に届かない音は、位置も形も変わらない
        let quiet = song.map { $0 * 0.3 }, q = lm(quiet) { $0.threshold = 0 }
        for i in stride(from: 0, to: 95000, by: 61) { XCTAssertEqual(q[i], quiet[i], accuracy: 1e-5) }
        // つぶした低音がひずまない
        let x = (0..<96000).map { Float(sin(2 * .pi * 60 * Double($0) / 48000)) * 0.9 }, y = lm(x) { $0.threshold = -6 }
        var a = 0.0, b = 0.0; for i in 48000..<88000 { let p = 2 * .pi * 60 * Double(i) / 48000; a += Double(y[i]) * sin(p); b += Double(y[i]) * cos(p) }
        a /= 20000; b /= 20000; var e = 0.0; for i in 48000..<88000 { let p = 2 * .pi * 60 * Double(i) / 48000; e += pow(Double(y[i]) - a * sin(p) - b * cos(p), 2) }
        let thd = 10 * log10(e / 40000 / ((a * a + b * b) / 2)); print("LOUDMAX distortion", thd, "dB"); XCTAssertLessThan(thd, -40)
    }
    /// 一瞬の大きな音のあと、本物と同じ速さで戻るか（しきい値-12dB。元の音より何dB大きいか）
    func testLoudMaxRelease() {
        let x = (0..<72000).map { (i: Int) -> Float in Float(sin(2 * .pi * Double(i) / 48) * (i >= 24000 && i < 24240 ? 1 : 0.2)) }
        let y = lm(x) { $0.threshold = -12; $0.output = 0 }
        for (ms, want) in [(10, 8.1), (20, 8.5), (100, 8.84)] { let a = 24240 + ms * 48; XCTAssertEqual(db(y[a..<(a + 240)]) - db(x[a..<(a + 240)]), want, accuracy: 1.2, "\(ms)") }
        XCTAssertEqual(db(y[12000..<23000]) - db(x[12000..<23000]), 12, accuracy: 0.2)
    }
    func testISP() {
        // サンプル上は0.707でも、間では1.0になる音
        let x = (0..<48000).map { Float(sin(.pi / 2 * Double($0) + .pi / 4)) }
        func real(_ y: [Float]) -> Double {      // 細かく補間した本当の高さ
            var best = 0.0
            for i in 20000..<20400 { for f in [0.25, 0.5, 0.75] {
                var v = 0.0
                for k in -24...24 { let t = Double(k) - f, w = 0.5 + 0.5 * cos(.pi * t / 25); v += Double(y[i + k]) * sin(.pi * t) / (.pi * t) * w }
                best = max(best, abs(v))
            } }
            return best
        }
        let on = real(lm(x) { $0.threshold = 0 }), off = real(lm(x) { $0.threshold = 0; $0.isp = false })
        print("ISP on", on, "off", off); XCTAssertLessThan(on, 1.03); let hot = x.map { $0 * 1.4 }
        XCTAssertGreaterThan(real(lm(hot) { $0.threshold = 0; $0.isp = false }), 1.3); XCTAssertLessThan(real(lm(hot) { $0.threshold = 0 }), 1.03)
    }
    func testOrder() throws {
        XCTAssertEqual(FX.tidy([.reverb, .eq, .reverb], FX.standard).prefix(3), [.kero, .reverb, .eq]); XCTAssertEqual(Set(FX.tidy([], FX.standard)), Set(FX.allCases))
        var o = FX.standard; o.shift(.kero, -1); XCTAssertEqual(o, FX.standard); o.shift(.kero, 1); XCTAssertEqual(o.prefix(2), [.eq, .kero])
        // 歪ませてから削るか、削ってから歪ませるかで結果が変わる
        var e = Effects(); e.eq.bands = [Band(kind: .highPass, freq: 400, width: EQ.round)]; e.shock.amount = 100
        func go(_ a: [FX]) -> [Float] { e.order = a; var l = tone(0.5) { _ in 110 }, r: [Float]? = nil; e.apply(&l, &r); return l }
        XCTAssertNotEqual(go([.eq, .shock]), go([.shock, .eq]))
        // 前の版の設定を引き継ぐ
        var p = Project(name: "a"); p.tracks = [Track(name: "x"), Track(name: "y")]
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]; var ts = j["tracks"] as! [[String: Any]]
        for k in 0..<2 { var f = ts[k]["fx"] as! [String: Any]; f["order"] = nil; f["max"] = nil; f["loudFirst"] = k == 0; ts[k]["fx"] = f }
        j["tracks"] = ts; j["max"] = nil; j["masterOrder"] = nil
        let d = try decodeProject(JSONSerialization.data(withJSONObject: j))
        XCTAssertEqual(d.tracks[0].fx.order, FX.voice); XCTAssertEqual(d.tracks[1].fx.order, FX.standard); XCTAssertEqual(d.masterOrder, FX.master)
        p.tracks[0].fx.order = FX.voice; XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
    }
    func testMasterOrder() {
        let x = tone(0.5) { _ in 220 }, b = Bank(Stem(l: x))
        func mix(_ f: MasterFX) -> [Float] { var o: [Float] = []; mixdown([b], [(1, 1)], fx: f) { p, _, n in o += UnsafeBufferPointer(start: p, count: n) }; return o }
        var m = MasterFX(); m.max.on = true; m.max.threshold = 0; m.max.output = 0; m.peak.on = true; m.peak.threshold = 0; m.peak.ceiling = 0
        let y = mix(m); XCTAssertEqual(y.count, x.count)
        for i in stride(from: 500, to: 23000, by: 37) { XCTAssertEqual(y[i], x[i], accuracy: 0.03) }        // 2つかけても遅れない
        m.max.threshold = -20; m.shock.amount = 100; let one = mix(m); m.order = [.max, .peak, .shock, .ott]; XCTAssertNotEqual(mix(m), one)
    }
}

final class HarmonyTests: XCTestCase {
    let C = MusicKey(root: 0, minor: false)
    func testKey() {
        func w(_ p: [Int]) -> [(pitch: Int, weight: Double)] { p.map { (pitch: $0, weight: 1) } }
        XCTAssertEqual(MusicKey.detect(w([60, 62, 64, 65, 67, 69, 71, 72, 67, 64, 60, 60])), C)
        XCTAssertEqual(MusicKey.detect(w([69, 71, 72, 74, 76, 77, 80, 81, 76, 72, 69, 69])), MusicKey(root: 9, minor: true))
        XCTAssertEqual(MusicKey.detect(w([62, 64, 66, 67, 69, 71, 73, 74, 69, 66, 62])), MusicKey(root: 2, minor: false)); XCTAssertNil(MusicKey.detect(w([60, 60])))
    }
    func testThirds() {
        XCTAssertEqual([60, 62, 64, 65, 67, 69, 71].map { C.shift($0, 2) }, [4, 3, 3, 4, 4, 3, 3])
        XCTAssertEqual([60, 62, 64, 65, 67, 69, 71].map { C.shift($0, -2) }, [-3, -3, -4, -3, -3, -4, -4])
        XCTAssertEqual(C.shift(64, 7), 12); XCTAssertEqual(C.shift(60, 5), 9); XCTAssertEqual(C.shift(71, 4), 6); XCTAssertEqual(C.shift(61, -2), -4)
        for k in MusicKey.all { for p in 40..<90 { for s in [2, -2, 4, 5, -5] {
            let d = k.shift(p, s); XCTAssertEqual(d.signum(), s.signum()); XCTAssertTrue((3...9).contains(abs(d)))
            if k.scale.contains(p % 12) { XCTAssertTrue(k.scale.contains(((p + d) % 12 + 12) % 12)) }
        } } }
    }
    func testTracks() {
        var p = Project(name: ""); var t = Track(name: "声"); t.volume = -2
        t.notes = [60, 62, 64, 65].enumerated().map { Note(beat: Double($0.offset), length: 1, pitch: $0.element) }
        p.tracks = [t]; var plan = HarmonyPlan(); plan.key = C
        let h = p.harmonies(t, plan)
        XCTAssertEqual(h.map(\.name), ["声 3度上", "声 3度下"]); XCTAssertEqual(h[0].notes.map(\.pitch), [64, 65, 67, 69]); XCTAssertEqual(h[1].notes.map(\.pitch), [57, 59, 60, 62])
        XCTAssertEqual(h[0].volume, -10); XCTAssertEqual(h.map(\.pan), [-0.4, 0.4]); XCTAssertNotEqual(h[0].id, t.id)
        // 音声アイテムでも、元の音程から正しい高さになる
        let c = Clip(name: "c", media: UUID(), start: 0, vowel: 0, end: 1, root: 57.2); p.clips = [c]
        var a = Track(name: "a", mode: .items); a.items = [Item(beat: 0, length: 1, takes: [Take(clip: c.id, pitch: 3)]), Item(beat: 1, length: 1, takes: [Take(clip: c.id, pitch: 5)])]
        XCTAssertEqual(p.harmonies(a, plan)[0].items.map(\.take.pitch), [7, 8]); XCTAssertNotEqual(p.harmonies(a, plan)[0].items[0].id, a.items[0].id)
        // 伴奏が半音でぶつかるとき（Cメジャーの曲のE7：ソ#）だけ避ける
        var b = Track(name: "b"); b.notes = [52, 56, 59, 62].map { Note(beat: 2, length: 1, pitch: $0) }; p.tracks.append(b)
        XCTAssertEqual(p.harmonies(t, plan)[0].notes.map(\.pitch), [64, 65, 68, 69])
        plan.chords = false; XCTAssertEqual(p.harmonies(t, plan)[0].notes.map(\.pitch), [64, 65, 67, 69])
        var d = t; d.mode = .oneShot; XCTAssertTrue(p.harmonies(d, plan).isEmpty)
    }
    func testSung() {       // ド→レと歌う声に、揺れを残したまま3度上を付ける
        let x = tone(1) { hz(($0 < 0.5 ? 60 : 62) + 0.3 * sin($0 * 35)) }, t = detectPitch(x)
        var e = VoiceEdit(start: 0, end: 1); e.harmonize(t.f0, key: C, steps: 2)
        let y = render(e, Stereo(l: x, r: nil), Voice(x, vowelSeconds: 0, root: 60, pitch: t)).l, f = detectPitch(y).f0
        func mid(_ r: Range<Int>) -> Double { let v = f[r].filter { $0 > 0 }.map { midi($0) }.sorted(); return v[v.count / 2] }
        XCTAssertEqual(mid(15..<85), 64, accuracy: 0.25); XCTAssertEqual(mid(115..<185), 65, accuracy: 0.25)
        let v = f[20..<80].map { midi($0) }; XCTAssertGreaterThan(v.max()! - v.min()!, 0.4)
    }
}
