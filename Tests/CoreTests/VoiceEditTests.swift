import XCTest
@testable import Core

final class VoiceEditTests: XCTestCase {
    func make(_ x: [Float], _ e: VoiceEdit) -> Stereo {
        let t = detectPitch(x)
        return render(e, Stereo(l: x, r: x), Voice(x, vowelSeconds: 0, root: 60, pitch: e.fill ? t.filled() : t))
    }
    let wobbly = tone(0.5) { 200 + 20 * sin($0 * 25) }

    func testFlat() {
        var e = VoiceEdit(start: 0, end: 0.5); e.flatten(to: 60)
        let y = make(wobbly, e).l, c = cents(y, 60)
        XCTAssertEqual(y.count, 24000); XCTAssertLessThan(c.filter { abs($0) > 12 }.count, c.count / 25)
        XCTAssertEqual(root(e, detectPitch(wobbly).f0)!, 60)
    }
    func testLine() {        // 斜めの直線どおりに音程が動く
        var e = VoiceEdit(start: 0, end: 0.5); e.line(\.pitch, (100, 67), (0, 55))
        let f = detectPitch(make(wobbly, e).l).f0
        for k in stride(from: 15, to: 85, by: 5) { XCTAssertEqual(midi(f[k]), 55 + 12 * Double(k) / 100, accuracy: 0.35) }
        e.clear(\.pitch, 0, 100); XCTAssertTrue(e.isPlain)
        // 一部だけ引いたら、残りは元の音程のまま
        e.line(\.pitch, (50, 62), (100, 62))
        let g = detectPitch(make(wobbly, e).l).f0, o = detectPitch(wobbly).f0
        XCTAssertEqual(g[25], o[25], accuracy: 4); XCTAssertEqual(midi(g[75]), 62, accuracy: 0.2)
    }
    func testWarp() {        // 制御点の片側だけが伸びる
        let x = tone(0.2) { _ in 200 } + tone(0.3) { _ in 300 }
        var e = VoiceEdit(start: 0, end: 0.5)
        XCTAssertEqual(e.addPoint(out: 0.2), 0); XCTAssertNil(e.addPoint(out: 0.201))
        e.setLength(1.4); XCTAssertEqual(e.toSource(0.1), 0.1, accuracy: 1e-9); XCTAssertEqual(e.toOutput(0.35), 0.8, accuracy: 1e-9)
        let y = make(x, e).l, f = detectPitch(y).f0
        XCTAssertEqual(y.count, 67200)
        XCTAssertEqual(Double(f.firstIndex { $0 > 280 } ?? 0) * 0.005, 0.2, accuracy: 0.08)     // 境目の検出誤差（約15ms）が4倍に伸びる
        XCTAssertEqual(f[200], 300, accuracy: 3); XCTAssertEqual(f[260], 300, accuracy: 3)
        e.movePoint(0, to: 9); XCTAssertLessThan(e.warp[0].out, e.warp[1].out)
        e.movePoint(0, to: -1); XCTAssertGreaterThan(e.warp[0].out, 0)
    }
    func testEven() {        // だんだん小さくなる声の音量がそろう
        let x = wobbly.enumerated().map { $0.element * Float(pow(10, -Double($0.offset) / 24000)) }
        var e = VoiceEdit(start: 0, end: 0.5); e.evenOut(x)
        XCTAssertFalse(e.tuned); let y = make(x, e).l
        func db(_ a: [Float], _ r: Range<Int>) -> Double { 10 * log10(a[r].reduce(0) { $0 + Double($1 * $1) } / Double(r.count)) }
        XCTAssertGreaterThan(db(x, 1000..<4000) - db(x, 20000..<23000), 14)
        XCTAssertEqual(db(y, 1000..<4000), db(y, 20000..<23000), accuracy: 1.5)
    }
    func testSynth() {       // 0.4秒の揺れる声を3秒の平らな音に
        let noise = (0..<4800).map { _ in Float.random(in: -0.1...0.1) }
        let x = noise + tone(0.4) { 220 + 15 * sin($0 * 30) - $0 * 40 }
        let t = detectPitch(x); var e = VoiceEdit(start: 0, end: 0.5)
        e.synthesize(x, t.f0, vowel: 0.12, seconds: 3)
        let y = make(x, e).l; XCTAssertEqual(y.count, 144000)
        let want = root(e, t.f0)!; XCTAssertEqual(want, want.rounded())
        let f = detectPitch(y).f0[40..<590].map { $0 > 0 ? abs(1200 * log2($0 / hz(want))) : 999 }
        print("SYNTH off", f.filter { $0 > 12 }.count, "of", f.count); XCTAssertLessThan(f.filter { $0 > 12 }.count, f.count / 50)
        let lv = stride(from: 12000, to: 138000, by: 6000).map { a in y[a..<(a + 6000)].reduce(0) { $0 + Double($1 * $1) } }
        XCTAssertLessThan(10 * log10(lv.max()! / lv.min()!), 4)
        for i in 0..<4000 where abs(y[i] - x[i]) > 0.06 { XCTFail("子音が変わった \(i)"); break }
    }
    func testWobbleFillFormant() {
        let f = detectPitch(wobbly).f0; var e = VoiceEdit(start: 0, end: 0.5); e.reduceWobble(f, keep: 0.5)
        func width(_ x: [Float]) -> Double { let c = cents(x, 55).sorted(); return c[c.count * 9 / 10] - c[c.count / 10] }
        XCTAssertEqual(width(make(wobbly, e).l) / width(wobbly), 0.5, accuracy: 0.1)
        XCTAssertEqual(PitchTrack(f0: [0, 100, 0, 0, 0, 400, 0]).filled().f0.map { $0.rounded() }, [0, 100, 141, 200, 283, 400, 400])
        var g = VoiceEdit(start: 0, end: 0.5); g.line(\.formant, (0, 5), (100, 5))
        let c = cents(make(wobbly, g).l, 55).sorted(); XCTAssertEqual(c[c.count / 2], cents(wobbly, 55).sorted()[c.count / 2], accuracy: 15)
    }
    func testFitted() throws {
        var e = VoiceEdit(start: 1, end: 2); e.line(\.pitch, (0, 60), (200, 60)); e.gain[100] = 3; e.addPoint(out: 0.5); e.setLength(2)
        let a = e.fitted(start: 1.25, end: 1.75)
        XCTAssertEqual(a.pitch.count, 101); XCTAssertEqual(a.gain[50], 3); XCTAssertEqual(a.warp.count, 2)
        XCTAssertEqual(a.warp[0].src, 0.25, accuracy: 1e-9); XCTAssertEqual(a.outLength, 0.25 + 0.75, accuracy: 1e-9)
        let b = e.fitted(start: 0.9, end: 2.1)
        XCTAssertEqual(b.pitch.first, 60); XCTAssertEqual(b.pitch.last, 60); XCTAssertEqual(b.warp[0].src, 0.6, accuracy: 1e-9); XCTAssertEqual(b.outLength, 2.2, accuracy: 1e-6)
        // 保存して読み直しても同じ
        var p = Project(name: "a"); p.media = [Media(name: "m", file: "f", duration: 3, hasVideo: false, made: true)]
        var c = Clip(name: "c", media: p.media[0].id, start: 0, vowel: 0.1, end: 2, root: 60)
        c.edit = e; c.raw = RawClip(media: UUID(), start: 1, vowel: 1.1, end: 2, root: 58.3); p.clips = [c]
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
        XCTAssertEqual(c.unbaked.start, 1); XCTAssertEqual(c.unbaked.root, 58.3); XCTAssertNotNil(c.unbaked.edit)
        // 前の版で保存した素材も読める
        let old = String(data: try JSONEncoder().encode(p), encoding: .utf8)!.replacingOccurrences(of: ",\"made\":true", with: "").replacingOccurrences(of: "\"made\":true,", with: "")
        XCTAssertFalse(old.contains("made")); XCTAssertFalse(try decodeProject(Data(old.utf8)).media[0].made)
    }
}
