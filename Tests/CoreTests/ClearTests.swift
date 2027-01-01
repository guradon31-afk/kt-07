import XCTest
@testable import Core
import Net

final class ClearTests: XCTestCase {
    func still(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8) -> Still {
        let m = { (v: UInt8) in UInt8(Int(v) * Int(a) / 255) }
        return Still(rgba: (0..<(32 * 32)).flatMap { _ in [m(r), m(g), m(b), a] }, stride: 128, 32, 32)
    }
    func render(_ o: VisualObject, _ s: Still, mult: Bool = false) -> [UInt8] {
        var p = Project(name: ""); p.video.width = 160; p.video.height = 90; p.objects = [o]; let l = Stage(p).layers(0.5)
        return Still.matte(mult: mult, (Still(160, 90), Still(160, 90))) { $0.draw(l, threads: 1) { _ in (s, 32, 32) } }
    }
    func shape() -> VisualObject { var o = VisualObject(name: "", kind: .shape); o.video.flip = .none; o.video.w = 0.5; o.video.h = 0.5; o.video.x = 0.25; o.video.y = 0.25; return o }
    func at(_ p: [UInt8], _ x: Int, _ y: Int) -> [Int] { (0..<4).map { Int(p[(y * 160 + x) * 4 + $0]) } }
    func close(_ a: [Int], _ b: [Int], _ e: Int = 4, line: UInt = #line) { for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: e, "\(a) \(b)", line: line) } }

    func testBackgroundBecomesTransparent() {
        let p = render(shape(), still(255, 0, 0, 255))
        close(at(p, 80, 44), [255, 0, 0, 255]); XCTAssertEqual(at(p, 4, 4), [0, 0, 0, 0])
        var o = shape(); o.video.opacity = 0.5
        close(at(render(o, still(40, 200, 90, 255)), 80, 44), [40, 200, 90, 128], 6)
        close(at(render(o, still(40, 200, 90, 255), mult: true), 80, 44), [20, 100, 45, 128], 4)
        close(at(render(shape(), still(200, 100, 50, 102)), 80, 44), [200, 100, 50, 102], 8)
    }
    func testGlowIsHalfTransparent() {
        var o = shape(); o.video.look.filters = [Filter(.glow)]; o.video.look.filters![0].values[1] = 150
        let p = render(o, still(255, 255, 255, 255)), a = at(p, 80, 20)[3]
        XCTAssertGreaterThan(a, 8); XCTAssertLessThan(a, 250); XCTAssertEqual(at(p, 80, 44)[3], 255)
    }
    func testReadsTransparentVideo() {
        // 左上だけ不透明な赤。1/2に縮め、時計回りに90度回すと右上に来る
        var b = [UInt8](repeating: 0, count: 64 * 32 * 4)
        for y in 0..<16 { for x in 0..<16 { let i = (y * 64 + x) * 4; b[i + 2] = 255; b[i + 3] = 255 } }
        let s = Still(16, 32, alpha: true); kp_import4(b, 256, 64, 32, 1, 1, 0, s.image)
        XCTAssertEqual(s.clear![2 * 16 + 12], 255); XCTAssertEqual(s.clear![2 * 16 + 3], 0); XCTAssertEqual(s.clear![28 * 16 + 12], 0)
        XCTAssertEqual(Int(s.bytes[2 * 16 + 12]), 63, accuracy: 2)
        // 色に透明度が掛かっていない映像
        let t = Still(4, 4, alpha: true); kp_import4((0..<16).flatMap { _ in [UInt8(0), 0, 200, 128] }, 16, 4, 4, 0, 0, 1, t.image)
        XCTAssertEqual(Int(t.bytes[5]), 16 + 219 * 2126 * 200 / 10000 / 255, accuracy: 2); XCTAssertEqual(t.clear![5], 128)
    }
    /// 動く半透明の絵をGIFにする。中身は別の読み取り機でも確かめられるように残す
    func testWritesGif() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kite-test.gif"), full = FileManager.default.temporaryDirectory.appendingPathComponent("kite-full.gif")
        for (u, clear) in [(url, true), (full, false)] {
            let g = try XCTUnwrap(kg_open(u.path, 120, 80, 1))
            for f in 0..<12 {
                var p = [UInt8](repeating: 0, count: 120 * 80 * 4); let k = f == 5 ? 4 : f
                for y in 0..<80 { for x in 0..<120 { let i = (y * 120 + x) * 4, d = hypot(Double(x - 20 - k * 7), Double(y - 40)), on = d < 18
                    p[i] = on ? UInt8(x * 2) : 30; p[i + 1] = on ? UInt8(y * 3) : UInt8(x); p[i + 2] = on ? 200 : 90; p[i + 3] = clear ? (on ? 255 : 0) : 255 } }
                XCTAssertEqual(kg_add(g, p, 480, GifShape.delay(f, 15), clear ? 1 : 0, 1), 1)
            }
            XCTAssertEqual(kg_close(g), 1)
        }
        let d = try Data(contentsOf: url); XCTAssertEqual(String(decoding: d.prefix(6), as: UTF8.self), "GIF89a"); XCTAssertEqual(d.last, 0x3b)
        XCTAssertNil(kg_open("/nowhere/x.gif", 10, 10, 1))
    }
    func testGifTimingAndSize() {
        XCTAssertEqual((0..<30).reduce(0) { $0 + Int(GifShape.delay($1, 15)) }, 200); XCTAssertEqual(GifShape.delay(3, 20), 5)
        var v = VideoSettings(); v.gif = GifShape(width: 321, fps: 15); XCTAssertEqual(v.small.width, 320); XCTAssertEqual(v.small.height, 180); XCTAssertEqual(v.small.fps, 15)
        XCTAssertEqual(VideoSettings.even(1081), 1080); XCTAssertEqual(VideoSettings.even(3), 16); XCTAssertEqual(VideoSettings.even(9000), 4096)
    }
    func testLastFrame() {
        XCTAssertEqual(VideoSettings.frames(2.5, 30), 75); XCTAssertEqual(VideoSettings.frames(2.5 + 1e-9, 30), 75); XCTAssertEqual(VideoSettings.frames(2.5, 33), 82); XCTAssertEqual(VideoSettings.frames(0, 30), 1)
        for n in 1...400 { XCTAssertEqual(VideoSettings.frames(Double(n) / 30, 30), n) }
        // 最後のコマの時刻は、必ず終わりより前
        for f in GifShape.rates { for l in stride(from: 0.2, to: 6, by: 0.173) { let n = VideoSettings.frames(l, f); XCTAssertLessThan((Double(n) - 0.5) * l / Double(n), l); XCTAssertEqual((0..<n).reduce(0) { $0 + Int(GifShape.delay($1, step: l / Double(n))) }, Int((l * 100).rounded()), accuracy: 1) } }
        var p = Project(name: ""); p.tempo = [TempoEvent(beat: 0, bpm: 60)]; XCTAssertNil(p.lastKey); var o = VisualObject(); o.length = 3; o.keys = [KeyFrame(at: 0, part: .tilt), KeyFrame(at: 2.5, part: .tilt)]; p.objects = [o]; XCTAssertEqual(p.lastKey, 75)
    }
    func testOldSettingsOpen() throws {
        let d = try JSONEncoder().encode(VideoSettings()); XCTAssertFalse(String(decoding: d, as: UTF8.self).contains("clear")); XCTAssertEqual(try JSONDecoder().decode(VideoSettings.self, from: d), VideoSettings())
    }
}
