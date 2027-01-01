import XCTest
@testable import Core
import Net

final class StageTests: XCTestCase {
    private func sample() -> Project {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 120)]
        let m = Media(name: "v", file: "v.mp4", duration: 60, hasVideo: true); p.media = [m]
        let c = Clip(name: "c", media: m.id, start: 10, vowel: 10.1, end: 10.5); p.clips = [c]
        var t = Track(name: "t", clip: c.id)
        t.notes = [Note(beat: 0, length: 1, pitch: 60), Note(beat: 0, length: 0.5, pitch: 64), Note(beat: 2, length: 1, pitch: 62), Note(beat: 4, length: 3, pitch: 62)]
        p.tracks = [t]; return p
    }

    func testCues() {
        var p = sample()
        var c = p.cues(p.tracks[0])
        XCTAssertEqual(c.map(\.start), [0, 1, 2]); XCTAssertEqual(c.map(\.end), [1, 2, .infinity]); XCTAssertEqual(c.map(\.index), [0, 1, 2])
        XCTAssertEqual(c[0].source(0.2), 10.2, accuracy: 1e-9); XCTAssertEqual(c[0].source(0.9), 10.499, accuracy: 1e-9)   // 素材の終わりで止まる
        XCTAssertEqual(c[2].source(9), 10.499, accuracy: 1e-9)
        p.tracks[0].video.gap = .hide; c = p.cues(p.tracks[0]); XCTAssertEqual(c.map(\.end), [0.5, 1.5, 3.5])
        p.tracks[0].video.gap = .flow; c = p.cues(p.tracks[0]); XCTAssertEqual(c[1].source(1.9), 10.9, accuracy: 1e-9)
        p.tracks[0].mode = .speed; p.tracks[0].video.gap = .hold; p.clips[0].root = 48; XCTAssertEqual(p.cues(p.tracks[0])[0].source(0.1), 10.2, accuracy: 0.1)
        // 加工した素材は、元の動画の範囲に読み替える
        let made = Media(name: "m", file: "made-1.wav", duration: 1, hasVideo: false, made: true); p.media.append(made); p.tracks[0].mode = .tune
        p.clips[0].raw = RawClip(media: p.clips[0].media, start: 10, vowel: 10.1, end: 10.5, root: 60); p.clips[0].media = made.id; p.clips[0].start = 0; p.clips[0].end = 1
        XCTAssertEqual(p.cues(p.tracks[0])[0].source(0.4), 10.2, accuracy: 1e-9)
        // 抜き出した声から切り出しても、元の動画が映る
        let voice = Media(name: "声", file: "v.wav", duration: 60, hasVideo: false, origin: p.media[0].id); p.media.append(voice); p.clips[0].raw = nil; p.clips[0].media = voice.id; p.clips[0].start = 20; p.clips[0].end = 21
        XCTAssertEqual(p.cues(p.tracks[0])[0].media, p.media[0].id); XCTAssertEqual(p.cues(p.tracks[0])[0].source(0.4), 20.4, accuracy: 1e-9)
        p.media[0].hasVideo = false; XCTAssertTrue(p.cues(p.tracks[0]).isEmpty)
        // 映像の設定を変えても音は作り直さない
        var t = p.tracks[0]; t.video.x = 0.5; XCTAssertTrue(t.sameSound(p.tracks[0]))
    }
    func testItemCues() {
        var p = sample(); let id = p.media[0].id
        var i = Item(beat: 2, length: 4, takes: [Take(media: id)]); i.take.offset = 5; i.take.rate = 2
        var t = Track(name: "i", mode: .items); t.items = [i]; p.tracks = [t]
        XCTAssertEqual(p.cues(t)[0].source(1.5), 6, accuracy: 1e-9)
        t.items[0].take.reverse = true; XCTAssertEqual(p.cues(t)[0].source(1.5), 54, accuracy: 1e-9)
        t.items[0].take = Take(clip: p.clips[0].id); t.items[0].loop = true
        XCTAssertEqual(p.cues(t)[0].source(1.7), 10.2, accuracy: 1e-9)
    }
    func testEase() {
        for k in EaseKind.allCases { for s in EaseSide.allCases {
            let e = Ease(kind: k, side: s)
            XCTAssertEqual(e.at(0), 0); XCTAssertEqual(e.at(1), 1); XCTAssertEqual(e.at(0.9999), 1, accuracy: 0.05); XCTAssertEqual(e.at(0.0001), 0, accuracy: 0.05)
        } }
        XCTAssertGreaterThan(Ease(kind: .expo, side: .out).at(0.2), 0.7); XCTAssertGreaterThan(Ease(kind: .back, side: .out).at(0.7), 1)
        XCTAssertEqual(Ease(kind: .curve, x1: 1 / 3, y1: 1 / 3, x2: 2 / 3, y2: 2 / 3).at(0.37), 0.37, accuracy: 1e-6)
    }
    func testLayersAndTile() {
        var p = sample(); p.tracks[0].video.motion = Motion(on: true, seconds: 0.2, scale: 2, x: -1, opacity: 0.5, ease: Ease(kind: .linear))
        var s = Stage(p); XCTAssertEqual(s.length, 3.5)
        var l = s.layers(1.1)[0]; XCTAssertTrue(l.flipX); XCTAssertEqual(l.scale, 1.5, accuracy: 1e-9); XCTAssertEqual(l.dx, -0.5, accuracy: 1e-9); XCTAssertEqual(l.opacity, 0.75, accuracy: 1e-9)
        l = s.layers(0.4)[0]; XCTAssertFalse(l.flipX); XCTAssertEqual(l.scale, 1)
        p.tracks[0].mute = true; s = Stage(p); XCTAssertTrue(s.rows.isEmpty)
        p.tracks[0].video.evenMuted = true; XCTAssertEqual(Stage(p).rows.count, 1)
        for (n, cols, rows) in [(1, 1, 1), (4, 2, 2), (9, 3, 3), (5, 2, 3)] as [(Int, Int, Int)] {
            p.tracks = (0..<n).map { _ in var t = p.tracks[0]; t.id = UUID(); return t }; p.tile(p.tracks.map(\.id))
            let area = p.tracks.reduce(0) { $0 + $1.video.w * $1.video.h }; XCTAssertEqual(area, 1, accuracy: 1e-9)
            XCTAssertEqual(p.tracks[0].video.w, 1 / Double(cols), accuracy: 0.17); XCTAssertEqual(p.tracks[0].video.h, 1 / Double(rows), accuracy: 0.17)
        }
    }

    private func gradient(_ w: Int, _ h: Int) -> Still {
        let p = Still(w, h)
        for y in 0..<h { for x in 0..<w { p.bytes[y * w + x] = UInt8(20 + x * 200 / w) } }
        for y in 0..<(h / 2) { for x in 0..<(w / 2) { p.bytes[w * h + y * w / 2 + x] = UInt8(40 + y * 100 / (h / 2)); p.bytes[w * h * 5 / 4 + y * w / 2 + x] = 200 } }
        return p
    }
    private func layer(_ v: TrackVideo) -> Layer { Layer(track: UUID(), media: UUID(), time: 0, video: v) }

    func testDraw() {
        let src = gradient(320, 180), out = Still(320, 180)
        func go(_ l: Layer, threads: Int = 1) { out.fill(VideoSettings()); out.draw([l], threads: threads) { _ in (src, 320, 180) } }
        out.fill(VideoSettings()); XCTAssertEqual([Int(out.bytes[0]), Int(out.bytes[320 * 180]), Int(out.bytes[320 * 225])], [16, 128, 128])
        go(layer(TrackVideo())); XCTAssertEqual(memcmp(out.bytes, src.bytes, src.size), 0)       // 等倍はそのまま
        var l = layer(TrackVideo()); l.flipX = true; go(l, threads: 4)
        for (x, y) in [(0, 0), (100, 50), (319, 179)] { XCTAssertEqual(out.bytes[y * 320 + x], src.bytes[y * 320 + 319 - x]) }
        l.flipX = false; l.flipY = true; go(l); XCTAssertEqual(out.bytes[320 * 180], src.bytes[320 * 180 + 89 * 160])
        // 縮めて右下に置く。枠の外は背景のまま
        l = layer(TrackVideo(x: 0.5, y: 0.5, w: 0.5, h: 0.5)); go(l)
        XCTAssertEqual(out.bytes[89 * 320 + 200], 16); XCTAssertEqual(out.bytes[90 * 320 + 159], 16); XCTAssertEqual(Int(out.bytes[90 * 320 + 160]), 20, accuracy: 1); XCTAssertEqual(Int(out.bytes[179 * 320 + 319]), 219, accuracy: 1)
        // 縦長の枠：いっぱいに広げると左右が切れ、収めると上下に余白
        l = layer(TrackVideo(x: 0, y: 0, w: 0.25, h: 1)); go(l); XCTAssertEqual(Int(out.bytes[5 * 320 + 40]), 120, accuracy: 2); XCTAssertEqual(out.bytes[5 * 320 + 81], 16)
        l.video.fill = false; go(l); XCTAssertEqual(out.bytes[5 * 320 + 40], 16); XCTAssertEqual(Int(out.bytes[90 * 320 + 40]), 120, accuracy: 2)
        // 90度回転、不透明度、枠での切り取り、複数CPUでも同じ
        l = layer(TrackVideo()); l.turn = 90; go(l); XCTAssertEqual(out.bytes[90 * 320 + 60], 16); XCTAssertEqual(Int(out.bytes[90 * 320 + 160]), 120, accuracy: 2); XCTAssertGreaterThan(out.bytes[170 * 320 + 160], out.bytes[10 * 320 + 160])
        l = layer(TrackVideo()); l.opacity = 0.5; go(l); XCTAssertEqual(Int(out.bytes[160]), (120 + 16) / 2, accuracy: 2)
        l = layer(TrackVideo(x: 0.25, y: 0.25, w: 0.5, h: 0.5, clip: true)); l.scale = 3; l.turn = 17; go(l); XCTAssertEqual(out.bytes[90 * 320 + 79], 16); XCTAssertNotEqual(out.bytes[90 * 320 + 80], 16)
        l.video.clip = false; go(l); let one = Data(bytes: out.bytes, count: out.size); go(l, threads: 5); XCTAssertEqual(one, Data(bytes: out.bytes, count: out.size))
    }
    /// どんな位置・角度・大きさでも、範囲外を読み書きしない
    func testDrawFuzz() {
        var g = SystemRandomNumberGenerator(); let src = gradient(34, 18), pad = 4096, soft = Still(rgba: [UInt8](repeating: 90, count: 34 * 18 * 4), stride: 34 * 4, 34, 18)
        for _ in 0..<4000 {
            let w = 64, h = 36, raw = UnsafeMutablePointer<UInt8>.allocate(capacity: w * h * 3 / 2 + pad * 2); defer { raw.deallocate() }
            raw.initialize(repeating: 77, count: w * h * 3 / 2 + pad * 2)
            let b = raw + pad, d = kp_image(y: b, u: b + w * h, v: b + w * h * 5 / 4, a: nil, w: Int32(w), h: Int32(h))
            func r(_ a: Double, _ b: Double) -> Double { .random(in: a...b, using: &g) }
            var l = layer(TrackVideo(x: r(-1, 1), y: r(-1, 1), w: r(0.01, 2), h: r(0.01, 2), fill: .random(), zoom: r(0.1, 4), panX: r(-1, 1), panY: r(-1, 1)))
            l.scale = r(0.01, 5); l.turn = [0, 90, r(-360, 360)].randomElement()!; l.dx = r(-2, 2); l.flipX = .random(); l.flipY = .random()
            guard let k = l.place(34, 18, 64, 36) else { continue }
            kp_draw(d, Bool.random() ? src.image : soft.image, k.m, k.box, [r(-9, 30), r(-9, 30), r(20, 90), r(20, 90)], r(0, 1), Int32.random(in: 0...3), 0, 1)
            for i in 0..<pad { if raw[i] != 77 || raw[pad + w * h * 3 / 2 + i] != 77 { XCTFail("範囲外"); return } }
        }
    }
    func testImport() {
        let w = 64, h = 48; var y = [UInt8](repeating: 0, count: 80 * h), uv = [UInt8](repeating: 0, count: 80 * h / 2)
        for j in 0..<h { for i in 0..<w { y[j * 80 + i] = UInt8(i * 2 + j) } }
        for j in 0..<(h / 2) { for i in 0..<(w / 2) { uv[j * 80 + i * 2] = UInt8(i * 3); uv[j * 80 + i * 2 + 1] = UInt8(j * 5) } }
        for turn in 0..<4 { for k in 0..<3 {
            var a: Int32 = 0, b: Int32 = 0; kp_size(64, 48, Int32(k), Int32(turn), &a, &b); let p = Still(Int(a), Int(b)); XCTAssertEqual(p.w * p.h, (64 >> k) * (48 >> k))
            kp_import(y, 80, uv, 80, 64, 48, Int32(k), Int32(turn), p.image)
            let n = 1 << k, corner = Double(n - 1) * 1.5            // 左上の角の平均
            let at = [0, p.w - 1, p.w * p.h - 1, p.w * (p.h - 1)][turn]
            XCTAssertEqual(Double(p.bytes[at]), corner, accuracy: 0.51)
        } }
        let p = Still(64, 48); kp_import(y, 80, uv, 80, 64, 48, 0, 0, p.image)
        var y2 = [UInt8](repeating: 0, count: 80 * h), uv2 = [UInt8](repeating: 0, count: 80 * h / 2); kp_nv12(p.image, &y2, 80, &uv2, 80)
        XCTAssertEqual(y2, y); XCTAssertEqual(uv2, uv)
        var s = VideoSettings(); s.red = 1; p.fill(s); var o = [UInt8](repeating: 0, count: 64 * 48 * 4); kp_rgba(p.image, &o, 256)
        XCTAssertEqual(Int(o[0]), 255, accuracy: 3); XCTAssertEqual(Int(o[1]), 0, accuracy: 3); XCTAssertEqual(Int(o[2]), 0, accuracy: 3)
    }
    func testDrawSpeed() {
        let a = gradient(1920, 1080), o = Still(1920, 1080); var l = layer(TrackVideo()); l.scale = 1.1; l.turn = 3
        let t = Date(); for _ in 0..<10 { o.draw([l], threads: 1) { _ in (a, 1920, 1080) } }
        print("PERF 1080pを1枚重ねる: \(Date().timeIntervalSince(t) * 100)ms（1CPU）")
    }
    func testObjects() throws {
        var p = sample(); let m = p.media[0]
        var o = VisualObject(kind: .movie, layer: 2, beat: 2, length: 4, media: m.id, offset: 3, speed: 2); o.fit(1000, 1000, p.video)
        XCTAssertEqual(o.video.h, 1); XCTAssertEqual(o.video.w, 0.5625, accuracy: 1e-9); XCTAssertEqual(o.video.x, 0.21875, accuracy: 1e-9)
        var t = VisualObject(kind: .text, layer: 1, beat: 0, length: 4); t.leave.on = true; t.leave.seconds = 0.5; t.leave.ease.kind = .linear
        p.objects = [o, t]
        var s = Stage(p), l = s.layers(1.5)                      // トラックの映像 → 文字 → 動画 の順に手前
        XCTAssertEqual(l.count, 3); XCTAssertEqual(l[1].object?.kind, .text); XCTAssertEqual(l[2].time, 4, accuracy: 1e-9); XCTAssertNil(l[2].object)
        XCTAssertEqual(s.layers(1.75)[1].opacity, 0.5, accuracy: 1e-9); XCTAssertEqual(s.layers(2.5).count, 2)
        // 音のトラックがなくても作れる
        p.tracks = []; s = Stage(p); XCTAssertEqual(s.length, 3); XCTAssertEqual(s.layers(0.5).count, 1)
        XCTAssertEqual(p.freeLayer(4, 5), 1); XCTAssertEqual(p.freeLayer(3, 5), 3)
        // 分けても見た目は変わらない
        o.travel = Travel(on: true, x: 0.4, y: -0.2, scale: 2, turn: 90, opacity: 0.5, ease: Ease(kind: .back)); o.adopt(); XCTAssertEqual(Part.each.map { o.keys($0).count }, [2, 2, 2, 0, 0, 2, 0, 0]); o.video.opacity = 0.8; p.objects = [o]
        let a = Stage(p); let (x, y) = try XCTUnwrap(p.split(o, at: 3.5)); p.objects = [x, y]; let b = Stage(p)
        for t in stride(from: 1.01, to: 3, by: 0.13) {
            let u = a.layers(t)[0], v = b.layers(t)[0]; l = [u, v]
            XCTAssertEqual(u.time, v.time, accuracy: 1e-6); XCTAssertEqual(u.opacity, v.opacity, accuracy: 1e-6); XCTAssertEqual(u.turn, v.turn, accuracy: 1e-6)
            let f = u.place(1000, 1000, 1920, 1080)!, g = v.place(1000, 1000, 1920, 1080)!
            for i in 0..<6 { XCTAssertEqual(f.m[i], g.m[i], accuracy: 1e-3) }
        }
        XCTAssertNil(p.split(o, at: 2)); XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
        o.reverse = true; o.loop = true; XCTAssertEqual(p.cue(o)!.source(1.5), 56, accuracy: 1e-9)
    }
    func testLink() {
        var p = sample(); let m = p.media[0]; p.tracks = []
        var o = VisualObject(name: "v", kind: .movie, layer: 2, beat: 2, length: 4, media: m.id, offset: 3); o.keys = [KeyFrame(at: 0), KeyFrame(at: 4, pose: Pose(x: 1))]
        func step(_ f: (inout Project) -> Void) { let q = p; f(&p); p.link(from: q) }
        step { $0.objects = [o] }
        XCTAssertEqual(p.tracks.count, 1); XCTAssertEqual(p.tracks[0].film, 2); XCTAssertEqual(p.tracks[0].items[0].id, o.id); XCTAssertEqual(p.tracks[0].items[0].take.offset, 3)
        XCTAssertFalse(p.hasFilm(p.tracks[0])); XCTAssertEqual(Stage(p).rows.count, 1)
        step { $0.objects[0].beat = 5; $0.objects[0].speed = 2 }; XCTAssertEqual(p.tracks[0].items[0].beat, 5); XCTAssertEqual(p.tracks[0].items[0].take.rate, 2)
        step { $0.tracks[0].items[0].beat = 1; $0.tracks[0].items[0].take.offset = 4 }; XCTAssertEqual(p.objects[0].beat, 1); XCTAssertEqual(p.objects[0].offset, 4)
        step { $0.tracks[0].items[0].fx = Effects() }; step { $0.objects[0].layer = 5 }
        XCTAssertEqual(p.tracks.map(\.film), [5]); XCTAssertNotNil(p.tracks[0].items[0].fx)
        // 配置画面で分けると、映像も分かれて動きが続く
        step { q in let (l, r) = q.split(q.tracks[0].items[0], at: 3)!; q.tracks[0].items = [l, r] }
        XCTAssertEqual(p.objects.count, 2); XCTAssertEqual(p.objects[1].beat, 3); XCTAssertEqual(p.objects[1].offset, 6, accuracy: 1e-9); XCTAssertEqual(p.objects[1].pose(0).x, 0.5, accuracy: 1e-9); XCTAssertEqual(p.objects[1].layer, 5)
        step { $0.objects.remove(at: 1) }; XCTAssertEqual(p.tracks[0].items.count, 1)
        step { $0.objects[0].sound = false }; XCTAssertTrue(p.tracks[0].items[0].mute); step { $0.objects[0].sound = true }; XCTAssertFalse(p.tracks[0].items[0].mute)
        step { $0.tracks[0].items = [] }; XCTAssertEqual(p.objects.count, 1); XCTAssertFalse(p.objects[0].sound)
        // 映像だけの変更は、音の作り直しにならない
        step { $0.objects[0].sound = true }; let s = p.soundOnly; step { $0.objects[0].video.x = 0.3; $0.objects[0].keys = [] }; XCTAssertEqual(p.soundOnly, s)
        let q = p; p.link(from: nil); XCTAssertEqual(p, q)
        p.tempo = [TempoEvent(beat: 0, bpm: 90)]; XCTAssertEqual(Stage(p, last: (q, Stage(q))).rows, Stage(p).rows)
    }
    func testKeys() {
        var o = VisualObject(length: 8); o.keys = [KeyFrame(at: 1, pose: Pose(x: 0), ease: Ease(kind: .elastic, side: .out)), KeyFrame(at: 5, pose: Pose(x: 1, scale: 2, turn: 90))]
        XCTAssertEqual(o.pose(0).x, 0); XCTAssertEqual(o.pose(9).scale, 2)
        let before = stride(from: 0.0, to: 6, by: 0.1).map { o.pose($0).x }
        XCTAssertEqual(o.addKey(3), 1); XCTAssertEqual(o.addKey(2.2), 1); XCTAssertEqual(o.addKey(3.01), 2); XCTAssertEqual(o.keys.count, 4)
        for (i, v) in before.enumerated() { XCTAssertEqual(o.pose(Double(i) * 0.1).x, v, accuracy: 1e-6) }      // キーを足しても動きは同じ
        o.removeKey(o.keys[1].id); XCTAssertEqual(o.keys.count, 3)
        o.video = TrackVideo(x: 0.2, y: 0.2, w: 0.2, h: 0.4); let v = o.shown(8); XCTAssertEqual(v.w, 0.4, accuracy: 1e-9); XCTAssertEqual(v.x + v.w / 2, 1.3, accuracy: 1e-9)
    }
    func testLook() {
        let src = gradient(320, 180), out = Still(320, 180)
        func go(_ f: (inout Look) -> Void) { var l = layer(TrackVideo()); f(&l.video.look); out.fill(VideoSettings()); out.draw([l], threads: 3) { _ in (src, 320, 180) } }
        go { $0.bright = 0.1 }; XCTAssertEqual(Int(out.bytes[160]), 142, accuracy: 1)
        go { $0.saturation = 0 }; XCTAssertEqual(out.bytes[320 * 225], 128)
        go { $0.mosaic = 0.2 }; XCTAssertEqual(out.bytes[0], out.bytes[35]); XCTAssertNotEqual(out.bytes[0], out.bytes[36])
        go { $0.blur = 0.05 }; XCTAssertEqual(Int(out.bytes[90 * 320 + 160]), 120, accuracy: 2); XCTAssertGreaterThan(out.bytes[0], 20)
        go { $0.left = 0.5 }; XCTAssertEqual(out.bytes[100], 16); XCTAssertEqual(out.bytes[200], src.bytes[200])
        go { $0.mono = true; $0.tone = Paint(r: 1, g: 1, b: 1) }; XCTAssertEqual(Int(out.bytes[320 * 225]), 128, accuracy: 1)
        // 色を抜くと背景が見える
        let green = Still(64, 64); var g = VideoSettings(); g.green = 1; green.fill(g); var l = layer(TrackVideo()); l.video.look.key = true; XCTAssertFalse(l.covers)
        out.fill(VideoSettings()); out.draw([l]) { _ in (green, 64, 64) }; XCTAssertEqual(out.bytes[90 * 320 + 160], 16)
        go { $0.key = true }; XCTAssertEqual(out.bytes[160], src.bytes[160])
        // 加算・乗算、影、並べる
        var w = VideoSettings(); w.red = 0.5; w.green = 0.5; w.blue = 0.5
        for (b, want) in [(Blend.add, 230), (.multiply, 68), (.screen, 178)] { var l = layer(TrackVideo()); l.video.look.blend = b; out.fill(w); out.draw([l]) { _ in (src, 320, 180) }; XCTAssertEqual(Int(out.bytes[160]), want, accuracy: 3, b.label) }
        l = layer(TrackVideo(x: 0.4, y: 0.4, w: 0.2, h: 0.2)); l.video.look.shadow = true; l.video.look.shadowY = 0.1; l.video.look.across = 3; out.fill(w); out.draw([l]) { _ in (src, 320, 180) }
        XCTAssertLessThan(out.bytes[115 * 320 + 160], 100); XCTAssertNotEqual(out.bytes[90 * 320 + 100], 126); XCTAssertEqual(out.bytes[90 * 320 + 50], 126)
        var k = Look(); k.shakeX = 0.1; XCTAssertNotEqual(k.shake(0.1).0, k.shake(0.3).0); XCTAssertEqual(k.shake(0.1).0, k.shake(0.101).0); XCTAssertLessThanOrEqual(abs(k.shake(5).0), 0.1)
        let a = gradient(640, 360); k = Look(); k.blur = 0.02; let t = Date(); for _ in 0..<5 { _ = a.painted(k, blur: 10, mosaic: 0) }; print("PERF 640x360のぼかし \(Date().timeIntervalSince(t) * 200)ms")
    }
    /// 透明な画像を重ねても、縁が黒ずまない
    func testAlpha() {
        let w = 64, h = 64; var px = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let d = hypot(Double(x) - 31.5, Double(y) - 31.5), a = max(0, min(1, 20 - d)); for c in 0..<4 { px[(y * w + x) * 4 + c] = UInt8(a * 255) } } }
        let s = Still(rgba: px, stride: w * 4, w, h), o = Still(160, 160); var v = VideoSettings(); v.red = 1; v.green = 1; v.blue = 1; o.fill(v)
        var l = layer(TrackVideo(fill: false)); l.object = VisualObject(kind: .image); XCTAssertFalse(l.covers)
        o.draw([l]) { _ in (s, 64, 64) }
        XCTAssertGreaterThan((0..<(160 * 160)).map { o.bytes[$0] }.min()!, 230)        // 白地に白い丸なので、暗い所が出ない
        v = VideoSettings(); o.fill(v); l.opacity = 0.5; o.draw([l]) { _ in (s, 64, 64) }
        XCTAssertEqual(Int(o.bytes[80 * 160 + 80]), 125, accuracy: 3); XCTAssertEqual(o.bytes[3 * 160 + 3], 16)
    }
    func testOldProjectGetsVideo() throws {
        let p = sample(); var d = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
        d["video"] = ["width": 1280, "encoding": ["crf": 18]] as [String: Any]
        var t = d["tracks"] as! [[String: Any]]; t[0]["video"] = ["x": 0.5, "motion": ["on": true]] as [String: Any]; d["tracks"] = t
        var q = try decodeProject(JSONSerialization.data(withJSONObject: d))
        XCTAssertEqual(q.video.width, 1280); XCTAssertEqual(q.video.height, 1080); XCTAssertEqual(q.video.encoding.crf, 18); XCTAssertEqual(q.video.encoding.preset, "medium")
        XCTAssertEqual(q.tracks[0].video.x, 0.5); XCTAssertTrue(q.tracks[0].video.motion.on); XCTAssertEqual(q.tracks[0].video.motion.ease.kind, .expo)
        d["video"] = nil; t[0]["video"] = nil; d["tracks"] = t; q = try decodeProject(JSONSerialization.data(withJSONObject: d)); XCTAssertEqual(q, p)
    }
}
