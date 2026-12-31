import Foundation

/// ノブ1つの音圧アップ。3つの帯域を別々につぶして持ち上げる
struct Shock: Codable, Hashable {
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

/// 1サンプルずつ処理する本体。再生中にも使うので、処理中にメモリを確保しない。
/// 本物に測定用の音を通し、出てきた音に合わせて決めた値を使う。帯域ごとに持ち上げ、軽く歪ませ、最後に上限で抑える
private final class Maximizer {
    private struct Rule {
        var low, high: Double                       // 帯域の境目（Hz）
        var gain, bend: [Double]                    // 帯域ごとの持ち上げ（dB）と、歪みの強さ
        var top, release, knee: Double              // 上限、戻り（ms）、抑え始める位置（上限に対する割合）
        var from, press: [Double]                   // 帯域ごとに、つぶし始める大きさ（dB）と強さ
        var up, down: Double                        // つぶしの反応と戻り（ms）
    }
    private static let table = [
        Rule(low: 202.8, high: 2924, gain: [15.39, 5.27, 16.09], bend: [0.574, 0, 1.05], top: 1.1, release: 49.5, knee: 0.389, from: [-7.42, -1.98, -21.24], press: [0.884, 0.9, 0.301], up: 0.3, down: 29.3),
        Rule(low: 197.3, high: 3079, gain: [4.94, 7.44, 7.58], bend: [1.097, 0.426, 0.074], top: 1.029, release: 72.9, knee: 0.3, from: [-17.0, -40, -5.81], press: [0.052, 0, 0.583], up: 0.3, down: 5),
        Rule(low: 215.7, high: 2211, gain: [8.71, 10.84, 10.20], bend: [0.725, 0, 0], top: 0.927, release: 62.2, knee: 0.572, from: [-13.29, -2.08, -14.88], press: [0.19, 0.9, 0.21], up: 0.3, down: 61.5),
        Rule(low: 0, high: 0, gain: [10.78, 10.78, 10.78], bend: [0, 0, 0], top: 0.92, release: 74.7, knee: 0.98, from: [0, 0, 0], press: [0, 0, 0], up: 1, down: 80),
    ]
    private static let size = 18
    private let bands = table.dropLast().map { Bands($0.low, $0.high) }
    private let env = UnsafeMutablePointer<Double>.allocate(capacity: 3)
    private let hold = UnsafeMutablePointer<Double>.allocate(capacity: 1)
    private let rule = UnsafeMutablePointer<Double>.allocate(capacity: 4 * size)
    private let split: [Unmanaged<Bands>]

    init() {
        split = bands.map { Unmanaged.passUnretained($0) }
        func k(_ ms: Double) -> Double { exp(-1 / (ms / 1000 * sampleRate)) }
        for (n, x) in Self.table.enumerated() {
            let p = rule + n * Self.size
            for b in 0..<3 { p[b] = pow(10, x.gain[b] / 20); p[3 + b] = x.bend[b]; p[6 + b] = x.from[b]; p[9 + b] = x.press[b] }
            p[12] = x.top; p[13] = k(x.release); p[14] = x.knee * x.top; p[15] = k(x.up); p[16] = k(x.down); p[17] = 0
        }
        reset()
    }
    deinit { env.deallocate(); hold.deallocate(); rule.deallocate() }
    func reset() { for b in bands { b.reset() }; env.update(repeating: 0, count: 3); hold[0] = 1 }

    @inline(__always) func process(_ l: inout Float, _ r: inout Float, kind: Int, wet: Double) {
        let p = rule + kind * Self.size
        var dl = Double(l), dr = Double(r), wl = 0.0, wr = 0.0
        if kind == 3 { wl = dl * p[0]; wr = dr * p[0] } else {
            let a = split[kind]._withUnsafeGuaranteedRef { $0.split(dl, side: 0) }, b = split[kind]._withUnsafeGuaranteedRef { $0.split(dr, side: 1) }
            // 原音側も同じ帯域分けを通し、混ぜたときに打ち消し合わないようにする
            dl = a.0 + a.1 + a.2; dr = b.0 + b.1 + b.2
            @inline(__always) func band(_ k: Int, _ x: Double, _ y: Double) {
                let q = max(x * x, y * y); env[k] = q + (env[k] - q) * (q > env[k] ? p[15] : p[16])
                var g = p[k]
                if p[9 + k] > 0, env[k] > 1e-5 { let over = 10 * log10(env[k] * 2) - p[6 + k]; if over > 0 { g *= pow(10, -over * p[9 + k] / 20) } }
                let d = p[3 + k]
                if d > 0 { wl += tanh(x * g * d) / d; wr += tanh(y * g * d) / d } else { wl += x * g; wr += y * g }
            }
            band(0, a.0, b.0); band(1, a.1, b.1); band(2, a.2, b.2)
        }
        let peak = max(abs(wl), abs(wr)), top = p[12], knee = p[14]
        let want = peak > knee ? (knee + (top - knee) * tanh((peak - knee) / (top - knee))) / peak : 1
        hold[0] = want < hold[0] ? want : want + (hold[0] - want) * p[13]
        // 本物と同じく、0dBは超えさせない
        let ol = max(-0.985, min(0.985, wl * hold[0])), or = max(-0.985, min(0.985, wr * hold[0]))
        l = Float(dl + (ol - dl) * wet); r = Float(dr + (or - dr) * wet)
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
