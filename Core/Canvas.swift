import Foundation
#if canImport(Net)
import Net
#endif

/// 映像1コマ。明るさの面と、縦横半分の色の面を持つ
final class Still {
    let w: Int, h: Int
    let bytes: UnsafeMutablePointer<UInt8>
    var size: Int { w * h * 3 / 2 + (clear == nil ? 0 : w * h * 5 / 4) }
    init(_ w: Int, _ h: Int, alpha: Bool) {
        self.w = w & ~1; self.h = h & ~1; bytes = .allocate(capacity: max(6, self.w * self.h * 3 / 2))
        if alpha { clear = .allocate(capacity: max(6, self.w * self.h * 5 / 4)) }
    }
    init(_ w: Int, _ h: Int) { self.w = w & ~1; self.h = h & ~1; bytes = .allocate(capacity: max(6, self.w * self.h * 3 / 2)) }
    deinit { bytes.deallocate(); clear?.deallocate() }
    /// 透明度。元の大きさのものと、色の面に合わせた縦横半分のもの
    private(set) var clear: UnsafeMutablePointer<UInt8>?
    private let lock = NSLock()
    private var memo: (Double, Outline?)?
    var image: kp_image { kp_image(y: bytes, u: bytes + w * h, v: bytes + w * h * 5 / 4, a: clear, w: Int32(w), h: Int32(h)) }

    /// 透明度つきの画像から作る（RGBA、色には透明度を掛けてあるもの）
    convenience init(rgba: UnsafePointer<UInt8>, stride: Int, _ w: Int, _ h: Int) {
        self.init(w, h)
        clear = .allocate(capacity: max(6, self.w * self.h * 5 / 4))
        kp_alpha(rgba, Int32(stride), image)
    }

    /// 色や輪郭の効果をかけたもの
    func painted(_ k: Look, blur: Double, mosaic: Double) -> Still {
        let o = Still(w, h, alpha: clear != nil || k.key)
        func uv(_ c: Paint) -> (Double, Double) { let y = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b; return ((c.b - y) / 1.8556, (c.r - y) / 1.5748) }
        let (ku, kv) = uv(k.keyColor), (tu, tv) = uv(k.tone)
        var q = kp_look()
        q.bright = k.bright; q.contrast = k.contrast; q.saturation = k.saturation; q.hue = k.hue * .pi / 180
        q.mono = k.mono ? 1 : 0; q.ty = 0.2126 * k.tone.r + 0.7152 * k.tone.g + 0.0722 * k.tone.b; q.tu = tu; q.tv = tv
        q.key = k.key ? 1 : 0; q.ku = ku; q.kv = kv; q.range = k.keyRange; q.soft = max(0.005, k.keySoft)
        q.blur = Int32(max(0, min(400, (blur / 1.7).rounded()))); q.mosaic = Int32(max(0, min(2000, mosaic.rounded())))
        kp_paint(image, &q, o.image)
        return o
    }
    /// 形のふちまでの距離。同じ絵なら前の計算を使う
    func outline(_ level: Double) -> Outline? {
        if clear == nil { return nil }
        lock.lock(); defer { lock.unlock() }
        if let m = memo, m.0 == level { return m.1 }
        let o = Outline(self, level: level); memo = (level, o); return o
    }
    /// 同じ形の黒い影
    func shade() -> Still {
        let o = Still(w, h, alpha: clear != nil)
        kp_fill(o.image, 16, 128, 128)
        if let a = clear, let b = o.clear { memcpy(b, a, w * h * 5 / 4) }
        return o
    }

    func fill(_ s: VideoSettings) {
        let r = s.red, g = s.green, b = s.blue, y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        func k(_ v: Double) -> UInt8 { UInt8(max(16, min(240, v.rounded()))) }
        kp_fill(image, k(16 + 219 * y), k(128 + 224 * (b - y) / 1.8556), k(128 + 224 * (r - y) / 1.5748))
    }
    /// プレビュー用の背景。透明なら市松模様にする
    func back(_ s: VideoSettings) { if s.clear == true { kp_checker(image, Int32(max(4, h / 36))) } else { fill(s) } }
    /// 黒と白の背景に描いて比べ、透明度つきのRGBAにする
    static func matte(mult: Bool, _ pair: (Still, Still), draw: (Still) -> Void) -> [UInt8] {
        kp_fill(pair.0.image, 16, 128, 128); kp_fill(pair.1.image, 235, 128, 128); draw(pair.0); draw(pair.1)
        var out = [UInt8](repeating: 0, count: pair.0.w * pair.0.h * 4); kp_matte(pair.0.image, pair.1.image, &out, Int32(pair.0.w * 4), mult ? 1 : 0)
        return out
    }
    /// find には素材の映像を返してもらう。なければその層は描かない
    func draw(_ layers: [Layer], threads: Int = 4, find: (Layer) -> (Still, Double, Double)?) {
        let cw = Double(w), ch = Double(h)
        for l in layers {
            if let k = l.warp { bend(k, threads: threads); continue }
            guard let (p, sw, sh) = find(l), let g = l.place(sw, sh, cw, ch) else { continue }
            let kx = Double(p.w) / sw, ky = Double(p.h) / sh, look = l.video.look
            // 画面1画素が、手元の映像の何画素にあたるか
            let fine = hypot(g.m[3], g.m[4]) * ky
            let s = look.paints ? p.painted(look, blur: look.blur * ch * fine, mosaic: look.mosaic * ch * fine) : p
            let v = l.video
            /// 手元の映像の、画面に見えている範囲
            func seen() -> [Double]? {
                guard look.chain.contains(where: { $0.kind == .spread }) else { return nil }
                var r = [Double.infinity, .infinity, -.infinity, -.infinity]
                for q in [l] + l.path {
                    guard let g = q.place(sw, sh, cw, ch) else { continue }
                    let f = q.flat(cw, ch)
                    for j in 0...8 { for i in 0...8 {
                        var p = [Double(i) / 8 * cw, Double(j) / 8 * ch, 1]
                        if let f { let e = f.at(p); guard e[2] > 1 / 5000 else { continue }; p = [e[0] / e[2], e[1] / e[2], 1] }
                        let u = (g.m[0] * p[0] + g.m[1] * p[1] + g.m[2]) * kx, w = (g.m[3] * p[0] + g.m[4] * p[1] + g.m[5]) * ky
                        r = [min(r[0], u), min(r[1], w), max(r[2], u), max(r[3], w)]
                    } }
                }
                return r[2] > r[0] && r[3] > r[1] ? r : nil
            }
            // 重ねがけの効果。使う範囲だけを切り出してかけるので、できた絵の位置を直して置く
            let fx: (Still, Double, Double)? = look.chain.isEmpty ? nil : {
                let box = [g.box[0] * kx, g.box[1] * ky, g.box[2] * kx, g.box[3] * ky], most = max(box[2] - box[0], box[3] - box[1])
                guard box[2] - box[0] >= 1, box[3] - box[1] >= 1 else { return nil }
                let view = seen(), wide = view == nil ? min(3200, max(most, 1.5 * max(cw, ch) * fine)) : min(4200, max(most, 3 * max(cw, ch) * fine))
                return s.filtered(look.chain, box: box, unit: fine * ch / 1080, limit: Int(wide), age: l.age, rest: l.rest, view: view)
            }()
            let clip = v.clip ? [(v.x * cw).rounded(), (v.y * ch).rounded(), ((v.x + v.w) * cw).rounded(), ((v.y + v.h) * ch).rounded()] : [0, 0, cw, ch]
            /// 縮めて取り込んだ映像に合わせて直した、置き方
            func grid(_ l: Layer) -> (m: [Double], box: [Double], flat: [Double]?, place: [Double]?)? {
                guard let g = l.place(sw, sh, cw, ch) else { return nil }
                var m = [g.m[0] * kx, g.m[1] * kx, g.m[2] * kx, g.m[3] * ky, g.m[4] * ky, g.m[5] * ky]
                var box = [g.box[0] * kx, g.box[1] * ky, g.box[2] * kx, g.box[3] * ky]
                if let fx { m[2] += fx.1; m[5] += fx.2; box = [0, 0, Double(fx.0.w), Double(fx.0.h)] }
                guard box[2] > box[0], box[3] > box[1] else { return nil }
                guard let f = l.flat(cw, ch) else { return (m, box, nil, nil) }
                return ((Grid3(m: m + [0, 0, 1]) * f).m, box, f.m, m)
            }
            func put(_ s: Still, _ l: Layer, _ alpha: Double, _ blend: Blend) {
                guard alpha > 0.002, let g = grid(l) else { return }
                let d = image, i = s.image
                if let b = l.block, let m = g.place { s.block(on: self, b, grid: m, box: g.box, edge: edge, cw, ch, alpha: alpha, blend: blend, threads: threads); return }
                if let f = g.flat {
                    let n = max(1, threads), hold: [Double]? = v.clip ? f : nil
                    DispatchQueue.concurrentPerform(iterations: n) { k in kp_tilt(d, i, g.m, g.box, hold, clip, alpha, blend.number, Int32(k), Int32(n)) }
                    return
                }
                if threads <= 1 { kp_draw(d, i, g.m, g.box, clip, alpha, blend.number, 0, 1) }
                else { DispatchQueue.concurrentPerform(iterations: threads) { n in kp_draw(d, i, g.m, g.box, clip, alpha, blend.number, Int32(n), Int32(threads)) } }
            }
            let nx = max(1, min(9, look.across)), ny = max(1, min(9, look.down))
            /// 並べる分も含めた置き場所
            func spots(_ l: Layer) -> [Layer] {
                let a = l.turn * .pi / 180; var out: [Layer] = []
                for j in 0..<ny { for i in 0..<nx {
                    var n = l; let px = (Double(i) - Double(nx - 1) / 2) * l.scale * l.wide * v.w * cw, py = (Double(j) - Double(ny - 1) / 2) * l.scale * v.h * ch, (ox, oy) = l.lean(px, py)
                    n.dx += (ox * cos(a) - oy * sin(a)) / (v.w * cw); n.dy += (ox * sin(a) + oy * cos(a)) / (v.h * ch); out.append(n)
                } }
                return out
            }
            func cast(_ n: Layer) -> Layer { var q = n; q.dx += look.shadowX * ch / (v.w * cw); q.dy += look.shadowY / v.h; return q }
            let top = fx?.0 ?? s, edge = l.video.look.solid.flatMap { $0.on ? top.outline($0.level) : nil }, dark = look.shadow ? top.shade() : nil
            func scene(_ l: Layer) {
                let all = spots(l)
                if let dark { for n in all { put(dark, cast(n), l.opacity * look.shadowAlpha, .normal) } }
                for n in all { put(top, n, l.opacity, look.blend) }
            }
            if !l.path.isEmpty {
                // 置き方を変えて何度も描き、重さに合わせて平均する。描く範囲だけを取り分けておく
                var r = [cw, ch, 0, 0]
                for q in l.path { for n in spots(q).flatMap({ dark == nil ? [$0] : [$0, cast($0)] }) {
                    guard let g = grid(n) else { continue }
                    if g.flat != nil {
                        // 一部がカメラの後ろに回るときは、画面全体を描く範囲にする
                        var all = [g.m]
                        if let b = n.block, let m = g.place { for e in [b.near, b.rear] { var q = n; q.lens = e; if let f = q.flat(cw, ch) { all.append((Grid3(m: m + [0, 0, 1]) * f).m) } } }
                        for k in all.map({ Grid3(m: $0).inverse }) { for (bx, by) in [(g.box[0], g.box[1]), (g.box[2], g.box[1]), (g.box[0], g.box[3]), (g.box[2], g.box[3])] {
                            guard let e = k?.at([bx, by, 1]), e[2] > 16 else { r = [0, 0, cw, ch]; break }
                            let x = e[0] / e[2], y = e[1] / e[2]; r = [min(r[0], x), min(r[1], y), max(r[2], x), max(r[3], y)]
                        } }
                        continue
                    }
                    let m = g.m, det = m[0] * m[4] - m[1] * m[3]
                    guard abs(det) > 1e-12 else { continue }
                    for (bx, by) in [(g.box[0], g.box[1]), (g.box[2], g.box[1]), (g.box[0], g.box[3]), (g.box[2], g.box[3])] {
                        let u = bx - m[2], w = by - m[5], x = (u * m[4] - w * m[1]) / det, y = (w * m[0] - u * m[3]) / det
                        r[0] = min(r[0], x); r[1] = min(r[1], y); r[2] = max(r[2], x); r[3] = max(r[3], y)
                    }
                } }
                let x0 = Int32(max(0, max(r[0] - 2, clip[0]))) & ~1, y0 = Int32(max(0, max(r[1] - 2, clip[1]))) & ~1, x1 = Int32(min(cw, min(r[2] + 3, clip[2] + 1))) & ~1, y1 = Int32(min(ch, min(r[3] + 3, clip[3] + 1))) & ~1
                if x1 > x0, y1 > y0 {
                    let n = Int(x1 - x0) * Int(y1 - y0) * 3 / 2; var back = [UInt8](repeating: 0, count: n), sum = [UInt32](repeating: 0, count: n), left: UInt32 = 65536
                    let total = max(1e-9, l.fade.reduce(0, +))
                    kp_keep(image, x0, y0, x1, y1, &back)
                    for (i, q) in l.path.enumerated() {
                        let w = i == l.path.count - 1 ? left : min(left, UInt32((l.fade[i] / total * 65536).rounded())); left -= w
                        if w == 0 { continue }
                        scene(q); kp_gather(image, x0, y0, x1, y1, w, &sum); kp_back(image, x0, y0, x1, y1, back)
                    }
                    kp_settle(image, x0, y0, x1, y1, sum)
                }
                if !l.ghost { continue }
            }
            scene(l)
        }
    }
}
