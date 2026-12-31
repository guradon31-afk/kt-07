import Foundation

/// 送られてきた音符（秒）
struct SentNote: Equatable { var start: Double; var end: Double; var pitch: Double }

/// 音程の自動補正。決めた音階か、送られてきた音符に合わせる
struct Kero: Codable, Hashable {
    struct Tone: Codable, Hashable {
        var level = 100.0, pan = 0.0            // %、-1〜1
        var transpose = 0.0, fine = 0.0         // 半音、セント
        var shift = 0.0                         // 声質（半音）
        var keep = true                         // 音程が変わっても声質を保つ
    }
    var on = false
    var scale = [Bool](repeating: true, count: 12)
    var toScale = true, toMidi = true, chord = false
    var speed = 100.0, nuance = 100.0, amount = 100.0       // %
    var calib = 440.0
    var hold = true                             // 音符が終わっても、鳴り終わるまで音程を保つ
    var bypass = 0.0, bypassPan = 0.0
    var tone1 = Tone(), tone2 = Tone(level: 0)
    var master = 0.0                            // dB

    static let shapes: [(String, [Int])] = [
        ("全部（半音階）", Array(0..<12)), ("メジャー", [0, 2, 4, 5, 7, 9, 11]), ("マイナー", [0, 2, 3, 5, 7, 8, 10]), ("ハーモニックマイナー", [0, 2, 3, 5, 7, 8, 11]),
        ("メジャーペンタトニック", [0, 2, 4, 7, 9]), ("マイナーペンタトニック", [0, 3, 5, 7, 10]), ("ブルース", [0, 3, 5, 6, 7, 10]), ("メジャーコード", [0, 4, 7]), ("マイナーコード", [0, 3, 7]),
    ]
    static func degree(_ p: Double) -> Int { let k = Int(p.rounded()) % 12; return k < 0 ? k + 12 : k }
    mutating func setScale(_ root: Int, _ shape: [Int]) { scale = (0..<12).map { (i: Int) -> Bool in shape.contains((i - root + 120) % 12) } }

    /// 最速でも、補正が追いつくまでにかかる時間（秒）。本物を測った値
    static let quick = 0.006, edge = 0.36      // edgeは、隣の音へ移りにくくする幅（半音）

    /// 5msごとの、元の音程と補正後の音程（MIDI番号）。0は音程なし
    func curve(_ f0: [Double], _ notes: [SentNote]) -> (from: [Double], to: [Double]) {
        let n = f0.count, step = Double(PitchTrack.hop) / sampleRate, tune = 12 * log2(Swift.max(1, calib) / 440)
        let from = f0.map { $0 > 0 ? midi($0) : 0 }
        var to = from
        let list = notes.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        let usesMidi = toMidi && !list.isEmpty, allowed = toScale ? (0..<12).filter { $0 < scale.count && scale[$0] } : []
        let keep = Swift.max(0, Swift.min(1, 1 - nuance / 100)), much = Swift.max(0, Swift.min(1, amount / 100))
        let lag = Kero.quick + 0.4 * pow(1 - Swift.max(0, Swift.min(100, speed)) / 100, 2), pull = lag > 0 ? 1 - exp(-step / lag) : 1
        func nearest(_ classes: [Int], _ p: Double, _ last: Double?) -> Double? {
            var best: Double?
            for c in classes { let d = Double(c), turns: Double = ((p - d) / 12).rounded(), v: Double = d + 12 * turns; if best.map({ abs(v - p) < abs($0 - p) }) ?? true { best = v } }
            // 2つの音の間で揺れているとき、行ったり来たりしない
            if let b = best, let l = last, b != l, classes.contains(Self.degree(l)), abs(l - p) < abs(b - p) + Kero.edge { return l }
            return best
        }
        var next = 0, held: [SentNote] = [], shift = 0.0, last: Double?, stuck: Double?, wasOn = false
        for k in 0..<n {
            let t = Double(k) * step
            while next < list.count, list[next].start <= t + 1e-6 { held.append(list[next]); next += 1 }
            held.removeAll { $0.end <= t + 1e-6 }
            guard from[k] > 0 else { wasOn = false; stuck = nil; last = nil; continue }
            if !wasOn { shift = 0 }
            wasOn = true
            // 細かな揺れを除いた、大まかな音程
            var slow = from[k]
            if keep > 0 {
                var s = 0.0, c = 0.0, a = k, b = k
                while a > 0, k - a < 14, from[a - 1] > 0, abs(from[a - 1] - from[k]) < 1.5 { a -= 1 }
                while b + 1 < n, b - k < 14, from[b + 1] > 0, abs(from[b + 1] - from[k]) < 1.5 { b += 1 }
                let r = Swift.min(k - a, b - k)                    // 端で偏らないよう、両側を同じ長さにする
                for i in (k - r)...(k + r) { s += from[i]; c += 1 }
                slow = s / c
            }
            // 行き先は、ごく短い間の音程で決める。1音ぶん揺れる声は、隣の音へもきちんと動く
            var spot = 0.0, count = 0.0
            for i in Swift.max(0, k - 1)...Swift.min(n - 1, k + 1) where from[i] > 0 && abs(from[i] - from[k]) < 1.5 { spot += from[i]; count += 1 }
            spot /= Swift.max(1, count)
            var want: Double?
            if usesMidi, !held.isEmpty {
                want = chord ? nearest(held.map { Self.degree($0.pitch) }, spot - tune, last) : held.last!.pitch
                stuck = want
            } else if hold, usesMidi, let s = stuck { want = s }
            if want == nil, !allowed.isEmpty { want = nearest(allowed, spot - tune, last) }
            last = want
            var aim = 0.0
            if let w = want {
                let fine: Double = (from[k] - slow) * (1 - keep), base: Double = slow + fine
                aim = (w + tune - base) * much
            }
            shift += (aim - shift) * pull
            to[k] = from[k] + shift
        }
        return (from, to)
    }

    func apply(_ l: inout [Float], _ r: inout [Float]?, _ notes: [SentNote]) {
        guard on, !l.isEmpty else { return }
        let mono = Stereo(l: l, r: r).mono, track = LongPitch.pitch(mono), n = l.count
        let (from, to) = curve(track.f0, notes), voice = Voice(mono, vowelSeconds: 0, root: 60, pitch: track)
        let tones = [tone1, tone2].filter { $0.level > 0 }
        let wide = r != nil || (bypass > 0 && bypassPan != 0) || tones.contains { $0.pan != 0 }
        let same = r == nil || r! == l, right = r ?? l
        var a = [Float](repeating: 0, count: n), b = wide ? a : []
        func add(_ x: [Float], _ y: [Float], _ level: Double, _ pan: Double) {
            let g = level / 100, gl = Float(g * Swift.min(1, 1 - pan)), gr = Float(g * Swift.min(1, 1 + pan))
            for i in 0..<n { a[i] += x[i] * gl }
            if wide { for i in 0..<n { b[i] += y[i] * gr } }
        }
        if bypass > 0 { add(l, right, bypass, bypassPan) }
        for t in tones {
            let up = t.transpose + t.fine / 100
            func at(_ s: Double) -> Int { Swift.max(0, Swift.min(from.count - 1, Int((s / Double(PitchTrack.hop)).rounded()))) }
            func make(_ x: [Float]) -> [Float] {
                voice.shaped(x, n, target: { let k = at($0); return to[k] > 0 ? hz(to[k] + up) : nil },
                             formant: { let k = at($0); return t.shift + (t.keep || to[k] <= 0 ? 0 : to[k] + up - from[k]) }, source: { $0 })
            }
            let x = make(l); add(x, same ? x : make(right), t.level, t.pan)
        }
        if master != 0 { let g = Float(pow(10, master / 20)); for i in 0..<n { a[i] *= g }; if wide { for i in 0..<n { b[i] *= g } } }
        l = a; if wide { r = b }
    }
}

/// 長い音の音程検出。分担して速くし、同じ音なら前の結果を使う
enum LongPitch {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [(key: UInt64, track: PitchTrack)] = []

    static func pitch(_ x: [Float]) -> PitchTrack {
        var key = UInt64(x.count) &* 0x9E37_79B9_7F4A_7C15
        for v in x { key = (key ^ UInt64(v.bitPattern)) &* 0x100_0000_01B3; key ^= key >> 29 }
        lock.lock(); let old = known.first { $0.key == key }?.track; lock.unlock()
        if let old { return old }
        let t = detect(x)
        lock.lock(); known.append((key, t)); if known.count > 12 { known.removeFirst() }; lock.unlock()
        return t
    }
    private static func detect(_ x: [Float]) -> PitchTrack {
        let hop = PitchTrack.hop, count = x.count / hop + 1, part = 1200, edge = 12, jobs = (count + part - 1) / part
        var f = [Double](repeating: 0, count: count)
        f.withUnsafeMutableBufferPointer { o in
            nonisolated(unsafe) let out = o.baseAddress!
            DispatchQueue.concurrentPerform(iterations: jobs) { j in
                let a = j * part, b = min(count, a + part), from = max(0, a - edge), to = min(x.count, (b + edge) * hop)
                guard to > from * hop else { return }
                let g = detectPitch(Array(x[(from * hop)..<to])).f0
                for k in a..<b where k - from < g.count { out[k] = g[k - from] }
            }
        }
        // 声の途中の短い途切れをつなぐ
        var k = 1
        while k < count {
            guard f[k] <= 0, f[k - 1] > 0 else { k += 1; continue }
            var e = k; while e < count, f[e] <= 0 { e += 1 }
            if e < count, e - k <= 5, abs(12 * log2(f[e] / f[k - 1])) < 3 { let a = f[k - 1], b = f[e]; let n = Double(e - k + 1); for i in k..<e { let u: Double = Double(i - k + 1) / n; f[i] = a * pow(b / a, u) } }
            k = e + 1
        }
        return PitchTrack(f0: f)
    }
}
