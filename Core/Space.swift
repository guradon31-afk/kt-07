import Foundation

struct Chorus: Codable, Hashable {
    var on = false
    var voices = 3
    var rate = 0.6, depth = 30.0            // 音程の揺れ（Hz、%。100%で約50セント）
    var levelRate = 0.4, levelDepth = 20.0  // 音量の揺れ
    var preDelay = 0.0                      // ミリ秒
    var lowCut = 120.0, highCut = 16_000.0
    var width = 100.0
    var wet = 50.0, dry = 100.0
}

struct Reverb: Codable, Hashable {
    enum Kind: Int, Codable, CaseIterable, Identifiable {
        case booth, room, studio, plate, chamber, hall, warmHall, bigHall, church, space, karma
        var id: Int { rawValue }
        var label: String { ["小部屋", "部屋", "スタジオ", "プレート", "チェンバー", "ホール", "暖かいホール", "大ホール", "教会", "宇宙", "KarmaFX型"][rawValue] }
        /// 広さ、初期反射の強さ、響きの最初のこもり具合
        var shape: (size: Double, early: Double, dull: Double) {
            [(0.35, 1.2, 0.2), (0.55, 1.0, 0.25), (0.7, 0.9, 0.1), (0.6, 0.15, 0), (0.85, 0.7, 0.15), (1.2, 0.6, 0.15), (1.3, 0.5, 0.5), (1.7, 0.45, 0.2), (2.2, 0.35, 0.3), (2.8, 0.1, 0.1), (0.6, 1, 0)][rawValue]
        }
        var seconds: Double { [0.4, 0.8, 1.0, 1.6, 1.4, 2.2, 2.4, 3.2, 5, 9, 1.5][rawValue] }
    }
    var on = false
    var kind = Kind.hall
    var decay = 2.2                         // 60dB下がるまでの秒数
    var preDelay = 20.0, feedback = 0.0     // ミリ秒、%
    var damping = 35.0, diffusion = 80.0, early = 60.0
    var lowCut = 150.0, highCut = 12_000.0
    var width = 100.0
    var wet = 30.0, dry = 100.0

    mutating func pick(_ k: Kind) {
        kind = k; decay = k.seconds
        // 本物の初期設定（Decay 19・Damping 63・Early Reflection 127・Diffusion 127）と同じ状態にする
        if k == .karma { damping = 50; early = 100; diffusion = 100; preDelay = 0; feedback = 0; lowCut = 20; highCut = 20_000; width = 100 }
    }
    /// KarmaFX型の初期反射（48kHzでの位置と大きさ）。本物に一瞬の音を通して測った値
    fileprivate static let karmaWait = 500, karmaLate: Float = 1.31
    fileprivate static let karmaL: [(Int, Float)] = [(236, -0.12), (237, -0.4), (239, 0.1), (241, -0.08), (408, 0.17), (506, -0.08), (507, -0.15), (600, 0.16), (677, -0.16), (766, 0.06), (767, 0.16), (850, -0.13), (851, -0.08), (852, 0.06), (902, -0.08), (903, -0.53), (905, 0.13), (907, -0.11), (915, 0.08), (916, 0.12), (917, -0.06), (984, -0.09), (985, -0.14), (1154, 0.11), (1155, 0.08), (1229, 0.08), (1230, 0.08), (1348, -0.15), (1425, 0.08), (1518, 0.06), (1519, 0.12), (1595, 0.3), (1596, 0.17), (1597, -0.1), (1599, 0.07), (1632, -0.13), (1685, -0.11), (1857, 0.1), (1903, 0.06), (1908, 0.1), (1909, 0.16), (1996, 0.07), (2004, -0.11), (2097, 0.06), (2130, -0.08), (2131, -0.17), (2138, 0.11), (2261, -0.11), (2262, -0.09), (2268, -0.09), (2377, -0.06), (2529, 0.06), (2575, -0.1), (2577, 0.06), (2784, 0.06), (2810, -0.22), (2812, 0.07), (2940, 0.1), (2941, 0.12), (3011, 0.08), (3058, -0.12), (3225, -0.06), (3254, 0.07), (3490, 0.15), (3491, 0.07), (3492, -0.07), (3738, -0.09), (3739, -0.06), (3740, 0.07), (3930, -0.07)]
    fileprivate static let karmaR: [(Int, Float)] = [(249, 0.1), (250, 0.41), (252, -0.1), (254, 0.08), (408, 0.16), (506, 0.08), (507, 0.14), (600, -0.16), (601, -0.06), (677, -0.17), (767, 0.16), (850, 0.14), (851, 0.07), (915, -0.09), (916, -0.11), (917, 0.06), (968, -0.44), (969, -0.25), (970, 0.18), (973, -0.08), (974, 0.07), (984, -0.09), (985, -0.14), (1154, 0.1), (1177, 0.13), (1178, 0.06), (1348, 0.15), (1519, -0.07), (1632, -0.13), (1685, -0.13), (1687, -0.11), (1688, -0.27), (1690, 0.06), (1857, 0.11), (1895, -0.11), (1896, -0.17), (1897, 0.06), (1987, 0.23), (1989, -0.06), (1995, 0.06), (1996, 0.1), (2004, 0.12), (2138, -0.09), (2267, 0.06), (2268, 0.08), (2377, -0.06), (2405, -0.19), (2528, -0.06), (2529, -0.07), (2620, -0.11), (2621, -0.11), (2705, -0.22), (2706, -0.2), (2707, 0.1), (2710, -0.06), (2776, -0.07), (2784, -0.08), (2803, -0.12), (2804, -0.09), (2918, -0.06), (3010, 0.07), (3123, -0.1), (3124, -0.05), (3218, -0.05), (3339, -0.06), (3430, -0.11), (3431, -0.07), (3528, 0.11), (3626, 0.09), (3848, -0.08)]
}

/// 長さを後から変えられる遅延
private struct Line {
    var buf: [Float], at = 0
    init(_ n: Int) { buf = [Float](repeating: 0, count: max(1, n)) }
}

private struct Rand { var s: UInt64
    mutating func next() -> Double { s = s &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Double(s >> 33) / Double(1 << 31) }
}

/// 音を、高さごとの大きさは変えずに、短い時間の中へ細かく散らす
private enum Scatter {
    static let length = 512, size = 2048
    /// 高さごとに時間のずれ方が違う、短い響き
    static func make(_ rng: inout Rand) -> [Double] {
        var re = [Double](repeating: 0, count: length), im = re
        for k in 1..<(length / 2) {
            let t = 2 * Double.pi * rng.next()
            re[k] = cos(t); im[k] = sin(t); re[length - k] = re[k]; im[length - k] = -im[k]
        }
        re[0] = 1; re[length / 2] = 1
        turn(&re, &im, back: true)
        // 後ろへいくほど少し弱くする。全体の大きさは1にそろえる
        for i in 0..<length { re[i] *= 1 - 0.55 * Double(i) / Double(length) }
        let e = re.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return re.map { $0 / e }
    }
    static func run(_ x: [Float], _ h: [Double]) -> [Float] {
        let n = x.count, hop = size - length
        var out = [Float](repeating: 0, count: n), a = h + [Double](repeating: 0, count: size - h.count), b = [Double](repeating: 0, count: size)
        turn(&a, &b, back: false)
        var re = b, im = b, at = 0
        while at < n {
            // 2区間を実部と虚部に入れて、一度に計算する
            for i in 0..<size { re[i] = i < hop && at + i < n ? Double(x[at + i]) : 0; im[i] = i < hop && at + hop + i < n ? Double(x[at + hop + i]) : 0 }
            turn(&re, &im, back: false)
            for i in 0..<size { let u = re[i] * a[i] - im[i] * b[i]; im[i] = re[i] * b[i] + im[i] * a[i]; re[i] = u }
            turn(&re, &im, back: true)
            for i in 0..<size { if at + i < n { out[at + i] += Float(re[i]) }; if at + hop + i < n { out[at + hop + i] += Float(im[i]) } }
            at += hop * 2
        }
        return out
    }
    /// フーリエ変換。backは逆向き（長さで割る）
    static func turn(_ re: inout [Double], _ im: inout [Double], back: Bool) {
        let n = re.count
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { m in
            var j = 0
            for i in 1..<n { var b = n >> 1; while j & b != 0 { j ^= b; b >>= 1 }; j |= b; if i < j { r.swapAt(i, j); m.swapAt(i, j) } }
            var len = 2
            while len <= n {
                let half = len / 2, w = (back ? 2 : -2) * Double.pi / Double(len)
                for k in 0..<half {
                    let c = cos(w * Double(k)), s = sin(w * Double(k)); var i = k
                    while i < n { let q = i + half, x = r[q] * c - m[q] * s, y = r[q] * s + m[q] * c; r[q] = r[i] - x; m[q] = m[i] - y; r[i] += x; m[i] += y; i += len }
                }
                len <<= 1
            }
            if back { for i in 0..<n { r[i] /= Double(n); m[i] /= Double(n) } }
        } }
    }
}

extension Chorus {
    func apply(_ l: inout [Float], _ r: inout [Float]?) {
        guard on, !l.isEmpty else { return }
        let inR = r ?? l, n = l.count, V = max(1, min(6, voices))
        var wetL = [Float](repeating: 0, count: n), wetR = wetL
        let hz = max(0.02, rate), swing = min(0.03, (pow(2, 50 * depth / 100 / 1200) - 1) / (2 * .pi * hz)) * sampleRate
        let base = preDelay / 1000 * sampleRate + swing + 2
        // 広がり50%で左右の似方が0.84、100%で0になる（本物を測った値）
        let alike = 1 - pow(max(0, min(1, width / 100)), 2.64), apart = max(0, 1 - alike * alike).squareRoot()
        let dip = levelDepth / 100, even = ((1 - dip / 2) * (1 - dip / 2) + dip * dip / 8).squareRoot()
        var rng = Rand(s: 7)
        for v in 0..<V {
            // 声ごとに違う、約10msの細かい響きへ散らしてから揺らす。重ねても特定の高さが消えにくい
            let one = Scatter.make(&rng), other = Scatter.make(&rng)
            let near = Scatter.run(l, one), far = Scatter.run(inR, zip(one, other).map { $0 * alike + $1 * apart })
            let step = 2 * Double.pi * hz / sampleRate, astep = 2 * Double.pi * levelRate / sampleRate
            let phase = 2 * Double.pi * Double(v) / Double(V), late = 2 * Double.pi * rng.next()
            near.withUnsafeBufferPointer { p in far.withUnsafeBufferPointer { q in
                var d = 0.0, g: Float = 0
                @inline(__always) func at(_ p: UnsafeBufferPointer<Float>, _ k: Int, _ f: Float) -> Float {
                    let a = p[k - 1], b = p[k], c = p[k + 1], e = p[k + 2]
                    return b + 0.5 * f * (c - a + f * (2 * a - 5 * b + 4 * c - e + f * (3 * (b - c) + e - a)))
                }
                for i in 0..<n {
                    let turn: Double = step * Double(i) + phase
                    if i & 15 == 0 {
                        d = base + swing * sin(turn)
                        g = Float((1 - dip * (0.5 + 0.5 * sin(astep * Double(i) + late))) / even)
                    } else { d += swing * step * cos(turn) }
                    let s = Double(i) - d
                    guard s >= 1 else { continue }
                    let k = Int(s), f = Float(s - Double(k))
                    guard k + 2 < n else { continue }
                    wetL[i] += at(p, k, f) * g; wetR[i] += at(q, k, f) * g
                }
            } }
        }
        for f in [Biquad(.highPass, max(20, lowCut)), Biquad.lowPass(min(20_000, highCut))] { f.run(&wetL); f.run(&wetR) }
        let a = Float(dry / 100), b = Float(wet / 100 / Double(V).squareRoot())
        var outR = inR
        for i in 0..<n {
            l[i] = l[i] * a + wetL[i] * b; outR[i] = inR[i] * a + wetR[i] * b
        }
        r = outR
    }
}

extension Biquad {
    static func lowPass(_ f: Double) -> Biquad {
        var b = Biquad(.highPass, f)
        // 高域通過の係数を低域通過に直す
        let w = 2 * Double.pi * f / sampleRate, c = cos(w), a0 = 1 + sin(w) / (2 * 0.707)
        b.b0 = (1 - c) / 2 / a0; b.b1 = (1 - c) / a0; b.b2 = b.b0
        return b
    }
}

extension Reverb {
    /// 響きが消えるまで、音の終わりを延ばす
    func apply(_ l: inout [Float], _ r: inout [Float]?) {
        guard on, !l.isEmpty, l.contains(where: { $0 != 0 }) || (r?.contains { $0 != 0 } ?? false) else { return }
        let T = max(0.1, min(10, decay)) * (kind == .karma ? 1.03 : 1), pre = Int(max(0, min(500, preDelay)) / 1000 * sampleRate)
        let extra = Int(T * sampleRate) + pre * (feedback > 0 ? 4 : 1) + 4800
        l += [Float](repeating: 0, count: extra)
        var right = r ?? Array(l.prefix(l.count - extra)); right += [Float](repeating: 0, count: extra)
        let n = l.count, shape = kind.shape

        // 前処理：低音・高音を落とす → 頭の遅れ（くり返し付き）
        var a = l, b = right
        for f in [Biquad(.highPass, max(20, lowCut)), Biquad.lowPass(min(20_000, highCut))] { f.run(&a); f.run(&b) }
        if shape.dull > 0 { let f = Biquad(.highShelf, 4000, db: -12 * shape.dull); f.run(&a); f.run(&b) }
        let fb = Float(max(0, min(0.9, feedback / 100)))
        func delay(_ x: inout [Float]) {
            guard pre > 0 else { return }
            var y = [Float](repeating: 0, count: n)
            for i in pre..<n { y[i] = x[i - pre] + (fb > 0 ? y[i - pre] * fb : 0) }
            x = y
        }
        delay(&a); delay(&b)
        let karma = kind == .karma
        if karma { for i in 0..<n { let m = (a[i] + b[i]) / 2; a[i] = m; b[i] = m } }       // 本物は、左右を混ぜてから響かせる

        var outL = [Float](repeating: 0, count: n), outR = outL
        // 初期反射
        var rng = Rand(s: UInt64(kind.rawValue) + 11)
        let e = early / 100 * shape.early * 0.5
        if karma {
            let g0 = Float(early / 100)
            for (d, g) in Reverb.karmaL where d < n { for i in d..<n { outL[i] += a[i - d] * g * g0 } }
            for (d, g) in Reverb.karmaR where d < n { for i in d..<n { outR[i] += a[i - d] * g * g0 } }
            // 後の響きは、初期反射が混み合ってくるころから
            let wait = min(n, Reverb.karmaWait)
            for i in stride(from: n - 1, through: wait, by: -1) { a[i] = a[i - wait] * Reverb.karmaLate; b[i] = a[i] }
            for i in 0..<wait { a[i] = 0; b[i] = 0 }
        } else if e > 0 {
            for k in 0..<12 {
                let base = (0.004 + 0.075 * pow(Double(k + 1) / 12, 1.3)) * shape.size
                for side in 0..<2 {
                    let d = Int(base * (0.85 + 0.3 * rng.next()) * sampleRate) + 1
                    let g = Float(e * exp(-Double(k) / 6) * (rng.next() < 0.5 ? -1 : 1))
                    if d < n { for i in d..<n { if side == 0 { outL[i] += (a[i - d] * 0.7 + b[i - d] * 0.3) * g } else { outR[i] += (b[i - d] * 0.7 + a[i - d] * 0.3) * g } } }
                }
            }
        }

        // 後の響き：8本の遅延を混ぜながら回す
        let lens = [1187, 1361, 1523, 1697, 1877, 2053, 2237, 2437].map { max(64, Int(Double($0) * (0.45 + 0.75 * shape.size))) }
        let gain = lens.map { Float(pow(10, -3 * Double($0) / (T * sampleRate))) }
        let damp = Float(max(0, min(0.85, damping / 100 * (karma ? 0.018 : 0.75))))
        let spread = Float(max(0, min(0.78, diffusion / 100 * 0.78)))
        let smear = [142, 107, 379, 277].map { Int(Double($0) * 1.6) }
        let swing = 9.0
        var line = lens.map { Line($0 + 32) }, low = [Float](repeating: 0, count: 8)
        var pa = smear.map { Line($0) }, pb = smear.map { Line($0 + 13) }
        func allpass(_ x: Float, _ q: inout Line) -> Float {
            let d = q.buf[q.at], v = x + d * spread
            q.buf[q.at] = v; q.at = q.at + 1 == q.buf.count ? 0 : q.at + 1
            return d - v * spread
        }
        var t = [Float](repeating: 0, count: 8)
        for i in 0..<n {
            var x = a[i], y = b[i]
            if spread > 0 { for k in 0..<4 { x = allpass(x, &pa[k]); y = allpass(y, &pb[k]) } }
            let turn = Float(swing * sin(2 * .pi * 0.7 * Double(i) / sampleRate))
            var sum: Float = 0
            for k in 0..<8 {
                let c = line[k].buf.count
                var v: Float
                if k == 0 || k == 5 {          // 2本だけ長さを揺らし、金属的な響きを防ぐ
                    let p = Float(lens[k]) + (k == 0 ? turn : -turn), whole = Int(p), f = p - Float(whole)
                    var j = line[k].at - whole; if j < 0 { j += c }
                    let j2 = j == 0 ? c - 1 : j - 1
                    v = line[k].buf[j] * (1 - f) + line[k].buf[j2] * f
                } else { var j = line[k].at - lens[k]; if j < 0 { j += c }; v = line[k].buf[j] }
                low[k] = v + (low[k] - v) * damp
                t[k] = low[k] * gain[k]
                sum += t[k]
            }
            outL[i] += (t[0] - t[1] + t[2] - t[3] + t[4] - t[5] + t[6] - t[7]) * 0.35
            outR[i] += (t[0] + t[1] - t[2] - t[3] + t[4] + t[5] - t[6] - t[7]) * 0.35
            sum *= 0.25
            for k in 0..<8 {
                line[k].buf[line[k].at] = t[k] - sum + (k & 1 == 0 ? x : y) * 0.5
                line[k].at = line[k].at + 1 == line[k].buf.count ? 0 : line[k].at + 1
            }
        }
        let w = Float(max(0, min(1, width / 100))), wetG = Float(wet / 100) * (karma ? 1.27 : 1), dryG = Float(dry / 100)
        for i in 0..<n {
            let m = (outL[i] + outR[i]) / 2, s = (outL[i] - outR[i]) / 2 * w
            l[i] = l[i] * dryG + (m + s) * wetG; right[i] = right[i] * dryG + (m - s) * wetG
        }
        r = right
    }
}
