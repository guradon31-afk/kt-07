import Foundation
#if canImport(Net)
import Net
#endif

/// 立体化。絵の形のまま奥へ厚みを付ける
struct Solid: Codable, Equatable {
    var on = false
    var depth = 60.0                // 厚み。画面の短い方を1080としたときの画素
    var tinted = false              // 側面を決めた色で塗る。切なら絵のふちの色を使う
    var color = Paint(r: 0.35, g: 0.35, b: 0.4)
    var shade = 0.6                 // 光の当たり方による明るさの差
    var lightX = -0.5, lightY = -0.8        // 光が来る向き。0なら正面から
    var level = 0.5                 // これより濃い所を形とみなす
    var front = false               // 表の面を元の位置に置く。切なら厚みの真ん中が元の位置
    var face = false                // 表と裏の面も、光の当たり方で暗くする
}
/// 描くときに使う、立体の置き方
struct Block: Equatable {
    var near: [Double], rear: [Double]      // 画面の点を、表の面・裏の面の上の点へ移す式。Layer.lens と同じ形
    var light: [Double]             // 板の横・縦・表向きの向きに対する、光の当たり方
    var solid: Solid
}
extension Solid {
    /// 光の来る向き
    var sun: [Double] { let n = sqrt(lightX * lightX + lightY * lightY + 1); return [lightX / n, lightY / n, -1 / n] }
}
/// 絵の形のふちまでの距離。中は負。計算に時間がかかるので、同じ絵の間は使い回す
final class Outline {
    let w: Int, h: Int, step: Double
    let far: UnsafeMutablePointer<Float>
    init?(_ s: Still, level: Double, most: Int = 1000) {
        guard let a = s.clear else { return nil }
        let k = Swift.max(1, (Swift.max(s.w, s.h) + most - 1) / most)
        w = (s.w + k - 1) / k + 4; h = (s.h + k - 1) / k + 4; step = Double(k); far = .allocate(capacity: w * h)
        kp_field(a, Int32(s.w), Int32(s.h), Int32(k), Swift.max(0.02, Swift.min(0.98, level)), far, Int32(w), Int32(h))
    }
    deinit { far.deallocate() }
}
extension Still {
    /// 立体にして描く。grid は板の上の点から、この絵の画素へ移す式
    func block(on d: Still, _ b: Block, grid: [Double], box: [Double], edge: Outline?, _ cw: Double, _ ch: Double, alpha: Double, blend: Blend, threads: Int) {
        func full(_ g: [Double]) -> [Double] { var l = Layer.blank; l.lens = g; return (Grid3(m: grid + [0, 0, 1]) * (l.flat(cw, ch) ?? Grid3())).m }
        let s = b.solid, c = s.color, y = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b
        var q = kp_block()
        withUnsafeMutableBytes(of: &q.near) { $0.copyBytes(from: full(b.near).withUnsafeBytes { Array($0) }) }
        withUnsafeMutableBytes(of: &q.rear) { $0.copyBytes(from: full(b.rear).withUnsafeBytes { Array($0) }) }
        q.box = (box[0], box[1], box[2], box[3]); q.skew = (grid[0], grid[1], grid[3], grid[4]); q.light = (b.light[0], b.light[1], b.light[2])
        q.shade = Swift.max(0, Swift.min(1, s.shade)); q.face = s.face ? 1 : 0; q.tint = s.tinted ? 1 : 0
        q.cy = 16 + 219 * y; q.cu = 128 + 224 * (c.b - y) / 1.8556; q.cv = 128 + 224 * (c.r - y) / 1.5748
        q.opacity = Swift.min(1, alpha); q.blend = blend.number
        if let e = edge { q.edge = UnsafePointer(e.far); q.ew = Int32(e.w); q.eh = Int32(e.h); q.step = e.step }
        // 描く範囲。角がどれか後ろに回っていれば画面全体
        var r = [cw, ch, 0.0, 0.0]
        find: for g in [full(b.near), full(b.rear)] {
            guard let k = Grid3(m: g).inverse else { continue }
            for (x, y) in [(box[0], box[1]), (box[2], box[1]), (box[0], box[3]), (box[2], box[3])] {
                let e = k.at([x, y, 1]); guard e[2] > 16 else { r = [0, 0, cw, ch]; break find }
                let u = e[0] / e[2], v = e[1] / e[2]; r = [Swift.min(r[0], u), Swift.min(r[1], v), Swift.max(r[2], u), Swift.max(r[3], v)]
            }
        }
        let x0 = Int32(Swift.max(0, r[0] - 2)) & ~1, y0 = Int32(Swift.max(0, r[1] - 2)) & ~1, x1 = Int32(Swift.min(cw, r[2] + 4)) & ~1, y1 = Int32(Swift.min(ch, r[3] + 4)) & ~1
        guard x1 > x0, y1 > y0 else { return }
        q.area = (x0, y0, x1, y1)
        let to = d.image, from = image, n = Swift.max(1, threads) * 4, ready = q
        DispatchQueue.concurrentPerform(iterations: n) { i in var k = ready; kp_solid(to, from, &k, Int32(i), Int32(n)) }
    }
}
extension Layer {
    static var blank: Layer { Layer(track: UUID(), media: UUID(), time: 0, video: TrackVideo()) }
}
