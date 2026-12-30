import XCTest
@testable import Core

final class CarveTests: XCTestCase {
    func setup() -> Project {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 60)]; p.media = [Media(name: "m", file: "m", duration: 100, hasVideo: false)]
        var n = Track(name: "midi", mode: .synth, notes: [Note(beat: 0, length: 2, pitch: 60, lyric: "あ"), Note(beat: 2, length: 1, pitch: 62, lyric: "い"), Note(beat: 3, length: 3, pitch: 64, lyric: "う")]); n.volume = -4
        var a = Track(name: "音", mode: .items); a.items = [Item(beat: 0, length: 6, takes: [Take(media: p.media[0].id)]), Item(beat: 8, length: 1, takes: [Take(media: p.media[0].id)])]
        p.tracks = [n, a]; return p
    }
    func testNotes() {
        let base = setup(), id = base.tracks[0].id; var p = base
        XCTAssertTrue(p.carve(id, 1...4, .keep).hit); var n = p.tracks[0].notes.sorted { $0.beat < $1.beat }
        XCTAssertEqual(n.map(\.beat), [1, 2, 3]); XCTAssertEqual(n.map(\.length), [1, 1, 1]); XCTAssertEqual(n.map(\.lyric), [nil, "い", "う"])
        p = base; XCTAssertTrue(p.carve(id, 1...4, .erase).hit); n = p.tracks[0].notes.sorted { $0.beat < $1.beat }
        XCTAssertEqual(n.map(\.beat), [0, 4]); XCTAssertEqual(n.map(\.length), [1, 2]); XCTAssertEqual(n[0].lyric, "あ")
        p = base; let m = p.carve(id, 1...4, .move).made!; XCTAssertEqual(p.tracks.count, 3); XCTAssertEqual(p.tracks[1].id, m); XCTAssertEqual(p.tracks[1].volume, -4); XCTAssertEqual(p.tracks[1].notes.count, 3); XCTAssertEqual(p.tracks[0].notes.count, 2)
        p = base; _ = p.carve(id, 1...4, .copy); XCTAssertEqual(p.tracks[0], base.tracks[0]); XCTAssertEqual(Set(p.tracks.flatMap(\.notes).map(\.id)).count, 6)
        p = base; XCTAssertFalse(p.carve(id, 20...22, .keep).hit); XCTAssertEqual(p, base)
        p.moveNotes(id, 2...3, by: 10); XCTAssertEqual(p.tracks[0].notes.map(\.beat).sorted(), [0, 3, 12]); p.moveNotes(id, 0...2, by: -5); XCTAssertEqual(p.tracks[0].notes.map(\.beat).min(), 0)
        p = base; XCTAssertTrue(p.splitNotes(id, at: [1])); XCTAssertEqual(p.tracks[0].notes.count, 4); XCTAssertFalse(p.splitNotes(id, at: [1]))
    }
    func testItems() {
        let base = setup(), id = base.tracks[1].id, first = base.tracks[1].items[0].id; var p = base
        XCTAssertTrue(p.carve(id, 2...3, .keep, only: [first]).hit); var i = p.tracks[1].items.sorted { $0.beat < $1.beat }
        XCTAssertEqual(i.map(\.beat), [2, 8]); XCTAssertEqual(i[0].take.offset, 2, accuracy: 1e-9)
        p = base; _ = p.carve(id, 2...3, .erase); i = p.tracks[1].items.sorted { $0.beat < $1.beat }; XCTAssertEqual(i.map(\.beat), [0, 3, 8]); XCTAssertEqual(i[1].take.offset, 3, accuracy: 1e-9)
        p = base; let m = p.carve(id, 2...3, .copy).made!; XCTAssertEqual(p.tracks[1], base.tracks[1]); let n = p.tracks.first { $0.id == m }!; XCTAssertEqual(n.items.map(\.beat), [2]); XCTAssertEqual(n.items[0].take.offset, 2, accuracy: 1e-9)
    }
    func testDuplicate() {
        var p = setup(); let a = p.tracks[0].id, b = p.tracks[1].id; p.setNotes(from: a, to: b); p.tracks[1].fx.kero.on = true
        let n = p.duplicateTrack(b)!, t = p.tracks[2]; XCTAssertEqual(t.id, n); XCTAssertEqual(t.items.map(\.beat), [0, 8]); XCTAssertEqual(t.fx, p.tracks[1].fx); XCTAssertTrue(Set(t.items.map(\.id)).isDisjoint(with: p.tracks[1].items.map(\.id)))
        XCTAssertEqual(p.notes(to: n), p.notes(to: b)); XCTAssertFalse(p.notes(to: n).isEmpty)
    }
    func testLibrary() throws {
        var p = setup(); let movie = Media(name: "mv", file: "mv", duration: 9, hasVideo: true), voice = Media(name: "声", file: "v", duration: 9, hasVideo: false, origin: movie.id), made = Media(name: "加工", file: "w", duration: 1, hasVideo: false, made: true)
        p.media += [movie, voice, made]
        var c = Clip(name: "か", media: made.id, start: 0, vowel: 0, end: 1); c.raw = RawClip(media: voice.id, start: 1, vowel: 1, end: 2, root: 60); c.folder = "五十音"
        p.clips = [c, Clip(name: "x", media: p.media[0].id, start: 0, vowel: 0, end: 1)]
        XCTAssertEqual(p.shelves.map(\.folder), ["五十音", nil])
        var lib = Project(name: "library"); XCTAssertEqual(lib.absorb([c.id], from: p, replace: true), 1); XCTAssertEqual(Set(lib.media.map(\.name)), ["mv", "声", "加工"])
        lib = try decodeProject(JSONEncoder().encode(lib)); XCTAssertEqual(lib.clips, [c])
        // 別のプロジェクトへ。2回入れても増えない
        var q = Project(name: "b"); XCTAssertEqual(q.absorb([c.id], from: lib, replace: false), 1); XCTAssertEqual(q.absorb([c.id], from: lib, replace: false), 0); XCTAssertEqual(q.clips, [c]); XCTAssertEqual(q.media.count, 3)
        // 直したものを保存し直すと、中身が替わる
        q.clips[0].root = 65; XCTAssertEqual(lib.absorb([c.id], from: q, replace: true), 1); XCTAssertEqual(lib.clips.count, 1); XCTAssertEqual(lib.clips[0].root, 65)
        lib.removeClips([c.id]); lib.pruneMedia(); XCTAssertTrue(lib.media.isEmpty)
        q.file([c.id], in: "  "); XCTAssertNil(q.clips[0].folder)
    }
    func testProjectGrid() {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 150)]
        let start = 7.3, heard = (0..<60).map { i in Heard(program: 0, pitch: 60, start: p.seconds(20 + Double(i) * 0.5) - start, end: p.seconds(20.4 + Double(i) * 0.5) - start) }
        var g = BeatGrid(p, start: start, seconds: 40); XCTAssertTrue(g.measure(heard)); XCTAssertEqual(g.delay, 0, accuracy: 0.002)
        let s = score(heard, delay: g.delay, snap: g.division, splitDrums: true, tempo: p.tempo, meter: p.meter) { p.beat(start + $0) }
        XCTAssertEqual(s.parts[0].notes.map(\.beat), (0..<60).map { 20 + Double($0) * 0.5 })
        // テンポが曲と違うと、合っていないとわかる
        p.tempo = [TempoEvent(beat: 0, bpm: 137)]; var w = BeatGrid(p, start: start, seconds: 40); XCTAssertFalse(w.measure(heard))
    }
    func testDropTrack() {
        var p = Project(name: "a"); p.tracks = ["a", "b", "c", "d"].map { Track(name: $0) }; let id = p.tracks.map(\.id)
        func names() -> String { p.tracks.map(\.name).joined() }
        p.dropTrack(id[0], gap: 3); XCTAssertEqual(names(), "bcad"); p.dropTrack(id[3], gap: 0); XCTAssertEqual(names(), "dbca")
        p.dropTrack(id[1], gap: 1); XCTAssertEqual(names(), "dbca"); p.dropTrack(id[1], gap: 2); XCTAssertEqual(names(), "dbca"); p.dropTrack(id[3], gap: 99); XCTAssertEqual(names(), "bcad")
    }
    func testDropUnused() {
        var p = Project(name: "a"); let m = ["元", "使う", "加工前", "余り"].enumerated().map { Media(name: $1, file: $1, duration: 1, hasVideo: false, made: $0 > 0) }; p.media = m
        var c = Clip(name: "c", media: m[1].id, start: 0, vowel: 0, end: 1); c.raw = RawClip(media: m[2].id, start: 0, vowel: 0, end: 1, root: 60); p.clips = [c]
        p.dropUnused(); XCTAssertEqual(p.media.map(\.name), ["元", "使う", "加工前"]); XCTAssertEqual(p.shownMedia.map(\.name), ["元"])
        var t = Track(name: "t", mode: .items); t.items = [Item(beat: 0, length: 1, takes: [Take(name: "c", clip: c.id)])]; p.tracks = [t]; XCTAssertEqual(p.shownMedia.count, 3); p.tracks = []
        p.clips = []; p.dropUnused(); XCTAssertEqual(p.media.map(\.name), ["元"])
    }
}
