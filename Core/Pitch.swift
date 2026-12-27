import Foundation

/// 5msごとの基本周波数。0は無声
struct PitchTrack {
    static let hop = 240
    var f0: [Double]
    func at(_ sample: Double) -> Double {
        guard !f0.isEmpty else { return 0 }
        return f0[max(0, min(f0.count - 1, Int((sample / Double(Self.hop)).rounded())))]
    }
}

/// YIN法による音程検出
func detectPitch(_ x: [Float], low: Double = 65, high: Double = 1100) -> PitchTrack {
    let win = 1024, maxLag = Int(sampleRate / low), minLag = Int(sampleRate / high)
    let count = x.count / PitchTrack.hop + 1
    var out = [Double](repeating: 0, count: count)
    var d = [Float](repeating: 0, count: maxLag + 2)
    let pad = win / 2 + maxLag / 2 + 2
    let padded = [Float](repeating: 0, count: pad) + x + [Float](repeating: 0, count: pad + win + maxLag)
    padded.withUnsafeBufferPointer { p in
        for i in 0..<count {
            let s = i * PitchTrack.hop + pad - win / 2 - maxLag / 2
            var energy: Float = 0
            for j in 0..<win { energy += p[s + j] * p[s + j] }
            if energy / Float(win) < 1e-6 { continue }
            var sum: Float = 0
            d[0] = 1
            for lag in 1...(maxLag + 1) {
                var e: Float = 0
                for j in 0..<win { let v = p[s + j] - p[s + j + lag]; e += v * v }
                sum += e
                d[lag] = sum > 0 ? e * Float(lag) / sum : 1
            }
            var lag = minLag, best = 0
            while lag <= maxLag {
                if d[lag] < 0.15 {
                    while lag + 1 <= maxLag, d[lag + 1] < d[lag] { lag += 1 }
                    best = lag; break
                }
                lag += 1
            }
            guard best > 1 else { continue }
            let a = Double(d[best - 1]), b = Double(d[best]), c = Double(d[best + 1])
            let q = a - 2 * b + c
            out[i] = sampleRate / (Double(best) + (q > 1e-9 ? (a - c) / (2 * q) : 0))
        }
    }
    // 1コマだけの飛びを中央値で除く
    var f = out
    if count > 2 { for i in 1..<(count - 1) where out[i] > 0 { f[i] = [out[i - 1], out[i], out[i + 1]].sorted()[1] } }
    return PitchTrack(f0: f)
}

struct ClipAnalysis { var root: Double?; var vowel: Double }   // vowelは切り出し先頭からの秒

/// 元の音程と、母音（伸ばせる部分）の始まりを推定する
func analyze(_ x: [Float]) -> ClipAnalysis {
    let f = detectPitch(x).f0
    var start = 0
    if f.count >= 4 { for i in 0...(f.count - 4) where f[i..<(i + 4)].allSatisfy({ $0 > 0 }) { start = i; break } }
    let v = f[min(start, f.count)...].filter { $0 > 0 }.sorted()
    return ClipAnalysis(root: v.count >= 4 ? midi(v[v.count / 2]) : nil,
                        vowel: v.count >= 4 ? Double(start * PitchTrack.hop) / sampleRate : 0)
}
