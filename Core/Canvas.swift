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
            // 重ねがけの効果。使う範囲だけを切り出してかけるので、できた絵の位置を直して置く
            let fx: (Still, Double, Double)? = look.chain.isEmpty ? nil : {
                let box = [g.box[0] * kx, g.box[1] * ky, g.box[2] * kx, g.box[3] * ky], most = max(box[2] - box[0], box[3] - box[1])
                guard box[2] - box[0] >= 1, box[3] - box[1] >= 1 else { return nil }
                return s.filtered(look.chain, box: box, unit: fine * ch / 1080, limit: Int(min(3200, max(most, 1.5 * max(cw, ch) * fine))), age: l.age, rest: l.rest)
            }()
            let clip = v.clip ? [(v.x * cw).rounded(), (v.y * ch).rounded(), ((v.x + v.w) * cw).rounded(), ((v.y + v.h) * ch).rounded()] : [0, 0, cw, ch]
            func put(_ s: Still, _ l: Layer, _ alpha: Double, _ blend: Blend) {
                // 縮めて取り込んだ映像に合わせて座標を直す
                guard let g = l.place(sw, sh, cw, ch) else { return }
                var m = [g.m[0] * kx, g.m[1] * kx, g.m[2] * kx, g.m[3] * ky, g.m[4] * ky, g.m[5] * ky]
                var box = [g.box[0] * kx, g.box[1] * ky, g.box[2] * kx, g.box[3] * ky]; let d = image, i = s.image
                if let fx { m[2] += fx.1; m[5] += fx.2; box = [0, 0, Double(s.w), Double(s.h)] }
                guard box[2] > box[0], box[3] > box[1] else { return }
                if threads <= 1 { kp_draw(d, i, m, box, clip, alpha, blend.number, 0, 1) }
                else { DispatchQueue.concurrentPerform(iterations: threads) { n in kp_draw(d, i, m, box, clip, alpha, blend.number, Int32(n), Int32(threads)) } }
            }
            let nx = max(1, min(9, look.across)), ny = max(1, min(9, look.down)), a = l.turn * .pi / 180
            var spots: [Layer] = []
            for j in 0..<ny { for i in 0..<nx {
                var n = l; let px = (Double(i) - Double(nx - 1) / 2) * l.scale * l.wide * v.w * cw, py = (Double(j) - Double(ny - 1) / 2) * l.scale * v.h * ch, (ox, oy) = l.lean(px, py)
                n.dx += (ox * cos(a) - oy * sin(a)) / (v.w * cw); n.dy += (ox * sin(a) + oy * cos(a)) / (v.h * ch); spots.append(n)
            } }
            if look.shadow {
                let dark = (fx?.0 ?? s).shade()
                for n in spots { var q = n; q.dx += look.shadowX * ch / (v.w * cw); q.dy += look.shadowY / v.h; put(dark, q, l.opacity * look.shadowAlpha, .normal) }
            }
            for n in spots { put(fx?.0 ?? s, n, l.opacity, look.blend) }
        }
    }
}
