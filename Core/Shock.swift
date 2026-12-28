import Foundation

/// ノブ1つの音圧アップ。3つの帯域を別々につぶして持ち上げる
struct Shock: Codable, Equatable {
    enum Kind: Int, Codable, CaseIterable, Identifiable {
        case a, b, c, d
        var id: Int { rawValue }
        var label: String { ["A", "B", "C", "D"][rawValue] }
        var note: String { ["低音と高音が強く出る派手な音（ドンシャリ）", "真ん中が前に出る温かい音", "真ん中と高音が出る明るい音", "全体を強くつぶす硬い音"][rawValue] }
    }
    var kind = Kind.a
    var amount = 0.0            // 0〜100%
    var stack = 1               // 重ねがけの回数
    var isOff: Bool { amount <= 0 }
}

/// 1サンプルずつ処理する本体。再生中にも使うので、処理中にメモリを確保しない
private final class Maximizer {
    private struct Band { var threshold, ratio, makeup, attack, release: Double }
    // 低・中・高（しきい値dB、比率、持ち上げdB、反応と戻りのms）
    private static let table: [[Band]] = [
        [Band(threshold: -26, ratio: 4, makeup: 15, attack: 12, release: 160), Band(threshold: -24, ratio: 3, makeup: 7, attack: 6, release: 120), Band(threshold: -34, ratio: 4, makeup: 17, attack: 1.5, release: 70)],
        [Band(threshold: -24, ratio: 3, makeup: 8, attack: 15, release: 180), Band(threshold: -28, ratio: 4, makeup: 14, attack: 5, release: 110), Band(threshold: -32, ratio: 3, makeup: 9, attack: 2, release: 80)],
        [Band(threshold: -24, ratio: 3, makeup: 6, attack: 12, release: 160), Band(threshold: -28, ratio: 4, makeup: 14, attack: 5, release: 100), Band(threshold: -34, ratio: 4, makeup: 16, attack: 1.5, release: 70)],
        [Band(threshold: -30, ratio: 12, makeup: 20, attack: 3, release: 90), Band(threshold: -30, ratio: 12, makeup: 20, attack: 2, release: 70), Band(threshold: -36, ratio: 12, makeup: 23, attack: 0.8, release: 50)],
    ]
    private static let every = 16               // 音量の計算は16サンプルごと
    private let bands = Bands(190, 3200)
    private let env = UnsafeMutablePointer<Double>.allocate(capacity: 3)
    private let gain = UnsafeMutablePointer<Double>.allocate(capacity: 3)
    private let step = UnsafeMutablePointer<Double>.allocate(capacity: 3)
    private let rule = UnsafeMutablePointer<Double>.allocate(capacity: 4 * 3 * 5)
    private var tick = 0

    init() {
        for (k, row) in Self.table.enumerated() { for (b, x) in row.enumerated() {
            let p = rule + (k * 3 + b) * 5
            p[0] = x.threshold; p[1] = 1 / x.ratio - 1; p[2] = x.makeup
            p[3] = exp(-1 / (x.attack / 1000 * sampleRate)); p[4] = exp(-1 / (x.release / 1000 * sampleRate))
        } }
        reset()
    }
    deinit { env.deallocate(); gain.deallocate(); step.deallocate(); rule.deallocate() }
    func reset() {
        bands.reset(); env.update(repeating: 0, count: 3)
        gain.update(repeating: 1, count: 3); step.update(repeating: 0, count: 3); tick = 0
    }
    /// 上限の手前からなめらかに丸める
    @inline(__always) private func soft(_ x: Double) -> Double {
        let a = abs(x)
        return a <= 0.7 ? x : (x < 0 ? -1 : 1) * (0.7 + 0.28 * tanh((a - 0.7) / 0.28))
    }
    @inline(__always) func process(_ l: inout Float, _ r: inout Float, kind: Int, wet: Double) {
        let a = bands.split(Double(l), side: 0), b = bands.split(Double(r), side: 1)
        let p = rule + kind * 15
        @inline(__always) func follow(_ k: Int, _ x: Double) {
            let q = p + k * 5
            env[k] = x + (env[k] - x) * (x > env[k] ? q[3] : q[4])
        }
        follow(0, max(abs(a.0), abs(b.0))); follow(1, max(abs(a.1), abs(b.1))); follow(2, max(abs(a.2), abs(b.2)))
        if tick == 0 {
            for k in 0..<3 {
                let q = p + k * 5, over = 20 * log10(env[k] + 1e-6) - q[0]
                // ごく小さい音は持ち上げない（無音のノイズが目立つのを防ぐ）
                let quiet = min(1, max(0, (over + 40) / 20))
                step[k] = (pow(10, ((over > 0 ? over * q[1] : 0) + q[2] * quiet) / 20) - gain[k]) / Double(Self.every)
            }
        }
        tick = (tick + 1) % Self.every
        gain[0] += step[0]; gain[1] += step[1]; gain[2] += step[2]
        // 原音側も同じ帯域分けを通し、混ぜたときに打ち消し合わないようにする
        let dl = a.0 + a.1 + a.2, dr = b.0 + b.1 + b.2
        let wl = soft(a.0 * gain[0] + a.1 * gain[1] + a.2 * gain[2]), wr = soft(b.0 * gain[0] + b.1 * gain[1] + b.2 * gain[2])
        l = Float(dl + (wl - dl) * wet); r = Float(dr + (wr - dr) * wet)
    }
}

final class ShockChain {
    static let most = 3
    private let units = (Maximizer(), Maximizer(), Maximizer())
    private let kind = UnsafeMutablePointer<Int>.allocate(capacity: 2)      // 種類と回数
    private let wet = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    init(_ s: Shock = Shock()) { kind.initialize(repeating: 0, count: 2); wet.initialize(to: 0); set(s) }
    deinit { kind.deallocate(); wet.deallocate() }
    func set(_ s: Shock) { kind[0] = s.kind.rawValue; kind[1] = max(1, min(Self.most, s.stack)); wet[0] = max(0, min(1, s.amount / 100)) }
    func reset() { units.0.reset(); units.1.reset(); units.2.reset() }
    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        let w = wet[0], k = kind[0], c = kind[1]
        guard w > 0 else { return }
        for i in 0..<n {
            units.0.process(&l[i], &r[i], kind: k, wet: w)
            if c > 1 { units.1.process(&l[i], &r[i], kind: k, wet: w) }
            if c > 2 { units.2.process(&l[i], &r[i], kind: k, wet: w) }
        }
    }
}
