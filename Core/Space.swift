import Foundation

struct Chorus: Codable, Equatable {
    var on = false
    var voices = 3
    var rate = 0.6, depth = 30.0            // 音程の揺れ（Hz、%。100%で約50セント）
    var levelRate = 0.4, levelDepth = 20.0  // 音量の揺れ
    var preDelay = 0.0                      // ミリ秒
    var lowCut = 120.0, highCut = 16_000.0
    var width = 100.0
    var wet = 50.0, dry = 100.0
}

struct Reverb: Codable, Equatable {
    enum Kind: Int, Codable, CaseIterable, Identifiable {
        case booth, room, studio, plate, chamber, hall, warmHall, bigHall, church, space
        var id: Int { rawValue }
        var label: String { ["小部屋", "部屋", "スタジオ", "プレート", "チェンバー", "ホール", "暖かいホール", "大ホール", "教会", "宇宙"][rawValue] }
        /// 広さ、初期反射の強さ、響きの最初のこもり具合
        var shape: (size: Double, early: Double, dull: Double) {
            [(0.35, 1.2, 0.2), (0.55, 1.0, 0.25), (0.7, 0.9, 0.1), (0.6, 0.15, 0), (0.85, 0.7, 0.15), (1.2, 0.6, 0.15), (1.3, 0.5, 0.5), (1.7, 0.45, 0.2), (2.2, 0.35, 0.3), (2.8, 0.1, 0.1)][rawValue]
        }
        var seconds: Double { [0.4, 0.8, 1.0, 1.6, 1.4, 2.2, 2.4, 3.2, 5, 9][rawValue] }
    }
    var on = false
    var kind = Kind.hall
    var decay = 2.2                         // 60dB下がるまでの秒数
    var preDelay = 20.0, feedback = 0.0     // ミリ秒、%
    var damping = 35.0, diffusion = 80.0, early = 60.0
    var lowCut = 150.0, highCut = 12_000.0
    var width = 100.0
    var wet = 30.0, dry = 100.0
}

/// 長さを後から変えられる遅延
private struct Line {
    var buf: [Float], at = 0
    init(_ n: Int) { buf = [Float](repeating: 0, count: max(1, n)) }
}

private struct Rand { var s: UInt64
    mutating func next() -> Double { s = s &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Double(s >> 33) / Double(1 << 31) }
}

extension Chorus {
    func apply(_ l: inout [Float], _ r: inout [Float]?) {
        guard on, !l.isEmpty else { return }
        let inR = r ?? l, n = l.count, V = max(1, min(6, voices))
        var wetL = [Float](repeating: 0, count: n), wetR = wetL
        let hz = max(0.02, rate), swing = min(0.03, (pow(2, 50 * depth / 100 / 1200) - 1) / (2 * .pi * hz)) * sampleRate
        let pre = preDelay / 1000 * sampleRate, w = Float(max(0, min(1, width / 100)))
        var rng = Rand(s: 7)
        for v in 0..<V {
            // 声ごとに違う位相の回転を通すので、重ねても特定の高さが消えにくい
            var stages: [(Double, Double)] = []
            for _ in 0..<6 {
                let f = 150 * pow(60, rng.next()), q = 0.5 + rng.next() * 1.2, a = tan(.pi * f / sampleRate)
                let d = 1 + a / q + a * a
                stages.append((2 * (a * a - 1) / d, (1 - a / q + a * a) / d))
            }
            let phase = rng.next(), slow = rng.next(), pace = 0.85 + 0.3 * rng.next()
            let base = pre + swing + (4 + 5 * Double(v) + 3 * rng.next()) / 1000 * sampleRate
            func voice(_ x: [Float], _ out: inout [Float], _ shift: Double) {
                var z = [Double](repeating: 0, count: 12)
                x.withUnsafeBufferPointer { p in out.withUnsafeMutableBufferPointer { o in
                    let step = 2 * Double.pi * hz * pace / sampleRate, astep = 2 * Double.pi * levelRate / sampleRate
                    var d = 0.0, g = 0.0
                    for i in 0..<n {
                        let turn: Double = step * Double(i) + 2 * Double.pi * (phase + shift)
                        if i & 15 == 0 {
                            d = base + swing * sin(turn)
                            let late: Double = astep * Double(i) + 2 * Double.pi * (slow + shift), wave: Double = 0.5 + 0.5 * sin(late)
                            g = 1 - levelDepth / 100 * wave
                        } else { d += swing * step * cos(turn) }
                        let s = Double(i) - d
                        var y = 0.0
                        if s >= 1, Int(s) + 2 < n {
                            let k = Int(s), f = Float(s - Double(k)), a = p[k - 1], b = p[k], c = p[k + 1], e = p[k + 2]
                            y = Double(b + 0.5 * f * (c - a + f * (2 * a - 5 * b + 4 * c - e + f * (3 * (b - c) + e - a))))
                        }
                        for (j, c) in stages.enumerated() {
                            let t = c.1 * y + z[j * 2]
                            z[j * 2] = c.0 * y - c.0 * t + z[j * 2 + 1]; z[j * 2 + 1] = y - c.1 * t
                            y = t
                        }
                        o[i] += Float(y * g)
                    }
                } }
            }
            voice(l, &wetL, 0); voice(inR, &wetR, 0.25 * width / 100)
        }
        for f in [Biquad(.highPass, max(20, lowCut)), Biquad.lowPass(min(20_000, highCut))] { f.run(&wetL); f.run(&wetR) }
        let a = Float(dry / 100), b = Float(wet / 100 / Double(V).squareRoot())
        var outR = inR
        for i in 0..<n {
            let m = (wetL[i] + wetR[i]) / 2, s = (wetL[i] - wetR[i]) / 2 * w
            l[i] = l[i] * a + (m + s) * b; outR[i] = inR[i] * a + (m - s) * b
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
        let T = max(0.1, min(10, decay)), pre = Int(max(0, min(500, preDelay)) / 1000 * sampleRate)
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

        var outL = [Float](repeating: 0, count: n), outR = outL
        // 初期反射
        var rng = Rand(s: UInt64(kind.rawValue) + 11)
        let e = early / 100 * shape.early * 0.5
        if e > 0 {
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
        let damp = Float(max(0, min(0.85, damping / 100 * 0.75)))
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
        let w = Float(max(0, min(1, width / 100))), wetG = Float(wet / 100), dryG = Float(dry / 100)
        for i in 0..<n {
            let m = (outL[i] + outR[i]) / 2, s = (outL[i] - outR[i]) / 2 * w
            l[i] = l[i] * dryG + (m + s) * wetG; right[i] = right[i] * dryG + (m - s) * wetG
        }
        r = right
    }
}
