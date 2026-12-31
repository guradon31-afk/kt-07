import XCTest
@testable import Core

final class ItemTests: XCTestCase {
    var media = Media(name: "m", file: "f", duration: 2, hasVideo: false)
    var data = Stereo(l: [], r: nil)
    func setup(_ x: [Float]) -> Project {
        data = Stereo(l: x, r: x.map { $0 * 0.5 }); media.duration = Double(x.count) / sampleRate
        var p = Project(name: ""); p.tempo = [.init(beat: 0, bpm: 60)]; p.media = [media]; return p     // 1拍=1秒
    }
    func render(_ p: Project, _ items: [Item], _ edit: (inout Track) -> Void = { _ in }) async throws -> Stem {
        var t = Track(name: "", mode: .items); t.items = items; edit(&t)
        var c = ItemCache(); let d = data
        return try await renderItems(t, p, &c) { _, a, b in
            let i = Int((a * sampleRate).rounded()), j = Int((b * sampleRate).rounded())
            return Stereo(l: Array(d.l[i..<min(j, d.l.count)]), r: d.r.map { Array($0[i..<min(j, d.l.count)]) })
        }
    }
    func item(_ b: Double, _ n: Double, _ f: (inout Take) -> Void = { _ in }) -> Item {
        var t = Take(media: media.id, method: .music); f(&t)
        return Item(beat: b, length: n, takes: [t], fadeIn: Fade(length: 0), fadeOut: Fade(length: 0))
    }

    func testFadeShapes() {
        for s in FadeShape.allCases { for c in [-1.0, -0.4, 0, 0.6, 1] {
            let f = Fade(length: 1, shape: s, curve: c); var last = 0.0
            for k in 0...100 { let g = f.gain(Double(k) / 100); XCTAssertGreaterThanOrEqual(g, last - 1e-9); last = g }
            XCTAssertEqual(f.gain(0), 0); XCTAssertEqual(f.gain(1), 1)
        } }
        XCTAssertGreaterThan(Fade(curve: 0.5).gain(0.5), 0.5); XCTAssertLessThan(Fade(curve: -0.5).gain(0.5), 0.5)
        let (a, b) = fitted(Fade(length: 3), Fade(length: 1), 2); XCTAssertEqual(a.length, 1.5); XCTAssertEqual(b.length, 0.5)
    }
    func testPlainAndFade() async throws {
        let p = setup([Float](repeating: 0.5, count: 96000))
        var i = item(1, 1); i.fadeIn = Fade(length: 0.5, shape: .fast); i.fadeOut = Fade(length: 0.25)
        let s = try await render(p, [i])
        XCTAssertEqual(s.l.count, 96000); XCTAssertEqual(s.l[47999], 0)
        XCTAssertEqual(s.l[48000 + 12000], 0.5 * Float(sin(Double.pi / 4)), accuracy: 1e-3)
        XCTAssertEqual(s.l[48000 + 30000], 0.5); XCTAssertEqual(s.r![48000 + 30000], 0.25)
        XCTAssertEqual(s.l[96000 - 6000], 0.25, accuracy: 1e-3)
        // トラック共通フェードが優先
        let t = try await render(p, [i]) { $0.fadeOn = true; $0.fadeIn = Fade(length: 0); $0.fadeOut = Fade(length: 0) }
        XCTAssertEqual(t.l[48000], 0.5)
    }
    func testCrossfade() async throws {
        let p = setup([Float](repeating: 0.5, count: 96000))
        let s = try await render(p, [item(0, 1), item(0.5, 1)])
        for i in stride(from: 100, to: 71000, by: 997) { XCTAssertEqual(s.l[i], 0.5, accuracy: 1e-3) }   // 直線どうしは一定
        var q = p; q.overlap = .mix
        let m = try await render(q, [item(0, 1), item(0.5, 1)]); XCTAssertEqual(m.l[36000], 1)
        q.overlap = .cut
        let c = try await render(q, [item(0, 1), item(0.5, 1)]); XCTAssertEqual(c.l[36000], 0.5)
    }
    func testReverseLoopSection() async throws {
        let p = setup((0..<48000).map { Float($0) / 48000 })
        let r = try await render(p, [item(0, 0.5) { $0.reverse = true }])
        XCTAssertEqual(r.l[0], 47999 / 48000, accuracy: 1e-5); XCTAssertEqual(r.l[20000], 27999 / 48000, accuracy: 1e-5)
        var lp = item(0, 2.5) { $0.offset = 0.25 }; lp.loop = true
        let l = try await render(p, [lp]); XCTAssertEqual(l.l.count, 120000)
        XCTAssertEqual(l.l[36000 + 48000 + 10], 10 / 48000, accuracy: 1e-5)
        var sc = item(0, 1) { $0.section = true; $0.sectionStart = 0.5; $0.sectionLength = 0.1; $0.sectionFade = 0 }; sc.loop = true
        let s = try await render(p, [sc]); XCTAssertEqual(s.l[4800 * 3 + 5], 24005 / 48000, accuracy: 1e-5)
        let e = try await render(p, [item(0, 3)]); XCTAssertEqual(e.l[60000], 0)   // 足りない分は無音
        let ch = try await render(p, [item(0, 0.5) { $0.channels = .swap; $0.invert = true; $0.pan = 1 }])
        XCTAssertEqual(ch.l[9000], 0); XCTAssertEqual(ch.r![9000], -9000 / 48000, accuracy: 1e-5)
    }
    func testPitchRate() async throws {
        let p = setup(tone(2) { _ in 220 })       // A3 = 57
        func check(_ sec: Double, _ want: Double, line: UInt = #line, _ f: (inout Take) -> Void) async throws {
            let s = try await render(p, [item(0, sec, f)])
            XCTAssertEqual(s.l.count, Int(sec * 48000), line: line)
            let c = cents(Array(s.l.prefix(Int(sec * 48000))), want).sorted()
            XCTAssertEqual(c[c.count / 2], 0, accuracy: 12, line: line)
            XCTAssertGreaterThan(s.l[(s.l.count - 9000)...].map { abs($0) }.max()!, 0.1, line: line)
            XCTAssertLessThan(s.l.map { abs($0) }.max()!, 1.2, line: line)
        }
        for m in [PitchMethod.voice, .speech, .music, .light] {
            try await check(1.8, 64) { $0.method = m; $0.pitch = 7 }
            try await check(1.8, 50) { $0.method = m; $0.pitch = -7 }
            try await check(3.6, 57) { $0.method = m; $0.rate = 0.5 }
            try await check(1.2, 57) { $0.method = m; $0.rate = 1.5 }
            try await check(3.6, 45) { $0.method = m; $0.rate = 0.5; $0.keepPitch = false }
        }
        try await check(0.9, 69) { $0.method = .tape; $0.pitch = 12 }
        try await check(0.8, 62) { $0.method = .voice; $0.pitch = 5; $0.flatten = true }
    }
    func level(_ x: ArraySlice<Float>, _ f: Double) -> Double {      // ある高さの音の強さ
        var a = 0.0, b = 0.0
        for (i, v) in x.enumerated() {
            let w = 0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(x.count)), p = 2 * .pi * f * Double(i) / sampleRate
            a += Double(v) * w * cos(p); b += Double(v) * w * sin(p)
        }
        return hypot(a, b) * 4 / Double(x.count)
    }
    func testChord() async throws {
        let p = setup((0..<96000).map { i in Float([60.0, 64, 67].reduce(0) { $0 + 0.2 * sin(2 * .pi * hz($1) * Double(i) / sampleRate) }) })
        for (pitch, rate) in [(5.0, 1.0), (-4, 1), (0, 0.6), (3, 1.4)] {
            let s = try await render(p, [item(0, 1.2) { $0.pitch = pitch; $0.rate = rate }])
            XCTAssertEqual(s.l.count, 57600)
            for k in [60.0, 64, 67] {
                XCTAssertEqual(level(s.l[12000..<50000], hz(k + pitch)), 0.2, accuracy: 0.03, "\(k) \(pitch) \(rate)")
                XCTAssertEqual(level(s.r![12000..<50000], hz(k + pitch)), 0.1, accuracy: 0.015)      // 左右の比も保つ
            }
        }
    }
    func testShortMusic() async throws {
        let p = setup(tone(0.06) { _ in 440 })
        let s = try await render(p, [item(0, 0.06) { $0.pitch = 3 }])
        XCTAssertEqual(s.l.count, 2880, accuracy: 1); XCTAssertGreaterThan(s.l.map { abs($0) }.max()!, 0.15)
    }
    func testAttack() async throws {        // 出だしの位置がずれない
        let p = setup([Float](repeating: 0, count: 24000) + tone(0.5) { _ in 220 })
        for m in PitchMethod.allCases where m != .tape {
            let s = try await render(p, [item(0, 0.9) { $0.method = m; $0.pitch = 4 }])
            let first = s.l.firstIndex { abs($0) > 0.1 } ?? 0
            XCTAssertEqual(Double(first), 24000, accuracy: 1500, "\(m)")
        }
    }
    func testSpeech() async throws {        // 子音の長さは変えず、母音だけ伸びる
        var g = SystemRandomNumberGenerator()
        let noise = (0..<9600).map { _ in Float.random(in: -0.2...0.2, using: &g) }
        let p = setup(noise + tone(0.4) { _ in 220 } + noise)       // 0.2 + 0.4 + 0.2秒
        func start(_ m: PitchMethod) async throws -> Double {
            let s = try await render(p, [item(0, 1.6) { $0.method = m; $0.rate = 0.5 }])
            let f = detectPitch(s.l).f0
            return Double(f.indices.first { i in i + 4 < f.count && f[i..<(i + 4)].allSatisfy { abs($0 - 220) < 8 } } ?? 0) * 0.005
        }
        let a = try await start(.speech), b = try await start(.voice)
        XCTAssertEqual(a, 0.2, accuracy: 0.04); XCTAssertEqual(b, 0.4, accuracy: 0.04)
    }
    func testLibraries() async throws {
        let p = setup(tone(1) { _ in 220 })
        for m in PitchMethod.allCases where m.library { for rate in [0.5, 1, 1.6] { for pitch in [-7.0, 0, 5] {
            let n = 0.95 / rate, s = try await render(p, [item(0, n) { $0.method = m; $0.rate = rate; $0.pitch = pitch }])
            XCTAssertEqual(s.l.count, Int(n * 48000)); XCTAssertFalse(s.l.contains { !$0.isFinite })
            let part = s.l[(s.l.count / 4)..<(s.l.count * 3 / 4)], loud = (part.reduce(0) { $0 + Double($1 * $1) } / Double(part.count)).squareRoot()
            XCTAssertEqual(loud, 0.26, accuracy: 0.07, "\(m) \(rate) \(pitch)")
            let c = cents(s.l, 57 + pitch).sorted(); XCTAssertEqual(c[c.count / 2], 0, accuracy: 10, "\(m) \(rate) \(pitch)")
        } } }
        for m in PitchMethod.allCases where m.library {     // 短すぎる音でも落ちない
            for len in [0.001, 0.02, 0.1] { _ = try await render(p, [item(0, len) { $0.method = m; $0.pitch = 3; $0.rate = 0.7 }]) }
            let t = Date(); _ = try await render(p, [item(0, 0.95) { $0.method = m; $0.pitch = 4 }]); print("PERF", m, Date().timeIntervalSince(t))
        }
    }
    func testStretchLength() async throws {
        let p = setup(tone(1) { _ in 220 })
        for m in StretchMode.allCases { for rate in [0.25, 0.7, 1.6] { for pitch in [0.0, 5] {
            let n = 0.95 / rate
            let s = try await render(p, [item(0, n) { $0.stretch = m; $0.rate = rate; $0.pitch = pitch }])
            XCTAssertEqual(s.l.count, Int(n * 48000), "\(m)")
            XCTAssertLessThan(s.l.map { abs($0) }.max()!, 2.2, "\(m) \(rate)")
            let part = s.l[(s.l.count / 4)..<(s.l.count * 3 / 4)]
            let loud = (part.reduce(0) { $0 + Double($1 * $1) } / Double(part.count)).squareRoot()
            XCTAssertEqual(loud, 0.26, accuracy: 0.09, "\(m) \(rate)")
            if m != .smear && m != .grain {
                let c = cents(s.l, 57 + pitch).sorted(); XCTAssertEqual(c[c.count / 2], 0, accuracy: 12, "\(m) \(rate) \(pitch)")
            }
        } } }
    }
    func testKeepAttack() async throws {
        // 0.25秒ごとの打撃音
        var x = [Float](repeating: 0, count: 48000)
        for k in 0..<4 { for j in 0..<9000 { x[1000 + k * 12000 + j] += Float(sin(Double(j) * 0.05) * exp(-Double(j) / 1800)) * 0.7 } }
        XCTAssertEqual(attacks(x).count, 4)
        for (a, b) in zip(attacks(x), [1000, 13000, 25000, 37000]) { XCTAssertEqual(a, b, accuracy: 40) }
        let p = setup(x)
        func early(_ m: StretchMode) async throws -> Double {      // 出だしの直前ににじんだ音の割合
            let s = try await render(p, [item(0, 1.9) { $0.stretch = m; $0.rate = 0.5 }])
            var pre = 0.0, post = 0.0
            for k in 1..<4 { let h = (m == .attack ? attacks(s.l)[k] : 2 * (1000 + k * 12000))
                for j in 200..<1200 { pre += Double(s.l[h - j] * s.l[h - j]); post += Double(s.l[h + j] * s.l[h + j]) } }
            return pre / post
        }
        let s = try await render(p, [item(0, 1.9) { $0.stretch = .attack; $0.rate = 0.5 }])
        for (a, b) in zip(attacks(s.l), [2000, 26000, 50000, 74000]) { XCTAssertEqual(Double(a), Double(b), accuracy: 2500) }
        let a = try await early(.attack), b = try await early(.smooth)
        print("PREECHO attack", a, "smooth", b); XCTAssertLessThan(a, b * 0.5)
    }
    func testLoopStretch() async throws {
        let x = tone(0.5) { 220 + $0 * 2 }, p = setup(x)
        let s = try await render(p, [item(0, 2) { $0.stretch = .loop; $0.rate = 0.25 }])
        for i in stride(from: 0, to: 4800, by: 97) { XCTAssertEqual(s.l[i], x[i], accuracy: 1e-5) }        // 出だしは元のまま
        for i in stride(from: 100, to: 2400, by: 97) {    // 終わりも（端数の調整で3サンプルまでのずれは許す）
            // ずれの途中の値も許すため、前後3サンプルの範囲に収まるかで見る
            let near = x[(24000 - i - 3)...(24000 - i + 3)]
            XCTAssertGreaterThan(s.l[96000 - i], near.min()! - 0.02); XCTAssertLessThan(s.l[96000 - i], near.max()! + 0.02)
        }
        var jump: Float = 0; for i in 1..<s.l.count { jump = max(jump, abs(s.l[i] - s.l[i - 1])) }
        var was: Float = 0; for i in 1..<x.count { was = max(was, abs(x[i] - x[i - 1])) }
        XCTAssertLessThan(jump, was * 1.5)                          // つなぎ目でプツッと鳴らない
    }
    func testFit() {
        var p = setup([Float](repeating: 0, count: 48000)); let k = Clip(name: "c", media: media.id, start: 0, vowel: 0, end: 0.5); p.clips = [k]
        var t = Track(name: "x"); t.notes = [Note(beat: 0, length: 2, pitch: 60), Note(beat: 2, length: 0.25, pitch: 60)]
        let i = itemTracks(from: t, NoteSplit(clip: k.id, fit: true, stretch: .loop), in: p)[0].items
        XCTAssertEqual(i[0].take.rate, 0.25); XCTAssertEqual(i[1].take.rate, 1); XCTAssertEqual(i[0].take.stretch, .loop)
    }
    func testWindowAndFormant() async throws {
        let p = setup(tone(2) { _ in 220 })
        let s = try await render(p, [item(0, 1.5) { $0.method = .window; $0.pitch = 12; $0.window = 30 }])
        XCTAssertGreaterThan(s.l[60000...].map { abs($0) }.max()!, 0.2); XCTAssertLessThan(s.l.map { abs($0) }.max()!, 1.3)
        let k = try await render(p, [item(0, 1.5) { $0.pitch = 7; $0.keepFormant = true }])
        let c = cents(k.l, 64).sorted(); XCTAssertEqual(c[c.count / 2], 0, accuracy: 15)
        // 1000Hz付近に山のある声で比べる
        var ph = 0.0
        var buzz: [Float] = []
        for _ in 0..<96000 {
            ph += 150 / sampleRate
            var v = 0.0
            for h in 1...30 { let f = 150 * Double(h), g = (f - 1000) / 300; v += sin(2 * .pi * ph * Double(h)) * 0.2 * exp(-g * g) }
            buzz.append(Float(v))
        }
        let q = setup(buzz)
        func center(_ x: [Float]) -> Double {
            var a = 0.0, b = 0.0
            for f in stride(from: 300.0, to: 3000, by: 25) { let v = pow(level(x[20000..<40000], f), 2); a += v * f; b += v }
            return a / b
        }
        let keep = try await render(q, [item(0, 1.2) { $0.pitch = 7; $0.keepFormant = true }]), move = try await render(q, [item(0, 1.2) { $0.pitch = 7 }])
        print("FORMANT keep", center(keep.l), "move", center(move.l))
        XCTAssertEqual(center(keep.l), 1000, accuracy: 170); XCTAssertEqual(center(move.l), 1498, accuracy: 80)
        let z = setup(tone(2) { _ in 220 }), d = Date(); _ = try await render(z, [item(0, 1.9) { $0.pitch = 3 }]); print("PERF music 1.9s", Date().timeIntervalSince(d))
    }
    func testSplitTrim() async throws {
        let p = setup((0..<96000).map { Float(sin(Double($0) * 0.01)) * 0.5 })
        for f: (inout Take) -> Void in [{ _ in }, { $0.reverse = true }, { $0.method = .tape; $0.pitch = 5 }] {
            let i = item(0, 1, f), (a, b) = p.split(i, at: 0.4)!
            let one = try await render(p, [i]), two = try await render(p, [a, b])
            for k in stride(from: 0, to: 47000, by: 501) { XCTAssertEqual(one.l[k], two.l[k], accuracy: 0.01) }
            let t = try await render(p, [p.trimmedStart(i, to: 0.3)])
            XCTAssertEqual(t.l[14000], 0); XCTAssertEqual(t.l[30000], one.l[30000], accuracy: 0.01)
        }
        XCTAssertNil(p.split(item(0, 1), at: 1))
    }
    func testSourceRange() async throws {
        let p = setup((0..<96000).map { Float($0) / 96000 })
        for (rev, rate) in [(false, 1.0), (true, 1.0), (false, 0.5)] {
            let i = item(1, 1) { $0.reverse = rev; $0.rate = rate; $0.keepPitch = false; $0.offset = 0.2 }
            let s = try await render(p, [i]), g = p.sourceRange(i, 1.25, 1.75)!
            // 切り出した範囲の両端が、実際に鳴っている音と一致する
            let a = s.l[Int(1.25 * 48000)], b = s.l[Int(1.75 * 48000) - 1]
            XCTAssertEqual(Double(min(a, b)) * 2, g.start, accuracy: 1e-3); XCTAssertEqual(Double(max(a, b)) * 2, g.end, accuracy: 1e-3)
        }
        XCTAssertNil(p.sourceRange(item(1, 1), 3, 4))
        XCTAssertEqual(p.sourceRange(item(1, 1), 0, 9)!.end, 1, accuracy: 1e-9)
        XCTAssertEqual(p.pieces(item(0, 4), at: [3, 1, 9]).map(\.length), [1, 2, 1])
    }
    func testStretchRestore() async throws {
        var p = setup(tone(2) { _ in 220 })
        let i = item(1, 1) { $0.offset = 0.5 }
        let l = p.limits(i); XCTAssertEqual(l.start, 0.5, accuracy: 1e-9); XCTAssertEqual(l.end, 2.5, accuracy: 1e-9)
        let w = p.stretched(i, end: 3)
        XCTAssertEqual(w.length, 2); XCTAssertEqual(w.take.rate, 0.5)
        let s = try await render(p, [w]), c = cents(Array(s.l[50000..<140000]), 57).sorted()
        XCTAssertEqual(c[c.count / 2], 0, accuracy: 10)                 // 伸ばしても音程は同じ
        let h = p.stretched(i, start: 1.5); XCTAssertEqual(h.beat, 1.5); XCTAssertEqual(h.take.rate, 2); XCTAssertEqual(h.beat + h.length, 2)
        XCTAssertEqual(p.sourceRange(w, 0, 99)!.start, 0.5, accuracy: 1e-9); XCTAssertEqual(p.sourceRange(w, 0, 99)!.end, 1.5, accuracy: 1e-9)
        for rev in [false, true] {
            var j = i; j.take.reverse = rev
            let r = p.restored(j); XCTAssertEqual(r.beat, 0.5, accuracy: 1e-9); XCTAssertEqual(r.length, 2, accuracy: 1e-9); XCTAssertEqual(r.take.offset, 0, accuracy: 1e-9)
            let a = try await render(p, [j]), b = try await render(p, [r])
            XCTAssertEqual(a.l[70000], b.l[70000], accuracy: 1e-4)      // 鳴っていた所は同じ音のまま
            // 切り出した素材から、元ファイル全体へ
            let k = Clip(name: "c", media: media.id, start: 0.4, vowel: 0.4, end: 1.2); p.clips = [k]
            var q = item(3, 0.3); q.take.media = nil; q.take.clip = k.id; q.take.offset = 0.1; q.take.reverse = rev
            let f = p.restored(q, wholeFile: true)
            XCTAssertEqual(f.length, 2, accuracy: 1e-9); XCTAssertNil(f.take.clip)
            let x = try await render(p, [q]), y = try await render(p, [f])
            XCTAssertEqual(x.l[150000], y.l[150000], accuracy: 1e-3)
            XCTAssertEqual(p.restored(q).length, 0.8, accuracy: 1e-9)
        }
        let edge = p.restored(item(0.2, 0.5) { $0.offset = 0.5 }); XCTAssertEqual(edge.beat, 0); XCTAssertEqual(edge.take.offset, 0.3, accuracy: 1e-9)
    }
    func testSlip() async throws {
        let p = setup((0..<96000).map { Float($0) / 96000 })
        for rev in [false, true] {
            let i = item(1, 0.5) { $0.offset = 0.2; $0.reverse = rev }, s = p.slipped(i, by: 0.3)
            XCTAssertEqual(s.beat, 1); XCTAssertEqual(s.length, 0.5); XCTAssertEqual(s.take.offset, 0.5, accuracy: 1e-9)
            let a = try await render(p, [i]), b = try await render(p, [s])
            XCTAssertEqual(b.l[50000], a.l[50000 + 14400], accuracy: 1e-4)     // 0.3秒先の音が鳴る
        }
        XCTAssertEqual(p.slipped(item(0, 1), by: -1).take.offset, 0); XCTAssertEqual(p.slipped(item(0, 1), by: 9).take.offset, 1.99, accuracy: 1e-9)
        XCTAssertEqual(p.slipped(item(0, 1) { $0.offset = -0.5 }, by: -1).take.offset, -0.5)
    }
    func testTransient() {
        func peak(_ x: [Float], _ r: Range<Int>) -> Double { 20 * log10(Double(x[r].map { abs($0) }.max()!)) }
        func apply(_ x: [Float], _ a: Double, _ s: Double) -> [Float] {
            var e = Effects(); e.attack = a; e.sustain = s
            var l = x, r: [Float]? = x; e.apply(&l, &r); XCTAssertEqual(l, r!); return l
        }
        // 0.5秒ごとの打撃音
        var hit = [Float](repeating: 0, count: 48000)
        for k in 0..<2 { for j in 0..<20000 { hit[2000 + k * 24000 + j] = Float(sin(Double(j) * 0.12) * exp(-Double(j) / 5000)) * 0.2 } }
        let up = apply(hit, 100, 0), some = apply(hit, 30, 0), down = apply(hit, -100, 0), ring = apply(hit, 0, 100), dry = apply(hit, 0, -100)
        for s in [2000, 26000] {
            let on = s..<(s + 400), off = (s + 12000)..<(s + 15000)
            let a = peak(up, on) - peak(hit, on), b = peak(some, on) - peak(hit, on)
            print("ATTACK 100%", a, "30%", b)
            XCTAssertGreaterThan(a, 8); XCTAssertEqual(a, 15, accuracy: 0.8); XCTAssertEqual(b, 7.5, accuracy: 0.8)      // 本物は最大で5.9倍
            XCTAssertLessThan(peak(down, on) - peak(hit, on), -5)
            XCTAssertEqual(peak(up, off), peak(hit, off), accuracy: 0.3)        // 余韻には触らない
            XCTAssertGreaterThan(peak(ring, off) - peak(hit, off), 5); XCTAssertLessThan(peak(dry, off) - peak(hit, off), -5)
        }
        // 伸びている音は変えない（倍音の多い低音では、本物と同じく1周期ごとに反応する）
        for x in [(0..<48000).map { Float(sin(2 * .pi * 55 * Double($0) / sampleRate) * 0.3) }, tone(1) { _ in 220 }] {
            let y = apply(x, 100, 100)
            for i in stride(from: 12000, to: 47000, by: 331) { XCTAssertEqual(y[i], x[i], accuracy: 0.02) }
        }
        XCTAssertEqual(apply([Float](repeating: 0, count: 100), 100, 100), [Float](repeating: 0, count: 100))
    }
    func testCleanName() {
        XCTAssertEqual(cleanName("C995C11F-4242-432F-8E4E-A344FF96A5B8-19.mov"), "19.mov")
        XCTAssertEqual(cleanName("声-1"), "声-1"); XCTAssertEqual(cleanName("C995C11F-4242-432F-8E4E-A344FF96A5B8"), "C995C11F-4242-432F-8E4E-A344FF96A5B8")
    }
    func testMidiToItems() {
        var t = Track(name: "x")
        t.notes = [Note(beat: 0, length: 1, pitch: 60), Note(beat: 0, length: 1, pitch: 64), Note(beat: 0, length: 2, pitch: 67), Note(beat: 1, length: 1, pitch: 62, velocity: 0.5)]
        let c = itemTracks(from: t, NoteSplit(base: 60))
        XCTAssertEqual(c.map { $0.items.count }, [1, 2, 1])
        XCTAssertEqual(c.map { $0.items[0].take.pitch }, [7, 4, 0]); XCTAssertEqual(c[1].items[1].take.pitch, 2)
        XCTAssertEqual(c[1].items[1].volume, -6.02, accuracy: 0.01)
        for tr in c { for (a, b) in zip(tr.items, tr.items.dropFirst()) { XCTAssertLessThanOrEqual(a.beat + a.length, b.beat) } }
        let d = itemTracks(from: t, NoteSplit(drum: true))
        XCTAssertEqual(d.map(\.name), ["x C4", "x D4", "x E4", "x G4"]); XCTAssertEqual(d[3].items[0].take.pitch, 0)
    }
    func testTempo() {
        var p = setup([0]); var t = Track(name: "", mode: .items)
        t.items = [Timebase.time, .position, .beats].map { var i = item(4, 2); i.timebase = $0; return i }
        p.tracks = [t]; p.setTempo([.init(beat: 0, bpm: 120)])
        let i = p.tracks[0].items
        XCTAssertEqual(i.map(\.beat), [8, 4, 4]); XCTAssertEqual(i.map(\.length), [4, 4, 2]); XCTAssertEqual(i[2].take.rate, 2)
    }
    func testOldFile() throws {     // 0.1.0で保存した形
        let old = """
        {"id":"6F1E1E4E-0000-0000-0000-000000000001","name":"旧","tempo":[{"beat":0,"bpm":150}],"meter":[{"beat":0,"num":4,"den":4}],"media":[],"clips":[],"master":-3,
        "tracks":[{"id":"6F1E1E4E-0000-0000-0000-000000000002","name":"a","mode":"tune","notes":[{"id":"6F1E1E4E-0000-0000-0000-000000000003","beat":1,"length":1,"pitch":60,"velocity":0.5}],"transpose":2,"flatten":true,"stretch":true,"choke":false,"formant":0,"attack":0.003,"release":0.02,"offset":0,"volume":-6,"pan":0,"mute":false,"solo":false,"fx":{"lowCut":20,"low":0,"mid":0,"high":0,"midFreq":1500,"comp":false,"threshold":-18,"ratio":3,"makeup":0}}]}
        """
        let p = try decodeProject(Data(old.utf8))
        XCTAssertEqual(p.name, "旧"); XCTAssertEqual(p.master, -3); XCTAssertEqual(p.tracks[0].transpose, 2)
        XCTAssertEqual(p.tracks[0].volume, -6); XCTAssertEqual(p.tracks[0].notes.count, 1); XCTAssertEqual(p.overlap, .crossfade)
        var q = p; q.tracks[0].items = [item(0, 1)]
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(q)), q)
        XCTAssertThrowsError(try decodeProject(Data("x".utf8)))
    }
    func testNoteFadeAndSpeed() async throws {
        let p = setup(tone(2) { _ in 220 }); var t = Track(name: ""); t.notes = [Note(beat: 0, length: 1, pitch: 57, velocity: 1)]
        t.fadeOn = true; t.fadeIn = Fade(length: 0.5); t.fadeOut = Fade(length: 0)
        let s = renderTrack(t, p, voice: Voice(data.l, vowelSeconds: 0, root: 57), song: nil)
        XCTAssertEqual(s.l.count, 48000)
        XCTAssertLessThan(s.l[0..<2400].map { abs($0) }.max()!, 0.1); XCTAssertGreaterThan(s.l[30000...].map { abs($0) }.max()!, 0.4)
        let d = Date()
        _ = stretch(data.l + data.l + data.l + data.l + data.l, data.l + data.l + data.l + data.l + data.l, speed: 0.8, 600000)
        print("PERF stretch 10s", Date().timeIntervalSince(d))
    }
}
