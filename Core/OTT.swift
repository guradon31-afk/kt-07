import Foundation

/// 小さい音を持ち上げ、大きい音をつぶす3帯域コンプ
struct OTT: Codable, Equatable {
    var on = false
    var depth = 100.0           // 原音との混ぜ具合（%）
    var time = 100.0            // 反応の速さ（%。大きいほど遅い）
    var input = 0.0, output = 0.0           // dB
    var low = 0.0, mid = 0.0, high = 0.0    // 帯域ごとの音量（dB）
    var up = 100.0, down = 100.0            // 持ち上げとつぶしの強さ（%）
}

/// 音を3つの帯域に分ける。足し戻すと元の大きさになる
final class Bands {
    private let coef = UnsafeMutablePointer<Double>.allocate(capacity: 5 * 5)
    private let state = UnsafeMutablePointer<Double>.allocate(capacity: 2 * 2 * 9)
    init(_ first: Double, _ second: Double) {
        func put(_ f: Double, _ at: Int, high: Bool = false, all: Bool = false) {
            let w = 2 * Double.pi * f / sampleRate, c = cos(w), al = sin(w) / (2 * 0.5.squareRoot()), a0 = 1 + al
            let b: (Double, Double, Double) = all ? (1 - al, -2 * c, 1 + al) : high ? ((1 + c) / 2, -(1 + c), (1 + c) / 2) : ((1 - c) / 2, 1 - c, (1 - c) / 2)
            for (k, v) in [b.0, b.1, b.2, -2 * c, 1 - al].enumerated() { coef[at * 5 + k] = v / a0 }
        }
        put(first, 0); put(first, 1, high: true); put(second, 2); put(second, 3, high: true); put(second, 4, all: true)
        reset()
    }
    deinit { coef.deallocate(); state.deallocate() }
    func reset() { state.update(repeating: 0, count: 36) }
    @inline(__always) private func filter(_ x: Double, _ c: Int, _ s: Int) -> Double {
        let k = coef + c * 5, z = state + s * 2, y = k[0] * x + z[0]
        z[0] = k[1] * x - k[3] * y + z[1]; z[1] = k[2] * x - k[4] * y
        return y
    }
    @inline(__always) func split(_ x: Double, side: Int) -> (Double, Double, Double) {
        let s = side * 9
        // 低音は、上の分割で生じる位相のずれに合わせておく
        let low = filter(filter(filter(x, 0, s), 0, s + 1), 4, s + 2)
        let rest = filter(filter(x, 1, s + 3), 1, s + 4)
        return (low, filter(filter(rest, 2, s + 5), 2, s + 6), filter(filter(rest, 3, s + 7), 3, s + 8))
    }
}

/// 再生中にも使うので、処理中にメモリを確保しない
final class OTTUnit {
    // 低・中・高。元になったプリセットとして公開されている値
    private static let above = [-33.8, -30.3, -35.5], below = [-40.8, -41.8, -40.8]
    private static let press = [1 / 66.7, 1 / 66.7, 0.0], lift = 1 / 4.17
    private static let attack = [47.8, 22.4, 13.5], release = [282.0, 282, 132]
    private static let drive = 5.2, makeup = [10.3, 5.7, 10.3], most = 36.0, every = 16
    private let bands = Bands(88.3, 2500)
    // 0:有効 1:混ぜ具合 2:入力 3:出力 4-6:帯域音量(dB) 7:持ち上げ 8:つぶし 9-11:反応 12-14:戻り
    private let set_ = UnsafeMutablePointer<Double>.allocate(capacity: 15)
    private let env = UnsafeMutablePointer<Double>.allocate(capacity: 3)
    private let gain = UnsafeMutablePointer<Double>.allocate(capacity: 3)
    private let step = UnsafeMutablePointer<Double>.allocate(capacity: 3)
    private var tick = 0

    init(_ o: OTT = OTT()) { set_.initialize(repeating: 0, count: 15); set(o); reset() }
    deinit { set_.deallocate(); env.deallocate(); gain.deallocate(); step.deallocate() }
    func set(_ o: OTT) {
        set_[1] = max(0, min(1, o.depth / 100)); set_[2] = pow(10, (o.input + Self.drive) / 20); set_[3] = pow(10, o.output / 20)
        for (k, v) in [o.low, o.mid, o.high].enumerated() {
            set_[4 + k] = v + Self.makeup[k]
            let t = max(0.02, o.time / 100) / 1000 * sampleRate
            set_[9 + k] = exp(-1 / (Self.attack[k] * t)); set_[12 + k] = exp(-1 / (Self.release[k] * t))
        }
        set_[7] = max(0, o.up / 100); set_[8] = max(0, o.down / 100)
        set_[0] = o.on && o.depth > 0 ? 1 : 0
    }
    func reset() {
        bands.reset(); env.update(repeating: 0, count: 3); gain.update(repeating: 1, count: 3); step.update(repeating: 0, count: 3); tick = 0
    }
    /// 折れ目を6dB幅でなめらかにした、しきい値を超えた量
    @inline(__always) private func over(_ d: Double) -> Double { d <= -3 ? 0 : d >= 3 ? d : (d + 3) * (d + 3) / 12 }

    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        guard set_[0] > 0 else { return }
        let wet = set_[1], drive = set_[2], out = set_[3]
        for i in 0..<n {
            let a = bands.split(Double(l[i]), side: 0), b = bands.split(Double(r[i]), side: 1)
            @inline(__always) func follow(_ k: Int, _ x: Double, _ y: Double) {
                let p = max(x * x, y * y) * drive * drive          // 平均の大きさ（RMS）で見る
                env[k] = p + (env[k] - p) * (p > env[k] ? set_[9 + k] : set_[12 + k])
            }
            follow(0, a.0, b.0); follow(1, a.1, b.1); follow(2, a.2, b.2)
            if tick == 0 {
                for k in 0..<3 {
                    let level = 10 * log10(env[k] + 1e-12)
                    let cut = over(level - Self.above[k]) * min(1, (1 - Self.press[k]) * set_[8])
                    var rise = min(Self.most, over(Self.below[k] - level) * min(1, (1 - Self.lift) * set_[7]))
                    // ほぼ無音の所は、ノイズだけを持ち上げないように戻す
                    let quiet = min(1, max(0, (level + 90) / 15))
                    rise *= quiet
                    step[k] = (pow(10, (rise - cut + set_[4 + k] * quiet) / 20) * drive - gain[k]) / Double(Self.every)
                }
            }
            tick = (tick + 1) % Self.every
            gain[0] += step[0]; gain[1] += step[1]; gain[2] += step[2]
            // 原音側も同じ帯域分けを通し、混ぜたときに打ち消し合わないようにする
            let dl = a.0 + a.1 + a.2, dr = b.0 + b.1 + b.2
            let wl = a.0 * gain[0] + a.1 * gain[1] + a.2 * gain[2], wr = b.0 * gain[0] + b.1 * gain[1] + b.2 * gain[2]
            l[i] = Float((dl + (wl - dl) * wet) * out); r[i] = Float((dr + (wr - dr) * wet) * out)
        }
    }
}

extension OTT {
    func apply(_ l: inout [Float], _ r: inout [Float]?) {
        guard on, !l.isEmpty else { return }
        var b = r ?? l
        OTTUnit(self).process(&l, &b, l.count)
        if r != nil { r = b }
    }
}
