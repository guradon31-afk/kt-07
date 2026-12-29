import XCTest
@testable import Core

final class SynthTests: XCTestCase {
    func testTones() {
        for t in Synth.Tone.allCases where t != .drums {
            let s = Synth(t)
            for p in [40.0, 60, 76] {
                let x = s.note(p, held: 0.6), top = x.map { abs($0) }.max()!
                XCTAssertGreaterThan(top, 0.05, "\(t) \(p)"); XCTAssertLessThan(top, 0.6, "\(t) \(p)"); XCTAssertLessThan(abs(x.last!), 0.003); XCTAssertTrue(x.allSatisfy(\.isFinite))
                // 鳴り終わりや途中でプツッと途切れない
                if t == .sine { for i in 1..<x.count { XCTAssertLessThan(abs(x[i] - x[i - 1]), 0.05) } }
                guard t != .bell, t != .organ else { continue }
                let f = detectPitch(Array(x[2400..<min(x.count, 14_400)])).f0.filter { $0 > 0 }.sorted(); XCTAssertFalse(f.isEmpty, "\(t) \(p)"); if !f.isEmpty { XCTAssertEqual(midi(f[f.count / 2]), p, accuracy: 0.15, "\(t) \(p)") }
            }
        }
        // 折り返しの雑音が小さい
        let x = Synth(.lead).note(96, held: 0.5); var y = Synth(.lead); y.spread = 0; let z = y.note(96, held: 0.5)
        func level(_ x: [Float], _ f: Double) -> Double { var a = 0.0, b = 0.0; for i in 4800..<19200 { let w = 2 * Double.pi * f * Double(i) / sampleRate; a += Double(x[i]) * cos(w); b += Double(x[i]) * sin(w) }; return (a * a + b * b).squareRoot() / 7200 }
        XCTAssertGreaterThan(level(z, hz(96)), 0.05); XCTAssertLessThan(level(z, hz(96) * 1.37), 0.002); XCTAssertFalse(x.isEmpty)
        for k in 27...87 { let d = Drum.hit(k, 0.7), top = d.map { abs($0) }.max()!; XCTAssertGreaterThan(top, 0.08, "\(k)"); XCTAssertLessThan(top, 0.9, "\(k)"); XCTAssertLessThan(abs(d.last!), 0.01) }
    }
    func testTrack() throws {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 60)]
        var t = Track(name: "m", mode: .synth, notes: [Note(beat: 1, length: 1, pitch: 60), Note(beat: 2, length: 1, pitch: 67, velocity: 0.4)]); t.synth = Synth(.square); t.synth.sustain = 1
        let s = renderTrack(t, p, voice: nil, song: nil)
        XCTAssertEqual(s.l[0..<47_900].map { abs($0) }.max()!, 0); func note(_ a: Int) -> Double { let f = detectPitch(Array(s.l[a..<(a + 24_000)])).f0.filter { $0 > 0 }.sorted(); return midi(f[f.count / 2]) }
        XCTAssertEqual(note(60_000), 60, accuracy: 0.1); XCTAssertEqual(note(108_000), 67, accuracy: 0.1)
        XCTAssertEqual(s.l[108_000..<130_000].map { abs($0) }.max()! / s.l[60_000..<80_000].map { abs($0) }.max()!, 0.5, accuracy: 0.12)
        p.tracks = [t]; XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]; var ts = j["tracks"] as! [[String: Any]]; ts[0]["synth"] = nil; j["tracks"] = ts
        XCTAssertEqual(try decodeProject(JSONSerialization.data(withJSONObject: j)).tracks[0].synth, Synth())
        XCTAssertEqual(["Slap Bass", "ギター", "Track 1"].map { Synth.guess($0, drum: false) }, [.bass, .pluck, .piano])
    }
}
