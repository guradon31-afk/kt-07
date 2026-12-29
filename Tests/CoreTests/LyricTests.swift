import XCTest
@testable import Core

final class LyricTests: XCTestCase {
    func testSplit() {
        XCTAssertEqual(Lyric.split("きゃっとー、 カレー・ん\nらいす"), ["きゃ", "っ", "と", "ー", "か", "れ", "ー", "・", "ん", "ら", "い", "す"])
        var t = Track(name: "m", notes: (0..<5).map { Note(beat: Double($0), length: 1, pitch: 60 + $0) }); t.notes.append(Note(beat: 1, length: 1, pitch: 40)); t.notes.shuffle()
        XCTAssertEqual(t.setLyrics("いっぱいー"), -1); XCTAssertEqual(t.melody.map { t.notes[$0].lyric }, ["いっ", "ぱ", "い", "ー", nil]); XCTAssertNil(t.notes.first { $0.pitch == 40 }!.lyric)
        XCTAssertEqual(t.setLyrics("いっぱいー", stopTakesNote: true), 0); XCTAssertEqual(t.lyrics(), "いっぱいー")
        t.shiftLyrics(1, later: true); XCTAssertEqual(t.melody.map { t.notes[$0].lyric }, ["い", nil, "っ", "ぱ", "い"]); t.shiftLyrics(1, later: false); XCTAssertEqual(t.melody.map { t.notes[$0].lyric }, ["い", "っ", "ぱ", "い", nil])
        func k(_ n: String) -> String? { Clip(name: n, media: UUID(), start: 0, vowel: 0, end: 1).kana }
        XCTAssertEqual(["か", "か2", "カ 12", "きゃ3", "素材1", "かに", "っ", "ん2"].map(k), ["か", "か", "か", "きゃ", nil, nil, nil, "ん"])
        XCTAssertEqual(Lyric.distance("を", "お"), 0); XCTAssertEqual(Lyric.distance("が", "か"), 1); XCTAssertEqual(Lyric.distance("ま", "あ"), 2); XCTAssertNil(Lyric.distance("か", "き")); XCTAssertNil(Lyric.distance("ん", "む"))
    }
    func testRange() {
        var t = Track(name: "m", notes: (0..<6).map { Note(beat: Double($0), length: 1, pitch: 60 + $0) }); t.notes.append(Note(beat: 3, length: 1, pitch: 40))
        let part = Set([t.notes[2].id, t.notes[3].id]); XCTAssertEqual(t.setLyrics("さくら", only: part), 1); XCTAssertEqual(t.lyrics(), "・・さく")
        XCTAssertEqual(t.setLyrics("は", only: [t.notes[5].id]), 0); XCTAssertEqual(t.lyrics(), "・・さく・は"); XCTAssertEqual(t.lyrics(part), "さく")
        // 開いて入れ直しても、位置は変わらない
        let was = t.lyrics(); t.setLyrics(was); XCTAssertEqual(t.lyrics(), was)
        // 和音の低い音だけを選んだら、その音が歌う
        t.setLyrics("ひ", only: [t.notes[6].id]); XCTAssertEqual(t.notes[6].lyric, "ひ"); XCTAssertNil(t.notes[3].lyric); XCTAssertTrue(t.melody.contains(6)); XCTAssertEqual(t.lyrics(), "・・さひ・は")
        XCTAssertEqual(t.setLyrics("", only: part), -2); XCTAssertEqual(t.lyrics(), "・・・ひ・は")
    }
    /// 子音0.08秒＋母音の、文字と高さの違う声
    func voice(_ f: Double, _ sec: Double, _ amp: Double) -> [Float] {
        var out: [Float] = [], ph = 0.0, seed: UInt32 = 7
        for i in 0..<Int(sec * sampleRate) {
            if i < 3840 { seed = seed &* 1_664_525 &+ 1_013_904_223; out.append((Float(seed >> 16) / 65536 - 0.5) * 0.05); continue }
            ph += f / sampleRate; var v = 0.0; for k in 1...8 { v += sin(2 * Double.pi * ph * Double(k)) / Double(k) }
            out.append(Float(v * amp))
        }
        return out
    }
    func setup() -> (Project, [Float]) {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 60)]
        let m = Media(name: "v", file: "v", duration: 3, hasVideo: true); p.media = [m]; var x: [Float] = []
        for (n, f, a) in [("か", 150.0, 0.03), ("か2", 220, 0.2), ("か3", 200, 0.12), ("ら", 180, 0.2), ("お", 170, 0.008)] {
            let s = Double(x.count) / sampleRate, w = voice(f, 0.4, a); x += w
            var c = Clip(name: n, media: m.id, start: s, vowel: s + 0.08, end: s + 0.4, root: midi(f)); c.vocal = weighVoice(w, vowel: 0.08); p.clips.append(c)
        }
        return (p, x)
    }
    func testChoosesStrong() async throws {
        var (p, x) = setup(); let s = p.strengths(), ids = p.clips.map(\.id)
        XCTAssertGreaterThan(s[ids[1]]!, s[ids[2]]!); XCTAssertGreaterThan(s[ids[2]]!, s[ids[0]]!); XCTAssertLessThan(s[ids[4]]!, Project.weakLine); XCTAssertGreaterThan(s[ids[3]]!, 70)
        XCTAssertEqual(p.candidates("か").map(\.clip.name), ["か2", "か3", "か", "ら"])
        var t = Track(name: "歌", notes: [57, 57, 59, 60, 62, 64].enumerated().map { Note(beat: Double($0.offset) + 1, length: 1, pitch: $0.element, velocity: 1) })
        t.setLyrics("かーーがをか"); p.tracks = [t]
        let (v, missing) = p.singing(t, SingOptions()); XCTAssertEqual(missing, ["が"])
        // 同じ高さの「ー」は前の音を伸ばし、違う高さなら母音だけの音を足す
        XCTAssertEqual(v.items.map { $0.sung!.kana }, ["か", "あ", "が", "を", "か"]); XCTAssertEqual(v.items.map { $0.sung!.hold }, [false, true, false, false, false])
        XCTAssertEqual(v.items.map { i in p.clips.first { $0.id == i.take.clip }!.name }, ["か2", "か2", "か2", "お", "か2"]); XCTAssertEqual(v.items.map { $0.sung!.weak }, [false, false, true, true, false])
        // 母音が拍に乗る
        for (i, b) in zip(v.items, [1.0, 3, 4, 5, 6]) { XCTAssertEqual(p.seconds(i.beat) + i.snapOffset, b, accuracy: 1e-6) }; XCTAssertEqual(v.items[2].snapOffset, 0.08, accuracy: 1e-6)
        // 使い回すと強い順。弱すぎるものは使わない
        t.setLyrics("かかかか"); let r = p.singing(t, SingOptions(rotate: true)).track; XCTAssertEqual(r.items.map { i in p.clips.first { $0.id == i.take.clip }!.name }, ["か2", "か3", "か2", "か3"])
        // 本当にその高さで鳴る
        var c = ItemCache(); let out = try await renderItems(v, p, &c) { _, a, b in Stereo(l: cut(x, a, b), r: nil) }
        func note(_ a: Double) -> Double { let f = detectPitch(Array(out.l[Int(a * sampleRate)..<Int((a + 0.5) * sampleRate)])).f0.filter { $0 > 0 }.sorted(); return f.isEmpty ? 0 : midi(f[f.count / 2]) }
        for (a, n) in [(1.3, 57.0), (2.3, 57), (3.3, 59), (4.3, 60), (5.3, 62), (6.3, 64)] { XCTAssertEqual(note(a), n, accuracy: 0.15, "\(a)") }
        XCTAssertFalse(p.cues(v).isEmpty)       // 映像も付いてくる
        x = []
    }
    func testSwapAndRemake() throws {
        var (p, _) = setup(); var t = Track(name: "歌", notes: (0..<3).map { Note(beat: Double($0) + 1, length: 1, pitch: 60) }); t.setLyrics("からぬ"); p.tracks = [t]
        var v = p.singing(t, SingOptions()).track; XCTAssertNil(v.items[2].take.clip); XCTAssertTrue(v.items[2].sung!.weak)
        let to = p.clips[2]; v.items[0] = p.swapped(v.items[0], to: to); v.items[2] = p.swapped(v.items[2], to: p.clips[3])
        for (i, b) in zip(v.items, [1.0, 2, 3]) { XCTAssertEqual(p.seconds(i.beat) + i.snapOffset, b, accuracy: 1e-6) }
        XCTAssertEqual(v.items[0].take.pitch + to.root, 60, accuracy: 1e-9); XCTAssertEqual(v.items[2].take.pitch + p.clips[3].root, 60, accuracy: 1e-9); XCTAssertEqual(p.seconds(v.items[2].beat + v.items[2].length), 4, accuracy: 1e-6)
        // 並べ直しても、手で選んだ音は残る。音符を動かせば付いてくる
        v.volume = -3; p.tracks[0].notes[0].pitch = 65; let n = p.singing(p.tracks[0], SingOptions(), old: v).track
        XCTAssertEqual(n.items.map(\.take.clip), v.items.map(\.take.clip)); XCTAssertEqual(n.id, v.id); XCTAssertEqual(n.volume, -3); XCTAssertEqual(n.items[0].take.pitch + to.root, 65, accuracy: 1e-9)
        // 素材の切り出しや音程を直しても、歌の高さと位置は変わらない
        p.tracks.append(n); var c = to; c.root += 1.5; c.start += 0.02; c.vowel += 0.03; p.replaceClip(c)
        let i = p.tracks[1].items[0]; XCTAssertEqual(i.take.pitch + c.root, 65, accuracy: 1e-9); XCTAssertEqual(p.seconds(i.beat) + i.snapOffset, 1, accuracy: 1e-6); XCTAssertTrue(i.sung!.hand)
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
    }
}
