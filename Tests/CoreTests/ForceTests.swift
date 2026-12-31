import XCTest
@testable import Core

final class ForceTests: XCTestCase {
    func testMark() throws {
        var e = VoiceEdit(start: 0, end: 0.05); let n = e.pitch.count; XCTAssertEqual(n, 11)
        let t = PitchTrack(f0: [0, 0, 220, 220, 0, 0, 0, 440, 440, 0, 0])
        XCTAssertEqual(e.heard(t).f0, t.f0); XCTAssertTrue(e.isPlain)
        e.mark(1, 0, 6); XCTAssertFalse(e.isPlain); XCTAssertFalse(e.tuned)
        let f = e.heard(t).f0
        XCTAssertEqual(f[0], 220); XCTAssertEqual(f[5], 220 * pow(2, 0.5), accuracy: 0.5); XCTAssertEqual(f[7], 440); XCTAssertEqual(f[9], 0)
        for k in 3..<7 { XCTAssertGreaterThan(f[k + 1], f[k]) }
        e.mark(1, 9, 99); XCTAssertEqual(e.heard(t).f0[10], 440); e.mark(-1, 2, 3); XCTAssertEqual(e.heard(t).f0[2], 0); XCTAssertTrue(e.tuned)
        XCTAssertEqual(e.fitted(start: 0.01, end: 0.05).force?[0], -1)
        var p = Project(name: "a"); p.clips = [Clip(name: "c", media: UUID(), start: 0, vowel: 0, end: 0.05, root: 60)]; p.clips[0].edit = e
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
        e.mark(0, 0, 99); XCTAssertNil(e.force); XCTAssertTrue(e.isPlain)
        e.mark(1, 0, 10); XCTAssertEqual(e.heard(PitchTrack(f0: [Double](repeating: 0, count: 11))).f0[3], hz(60), accuracy: 1e-9)
    }
    /// 雑音で音程が切れた所も、音程ありにすれば引いた線の高さになる
    func testSound() {
        let a = tone(0.3) { _ in 220 }, hiss = (0..<9600).map { _ in Float.random(in: -0.15...0.15) }
        let x = a + zip(tone(0.2) { _ in 220 }, hiss).map { $0 * 0.35 + $1 } + a, len = Double(x.count) / 48000
        var t = detectPitch(x); for k in 60..<100 { t.f0[k] = 0 }      // 検出に失敗したとき
        var e = VoiceEdit(start: 0, end: len); e.flatten(to: 64)
        func level(_ e: VoiceEdit) -> Double {      // 途切れた所での、狙った高さの強さ
            let y = render(e, Stereo(l: x, r: nil), Voice(x, vowelSeconds: 0, root: 57, pitch: e.heard(t))).l[16000..<22000]
            var s = 0.0, c = 0.0; for (i, v) in y.enumerated() { let w = 2 * Double.pi * hz(64) * Double(i) / 48000; s += Double(v) * sin(w); c += Double(v) * cos(w) }
            return (s * s + c * c).squareRoot() / 3000
        }
        let before = level(e); e.mark(1, 60, 100); let after = level(e)
        print("FORCE", before, after); XCTAssertGreaterThan(after, before * 3); XCTAssertGreaterThan(after, 0.05)
    }
}
