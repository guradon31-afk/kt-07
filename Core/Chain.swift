import Foundation

/// 先読みと自動リリースのマキシマイザー
struct LoudMax: Codable, Hashable {
    var on = false
    var threshold = -6.0, output = -0.3     // dB
    var link = false                        // しきい値と一緒に出力も動かす
    var isp = true                          // サンプルの間の山も見る
}

final class MaxUnit {
    private static let look = 76, taps = 6              // 1.6ms、山の検出に6サンプル
    private static let line = 256
    // 0:有効 1:入力倍率 2:出力の上限 3:山の検出
    private let p = UnsafeMutablePointer<Float>.allocate(capacity: 4)
    private let dl = UnsafeMutablePointer<Float>.allocate(capacity: line), dr = UnsafeMutablePointer<Float>.allocate(capacity: line)
    private let sinc = UnsafeMutablePointer<Float>.allocate(capacity: 3 * 12)
    private let low = UnsafeMutablePointer<Float>.allocate(capacity: look + 2), box = UnsafeMutablePointer<Float>.allocate(capacity: look)
    private let when = UnsafeMutablePointer<Int>.allocate(capacity: look + 2)
    private var i = 0, head = 0, tail = 0, sum = 0.0, fast: Float = 0, near = 0.0, far = 0.0

    init(_ m: LoudMax = LoudMax()) {
        p.initialize(repeating: 0, count: 4)
        for q in 0..<3 { for k in 0..<12 {
            let t = Double(k - 5) - Double(q + 1) / 4, w = 0.5 + 0.5 * cos(.pi * t / 6.5)
            sinc[q * 12 + k] = Float(sin(.pi * t) / (.pi * t) * w)
        } }
        set(m); reset()
    }
    deinit { p.deallocate(); dl.deallocate(); dr.deallocate(); sinc.deallocate(); low.deallocate(); box.deallocate(); when.deallocate() }
    static func latency(_ m: LoudMax) -> Int { m.on ? look + taps : 0 }
    func set(_ m: LoudMax) {
        p[1] = Float(pow(10, -min(0, m.threshold) / 20)); p[2] = Float(pow(10, min(0, m.output) / 20)); p[3] = m.isp ? 1 : 0; p[0] = m.on ? 1 : 0
    }
    func reset() {
        dl.update(repeating: 0, count: Self.line); dr.update(repeating: 0, count: Self.line); box.update(repeating: 1, count: Self.look)
        low.update(repeating: 0, count: Self.look + 2); when.update(repeating: 0, count: Self.look + 2)
        i = 0; head = 0; tail = 0; sum = Double(Self.look); fast = 0; near = 0; far = 0
    }
    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        guard p[0] > 0 else { return }
        let drive = p[1], top = p[2], isp = p[3] > 0, M = Self.line - 1, N = Self.look, cap = N + 2
        // 本物に測定用の音を通し、戻り方を合わせた値（秒）
        let quick = Float(exp(-1 / (0.0013 * sampleRate)))
        let nearUp = exp(-1 / (0.0308 * sampleRate)), nearDown = exp(-1 / (0.3746 * sampleRate))
        let farUp = exp(-1 / (0.00385 * sampleRate)), farDown = exp(-1 / (2.212 * sampleRate))
        for s in 0..<n {
            dl[i & M] = l[s] * drive; dr[i & M] = r[s] * drive
            // 見る位置は6サンプル前。前後の音から、サンプルの間の高さも計算する
            let c = i - Self.taps
            var peak: Float = c < 0 ? 0 : max(abs(dl[c & M]), abs(dr[c & M]))
            if isp, c >= 6, peak > 0.5 {
                for q in 0..<3 {
                    var a: Float = 0, b: Float = 0
                    for k in 0..<12 { let j = (c + k - 5) & M, w = sinc[q * 12 + k]; a += dl[j] * w; b += dr[j] * w }
                    peak = max(peak, abs(a), abs(b))
                }
            }
            while tail > head, low[(tail - 1) % cap] <= peak { tail -= 1 }
            low[tail % cap] = peak; when[tail % cap] = i; tail += 1
            while when[head % cap] < i - N { head += 1 }
            let held = low[head % cap]
            // 一瞬の山はすぐ戻す。その山の高さをゆっくり追い、上限を超えている間は、その分だけ下げたままにする
            fast = held > fast ? held : held + (fast - held) * quick
            let v = Double(fast)
            near = v + (near - v) * (v > near ? nearUp : nearDown); far = v + (far - v) * (v > far ? farUp : farDown)
            let g = Float(1 / max(1, v, near * 1.003, far * 0.403)), k = i % N
            sum += Double(g) - Double(box[k]); box[k] = g
            let gain = Float(sum / Double(N)) * top, o = i - Self.taps - N
            l[s] = o < 0 ? 0 : max(-top, min(top, dl[o & M] * gain)); r[s] = o < 0 ? 0 : max(-top, min(top, dr[o & M] * gain))
            i += 1
        }
    }
}

extension LoudMax {
    func apply(_ l: inout [Float], _ r: inout [Float]?) {
        guard on, !l.isEmpty else { return }
        let d = MaxUnit.latency(self), pad = [Float](repeating: 0, count: d), n = l.count + d
        var a = l + pad, b = (r ?? l) + pad
        MaxUnit(self).process(&a, &b, n)
        l = Array(a[d...]); if r != nil { r = Array(b[d...]) }
    }
}

// MARK: かける順番

enum FX: String, Codable, CaseIterable, Identifiable {
    case kero, eq, attack, comp, ott, chorus, reverb, shock, peak, max
    var id: String { rawValue }
    var label: String {
        switch self {
        case .kero: return "ピッチ補正（KeroVee型）"
        case .eq: return "イコライザー"; case .attack: return "アタック"; case .comp: return "コンプレッサー"; case .ott: return "OTT"
        case .chorus: return "コーラス"; case .reverb: return "リバーブ"; case .shock: return "音圧アップ（ABCD）"
        case .peak: return "リミッター（W1）"; case .max: return "マキシマイザー（LoudMax型）"
        }
    }
    static let standard: [FX] = [.kero, .eq, .attack, .comp, .ott, .chorus, .reverb, .shock, .peak, .max]
    /// 音圧を上げてから響きを足す。声を前に出すときの並び
    static let voice: [FX] = [.kero, .eq, .attack, .comp, .ott, .shock, .peak, .chorus, .reverb, .max]
    static let master: [FX] = [.eq, .ott, .shock, .peak, .max]
    /// 重複や抜けを直す。後の版で増えた効果は最後に入る（音程の補正とイコライザーは最初）
    static func tidy(_ a: [FX], _ all: [FX]) -> [FX] {
        var out: [FX] = []
        let first: [FX] = [.kero, .eq].filter { !a.contains($0) }
        for x in first + a + all where all.contains(x) && !out.contains(x) { out.append(x) }
        return out
    }
}

extension Array where Element == FX {
    mutating func shift(_ x: FX, _ by: Int) {
        guard let i = firstIndex(of: x), indices.contains(i + by) else { return }
        swapAt(i, i + by)
    }
}

/// マスターの設定
struct MasterFX: Equatable {
    var eq = EQ(), ott = OTT(), shock = Shock(), peak = Peak(), max = LoudMax(), order = FX.master
    var isOn: Bool { eq.works || ott.on || !shock.isOff || peak.on || max.on }
    var latency: Int { (peak.on ? PeakUnit.latency : 0) + MaxUnit.latency(max) }
}

/// マスターの処理。再生と書き出しで共用する
final class MasterBus {
    let eq = EQUnit()
    private let ott = OTTUnit(), shock = ShockChain(), peak = PeakUnit(), top = MaxUnit()
    private let order = UnsafeMutablePointer<Int>.allocate(capacity: 5)
    init(_ m: MasterFX = MasterFX()) { order.initialize(repeating: 0, count: 5); set(m) }
    deinit { order.deallocate() }
    func set(_ m: MasterFX) {
        eq.set(m.eq); ott.set(m.ott); shock.set(m.shock); peak.set(m.peak); top.set(m.max)
        for (i, x) in FX.tidy(m.order, FX.master).enumerated() { order[i] = FX.master.firstIndex(of: x)! }
    }
    func reset() { eq.reset(); ott.reset(); shock.reset(); peak.reset(); top.reset() }
    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        for i in 0..<5 {
            switch order[i] {
            case 0: eq.process(l, r, n)
            case 1: ott.process(l, r, n)
            case 2: shock.process(l, r, n)
            case 3: peak.process(l, r, n)
            default: top.process(l, r, n)
            }
        }
    }
}
