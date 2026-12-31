import Foundation

struct WarpPoint: Codable, Hashable { var src: Double; var out: Double }     // 秒

/// 素材の声の加工。時間はすべて元の音の先頭からの秒、曲線は5msごと
struct VoiceEdit: Codable, Hashable {
    var start: Double           // 加工したときの切り出し範囲（元ファイルの秒）
    var end: Double
    var warp: [WarpPoint]       // 時間の制御点。最後の点が終わり
    var pitch: [Float]          // 音程（MIDI番号）。0は元のまま
    var gain: [Float]           // dB
    var formant: [Float]        // 半音
    var fill = false            // 途切れた所にも音程があるとみなす
    var force: [Int8]?          // 5msごと。1は音程あり、-1は音程なしに決めた所、0は検出どおり

    static let step = Double(PitchTrack.hop) / sampleRate
    static func frames(_ seconds: Double) -> Int { Int(seconds * sampleRate) / PitchTrack.hop + 1 }

    init(start: Double, end: Double) {
        self.start = start; self.end = end
        let n = Self.frames(end - start)
        warp = [WarpPoint(src: end - start, out: end - start)]
        pitch = [Float](repeating: 0, count: n); gain = pitch; formant = pitch
    }
    var length: Double { end - start }
    var outLength: Double { warp.last?.out ?? length }
    var warped: Bool { warp.contains { abs($0.src - $0.out) > 1e-6 } }
    var tuned: Bool { warped || fill || (force?.contains(-1) ?? false) || pitch.contains { $0 != 0 } || formant.contains { $0 != 0 } }
    var isPlain: Bool { force == nil && !tuned && !gain.contains { $0 != 0 } }

    private func map(_ t: Double, _ a: KeyPath<WarpPoint, Double>, _ b: KeyPath<WarpPoint, Double>) -> Double {
        var p = WarpPoint(src: 0, out: 0)
        for q in warp {
            if t <= q[keyPath: a] {
                let w = q[keyPath: a] - p[keyPath: a]
                return w > 0 ? p[keyPath: b] + (t - p[keyPath: a]) / w * (q[keyPath: b] - p[keyPath: b]) : q[keyPath: b]
            }
            p = q
        }
        return p[keyPath: b] + (t - p[keyPath: a])
    }
    func toSource(_ out: Double) -> Double { map(out, \.out, \.src) }
    func toOutput(_ src: Double) -> Double { map(src, \.src, \.out) }

    // MARK: 時間

    @discardableResult
    mutating func addPoint(out: Double) -> Int? {
        let s = toSource(out)
        guard s > 0.01, s < length - 0.01, !warp.contains(where: { abs($0.src - s) < 0.01 }) else { return nil }
        let i = warp.firstIndex { $0.src > s } ?? warp.count
        warp.insert(WarpPoint(src: s, out: out), at: i)
        return i
    }
    /// 点を動かす。隣の点は動かさないので、両側だけが伸び縮みする
    mutating func movePoint(_ i: Int, to out: Double) {
        guard warp.indices.contains(i) else { return }
        let lo = (i > 0 ? warp[i - 1].out : 0) + 0.005
        let hi = i + 1 < warp.count ? warp[i + 1].out - 0.005 : 60
        warp[i].out = max(lo, min(max(lo, hi), out))
    }
    /// 全体の長さを変える。最後の制御点より後ろだけが伸びる
    mutating func setLength(_ seconds: Double) { movePoint(warp.count - 1, to: seconds) }

    // MARK: 曲線

    mutating func line(_ key: WritableKeyPath<VoiceEdit, [Float]>, _ a: (Int, Float), _ b: (Int, Float)) {
        let (p, q) = a.0 <= b.0 ? (a, b) : (b, a)
        for k in max(0, p.0)...max(0, min(self[keyPath: key].count - 1, q.0)) where k >= p.0 && k < self[keyPath: key].count {
            let t = q.0 > p.0 ? Float(k - p.0) / Float(q.0 - p.0) : 0
            self[keyPath: key][k] = p.1 + (q.1 - p.1) * t
        }
    }
    mutating func clear(_ key: WritableKeyPath<VoiceEdit, [Float]>, _ a: Int, _ b: Int) {
        for k in max(0, min(a, b))...max(0, max(a, b)) where k < self[keyPath: key].count { self[keyPath: key][k] = 0 }
    }
    /// 選んだ範囲を、音程あり（1）・なし（-1）・検出どおり（0）にする
    mutating func mark(_ v: Int8, _ a: Int, _ b: Int) {
        var f = force ?? [Int8](repeating: 0, count: pitch.count)
        for k in max(0, min(a, b))...max(0, max(a, b)) where k < f.count { f[k] = v }
        force = f.contains { $0 != 0 } ? f : nil
    }
    /// 検出した音程に、音程あり・なしの指定を重ねたもの。加工と表示はこれを元にする
    func heard(_ t: PitchTrack) -> PitchTrack {
        let base = fill ? t.filled() : t
        guard let force else { return base }
        var f = base.f0; let n = min(f.count, force.count), v = f.indices.filter { base.f0[$0] > 0 }
        // 途切れた所は前後の音程をつなぎ、端は一番近い音程を続ける。どこにも音程がなければ真ん中のド
        var j = 0
        for k in 0..<n where force[k] > 0 && f[k] <= 0 {
            while j < v.count, v[j] < k { j += 1 }
            let q = j < v.count ? v[j] : nil, p = j > 0 ? v[j - 1] : nil
            switch (p, q) {
            case let (p?, q?): f[k] = base.f0[p] * pow(base.f0[q] / base.f0[p], Double(k - p) / Double(q - p))
            case let (p?, nil): f[k] = base.f0[p]
            case let (nil, q?): f[k] = base.f0[q]
            default: f[k] = hz(60)
            }
        }
        for k in 0..<n where force[k] < 0 { f[k] = 0 }
        return PitchTrack(f0: f)
    }
    /// 今の音程（加工後）。0は音程なし
    func current(_ f0: [Double]) -> [Double] {
        f0.indices.map { k in f0[k] <= 0 ? 0 : k < pitch.count && pitch[k] > 0 ? Double(pitch[k]) : midi(f0[k]) }
    }
    /// 揺れを中心に向けて縮める。0で完全に平ら
    mutating func reduceWobble(_ f0: [Double], keep: Double) {
        let now = current(f0), v = now.filter { $0 > 0 }.sorted()
        guard !v.isEmpty else { return }
        let c = v[v.count / 2]
        for k in now.indices where now[k] > 0 && k < pitch.count { pitch[k] = Float(c + (now[k] - c) * keep) }
    }
    mutating func flatten(to note: Double) { for k in pitch.indices { pitch[k] = Float(note) } }
    /// 音量のばらつきをならす
    mutating func evenOut(_ x: [Float]) {
        let hop = PitchTrack.hop, half = 480
        let level = gain.indices.map { k -> Double in
            let a = max(0, k * hop - half), b = min(x.count, k * hop + half)
            guard b > a else { return -120 }
            var s = 0.0
            for i in a..<b { s += Double(x[i] * x[i]) }
            return 10 * log10(s / Double(b - a) + 1e-12)
        }
        let top = level.max() ?? -120, loud = level.filter { $0 > top - 30 }.sorted()
        guard top > -80, !loud.isEmpty else { return }
        let want = loud[loud.count / 2]
        // ごく小さい所（息の終わりなど）は持ち上げすぎない
        let raw = level.map { $0 > top - 30 ? max(-12, min(15, want - $0)) : 0 }
        for k in gain.indices {
            let r = max(0, k - 2)...min(raw.count - 1, k + 2)
            gain[k] = Float(r.reduce(0) { $0 + raw[$1] } / Double(r.count))
        }
    }
    /// 音程を平らに、音量を一定にして、母音をsecondsまで伸ばす
    mutating func synthesize(_ x: [Float], _ f0: [Double], vowel: Double, seconds: Double) {
        let v = f0.filter { $0 > 0 }.sorted()
        if !v.isEmpty { flatten(to: midi(v[v.count / 2]).rounded()) }
        fill = true
        evenOut(x)
        for k in gain.indices where Double(k) * Self.step < vowel { gain[k] = 0 }     // 子音の大きさは変えない
        let whole = WarpPoint(src: length, out: max(seconds, vowel + 0.05))
        warp = vowel > 0.01 && vowel < length - 0.02 ? [WarpPoint(src: vowel, out: vowel), whole] : [whole]
    }

    /// 切り出し範囲が変わったとき、加工を同じ音の位置に合わせ直す
    func fitted(start s: Double, end e: Double) -> VoiceEdit {
        guard s != start || e != end else { return self }
        var n = VoiceEdit(start: s, end: e)
        let d = s - start, k = Int((d / Self.step).rounded()), len = e - s
        for i in n.pitch.indices where pitch.indices.contains(i + k) { n.pitch[i] = pitch[i + k]; n.gain[i] = gain[i + k]; n.formant[i] = formant[i + k] }
        // 外へ広げた部分は、平らにそろえてあればその音程を続ける
        if let a = pitch.first, a > 0 { for i in n.pitch.indices where i + k < 0 { n.pitch[i] = a } }
        if let b = pitch.last, b > 0 { for i in n.pitch.indices where i + k >= pitch.count { n.pitch[i] = b } }
        let zero = d >= 0 ? toOutput(d) : d
        n.warp = warp.dropLast().filter { $0.src > d + 0.01 && $0.src < e - start - 0.01 }.map { WarpPoint(src: $0.src - d, out: $0.out - zero) }
        n.warp.append(WarpPoint(src: len, out: max((n.warp.last?.out ?? 0) + 0.005, toOutput(e - start) - zero)))
        n.fill = fill
        if let force {
            var f = [Int8](repeating: 0, count: n.pitch.count)
            for i in f.indices where force.indices.contains(i + k) { f[i] = force[i + k] }
            n.force = f.contains { $0 != 0 } ? f : nil
        }
        return n
    }
}

extension PitchTrack {
    /// 途切れた所を前後からつないで埋める。出だしの子音や息はそのまま残す
    func filled() -> PitchTrack {
        var f = f0
        let v = f.indices.filter { f[$0] > 0 }
        guard let b = v.last else { return self }
        for i in b..<f.count { f[i] = f[b] }
        for (p, q) in zip(v, v.dropFirst()) where q - p > 1 {
            for i in (p + 1)..<q { f[i] = f[p] * pow(f[q] / f[p], Double(i - p) / Double(q - p)) }
        }
        return PitchTrack(f0: f)
    }
}

/// 加工した音を作る。voiceは元の音から作ったもの（fillなら埋めた音程で）
func render(_ e: VoiceEdit, _ s: Stereo, _ voice: Voice) -> Stereo {
    guard !e.isPlain else { return s }
    let n = Int((e.outLength * sampleRate).rounded())
    func curve(_ c: [Float], _ src: Double) -> Double {
        let p = max(0, min(Double(c.count - 1), src / Double(PitchTrack.hop))), k = Int(p), f = p - Double(k)
        return k + 1 < c.count ? Double(c[k]) * (1 - f) + Double(c[k + 1]) * f : Double(c[c.count - 1])
    }
    func one(_ x: [Float]) -> [Float] {
        var y: [Float]
        if e.tuned {
            y = voice.shaped(x, n, target: { src in
                let k = max(0, min(e.pitch.count - 1, Int(src / Double(PitchTrack.hop)))), j = min(e.pitch.count - 1, k + 1)
                if e.pitch[k] <= 0 { return nil }
                return hz(e.pitch[j] > 0 ? curve(e.pitch, src) : Double(e.pitch[k]))
            }, formant: { curve(e.formant, $0) }, source: { e.toSource($0 / sampleRate) * sampleRate })
        } else { y = Array(x.prefix(n)) + [Float](repeating: 0, count: max(0, n - x.count)) }
        if e.gain.contains(where: { $0 != 0 }) {
            var i = 0, g = pow(10, curve(e.gain, 0) / 20)
            while i < y.count {
                let m = min(64, y.count - i), h = pow(10, curve(e.gain, e.toSource(Double(i + m) / sampleRate) * sampleRate) / 20)
                for j in 0..<m { y[i + j] *= Float(g + (h - g) * Double(j) / Double(m)) }
                g = h; i += m
            }
        }
        return y
    }
    let l = one(s.l)
    guard let r = s.r else { return Stereo(l: l, r: nil) }
    return Stereo(l: l, r: r == s.l ? l : one(r))
}

/// 加工後の音程の中心
func root(_ e: VoiceEdit, _ f0: [Double]) -> Double? {
    let v = e.current(f0).filter { $0 > 0 }.sorted()
    return v.isEmpty ? nil : v[v.count / 2]
}

/// 加工前の切り出し
struct RawClip: Codable, Hashable { var media: UUID; var start: Double; var vowel: Double; var end: Double; var root: Double }

extension Clip {
    /// 音程がまだ検出されていない（初期値のまま）
    var unheard: Bool { root == 60 && vowel == start }
    /// 編集用に、加工前の範囲へ戻した形
    var unbaked: Clip {
        guard let raw else { return self }
        var c = self
        c.media = raw.media; c.start = raw.start; c.vowel = raw.vowel; c.end = raw.end; c.root = raw.root; c.raw = nil
        return c
    }
}
