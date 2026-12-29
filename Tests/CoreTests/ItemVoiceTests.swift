import XCTest
@testable import Core

final class ItemVoiceTests: XCTestCase {
    func testKeepAndRestore() throws {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 120)]
        let mv = Media(name: "v", file: "v", duration: 20, hasVideo: true), raw = Media(name: "r", file: "made-r", duration: 1, hasVideo: false, made: true), made = Media(name: "m", file: "made-m", duration: 1.5, hasVideo: false, made: true)
        p.media = [mv, raw, made]
        var i = Item(beat: 4, length: 2, takes: [Take(name: "声", media: mv.id, offset: 3, rate: 0.5, pitch: 2, volume: -3)]); i.snapOffset = 0.1
        var t = Track(name: "t", mode: .items); t.items = [i]; p.tracks = [t]
        let was = p.cues(t)[0]
        var e = VoiceEdit(start: 0, end: 1); e.setLength(1.5); e.flatten(to: 62)
        let v = p.voiced(i, made: made.id, raw: RawClip(media: raw.id, start: 0, vowel: 0, end: 1, root: 60), edit: e, last: 1)
        XCTAssertTrue(v.voiceIntact); XCTAssertEqual(v.take.volume, -3); XCTAssertEqual(p.seconds(v.beat + v.length) - p.seconds(v.beat), 1.5, accuracy: 1e-9); XCTAssertEqual(v.snapOffset, 0.15, accuracy: 1e-9)
        p.tracks[0].items = [v]; XCTAssertEqual(p.usedMedia, Set(p.media.map(\.id)))
        // 映像は、伸ばした分だけゆっくり同じ所を映す
        XCTAssertTrue(p.hasFilm(p.tracks[0])); let c = p.cues(p.tracks[0])[0]; XCTAssertEqual(c.media, mv.id); XCTAssertEqual(c.from, was.from, accuracy: 1e-9); XCTAssertEqual(c.speed, was.speed / 1.5, accuracy: 1e-9)
        // もう一度直しても、元のテイクを覚えている
        var f = e; f.setLength(1); let w = p.voiced(v, made: made.id, raw: v.voice!.raw, edit: f, last: 1.5); XCTAssertEqual(w.voice!.before, i.take); XCTAssertEqual(w.snapOffset, 0.1, accuracy: 1e-9); XCTAssertEqual(w.length, 2, accuracy: 1e-9)
        var back = p.unvoiced(v); XCTAssertEqual(back.snapOffset, 0.1, accuracy: 1e-9); back.snapOffset = 0.1; XCTAssertEqual(back, i)
        // 加工のあとで半分に分けた後ろ側も、同じ所に戻る
        let half = p.pieces(v, at: [v.beat + v.length / 2])[1], h = p.unvoiced(half); XCTAssertEqual(h.take.offset, 3.25, accuracy: 1e-6); XCTAssertEqual(h.length, 1, accuracy: 1e-6)
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
    }
    func testFollow() {
        var e = VoiceEdit(start: 0, end: 1); e.setLength(2)
        e.follow([SentNote(start: 0, end: 1, pitch: 60), SentNote(start: 1.5, end: 2, pitch: 64)])
        XCTAssertEqual(e.pitch[10], 60); XCTAssertEqual(e.pitch[98], 60); XCTAssertEqual(e.pitch[120], 0); XCTAssertEqual(e.pitch[170], 64)
    }
    func testLyricsKeepEditedVoice() {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 60)]; let m = Media(name: "v", file: "v", duration: 3, hasVideo: false), x = Media(name: "x", file: "made-x", duration: 1, hasVideo: false, made: true); p.media = [m, x]
        var c = Clip(name: "か", media: m.id, start: 0, vowel: 0.05, end: 0.4, root: 60); c.vocal = Vocal(loud: -10, clear: 1, seconds: 0.3); p.clips = [c]
        var t = Track(name: "歌", notes: [Note(beat: 1, length: 1, pitch: 62), Note(beat: 2, length: 1, pitch: 64)]); t.setLyrics("かか"); p.tracks = [t]
        var v = p.singing(t, SingOptions()).track; v.items[0] = p.voiced(v.items[0], made: x.id, raw: RawClip(media: m.id, start: 0, vowel: 0, end: 1, root: 60), edit: { var e = VoiceEdit(start: 0, end: 1); e.flatten(to: 62); return e }(), last: 1)
        let same = p.singing(t, SingOptions(), old: v).track; XCTAssertEqual(same.items[0].voice, v.items[0].voice); XCTAssertEqual(same.items[0].take.media, x.id)
        // 音符の高さが変わったら、加工前の素材で並べ直す
        t.notes[0].pitch = 65; let n = p.singing(t, SingOptions(), old: v).track; XCTAssertNil(n.items[0].voice); XCTAssertEqual(n.items[0].take.clip, c.id)
    }
}
