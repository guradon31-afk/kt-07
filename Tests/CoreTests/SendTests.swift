import XCTest
@testable import Core

final class SendTests: XCTestCase {
    /// 声に似た音
    func sung(_ sec: Double, _ f: (Double) -> Double) -> [Float] {
        var ph = 0.0
        return (0..<Int(sec * sampleRate)).map { i in
            ph += f(Double(i) / sampleRate) / sampleRate
            var v = 0.0
            for k in 1...12 { let d = Double(k); v += sin(2 * Double.pi * ph * d) / d }
            return Float(v * 0.15)
        }
    }
    func note(_ x: [Float], _ a: Double, _ b: Double) -> [Double] { detectPitch(Array(x[Int(a * sampleRate)..<Int(b * sampleRate)])).f0.dropFirst(6).dropLast(6).map { $0 > 0 ? midi($0) : 0 } }
    func run(_ x: [Float], _ notes: [SentNote], _ f: (inout Kero) -> Void = { _ in }) -> [Float] {
        var k = Kero(); k.on = true; f(&k); var l = x, r: [Float]? = nil; k.apply(&l, &r, notes); XCTAssertEqual(l.count, x.count); return l
    }

    func testFollowsNotes() {
        let x = sung(2) { 200 + 6 * sin(2 * .pi * 5.5 * $0) }       // 揺れのある声
        let y = run(x, [SentNote(start: 0, end: 1, pitch: 60), SentNote(start: 1, end: 2, pitch: 64)])
        for p in note(y, 0.05, 0.95) { XCTAssertEqual(p, 60, accuracy: 0.12) }
        for p in note(y, 1.05, 1.95) { XCTAssertEqual(p, 64, accuracy: 0.12) }
        // 音の大きさは大きく変わらない
        func rms(_ v: [Float]) -> Float { sqrt(v.reduce(0) { $0 + $1 * $1 } / Float(v.count)) }
        XCTAssertEqual(rms(y) / rms(x), 1, accuracy: 0.3)
        // 量を半分にすると、半分だけ近づく
        let h = run(sung(1) { _ in hz(55) }, [SentNote(start: 0, end: 1, pitch: 57)]) { $0.amount = 50 }
        for p in note(h, 0.1, 0.9) { XCTAssertEqual(p, 56, accuracy: 0.1) }
    }
    func testNuanceAndSpeed() {
        let x = sung(1.5) { hz(57.3 + 0.4 * sin(2 * .pi * 6 * $0)) }, n = [SentNote(start: 0, end: 1.5, pitch: 59)]
        func width(_ v: [Double]) -> Double { v.max()! - v.min()! }
        let flat = note(run(x, n), 0.3, 1.3), alive = note(run(x, n) { $0.nuance = 0 }, 0.3, 1.3)
        XCTAssertLessThan(width(flat), 0.15); XCTAssertGreaterThan(width(alive), 0.4)
        XCTAssertEqual(alive.reduce(0, +) / Double(alive.count), 59, accuracy: 0.1)
        let slow = note(run(x, n) { $0.speed = 40; $0.nuance = 0 }, 0, 1.4)
        XCTAssertLessThan(slow[2], 58.2); XCTAssertEqual(slow[(slow.count - 40)...].reduce(0, +) / 40, 59, accuracy: 0.25)
    }
    func testScaleChordHold() {
        let x = sung(1) { _ in hz(61.4) }
        XCTAssertEqual(note(run(x, []), 0.1, 0.9)[50], 61, accuracy: 0.1)
        XCTAssertEqual(note(run(x, []) { $0.setScale(0, Kero.shapes[1].1) }, 0.1, 0.9)[50], 62, accuracy: 0.1)
        XCTAssertEqual(note(run(x, []) { $0.toScale = false }, 0.1, 0.9)[50], 61.4, accuracy: 0.1)
        XCTAssertEqual(note(run(x, []) { $0.toScale = false; $0.tone1.transpose = 12 }, 0.1, 0.9)[50], 73.4, accuracy: 0.1)
        // 和音はオクターブを無視して近い音へ
        let c = [48.0, 52, 55].map { SentNote(start: 0, end: 1, pitch: $0) }
        XCTAssertEqual(note(run(x, c) { $0.chord = true }, 0.1, 0.9)[50], 60, accuracy: 0.1)
        // 音符が先に終わっても、鳴り終わるまで保つ
        let short = [SentNote(start: 0, end: 0.5, pitch: 65)]
        XCTAssertEqual(note(run(x, short), 0.6, 0.95)[20], 65, accuracy: 0.1); XCTAssertEqual(note(run(x, short) { $0.hold = false }, 0.6, 0.95)[20], 61, accuracy: 0.1)
        XCTAssertEqual(note(run(x, []) { $0.calib = 450 }, 0.1, 0.9)[50], 61 + 12 * log2(450 / 440), accuracy: 0.1)
        // 2声とパン
        var k = Kero(); k.on = true; k.tone1.pan = -1; k.tone2.level = 100; k.tone2.pan = 1; k.tone2.transpose = 7
        var l = x, r: [Float]? = nil; k.apply(&l, &r, []); XCTAssertEqual(note(l, 0.1, 0.9)[50], 61, accuracy: 0.1); XCTAssertEqual(note(r!, 0.1, 0.9)[50], 68, accuracy: 0.1)
    }
    func testLong() {
        // 分担して調べても、つなぎ目で乱れない
        let x = sung(20) { hz(57 + 2 * sin($0)) }, t = Date(), p = LongPitch.pitch(x).f0; print("KERO detect 20s:", Date().timeIntervalSince(t))
        for (i, f) in p.enumerated() where i > 8 && i < p.count - 9 { XCTAssertEqual(midi(f), 57 + 2 * sin(Double(i) * 0.005), accuracy: 0.1) }
        let u = Date(); let y = run(x, []); print("KERO 20s:", Date().timeIntervalSince(u)); XCTAssertLessThan(y.map { abs($0) }.max()!, 1)
    }

    func project() -> Project {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 60)]
        p.tracks = [Track(name: "MIDI", notes: [Note(beat: 0, length: 1, pitch: 60), Note(beat: 1, length: 1, pitch: 64)]), Track(name: "声", mode: .items), Track(name: "まとめ", mode: .items)]
        return p
    }
    func testNotesArrive() async throws {
        var p = project(); let voice = sung(2) { _ in 190 }
        p.media = [Media(name: "v", file: "v", duration: 2, hasVideo: false)]
        p.tracks[1].items = [Item(beat: 0, length: 2, takes: [Take(media: p.media[0].id)])]; p.tracks[1].fx.kero.on = true
        p.setNotes(from: p.tracks[0].id, to: p.tracks[1].id); p.tracks[0].mute = true
        XCTAssertEqual(p.notes(to: p.tracks[1].id), [SentNote(start: 0, end: 1, pitch: 60), SentNote(start: 1, end: 2, pitch: 64)])
        var c = ItemCache()
        let s = try await renderItems(p.tracks[1], p, &c, feed: Feed(notes: p.notes(to: p.tracks[1].id))) { _, a, b in Stereo(l: cut(voice, a, b), r: nil) }
        XCTAssertEqual(note(s.l, 0.1, 0.9)[40], 60, accuracy: 0.12); XCTAssertEqual(note(s.l, 1.1, 1.9)[40], 64, accuracy: 0.12)
        p.tracks[0].transpose = 12; p.tracks[0].sends[0].transpose = -5; XCTAssertEqual(p.notes(to: p.tracks[1].id)[0].pitch, 67)
        // 送り元を変えると前の線は消える
        p.tracks.append(Track(name: "別")); p.setNotes(from: p.tracks[3].id, to: p.tracks[1].id); XCTAssertTrue(p.tracks[0].sends.isEmpty); XCTAssertEqual(p.tracks[3].sends.count, 1)
        p.tracks.remove(at: 1); p.tidySends(); XCTAssertTrue(p.tracks[2].sends.isEmpty)
    }
    func testAudioSends() {
        var p = project(); let a = p.tracks[0].id, b = p.tracks[1].id, c = p.tracks[2].id
        p.tracks[1].sends = [Send(to: c, audio: true, volume: -6)]; p.tracks[1].volume = -6; p.tracks[1].toMaster = false
        XCTAssertEqual(p.gains()[1].0, 0); XCTAssertEqual(p.sources(c)[0].l, Float(pow(10, -0.6)), accuracy: 1e-5)
        p.tracks[1].sends[0].pre = true; XCTAssertEqual(p.sources(c)[0].l, Float(pow(10, -0.3)), accuracy: 1e-5)
        XCTAssertFalse(p.canSend(c, b)); XCTAssertTrue(p.canSend(a, b)); XCTAssertFalse(p.canSend(a, a))
        p.tracks[0].sends = [Send(to: b, audio: true)]; XCTAssertFalse(p.canSend(c, a))
        p.tracks.reverse(); XCTAssertEqual(p.renderOrder.map(\.id), [a, b, c]); p.tracks.reverse()
        // ソロ：送り先まで鳴る。送り先のソロでは送り元も届く
        p.tracks[1].solo = true; XCTAssertEqual(p.audible(), [false, true, true]); XCTAssertEqual(p.sources(b).count, 1); XCTAssertEqual(p.sources(c).count, 1)
        p.tracks[1].solo = false; p.tracks[2].solo = true; XCTAssertEqual(p.audible(), [false, false, true]); XCTAssertEqual(p.sources(c).count, 1)
        p.tracks[2].solo = false; p.tracks[0].solo = true; XCTAssertEqual(p.sources(c).count, 1); p.tracks[0].solo = false
        p.tracks[1].mute = true; XCTAssertTrue(p.sources(c).isEmpty)
        // 空のトラックで受けて、効果をまとめてかける
        let x = tone(0.5) { _ in 440 }, s = finish(Stem(), p.tracks[2], Feed(sounds: [(Bank(Stem(l: x)), 0.5, 0.5), (Bank(Stem(l: x)), 0.25, 0.25)]))
        XCTAssertNil(s.r); for i in stride(from: 0, to: x.count, by: 77) { XCTAssertEqual(s.l[i], x[i] * 0.75, accuracy: 1e-5) }
        let w = finish(Stem(l: Array(x[0..<100])), p.tracks[2], Feed(sounds: [(Bank(Stem(l: x)), 0, 1)])); XCTAssertEqual(w.r!.count, x.count); XCTAssertEqual(w.l[200], 0); XCTAssertEqual(w.r![50], x[50] * 2, accuracy: 1e-5)
    }
    func testOldFiles() throws {
        let p = project(); var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]; var ts = j["tracks"] as! [[String: Any]]
        for k in ts.indices { ts[k]["sends"] = nil; ts[k]["toMaster"] = nil; var f = ts[k]["fx"] as! [String: Any]; f["kero"] = nil; f["order"] = ["eq", "attack", "comp", "ott", "chorus", "reverb", "shock", "peak", "max"]; ts[k]["fx"] = f }
        j["tracks"] = ts
        let d = try decodeProject(JSONSerialization.data(withJSONObject: j)); XCTAssertTrue(d.tracks[0].toMaster); XCTAssertFalse(d.tracks[0].fx.kero.on)
        XCTAssertEqual(FX.tidy(d.tracks[0].fx.order, FX.standard).first, .kero)
        XCTAssertEqual(FX.tidy([], FX.master), FX.master)
        var q = p; q.tracks[0].sends = [Send(to: p.tracks[1].id, midi: true)]; XCTAssertEqual(try decodeProject(JSONEncoder().encode(q)), q)
    }

    func testSpot() {
        let s = VideoSettings(); var o = VisualObject(name: "a", kind: .shape); o.video.w = 0.25; o.video.h = 0.5; o.video.x = 0.375; o.video.y = 0.25
        XCTAssertEqual(o.spot(0, s), Spot(w: 480, h: 540))
        o.setSpot(0, s) { $0.x += 1; $0.w = 600 }; var q = o.spot(0, s); XCTAssertEqual(q.x, 1, accuracy: 1e-9); XCTAssertEqual(q.w, 600, accuracy: 1e-9); XCTAssertEqual(q.h, 540, accuracy: 1e-9); XCTAssertEqual(q.y, 0, accuracy: 1e-9)
        o.addKey(0); o.setSpot(4, s) { $0.x = -300; $0.h = 270; $0.turn = 90; $0.skewX = 20; $0.z = 1024; $0.opacity = 0.5 }
        XCTAssertEqual(o.keys.count, 2); q = o.spot(4, s)
        XCTAssertEqual(q.x, -300, accuracy: 1e-6); XCTAssertEqual(q.w, 600, accuracy: 1e-6); XCTAssertEqual(q.h, 270, accuracy: 1e-6); XCTAssertEqual(q.turn, 90); XCTAssertEqual(q.skewX, 20); XCTAssertEqual(q.opacity, 0.5)
        XCTAssertEqual(o.spot(0, s).x, 1, accuracy: 1e-6); XCTAssertEqual(o.spot(2, s).turn, 45, accuracy: 1e-9)
        // 奥行きで半分に見える
        let v = o.shown(4); XCTAssertEqual(v.w, 300 / 1920, accuracy: 1e-9); XCTAssertEqual(v.x + v.w / 2, 0.5 - 150 / 1920, accuracy: 1e-9)
        // 文字は形を保って大きさが変わる
        var t = VisualObject(name: "t", kind: .text); t.video.w = 0.2; t.video.h = 0.1; let was = t.caption.size
        t.setSpot(0, s) { $0.w *= 2 }; XCTAssertEqual(t.caption.size, was * 2, accuracy: 1e-9); XCTAssertEqual(t.spot(0, s).h, 216, accuracy: 1e-6)
        var p = Project(name: "a"); XCTAssertEqual(p.frame(p.beat(frame: 47)), 47); p.video.fps = 24; XCTAssertEqual(p.frame(p.beat(frame: 101)), 101)
    }
    func testPartsAreSeparate() throws {
        let s = VideoSettings(); var o = VisualObject(name: "a", kind: .shape, length: 8); o.video.w = 0.2; o.video.h = 0.2; o.video.x = 0.4; o.video.y = 0.4
        o.addKey(0, .move); o.setSpot(4, s) { $0.x = 100 }
        // 位置だけにキーがある間、大きさと回転は全体に効く
        o.setSpot(4, s) { $0.w = 800; $0.turn = 30 }
        XCTAssertEqual(o.keys.count, 2); XCTAssertEqual(o.spot(0, s).w, 800, accuracy: 1e-6); XCTAssertEqual(o.spot(0, s).turn, 30); XCTAssertEqual(o.spot(0, s).x, 0, accuracy: 1e-6); XCTAssertEqual(o.spot(4, s).x, 100, accuracy: 1e-6)
        // 回転のキーは、位置の動きにも緩急にも影響しない
        o.keys[0].ease = Ease(kind: .expo); let before = stride(from: 0.0, through: 8, by: 0.5).map { o.spot($0, s).x }
        o.addKey(1, .turn); o.setSpot(7, s) { $0.turn = 390 }
        XCTAssertEqual(o.keys(.turn).map(\.at), [1, 7]); XCTAssertEqual(o.keys(.move).count, 2); XCTAssertEqual(o.spot(4, s).turn, 210, accuracy: 1e-9)
        XCTAssertEqual(stride(from: 0.0, through: 8, by: 0.5).map { o.spot($0, s).x }, before)
        // 台本側も同じ
        var p = Project(name: "a"); p.objects = [o]; let st = Stage(p)
        for b in [0.5, 2, 3.3, 6] { let l = st.layers(p.seconds(b))[0]; XCTAssertEqual(l.turn, o.spot(b, s).turn, accuracy: 1e-6); XCTAssertEqual((l.video.x + l.video.w / 2 + l.dx * l.video.w - 0.5) * 1920, o.spot(b, s).x, accuracy: 1e-6) }
        // 分けても、それぞれの動きがつながる
        let (l, r) = p.split(o, at: 3)!
        for b in [0.5, 2.5] { XCTAssertEqual(l.spot(b, s).x, o.spot(b, s).x, accuracy: 1e-6); XCTAssertEqual(l.spot(b, s).turn, o.spot(b, s).turn, accuracy: 1e-6) }
        for b in [3.5, 6] { XCTAssertEqual(r.spot(b - 3, s).x, o.spot(b, s).x, accuracy: 1e-6); XCTAssertEqual(r.spot(b - 3, s).turn, o.spot(b, s).turn, accuracy: 1e-6) }
        // 片方だけ消しても、もう片方は残る。消した項目は今の状態で止まる
        o.clearKeys(.turn, at: 4); XCTAssertEqual(o.keys(.move).count, 2); XCTAssertFalse(o.has(.turn)); XCTAssertEqual(o.spot(0, s).turn, 210, accuracy: 1e-9)
        for k in o.keys(.move).reversed() { o.removeKey(k.id) }; XCTAssertTrue(o.keys.isEmpty); XCTAssertEqual(o.spot(5, s).x, 0, accuracy: 1e-6)
    }
    func testOldKeysSplit() throws {
        let s = VideoSettings(); var o = VisualObject(name: "a", kind: .shape, length: 8); o.video.w = 0.2; o.video.h = 0.3; o.video.x = 0.1; o.video.y = 0.4
        o.keys = [KeyFrame(at: 1, pose: Pose(x: 0.1, scale: 2, turn: 10, opacity: 0.5), ease: Ease(kind: .back)), KeyFrame(at: 5, pose: Pose(x: 0.4, scale: 2, turn: 90, opacity: 0.5))]
        var p = Project(name: "a"); p.objects = [o]
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]; var os = j["objects"] as! [[String: Any]]; var ks = os[0]["keys"] as! [[String: Any]]
        for i in ks.indices { ks[i]["part"] = nil }; os[0]["keys"] = ks; j["objects"] = os
        let n = try decodeProject(JSONSerialization.data(withJSONObject: j)).objects[0]
        // 動く項目だけがキーになり、見た目は変わらない
        XCTAssertEqual(Part.allCases.map { n.keys($0).count }, [0, 2, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0])
        for b in stride(from: 0.0, through: 8, by: 0.4) {
            let x = n.spot(b, s), y = o.spot(b, s)
            for (u, v) in [(x.x, y.x), (x.y, y.y), (x.w, y.w), (x.h, y.h), (x.turn, y.turn), (x.opacity, y.opacity)] { XCTAssertEqual(u, v, accuracy: 1e-6) }
        }
    }
    func testTrail() {
        let s = VideoSettings(); var o = VisualObject(name: "a", kind: .shape); o.video.w = 0.2; o.video.h = 0.2; o.video.x = 0.4; o.video.y = 0.4
        XCTAssertTrue(o.trail().isEmpty); o.addKey(0); o.addKey(4); XCTAssertTrue(o.trail().isEmpty)
        o.setSpot(4, s) { $0.x = 480; $0.y = -270 }
        let t = o.trail(); XCTAssertEqual(t.count, 25); XCTAssertEqual(t[0].x, 0.5, accuracy: 1e-9); XCTAssertEqual(t[24].x, 0.75, accuracy: 1e-9); XCTAssertEqual(t[24].y, 0.25, accuracy: 1e-9); XCTAssertEqual(t[12].x, 0.625, accuracy: 1e-9)
        // 行き過ぎる動きは、道もはみ出す
        o.keys[0].ease = Ease(kind: .back); XCTAssertGreaterThan(o.trail().map(\.x).max()!, 0.76)
    }
    func testSkew() {
        // 変換の式が、傾けて回して置いた結果の逆になっている
        var l = Layer(track: UUID(), media: UUID(), time: 0, video: TrackVideo()); l.video.w = 0.5; l.video.h = 0.5; l.video.x = 0.2; l.video.y = 0.1; l.skewX = 30; l.skewY = -12; l.turn = 25; l.scale = 1.3; l.wide = 0.8
        let g = l.place(400, 200, 800, 400)!, base = 1.0 * 1.3, px = 0.45 * 800, py = 0.35 * 400, a = 25 * Double.pi / 180
        for (x, y) in [(-100.0, -40.0), (60, 30), (0, 0), (100, -70)] {
            let (u, v) = l.lean(x * base * 0.8, y * base), sx = px + u * cos(a) - v * sin(a), sy = py + u * sin(a) + v * cos(a)
            XCTAssertEqual(g.m[0] * sx + g.m[1] * sy + g.m[2], 200 + x, accuracy: 1e-6); XCTAssertEqual(g.m[3] * sx + g.m[4] * sy + g.m[5], 100 + y, accuracy: 1e-6)
        }
        // 正の値で上が右へ傾く
        XCTAssertGreaterThan(l.lean(0, -10).0, 0); XCTAssertFalse(l.covers)
    }
}
