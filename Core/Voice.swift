import Foundation

/// 切り出した素材を解析済みの形で持ち、音符ごとの波形を作る
final class Voice {
    let x: [Float]
    let vowel: Double                    // サンプル数
    let root: Double
    private let pitch: PitchTrack
    private var marks: [(pos: Double, period: Double, voiced: Bool)] = []

    init(_ x: [Float], vowelSeconds: Double, root: Double) {
        self.x = x
        self.vowel = max(0, min(Double(x.count), vowelSeconds * sampleRate))
        self.root = root
        self.pitch = detectPitch(x)
        makeMarks()
    }

    /// 1周期ごとの目印。波形の山にそろえると継ぎ目が濁らない
    private func makeMarks() {
        var p = 0.0
        var sign: Float = 1
        if let peak = x.max(by: { abs($0) < abs($1) }), peak < 0 { sign = -1 }
        while p < Double(x.count) {
            let f = pitch.at(p)
            guard f > 0 else { marks.append((p, 240, false)); p += 240; continue }
            let T = sampleRate / f
            let continuing = marks.last?.voiced ?? false
            let r = continuing ? T * 0.15 : T * 0.5
            let lo = max(0, Int(p - r)), hi = min(x.count - 1, Int(p + r))
            var at = Int(p), top = -Float.infinity
            if lo <= hi { for i in lo...hi where x[i] * sign > top { top = x[i] * sign; at = i } }
            let last = marks.last?.pos ?? -1
            let pos = Double(at) > last + T * 0.5 ? Double(at) : p
            marks.append((pos, T, true))
            p = pos + T
        }
    }

    @inline(__always) private func read(_ p: Double) -> Float {
        let i = Int(p.rounded(.down))
        guard i >= 0, i + 1 < x.count else { return 0 }
        let f = Float(p - Double(i))
        return x[i] * (1 - f) + x[i + 1] * f
    }

    /// 声質を保ったまま音程を合わせる（TD-PSOLA）
    func tuned(pitch target: Double, length: Int, flatten: Bool, stretch: Bool, formant: Double) -> [Float] {
        guard !marks.isEmpty, length > 0 else { return [] }
        let total = Double(x.count)
        let rate: Double = (stretch && Double(length) > total && total > vowel)
            ? (total - vowel) / (Double(length) - vowel) : 1
        let n = stretch ? length : min(length, x.count)
        var out = [Float](repeating: 0, count: n), w = out
        let targetHz = hz(target), ratio = targetHz / hz(root), warp = pow(2, formant / 12)
        var t = 0.0, m = 0
        while t < Double(n) {
            let src = t < vowel ? t : vowel + (t - vowel) * rate
            while m + 1 < marks.count, abs(marks[m + 1].pos - src) <= abs(marks[m].pos - src) { m += 1 }
            let g = marks[m]
            let step = !g.voiced ? g.period : flatten ? sampleRate / targetHz : g.period / ratio
            let warpNow = g.voiced ? warp : 1
            // 低くするときは窓を広げて隙間をなくす
            let half = max(g.period, min(step, g.period * 1.5)) / warpNow
            let a = max(0, Int((t - half).rounded(.up))), b = min(n - 1, Int((t + half).rounded(.down)))
            if a <= b {
                for i in a...b {
                    let d = Double(i) - t
                    let win = Float(0.5 + 0.5 * cos(.pi * d / half))
                    out[i] += read(g.pos + d * warpNow) * win
                    w[i] += win
                }
            }
            t += max(16, step)
        }
        for i in 0..<n where w[i] > 1 { out[i] /= w[i] }
        return out
    }

    /// 再生速度で音程を変える
    func sped(pitch target: Double, length: Int) -> [Float] {
        let r = pow(2, (target - root) / 12)
        let n = min(length, Int(Double(x.count) / r))
        return (0..<max(0, n)).map { read(Double($0) * r) }
    }
}
