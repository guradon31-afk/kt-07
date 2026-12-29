import Foundation
#if canImport(Net)
import Net
#endif

/// 映像1コマ。明るさの面と、縦横半分の色の面を持つ
final class Picture {
    let w: Int, h: Int
    let bytes: UnsafeMutablePointer<UInt8>
    var size: Int { w * h * 3 / 2 }
    init(_ w: Int, _ h: Int) { self.w = w & ~1; self.h = h & ~1; bytes = .allocate(capacity: max(6, self.w * self.h * 3 / 2)) }
    deinit { bytes.deallocate() }
    var image: kp_image { kp_image(y: bytes, u: bytes + w * h, v: bytes + w * h * 5 / 4, w: Int32(w), h: Int32(h)) }

    func fill(_ s: VideoSettings) {
        let r = s.red, g = s.green, b = s.blue, y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        func k(_ v: Double) -> UInt8 { UInt8(max(16, min(240, v.rounded()))) }
        kp_fill(image, k(16 + 219 * y), k(128 + 224 * (b - y) / 1.8556), k(128 + 224 * (r - y) / 1.5748))
    }
    /// find には素材の映像を返してもらう。なければその層は描かない
    func draw(_ layers: [Layer], threads: Int = 4, find: (Layer) -> (Picture, Double, Double)?) {
        for l in layers {
            guard let (p, sw, sh) = find(l), let g = l.place(sw, sh, Double(w), Double(h)) else { continue }
            // 縮めて取り込んだ映像に合わせて座標を直す
            let kx = Double(p.w) / sw, ky = Double(p.h) / sh
            let m = [g.m[0] * kx, g.m[1] * kx, g.m[2] * kx, g.m[3] * ky, g.m[4] * ky, g.m[5] * ky]
            let box = [g.box[0] * kx, g.box[1] * ky, g.box[2] * kx, g.box[3] * ky]
            let v = l.video, cw = Double(w), ch = Double(h)
            let clip = v.clip ? [(v.x * cw).rounded(), (v.y * ch).rounded(), ((v.x + v.w) * cw).rounded(), ((v.y + v.h) * ch).rounded()] : [0, 0, cw, ch]
            let d = image, s = p.image
            if threads <= 1 { kp_draw(d, s, m, box, clip, l.opacity, 0, 1) }
            else { DispatchQueue.concurrentPerform(iterations: threads) { i in kp_draw(d, s, m, box, clip, l.opacity, Int32(i), Int32(threads)) } }
        }
    }
}
