import XCTest
@testable import Core
#if canImport(Net)
import Net
#endif

final class CrossTests: XCTestCase {
    private func picture(_ w: Int, _ h: Int) -> Still {
        let s = Still(w, h); let m = s.image
        for y in 0..<h { for x in 0..<w { m.y[y * w + x] = UInt8(40 + (x * 90 / w) + (y * 60 / h) + ((x / 20 + y / 20) % 2) * 40) } }
        for i in 0..<(w * h / 4) { m.u[i] = UInt8(100 + i % 50); m.v[i] = 140 }
        return s
    }
    private func bytes(_ s: Still) -> [UInt8] { Array(UnsafeBufferPointer(start: s.bytes, count: s.w * s.h * 3 / 2)) }
    func testCurves() {
        for k in Cross.Kind.allCases { for back in [false, true] {
            let c = Cross(kind: k, back: back)
            // 始まりと終わりでは、元の映像そのまま
            XCTAssertTrue(c.warp(0).idle, "\(k)"); XCTAssertTrue(c.warp(1).idle, "\(k)"); XCTAssertFalse(c.warp(0.49).idle); XCTAssertFalse(c.warp(0.51).idle)
            for i in 0...200 { let w = c.warp(Double(i) / 200); for v in [w.lens, w.shrink, w.turn, w.blur, w.swirl, w.gain] { XCTAssertTrue(v.isFinite) }; XCTAssertGreaterThan(w.shrink, 0); XCTAssertGreaterThanOrEqual(w.lens, 0) }
        } }
        // 手本を測った値（切り替わりまでの秒、ゆがみ、寄り）
        let c = Cross(); for (t, a, z) in [(0.6, 0.57, 1.19), (0.4, 1.0, 1.325), (0.23, 1.82, 1.466), (0.13, 3.4, 1.58)] { let w = c.warp((1 - t) / 2); XCTAssertEqual(w.lens / a, 1, accuracy: 0.15); XCTAssertEqual(1 / w.shrink, z, accuracy: 0.06) }
        for (t, a, z) in [(0.15, 7.4, 0.409), (0.25, 2.58, 0.614), (0.483, 0.99, 0.78), (0.75, 0.316, 0.91)] { let w = c.warp((1 + t) / 2); XCTAssertEqual(w.lens / a, 1, accuracy: 0.35); XCTAssertEqual(1 / w.shrink, z, accuracy: 0.09) }
    }
    func testBend() {
        let a = picture(160, 90), was = bytes(a); a.bend(Warp(), threads: 3); XCTAssertEqual(bytes(a), was)
        // 分担の数を変えても同じ絵になる
        for k in Cross.Kind.allCases { for u in [0.3, 0.48, 0.5, 0.52, 0.8] { let w = Cross(kind: k, x: 0.3, y: 0.8).warp(u), p = picture(160, 90), q = picture(160, 90); p.bend(w, threads: 1); q.bend(w, threads: 7); XCTAssertEqual(bytes(p), bytes(q), "\(k)"); XCTAssertNotEqual(bytes(p), was) } }
        // 縮小すると、中心は動かず、外側は折り返しで埋まる
        let p = picture(160, 90); p.bend(Warp(shrink: 2), threads: 2); XCTAssertEqual(Int(p.bytes[45 * 160 + 80]), Int(was[45 * 160 + 80]), accuracy: 42)
        // 真っ平らな映像は、明るさのほか変わらない
        let f = Still(64, 36); kp_fill(f.image, 116, 90, 150); f.bend(Warp(lens: 5, shrink: 1.5, turn: 1, blur: 0.5, swirl: 0.4), threads: 2); XCTAssertEqual(Set(bytes(f)), [116, 90, 150]); f.bend(Warp(gain: 0.5), threads: 1); XCTAssertEqual(f.bytes[0], 66)
        Still(2, 2).bend(Warp(lens: 3), threads: 2)
    }
    func testGlitch() {
        let c = Cross(kind: .glitch), a = c.warp(0.45, at: 0.3).glitch!, b = c.warp(0.05, at: 0.03).glitch!
        XCTAssertEqual(a, c.warp(0.45, at: 0.31).glitch); XCTAssertNotEqual(a.seed, c.warp(0.45, at: 0.34).glitch!.seed); XCTAssertGreaterThan(a.spread, b.spread * 2)
        // ずれの散らばりは、決めた大きさになる
        var all: [Float] = []; for i in 0..<60 { all += Glitch(spread: 0.07, tint: 1, seed: i).table().rows }
        let v = (all.reduce(0) { $0 + $1 * $1 } / Float(all.count)).squareRoot(); XCTAssertEqual(v, 0.07, accuracy: 0.008)
        // ずれがなければ元の映像のまま（色の変換の丸めだけ）
        let p = picture(160, 90); for i in 0..<(80 * 45) { p.image.u[i] = 122; p.image.v[i] = 133 }; let was = bytes(p); p.glitch(Glitch(spread: 0, tint: 0, seed: 3), threads: 3); let gap = zip(bytes(p), was).map { abs(Int($0) - Int($1)) }; XCTAssertLessThanOrEqual(gap.max()!, 2)
        // 大きさの違う画面でも、模様は同じ場所に出る
        let t = a.table(), u = a.table(); XCTAssertEqual(t.rows, u.rows); XCTAssertEqual(t.cells, u.cells); XCTAssertEqual(t.tint, u.tint)
        let q = picture(160, 90); q.glitch(Glitch(spread: 3, tint: 30, seed: 1), threads: 5); Still(2, 2).glitch(a, threads: 3)
    }
    func testRush() throws {
        let c = Cross(kind: .rush)
        // 手本を測った流れの量（60分の1秒のコマ、画面の幅に対する割合）
        for (f, v) in [(28.0, 0.018), (36, 0.08), (40, 0.127), (44, 0.197), (48, 0.32)] { XCTAssertEqual(c.warp(0.5 * (f - 20) / 46).slide!.shift, v, accuracy: 0.05, "\(f)") }
        for (f, v) in [(70.0, 0.19), (76, 0.09), (82, 0.033), (86, 0.017)] { XCTAssertEqual(-c.warp(0.5 + 0.5 * (f - 66) / 42).slide!.shift, v, accuracy: 0.02, "\(f)") }
        XCTAssertGreaterThan(c.warp(0.5 * 35 / 46).lens, 100); XCTAssertLessThan(c.warp(0.2).lens, 0.01)
        XCTAssertEqual(Cross(kind: .rush, back: true).warp(0.3).slide!.shift, -c.warp(0.3).slide!.shift)
        XCTAssertGreaterThan(Shard.set(25, 1).count, 15); XCTAssertEqual(Shard.set(25, 1).map(\.y), Shard.set(27, 1).map(\.y)); XCTAssertTrue(Shard.set(25, 0).isEmpty); XCTAssertLessThan(Shard.set(104, 1).count, 8)
        // 横へ流すだけなら、絵はそのままずれる
        let p = Still(160, 90), q = Still(160, 90); kp_fill(p.image, 60, 128, 128); kp_patch(p.image, 0.5, 0, 0.75, 1, 200, 128, 128)
        kp_slide(p.image, 0.25, 0, [0, 0, 0], q.image, 0, 1); XCTAssertEqual(Int(q.bytes[45 * 160 + 60]), 200, accuracy: 1); XCTAssertEqual(Int(q.bytes[45 * 160 + 30]), 60, accuracy: 1); XCTAssertEqual(Int(q.bytes[45 * 160 + 100]), 60, accuracy: 1)
        for n in [1, 3] { for i in 0..<n { kp_slide(p.image, -3.7, 0.9, [5, -5, 0.3], q.image, Int32(i), Int32(n)) } }
        // 一瞬だけ前の映像に戻る。ほかの瞬間は、次の映像のまま
        var s = Project(name: "a"); s.tempo[0].bpm = 60; s.video.fps = 30
        var a = VisualObject(name: "a", kind: .shape, layer: 1, beat: 0, length: 4), b = a, x = a, top = a; b.id = UUID(); b.beat = 4; x.id = UUID(); x.kind = .cross; x.layer = 2; x.beat = 3; x.length = 2; x.cross.kind = .rush; top.id = UUID(); top.layer = 3; top.beat = 4; a.name = "x"; s.objects = [a, b, x, top]
        func seen(_ p: Project) -> [UUID] { let g = Stage(p); return (0..<30).map { g.layers(4 + (Double($0) + 0.5) / 30)[0].track } }
        XCTAssertEqual(seen(s).filter { $0 == a.id }.count, 1); XCTAssertEqual(Stage(s).layers(4.2).last?.track, top.id)
        s.objects[2].cross.flash = false; XCTAssertFalse(seen(s).contains(a.id)); XCTAssertEqual(try decodeProject(JSONEncoder().encode(s)), s)
    }
    func testStage() throws {
        var p = Project(name: "a"); p.tempo[0].bpm = 60
        var a = VisualObject(name: "a", kind: .shape, layer: 1, beat: 0, length: 4), b = a, c = a, top = a; b.id = UUID(); b.beat = 4; c.id = UUID(); c.kind = .cross; c.layer = 2; c.beat = 3; c.length = 2; top.id = UUID(); top.layer = 3; top.length = 8; a.name = "x"
        p.objects = [a, b, c, top]
        let s = Stage(p); XCTAssertEqual(s.layers(1).map(\.track), [a.id, top.id]); let l = s.layers(3.8); XCTAssertEqual(l.map(\.track), [a.id, c.id, top.id]); XCTAssertEqual(l[1].warp!.lens, Cross().warp(0.4).lens, accuracy: 1e-6); XCTAssertEqual(s.layers(4.2)[0].track, b.id); XCTAssertNil(l[0].warp)
        XCTAssertEqual(p.seam(3.6, within: 1)!, 4, accuracy: 1e-9); XCTAssertNil(p.seam(2, within: 1)); XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any], os = j["objects"] as! [[String: Any]]; os[0]["cross"] = nil; j["objects"] = os; XCTAssertEqual(try decodeProject(JSONSerialization.data(withJSONObject: j)).objects[0].cross, Cross())
    }
    func testRange() {
        // 途中だけの書き出しは、全部を書き出したときの同じ場所と一致する
        let x = (0..<400_000).map { (i: Int) -> Float in let a: Double = sin(Double(i) * 0.03), v: Double = 0.6 + 0.4 * sin(Double(i) * 0.0002); return Float(0.7 * a * v) }, b = Bank(Stem(l: x)); var m = MasterFX(); m.peak.on = true; m.peak.threshold = -6; m.eq.gain = 3
        func go(_ r: Range<Int>?) -> [Float] { var o: [Float] = []; mixdown([b], [(1, 1)], fx: m, range: r) { l, _, n in o += UnsafeBufferPointer(start: l, count: n) }; return o }
        let all = go(nil), part = go(200_000..<260_000); XCTAssertEqual(all.count, 400_000); XCTAssertEqual(part.count, 60_000); XCTAssertLessThan(zip(part, all[200_000...]).map { abs($0 - $1) }.max()!, 0.01)
        XCTAssertEqual(go(0..<1000).count, 1000); let late = go(399_000..<410_000); XCTAssertEqual(late.count, 11_000); XCTAssertEqual(late.last, 0)
        var p = Project(name: "a"); p.tracks = [Track(name: "a", mode: .items), Track(name: "b", mode: .items)]; for i in 0..<2 { p.tracks[i].items = [Item(beat: 0, length: 1), Item(beat: 2, length: 1)] }; p.tracks[1].solo = true
        let o = p.only([p.tracks[0].items[1].id]); XCTAssertEqual(o.tracks[0].items, [p.tracks[0].items[1]]); XCTAssertEqual(o.gains().map(\.0), [1, 0])
    }
}
