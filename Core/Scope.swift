import Foundation

/// 音に合わせて動く波形
struct Scope: Codable, Equatable {
    var bars = false                // 切:波の線　入:高さの音ごとの棒
    var cols = 0, rows = 0          // 横と縦をいくつに区切るか。0なら区切らない
    var gapX = 0.0, gapY = 0.0      // 区切りのすき間（1で全部すき間）
    var mirror = false              // 上下対称の棒
    var thick = 2.0                 // 線の太さ
    var gain = 1.0                  // 音量
    var hold = 0.0                  // 棒の落ち方のゆっくりさ
    var source = Source.all, track: UUID?
    var shift = 0.0                 // ファイルの音を使うときの、始まりの位置（秒）
    enum Source: String, Codable, CaseIterable, Identifiable {
        case all, track, file
        var id: String { rawValue }
        var label: String { switch self { case .all: return "全体の音"; case .track: return "1つのトラック"; case .file: return "ファイル" } }
    }
    enum Preset: String, CaseIterable, Identifiable {
        case line, dots, blocks, hills, sticks
        var id: String { rawValue }
        var label: String { switch self { case .line: return "線"; case .dots: return "点線"; case .blocks: return "ブロック"; case .hills: return "山"; case .sticks: return "上下の棒" } }
    }
    mutating func use(_ p: Preset) {
        let v: (Bool, Int, Int, Double, Double, Bool)
        switch p {
        case .line: v = (false, 0, 0, 0, 0, false)
        case .dots: v = (false, 320, 64, 0.5, 0.5, false)
        case .blocks: v = (true, 32, 40, 0.25, 0.25, false)
        case .hills: v = (true, 1024, 0, 0, 0, false)
        case .sticks: v = (true, 36, 72, 0.75, 0, true)
        }
        (bars, cols, rows, gapX, gapY, mirror) = v
    }
    var preset: Preset? { Preset.allCases.first { p in var s = self; s.use(p); return s == self } }

    // MARK: 計算

    /// 棒は、この長さの音を高さごとに分けて決める
    static let span = 1.0 / 30, wave = 44_100.0
    /// 横の位置（0〜1）と、その高さ。43Hzを1とする
    private static let axis: [(Double, Double)] = [(0, 0.5), (31, 1), (56, 2), (89, 3), (112, 4), (130, 5), (157, 7), (185.5, 10), (212.5, 14), (241, 20), (267, 28), (294, 40), (320, 56), (346, 80), (370, 112), (397, 160), (421, 224), (446, 320), (470, 448), (480, 512)].map { ($0.0 / 480, $0.1) }
    static func pitch(_ x: Double) -> Double {
        guard let i = axis.firstIndex(where: { $0.0 >= x }), i > 0 else { return x <= 0 ? axis[0].1 : axis[axis.count - 1].1 }
        let a = axis[i - 1], b = axis[i], r = (x - a.0) / (b.0 - a.0)
        return a.1 * pow(b.1 / a.1, r)
    }
    /// 音の強さを高さごとに分ける。n番目は 1/長さ × n Hz
    static func spectrum(_ x: [Float]) -> [Float] {
        let n = x.count & ~1, h = n / 2; guard h > 1 else { return [] }
        var even = [Float](repeating: 0, count: h + 1), odd = even, c = [Float](repeating: 0, count: n), s = c, out = [Float](repeating: 0, count: h + 1)
        for i in 0..<n { let a = 2 * Double.pi * Double(i) / Double(n); c[i] = Float(cos(a)); s[i] = Float(sin(a)) }
        even[0] = x[0]; even[h] = x[h]; for i in 1..<h { even[i] = x[i] + x[n - i]; odd[i] = x[i] - x[n - i] }
        for k in 1...h {
            var re: Float = 0, im: Float = 0, j = 0
            for i in 0...h { re += even[i] * c[j]; im += odd[i] * s[j]; j += k; if j >= n { j -= n } }
            out[k] = (re * re + im * im).squareRoot() * 2 / Float(n)
        }
        return out
    }
    /// 棒の高さ。0〜1
    static func levels(_ x: [Float], _ count: Int, gain: Double) -> [Double] {
        // 本数が少ないときは、細かく計算してから、近くの一番高い所を離れた分だけ低くして使う
        let fine = (480 + count - 1) / count
        if fine > 1 {
            let v = raw(x, count * fine)
            return (0..<count).map { i in
                var top = 0.0
                for k in Swift.max(0, (i * 4 - 5) * fine / 4)...Swift.min(v.count - 1, (i * 4 + 5) * fine / 4) { let d = 1 - abs((Double(k) + 0.5) / Double(fine) - Double(i)) / 1.25; top = Swift.max(top, v[k] * d) }
                return Swift.max(0, Swift.min(1, top * gain))
            }
        }
        return raw(x, count).map { Swift.max(0, Swift.min(1, $0 * gain)) }
    }
    private static func raw(_ x: [Float], _ count: Int) -> [Double] {
        let m = spectrum(x), unit = 1 / span / (wave / 1024)
        return (0..<count).map { i in
            let c = pitch((Double(i) + 0.5) / Double(count)), w = Swift.max(0.7, 0.08 * c); var sum = 0.0
            let a = Swift.max(1, Int((c - w) / unit)), b = Swift.min(m.count - 1, Int((c + w) / unit) + 1)
            if a <= b { for k in a...b { let d = 1 - abs(Double(k) * unit - c) / w; if d > 0 { sum += d * Double(m[k]) * Double(m[k]) } } }
            return 4.6 * sum.squareRoot() * Swift.min(1, 0.27 * c) - 1.0 / 60
        }
    }

    /// 絵にする。w×h は画素、wide×tall は画面の短い方を1080とした大きさ。get(ずれ秒, 長さ秒) は今の音
    func paint(_ w: Int, _ h: Int, wide: Double, tall: Double, color: Paint, get: (Double, Double) -> [Float]) -> Still {
        let w = Swift.max(2, w) & ~1, h = Swift.max(2, h) & ~1; var ink = [Float](repeating: 0, count: w * h)
        let n = Swift.max(2, Swift.min(2048, cols > 0 ? cols : Int(wide))), R = Swift.max(2, Swift.min(4096, rows > 0 ? rows : Int(tall)))
        let gx = Swift.max(0, Swift.min(0.95, gapX)), gy = rows > 0 ? Swift.max(0, Swift.min(0.95, gapY)) : 0, sx = Double(w) / Double(n), sy = Double(h) / Double(R)
        /// 横 x0〜x1、縦 y0〜y1 を、はみ出した分は薄くして塗り重ねる
        func fill(_ x0: Double, _ x1: Double, _ y0: Double, _ y1: Double, _ v: Float) {
            let xa = Swift.max(0, Int(x0)), xb = Swift.min(w - 1, Int(x1.rounded(.up)) - 1), ya = Swift.max(0, Int(y0)), yb = Swift.min(h - 1, Int(y1.rounded(.up)) - 1)
            guard xa <= xb, ya <= yb, v > 0 else { return }
            for y in ya...yb {
                let cy = Float(Swift.min(y1, Double(y + 1)) - Swift.max(y0, Double(y))) * v
                for x in xa...xb { ink[y * w + x] += cy * Float(Swift.min(x1, Double(x + 1)) - Swift.max(x0, Double(x))) }
            }
        }
        func cell(_ i: Int, _ a: Int, _ b: Int, _ v: Float = 1) {      // 縦は a から b の手前まで
            let x0 = (Double(i) + gx / 2) * sx, x1 = (Double(i + 1) - gx / 2) * sx
            if gy == 0 { fill(x0, x1, Double(a) * sy, Double(b) * sy, v) } else if a < b { for r in a..<b { fill(x0, x1, (Double(r) + gy / 2) * sy, (Double(r + 1) - gy / 2) * sy, v) } }
        }
        if bars {
            var v = Scope.levels(get(0, Scope.span), n, gain: gain)
            if hold > 0 {
                // 少し前の音の棒が、落ちてくる途中として残る
                let fall = 0.34 * pow(0.16, Swift.min(1, hold)); var k = 1
                while Double(k) * fall < 1, k <= 8 { let o = Scope.levels(get(-Double(k) * Scope.span, Scope.span), n, gain: gain); for i in 0..<n { v[i] = Swift.max(v[i], o[i] - Double(k) * fall) }; k += 1 }
            }
            for i in 0..<n {
                if mirror {
                    if rows > 0 { let m = Swift.max(1, Int(v[i] * Double(R) / 2)); cell(i, R / 2 - m, R / 2 + m) }
                    else { let m = Swift.max(2 * Double(h) / tall, v[i] * Double(h) / 2), y = Double(h) / 2; fill((Double(i) + gx / 2) * sx, (Double(i + 1) - gx / 2) * sx, y - m, y + m, 1) }
                } else if rows > 0 { cell(i, R - Int(v[i] * Double(R)), R) }
                else { fill((Double(i) + gx / 2) * sx, (Double(i + 1) - gx / 2) * sx, Double(h) * (1 - v[i]), Double(h), 1) }
            }
        } else {
            let x = get(0, Double(n + 2) / Scope.wave), more = rows > 0 ? 0 : Swift.max(0, thick - 1) / 2 * Double(R) / tall
            func row(_ i: Int) -> Int { let v: Double = Double(x[Swift.max(0, Swift.min(x.count - 1, i))]) * gain; return Swift.max(0, Swift.min(R - 1, Int((1 + v) * Double(R) / 2))) }
            guard !x.isEmpty else { return Still(rgba: [UInt8](repeating: 0, count: w * h * 4), stride: w * 4, w, h) }
            var p = row(0), a = p, b = row(1)
            for i in 0..<n {
                let c = row(i + 2), lo = Swift.min(a, b), hi = Swift.max(a, b)
                if more > 0 { fill((Double(i) + gx / 2) * sx, (Double(i + 1) - gx / 2) * sx, (Double(lo) - more) * sy, (Double(hi + 1) + more) * sy, 1) }
                else {
                    cell(i, lo, hi + 1)
                    // 前後の点へ向かって、なめらかに薄くする
                    for (from, to) in [(a, p), (b, c)] where to < lo || to > hi {
                        let d = abs(to - from) + 1, s = to < from ? -1 : 1
                        for k in 1..<d { let r = from + s * k; if r < lo || r > hi { cell(i, r, r + 1, Float(d - k) / Float(d)) } }
                    }
                }
                p = a; a = b; b = c
            }
        }
        let r = Float(Swift.max(0, Swift.min(1, color.r))) * 255, g = Float(Swift.max(0, Swift.min(1, color.g))) * 255, bl = Float(Swift.max(0, Swift.min(1, color.b))) * 255
        var px = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) where ink[i] > 0 { let a = Swift.min(1, ink[i]); px[i * 4] = UInt8(r * a + 0.5); px[i * 4 + 1] = UInt8(g * a + 0.5); px[i * 4 + 2] = UInt8(bl * a + 0.5); px[i * 4 + 3] = UInt8(a * 255 + 0.5) }
        return Still(rgba: px, stride: w * 4, w, h)
    }
}

/// 波形にする音の置き場所
final class Hall: @unchecked Sendable {
    private let all: [(Bank, Float, Float)], one: [UUID: (Bank, Float)], files: [UUID: Bank]
    let stamp: Int
    init(_ p: Project, _ stems: [UUID: Bank], files: [UUID: Bank], stamp: Int) {
        all = zip(p.tracks, p.gains()).compactMap { t, g in stems[t.id].map { ($0, g.0 * p.masterGain / 2, g.1 * p.masterGain / 2) } }
        one = Dictionary(p.tracks.compactMap { t in stems[t.id].map { (t.id, ($0, Float(pow(10, t.volume / 20) / 2))) } }, uniquingKeysWith: { a, _ in a })
        self.files = files; self.stamp = stamp
    }
    /// clock は曲の中の時刻、age は置いたものが始まってからの秒。1秒44100個にそろえて返す
    func hear(_ s: Scope, _ media: UUID, clock: Double, age: Double, _ off: Double, _ long: Double) -> [Float] {
        let n = Int((long * Scope.wave).rounded()), t = (s.source == .file ? age + s.shift : clock) + off, k = sampleRate / Scope.wave, from = t * sampleRate, a = Int(from.rounded(.down)), m = Int(Double(n) * k) + 3
        guard n > 0, a + m > 0 else { return [Float](repeating: 0, count: Swift.max(0, n)) }
        var l = [Float](repeating: 0, count: m), r = l; let skip = Swift.max(0, -a)
        l.withUnsafeMutableBufferPointer { l in r.withUnsafeMutableBufferPointer { r in
            func add(_ b: Bank, _ x: Float, _ y: Float) { _ = b.mix(l.baseAddress! + skip, r.baseAddress! + skip, at: a + skip, frames: m - skip, x, y) }
            switch s.source {
            case .all: for (b, x, y) in all where x > 0 || y > 0 { add(b, x, y) }
            case .track: if let id = s.track, let (b, g) = one[id] { add(b, g, g) }
            case .file: if let b = files[media] { add(b, 0.5, 0.5) }
            }
        } }
        return (0..<n).map { i in let p = from - Double(a) + Double(i) * k, j = Int(p), f = Float(p - Double(j)), u = l[j] + r[j], v = l[j + 1] + r[j + 1]; return u + (v - u) * f }
    }
}
extension Project {
    /// 波形に使うファイル
    var scoped: Set<UUID> { Set(objects.compactMap { $0.kind == .wave && $0.scope?.source == .file ? $0.media : nil }) }
}
