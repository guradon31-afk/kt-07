import Foundation

/// 切り出した素材を解析済みの形で持ち、音符ごとの波形を作る
final class Voice {
    let x: [Float]
    let vowel: Double                    // サンプル数
    let root: Double
    private let pitch: PitchTrack
    private var marks: [(pos: Double, period: Double, voiced: Bool)] = []

    init(_ x: [Float], vowelSeconds: Double, root: Double, pitch: PitchTrack? = nil) {
        self.x = x
        self.vowel = max(0, min(Double(x.count), vowelSeconds * sampleRate))
        self.root = root
        self.pitch = pitch ?? detectPitch(x)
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

    /// 次の目印までの実際の間隔。検出した周期より正確なので、音程を変えない所が元の音と一致する
    private func period(_ m: Int) -> Double {
        let g = marks[m]
        guard m + 1 < marks.count, marks[m + 1].voiced else { return g.period }
        let d = marks[m + 1].pos - g.pos
        return abs(d / g.period - 1) < 0.2 ? d : g.period
    }

    @inline(__always) private static func read(_ x: [Float], _ p: Double) -> Float {
        let i = Int(p.rounded(.down))
        guard i >= 0, i + 1 < x.count else { return 0 }
        let f = Float(p - Double(i))
        return x[i] * (1 - f) + x[i + 1] * f
    }

    /// 声質を保ったまま音程を合わせる（TD-PSOLA）
    func tuned(pitch target: Double, length: Int, flatten: Bool, stretch: Bool, formant: Double) -> [Float] {
        guard length > 0 else { return [] }
        let total = Double(x.count)
        let rate: Double = (stretch && Double(length) > total && total > vowel)
            ? (total - vowel) / (Double(length) - vowel) : 1
        let n = stretch ? length : min(length, x.count)
        let vowel = self.vowel
        return synth(x, n, ratio: hz(target) / hz(root), flat: flatten ? hz(target) : nil, formant: formant) {
            $0 < vowel ? $0 : vowel + ($0 - vowel) * rate
        }
    }

    /// 音程と速さを別々に変える。ステレオは左右それぞれのchannelを渡せば位相がそろう
    func shifted(_ channel: [Float], _ n: Int, ratio: Double, rate: Double, flat: Double?, formant: Double) -> [Float] {
        synth(channel, n, ratio: ratio, flat: flat, formant: formant) { $0 * rate }
    }

    /// 話し声向け。子音や息は元の速さのまま残し、母音だけで長さを合わせる
    func speech(_ channel: [Float], _ n: Int, ratio: Double, rate: Double, flat: Double?, formant: Double) -> [Float] {
        let hop = Double(PitchTrack.hop), used = min(Double(channel.count), Double(n) * rate)
        let frames = Int(used / hop)
        guard rate != 1, frames > 2 else { return shifted(channel, n, ratio: ratio, rate: rate, flat: flat, formant: formant) }
        let voiced = (0..<frames).map { pitch.at((Double($0) + 0.5) * hop) > 0 }
        let v = Double(voiced.filter { $0 }.count) * hop, u = Double(frames) * hop - v
        let room = Double(frames) * hop / rate - u
        // 母音が少なすぎて無理が出るときは、全体を均等に伸縮する
        guard v > 0, room > v * 0.2, room < v * 12 else { return shifted(channel, n, ratio: ratio, rate: rate, flat: flat, formant: formant) }
        let speed = v / room
        var at = [0.0]                       // 各コマの始まりの、出力での位置
        for k in voiced { at.append(at.last! + (k ? hop / speed : hop)) }
        var k = 0
        return synth(channel, n, ratio: ratio, flat: flat, formant: formant) { t in
            while k + 1 < at.count, at[k + 1] <= t { k += 1 }
            if k >= frames { return Double(frames) * hop + (t - at[frames]) * rate }
            return Double(k) * hop + (t - at[k]) * (voiced[k] ? speed : 1)
        }
    }

    private func synth(_ x: [Float], _ n: Int, ratio: Double, flat: Double?, formant: Double, _ source: (Double) -> Double) -> [Float] {
        grains(x, n, step: { period, _ in flat.map { sampleRate / $0 } ?? (period / ratio) }, formant: { _ in formant }, source: source)
    }

    /// 音程・声質・時間を、元の音の位置ごとに変える。targetがnilの所は元の音程のまま
    func shaped(_ x: [Float], _ n: Int, target: (Double) -> Double?, formant: (Double) -> Double, source: (Double) -> Double) -> [Float] {
        grains(x, n, step: { period, src in target(src).map { sampleRate / $0 } ?? period }, formant: formant, source: source)
    }

    private func grains(_ x: [Float], _ n: Int, step stepAt: (Double, Double) -> Double, formant: (Double) -> Double, source: (Double) -> Double) -> [Float] {
        var out = [Float](repeating: 0, count: max(0, n)), w = out
        guard !marks.isEmpty else { return out }
        let end = Double(x.count)
        var t = 0.0, m = 0, last = -240.0, seed: UInt32 = 1, path: [(at: Double, src: Double)] = []
        while t < Double(n) {
            let src = source(t)
            if src > end { break }
            path.append((t, src))
            while m + 1 < marks.count, abs(marks[m + 1].pos - src) <= abs(marks[m].pos - src) { m += 1 }
            let g = marks[m]
            // 無声音は目印にそろえず読み、伸ばすときは少しずらして「ジー」という音を防ぐ
            var pos = g.pos
            if !g.voiced {
                pos = src
                if abs(src - last - g.period) > 1 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    pos += (Double(seed >> 16) / 65536 - 0.5) * g.period
                }
            }
            last = src
            let step = !g.voiced ? g.period : stepAt(period(m), src)
            let warpNow = g.voiced ? pow(2, formant(src) / 12) : 1
            // 低くするときは窓を広げて隙間をなくす
            let half = max(g.period, min(step, g.period * 1.5)) / warpNow
            let a = max(0, Int((t - half).rounded(.up))), b = min(n - 1, Int((t + half).rounded(.down)))
            if a <= b {
                for i in a...b {
                    let d = Double(i) - t
                    let win = Float(0.5 + 0.5 * cos(.pi * d / half))
                    out[i] += Self.read(x, pos + d * warpNow) * win
                    w[i] += win
                }
            }
            t += max(16, step)
        }
        for i in 0..<n where w[i] > 1 { out[i] /= w[i] }
        level(&out, x, path)
        return out
    }

    /// 音程を変えると周期の重なり方が変わって音量がずれるので、元の音の大きさに合わせ直す
    private func level(_ y: inout [Float], _ x: [Float], _ path: [(at: Double, src: Double)]) {
        guard path.count > 1 else { return }
        func power(_ a: [Float]) -> [Double] {                        // 先頭からの合計。どの区間もすぐ求まる
            var s = [0.0]; s.reserveCapacity(a.count + 1)
            for v in a { s.append(s[s.count - 1] + Double(v) * Double(v)) }
            return s
        }
        let px = power(x), py = power(y), half = 960.0, hop = 240
        func mean(_ p: [Double], _ c: Double) -> Double {
            let a = max(0, min(p.count - 1, Int(c - half))), b = max(a, min(p.count - 1, Int(c + half)))
            return b > a ? (p[b] - p[a]) / Double(b - a) : 0
        }
        let count = y.count / hop + 2
        var g = [Double](repeating: 1, count: count), k = 0
        for i in 0..<count {
            let t = Double(i * hop)
            while k + 1 < path.count, path[k + 1].at <= t { k += 1 }
            let a = path[k], b = path[min(k + 1, path.count - 1)], f = b.at > a.at ? min(1, max(0, (t - a.at) / (b.at - a.at))) : 0
            let want = mean(px, a.src + (b.src - a.src) * f), have = mean(py, t)
            if want > 1e-9, have > 1e-9 { g[i] = min(2.5, max(0.5, (want / have).squareRoot())) }
        }
        // 急に動かないよう、前後25msでならす
        let raw = g
        for i in 0..<count { let a = max(0, i - 2), b = min(count - 1, i + 2); g[i] = raw[a...b].reduce(0, +) / Double(b - a + 1) }
        for i in y.indices { let j = i / hop, f = Double(i % hop) / Double(hop); y[i] *= Float(g[j] + (g[j + 1] - g[j]) * f) }
    }

    /// 再生速度で音程を変える
    func sped(pitch target: Double, length: Int) -> [Float] {
        let r = pow(2, (target - root) / 12)
        let n = min(length, Int(Double(x.count) / r))
        return (0..<max(0, n)).map { Self.read(x, Double($0) * r) }
    }
}
