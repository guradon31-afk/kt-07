import Foundation

/// 決まった長さの遅れを行き来する読み取り口を重ねて、音程だけを変える。窓の長さがそのまま「機械っぽさ」になる
func heads(_ x: [Float], ratio: Double, window: Int, fade: Int, _ n: Int) -> [Float] {
    let W = Double(max(64, window)), F = max(8, min(W / 2, Double(fade))), S = W - F, slide = ratio - 1
    var out = [Float](repeating: 0, count: max(0, n))
    guard !x.isEmpty else { return out }
    x.withUnsafeBufferPointer { p in
        for i in out.indices {
            // 平均の遅れは窓の半分なので、その分だけ先を読んで位置をそろえる
            let t = Double(i) + W / 2, shift = slide * t
            var k = (shift / S).rounded(.up), sum: Float = 0
            while true {
                let d = k * S - shift
                if d >= W { break }
                let g = min(1, d / F, (W - d) / F), at = t - d
                if g > 0, at >= 0 {
                    let j = Int(at), f = Float(at - Double(j))
                    if j < p.count { sum += (p[j] * (1 - f) + (j + 1 < p.count ? p[j + 1] : 0) * f) * Float(g) }
                }
                k += 1
            }
            out[i] = sum
        }
    }
    return out
}

/// 音程と速さを別々に変える（窓式）。音程を先に変え、長さは直線でつないで合わせる
func windowed(_ x: [Float], ratio: Double, rate: Double, window: Int, fade: Int, _ n: Int) -> [Float] {
    let y = abs(ratio / rate - 1) < 1e-9 ? x : heads(x, ratio: ratio / rate, window: window, fade: fade, min(x.count, Int(Double(n) * rate) + 4))
    guard rate != 1 else { return Array(y.prefix(n)) + [Float](repeating: 0, count: max(0, n - y.count)) }
    return (0..<max(0, n)).map { i in
        let s = max(0, Double(i) * rate - 1), j = Int(s), f = Float(s - Double(j))
        return j < y.count ? y[j] * (1 - f) + (j + 1 < y.count ? y[j + 1] : 0) * f : 0
    }
}

/// 粒に切り、sinの山で半分ずつ重ねて並べる。粒の真ん中が、元の音の同じ時刻に来る
/// scatterを上げると読む位置が前後にばらつき、周期的な揺れが目立たなくなる
func sift(_ x: [Float], speed: Double, fade: Int, scatter: Double = 0, _ n: Int) -> [Float] {
    let F = max(32, fade), L = 2 * F
    var out = [Float](repeating: 0, count: max(0, n)), seed: UInt32 = 1
    let hill = (0..<L).map { Float(sin(.pi * Double($0) / Double(L))) }
    var at = -F
    while at < n {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        let sway = (Double(seed >> 16) / 65536 - 0.5) * scatter / 100 * Double(F)
        let from = Int((speed * Double(at) + (speed - 1) * Double(F) + sway).rounded())
        let a = max(0, -at, -from), b = min(L, n - at, x.count - from)
        if a < b { for j in a..<b { out[at + j] += x[from + j] * hill[j] } }
        at += F
    }
    return out
}

/// 粒の重ね合わせで音程と速さを別々に変える。上げるときは長さを先に、下げるときは音程を先に変える
func sifted(_ x: [Float], ratio: Double, rate: Double, fade: Int, scatter: Double = 0, _ n: Int) -> [Float] {
    if ratio == 1 { return sift(x, speed: rate, fade: fade, scatter: scatter, n) }
    if ratio < 1 { return sift(resample(x, ratio, Int(Double(x.count) / ratio)), speed: rate / ratio, fade: fade, scatter: scatter, n) }
    return resample(sift(x, speed: rate / ratio, fade: fade, scatter: scatter, Int(Double(n) * ratio) + 4), ratio, n)
}
