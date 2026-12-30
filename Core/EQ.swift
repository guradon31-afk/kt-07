import Foundation

/// イコライザーの点1つ
struct Band: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case band, lowShelf, highShelf, highPass, lowPass, notch, bandPass
        var id: String { rawValue }
        var label: String {
            switch self {
            case .band: return "バンド"; case .lowShelf: return "ローシェルフ"; case .highShelf: return "ハイシェルフ"
            case .highPass: return "ハイパス（低音カット）"; case .lowPass: return "ローパス（高音カット）"; case .notch: return "ノッチ"; case .bandPass: return "バンドパス"
            }
        }
        /// 上げ下げの量を使うか。使わないものは、置くだけで効く
        var gained: Bool { self == .band || self == .lowShelf || self == .highShelf }
    }
    static let most = 16, hertz = 20.0...20_000.0, decibel = -24.0...24.0, octave = 0.05...4.0
    var on = true
    var kind = Kind.band
    var freq = 1000.0, gain = 0.0
    var width = 1.0             // 帯域の幅（オクターブ）
    var q: Double { 1 / (2 * sinh(log(2) / 2 * Swift.max(0.01, width))) }
    var works: Bool { on && (!kind.gained || gain != 0) }
    var filter: Biquad {
        let f: Double = Swift.max(10, min(sampleRate * 0.45, freq))
        switch kind {
        case .band: return Biquad(.peak, f, db: gain, q: q)
        case .lowShelf: return Biquad(.lowShelf, f, db: gain, q: q)
        case .highShelf: return Biquad(.highShelf, f, db: gain, q: q)
        case .highPass: return Biquad(.highPass, f, q: q)
        case .lowPass: return Biquad(.lowPass, f, q: q)
        case .notch: return Biquad(.notch, f, q: q)
        case .bandPass: return Biquad(.bandPass, f, q: q)
        }
    }
}

struct EQ: Codable, Hashable {
    var on = true
    var bands = EQ.five
    var gain = 0.0              // 全体の音量（dB）
    static let round = 1.9      // Qが約0.707になる幅。棚やカットの角がなめらかになる
    static let five = [Band(kind: .lowShelf, freq: 100, width: round), Band(freq: 300, width: 1.4), Band(freq: 1000, width: 1.4), Band(freq: 3000, width: 1.4), Band(kind: .highShelf, freq: 8000, width: round)]
    static let eleven = [58.0, 145, 245, 440, 870, 1500, 2400, 3900, 5700, 9500, 14_500].map { Band(freq: $0) }

    /// 2つ重ねて、1つより急に切る
    private static func steep(_ k: Band.Kind, _ f: Double) -> [Band] { [0.5412, 1.3066].map { (q: Double) -> Band in Band(kind: k, freq: f, width: 2 * asinh(1 / (2 * q)) / log(2)) } }
    /// a〜bの間をならして上げ下げする
    private static func zone(_ a: Double, _ b: Double, _ db: Double) -> Band { Band(freq: (a * b).squareRoot().rounded(), gain: db, width: log2(b / a)) }
    /// パートごとの出発点
    static let parts: [(name: String, bands: [Band])] = [
        ("原曲・伴奏（声の場所を空ける）", [zone(400, 2000, -5)]),
        ("原曲・伴奏（バスドラも空ける）", [zone(40, 200, -6), zone(400, 2000, -5)]),
        ("セリフ・声", steep(.highPass, 270) + [Band(kind: .highShelf, freq: 10_000, gain: 2, width: round)]),
        ("リード", steep(.highPass, 250) + [Band(kind: .highShelf, freq: 10_000, gain: 2, width: round)]),
        ("パッド・アルペジオ", steep(.highPass, 250) + [zone(400, 2000, -2.5), Band(kind: .highShelf, freq: 10_000, gain: 1, width: round)]),
        ("ベース", [Band(kind: .highPass, freq: 35, width: round), Band(kind: .lowPass, freq: 6000, width: round)]),
        ("バスドラム（低音を控えめに）", [Band(kind: .lowShelf, freq: 90, gain: -4, width: round)]),
        ("クラップ・スネア", steep(.highPass, 150)),
        ("ハイハット", steep(.highPass, 500) + [Band(kind: .highShelf, freq: 8000, gain: 3, width: round)]),
    ]

    var works: Bool { on && (gain != 0 || bands.contains(where: \.works)) }
    /// その高さを何dB変えるか
    func curve(_ hz: [Double]) -> [Double] {
        let f = bands.filter(\.works).map(\.filter)
        return hz.map { (h: Double) -> Double in f.reduce(gain) { $0 + $1.db(at: h) } }
    }
    func apply(_ l: inout [Float], _ r: inout [Float]?) {
        for b in bands where b.works { let f = b.filter; f.run(&l); if r != nil { f.run(&r!) } }
        if gain != 0 { let g = Float(pow(10, gain / 20)); for i in l.indices { l[i] *= g }; if r != nil { for i in r!.indices { r![i] *= g } } }
    }
    /// 前の版の「低音カット・低・中・高」のつまみを、同じ音になる点に置き換える
    init?(old d: [String: Any]) {
        func v(_ k: String, _ n: Double) -> Double { (d[k] as? NSNumber)?.doubleValue ?? n }
        let cut = v("lowCut", 20), low = v("low", 0), mid = v("mid", 0), high = v("high", 0)
        guard cut > 20.5 || low != 0 || mid != 0 || high != 0 else { return nil }
        let w: Double = 2 * asinh(1 / (2 * 0.707)) / log(2), one: Double = 2 * asinh(0.5) / log(2)
        bands = [Band(kind: .lowShelf, freq: 150, gain: low, width: w), Band(freq: v("midFreq", 1500), gain: mid, width: one), Band(kind: .highShelf, freq: 6000, gain: high, width: w)]
        if cut > 20.5 { bands.insert(Band(kind: .highPass, freq: cut, width: w), at: 0) }
    }
    init(bands: [Band] = EQ.five) { self.bands = bands }
}

/// 再生しながら使うイコライザー。値が変わったら短い時間でなめらかに移るので、動かしている間も雑音が出ない。処理中にメモリを確保しない
final class EQUnit {
    private static let kinds = 5, every = 32
    // 点ごとに b0 b1 b2 a1 a2。最後の1つは全体の音量
    private let goal, now: UnsafeMutablePointer<Double>
    private let state: UnsafeMutablePointer<Double>
    private let live: UnsafeMutablePointer<Bool>
    private let count = Band.most * EQUnit.kinds + 1
    init(_ e: EQ = EQ()) {
        goal = .allocate(capacity: count); now = .allocate(capacity: count); state = .allocate(capacity: Band.most * 4); live = .allocate(capacity: 2)
        goal.initialize(repeating: 0, count: count); now.initialize(repeating: 0, count: count); state.initialize(repeating: 0, count: Band.most * 4); live.initialize(repeating: false, count: 2)
        set(e); reset()
    }
    deinit { goal.deallocate(); now.deallocate(); state.deallocate(); live.deallocate() }
    func set(_ e: EQ) {
        for i in 0..<Band.most {
            let b = e.on && i < e.bands.count && e.bands[i].works ? e.bands[i].filter : nil, p = goal + i * Self.kinds
            p[0] = b?.b0 ?? 1; p[1] = b?.b1 ?? 0; p[2] = b?.b2 ?? 0; p[3] = b?.a1 ?? 0; p[4] = b?.a2 ?? 0
        }
        goal[count - 1] = e.on ? pow(10, e.gain / 20) : 1
        if !live[1] { settle() }                    // まだ鳴らしていなければ、すぐその値にする
    }
    private func settle() { now.update(from: goal, count: count); state.update(repeating: 0, count: Band.most * 4) }
    func reset() { settle(); live[1] = false }
    @inline(__always) private func plain(_ p: UnsafeMutablePointer<Double>) -> Bool { p[0] == 1 && p[1] == 0 && p[2] == 0 && p[3] == 0 && p[4] == 0 }

    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        live[1] = true
        var at = 0
        while at < n {
            let m = min(Self.every, n - at)
            for i in 0..<count { let d = goal[i] - now[i]; now[i] = abs(d) < 1e-7 ? goal[i] : now[i] + d * 0.12 }
            for i in 0..<Band.most {
                let c = now + i * Self.kinds, z = state + i * 4
                if plain(c) { z[0] = 0; z[1] = 0; z[2] = 0; z[3] = 0; continue }
                let b0 = c[0], b1 = c[1], b2 = c[2], a1 = c[3], a2 = c[4]
                for k in at..<(at + m) {
                    let x = Double(l[k]), y = b0 * x + z[0], u = Double(r[k]), v = b0 * u + z[2]
                    z[0] = b1 * x - a1 * y + z[1]; z[1] = b2 * x - a2 * y
                    z[2] = b1 * u - a1 * v + z[3]; z[3] = b2 * u - a2 * v
                    l[k] = Float(y); r[k] = Float(v)
                }
            }
            let g = now[count - 1]
            if g != 1 { let f = Float(g); for k in at..<(at + m) { l[k] *= f; r[k] *= f } }
            at += m
        }
    }
}

extension Biquad {
    /// その高さの音を何dB変えるか
    func db(at hz: Double) -> Double {
        let w: Double = 2 * Double.pi * hz / sampleRate, c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
        let nr: Double = b0 + b1 * c1 + b2 * c2, ni: Double = b1 * s1 + b2 * s2
        let dr: Double = 1 + a1 * c1 + a2 * c2, di: Double = a1 * s1 + a2 * s2
        return 10 * log10(Swift.max(1e-12, nr * nr + ni * ni) / Swift.max(1e-12, dr * dr + di * di))
    }
}

/// 音の成分を調べる。長さは2の累乗
final class Spectrum {
    let size: Int
    private let window: [Float], cosine: [Float], sine: [Float], swap: [Int]
    init(_ size: Int = 8192) {
        self.size = size; let bits = size.trailingZeroBitCount
        window = (0..<size).map { (i: Int) -> Float in Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(size))) }
        cosine = (0..<(size / 2)).map { (i: Int) -> Float in Float(cos(2 * Double.pi * Double(i) / Double(size))) }
        sine = (0..<(size / 2)).map { (i: Int) -> Float in Float(-sin(2 * Double.pi * Double(i) / Double(size))) }
        swap = (0..<size).map { (i: Int) -> Int in var r = 0; for b in 0..<bits where i >> b & 1 == 1 { r |= 1 << (bits - 1 - b) }; return r }
    }
    /// 各周波数の大きさ（dB）。いっぱいの大きさの正弦波が0dB
    func decibels(_ x: [Float], at hz: [Double]) -> [Double] {
        guard x.count == size else { return hz.map { _ in -160 } }
        var re = [Float](repeating: 0, count: size), im = re
        for i in 0..<size { re[swap[i]] = x[i] * window[i] }
        re.withUnsafeMutableBufferPointer { a in im.withUnsafeMutableBufferPointer { b in
            var half = 1
            while half < size {
                let step = size / (half * 2); var s = 0
                while s < size {
                    for k in 0..<half {
                        let c = cosine[k * step], d = sine[k * step], p = s + k, q = p + half
                        let tr: Float = a[q] * c - b[q] * d, ti: Float = a[q] * d + b[q] * c
                        a[q] = a[p] - tr; b[q] = b[p] - ti; a[p] += tr; b[p] += ti
                    }
                    s += half * 2
                }
                half *= 2
            }
        } }
        let scale: Double = 4 / Double(size)
        func level(_ k: Int) -> Double { let i = Swift.max(0, min(size / 2 - 1, k)); return 20 * log10(Double((re[i] * re[i] + im[i] * im[i]).squareRoot()) * scale + 1e-8) }
        let pos = hz.map { $0 / sampleRate * Double(size) }
        return pos.indices.map { (i: Int) -> Double in
            // 低い所はなめらかにつなぎ、高い所は間に入る成分の一番大きいものを採る
            let a = i > 0 ? (pos[i - 1] + pos[i]) / 2 : pos[i], b = i + 1 < pos.count ? (pos[i] + pos[i + 1]) / 2 : pos[i]
            if b - a < 1 { let k = Int(pos[i]), t = pos[i] - Double(k); return level(k) * (1 - t) + level(k + 1) * t }
            return (Int(a.rounded(.up))...Swift.max(Int(a.rounded(.up)), Int(b))).map(level).max() ?? -160
        }
    }
}
