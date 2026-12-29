import Foundation

/// 音符をそのまま鳴らす簡単な音源
struct Synth: Codable, Hashable {
    enum Tone: String, Codable, CaseIterable, Identifiable {
        case piano, electric, organ, square, pulse, triangle, sine, lead, bass, strings, pluck, bell, drums
        var id: String { rawValue }
        var label: String {
            switch self {
            case .piano: return "ピアノ"; case .electric: return "エレピ"; case .organ: return "オルガン"
            case .square: return "矩形波（ファミコン風）"; case .pulse: return "細い矩形波"; case .triangle: return "三角波"; case .sine: return "サイン波"
            case .lead: return "シンセリード（ノコギリ波）"; case .bass: return "シンセベース"; case .strings: return "ストリングス"
            case .pluck: return "プラック（短く弾く音）"; case .bell: return "ベル"; case .drums: return "ドラムセット（GM配列）"
            }
        }
    }
    var tone = Tone.piano
    var attack = 0.002, decay = 1.6, sustain = 0.0, release = 0.15      // 秒、sustainは0〜1
    var bright = 0.6            // 明るさ 0〜1
    var spread = 0.0            // 重ねた音のずれ（セント）。0なら1つだけ
    var vibrato = 0.0           // 揺れの深さ（セント）

    init(_ t: Tone = .piano) {
        tone = t
        func set(_ a: Double, _ d: Double, _ s: Double, _ r: Double, _ b: Double, _ w: Double = 0, _ v: Double = 0) { attack = a; decay = d; sustain = s; release = r; bright = b; spread = w; vibrato = v }
        switch t {
        case .piano: set(0.002, 1.6, 0, 0.15, 0.6)
        case .electric: set(0.002, 1.8, 0.1, 0.2, 0.5)
        case .organ: set(0.008, 0.1, 1, 0.05, 0.6)
        case .square, .pulse: set(0.002, 0.15, 0.7, 0.03, 0.9)
        case .triangle, .sine: set(0.004, 0.2, 0.8, 0.05, 0.9)
        case .lead: set(0.004, 0.2, 0.75, 0.08, 0.7, 12, 0)
        case .bass: set(0.003, 0.35, 0.6, 0.06, 0.4)
        case .strings: set(0.12, 0.3, 0.85, 0.3, 0.5, 16, 6)
        case .pluck: set(0.001, 0.3, 0, 0.1, 0.7, 6)
        case .bell: set(0.001, 2.5, 0, 0.8, 0.6)
        case .drums: set(0.001, 1, 1, 0.1, 0.7)
        }
    }

    /// トラック名から、合いそうな音色を選ぶ
    static func guess(_ name: String, drum: Bool) -> Tone {
        if drum { return .drums }
        let n = name.lowercased()
        let table: [(Tone, [String])] = [(.bass, ["bass", "ベース"]), (.strings, ["string", "ストリングス", "pad", "パッド", "violin", "バイオリン", "cello", "チェロ"]), (.organ, ["organ", "オルガン"]),
            (.bell, ["bell", "ベル", "glock", "鉄琴", "vibra"]), (.electric, ["e.piano", "electric piano", "エレピ", "rhodes"]), (.pluck, ["guitar", "ギター", "アコギ", "エレキ", "harp", "ハープ"]),
            (.lead, ["lead", "リード", "synth", "シンセ", "brass", "ブラス", "trumpet", "sax", "サックス"]), (.triangle, ["flute", "フルート", "vocal", "ボーカル", "歌", "melody", "メロ"])]
        return table.first { $0.1.contains { n.contains($0) } }?.0 ?? .piano
    }

    /// 1音を作る。held は鍵盤を押している秒数。離したあとの余韻まで入る
    func note(_ pitch: Double, held: Double) -> [Float] {
        if tone == .drums { return Drum.hit(Int(pitch.rounded()), bright) }
        let f = hz(pitch), sr = sampleRate
        guard f > 5, f < 16_000, held > 0 else { return [] }
        // 自然に消える音は、聞こえなくなった所で終える
        let fade = sustain <= 0.001 ? attack + decay * 1.6 : Double.infinity
        let n = max(1, Int(min(held + release, fade) * sr))
        var out = [Float](repeating: 0, count: n)
        let voices = spread > 0 ? [-1.0, 0, 1] : [0.0]
        for v in voices {
            let g = f * pow(2, v * spread / 1200), start = v * 0.31 + 0.37
            wave(&out, g, start, Float(1 / Double(voices.count).squareRoot()))
        }
        switch tone { case .square, .pulse, .lead, .bass, .strings, .pluck: filter(&out, f); default: break }
        // 音量の形
        let down = max(0.005, decay) / 5
        func level(_ t: Double) -> Double { t < attack ? t / max(1e-4, attack) : sustain + (1 - sustain) * exp(-(t - attack) / down * 1.0) }
        let end = level(held)
        for i in 0..<n {
            let t = Double(i) / sr
            var e = t <= held ? level(t) : end * exp(-(t - held) / max(0.001, release) * 5)
            e *= min(1, Double(n - i) / 96)            // 最後の2msで必ず0にする
            out[i] *= Float(e * 0.22)
        }
        return out
    }

    private func wave(_ out: inout [Float], _ f: Double, _ start: Double, _ gain: Float) {
        let sr = sampleRate, n = out.count
        switch tone {
        case .piano, .organ, .bell:
            // 倍音を重ねる。高い倍音ほど早く消える
            var parts: [(ratio: Double, amp: Double, fall: Double)] = []
            if tone == .piano { for k in 1...10 { let d = Double(k); parts.append((d * (1 + 0.0004 * d * d).squareRoot(), pow(d, -2.1 + bright * 1.4), 0.5 + d * 0.9)) } }
            else if tone == .organ { parts = [(0.5, 0.5, 0), (1, 1, 0), (1.5, 0.35, 0), (2, 0.6 * bright + 0.2, 0), (3, 0.4 * bright, 0), (4, 0.4 * bright, 0), (6, 0.2 * bright, 0), (8, 0.25 * bright, 0)] }
            else { parts = [(1, 1, 0.3), (2, 0.5, 0.8), (2.76, 0.6 * bright + 0.1, 1.5), (5.4, 0.5 * bright, 3), (8.93, 0.3 * bright, 6)] }
            let total = parts.reduce(0) { $0 + $1.amp } * 0.6
            for p in parts where f * p.ratio < 18_000 {
                let w = 2 * Double.pi * f * p.ratio / sr, c = 2 * cos(w), fall = exp(-p.fall / sr)
                var a = 0.0, b = -sin(w), g = p.amp / total
                for i in 0..<n { out[i] += Float(a * g) * gain; let x = c * a - b; b = a; a = x; g *= fall }
            }
        case .electric:
            let w = 2 * Double.pi * f / sr, fall = exp(-3 / sr), quick = exp(-25 / sr)
            var index = 0.6 + bright * 1.8, tine = 0.25 * bright
            for i in 0..<n { let p = w * Double(i); out[i] += Float(sin(p + index * sin(p)) + tine * sin(p * 14)) * gain; index *= fall; tine *= f * 14 < 18_000 ? quick : 0 }
        default:
            var p = start - floor(start)
            for i in 0..<n {
                let turn: Double = 2 * Double.pi * 5.2 * Double(i) / sr, sway: Double = vibrato > 0 ? pow(2, vibrato * sin(turn) / 1200) : 1
                let dt = f * sway / sr
                func blep(_ t: Double) -> Double { if t < dt { let x = t / dt; return x + x - x * x - 1 }; if t > 1 - dt { let x = (t - 1) / dt; return x * x + x + x + 1 }; return 0 }
                var y = 0.0
                switch tone {
                case .sine: y = sin(2 * .pi * p)
                case .triangle: y = 4 * abs(p - 0.5) - 1
                case .square, .pulse:
                    let duty = tone == .pulse ? 0.25 : 0.5
                    var q = p - duty; if q < 0 { q += 1 }
                    let side: Double = p < duty ? 1 : -1, even: Double = 2 * duty - 1
                    y = (side + blep(p) - blep(q) - even) * 0.7
                default: y = (2 * p - 1 - blep(p)) * 0.9
                }
                out[i] += Float(y) * gain
                p += dt; if p >= 1 { p -= 1 }
            }
        }
    }
    /// 高い音を削る。弾いた瞬間だけ明るくなる
    private func filter(_ x: inout [Float], _ f: Double) {
        let sr = sampleRate, base = 200 * pow(80, bright), quick = tone == .pluck || tone == .bass ? 0.12 : 0.4, more = tone == .strings ? 0.0 : 1.5
        var lo = 0.0, band = 0.0, g = 0.0, k = 1.2, a1 = 0.0
        for i in x.indices {
            if i & 15 == 0 {
                let open: Double = 1 + more * exp(-Double(i) / sr / quick), c: Double = min(18_000, max(f * 1.2, base) * open)
                g = tan(.pi * c / sr); a1 = 1 / (1 + g * (g + k)); k = 1.2
            }
            let hi = (Double(x[i]) - (g + k) * band - lo) * a1, b = g * hi + band, l = g * b + lo
            band = g * hi + b; lo = g * b + l; x[i] = Float(l)
        }
    }
}

/// 合成した打楽器
enum Drum {
    static func hit(_ key: Int, _ bright: Double) -> [Float] {
        switch key {
        case ...36: return body(150, 48, 0.045, 0.32, noise: 0.05, 0.01, tone: 0.95)
        case 37: return body(1700, 1500, 0.01, 0.04, noise: 0.3, 0.02, tone: 0.5)
        case 38, 40: return body(260, 180, 0.03, 0.12, noise: 0.5 + bright * 0.3, 0.16, tone: 0.45)
        case 39: return clap()
        case 42, 44: return metal(0.05, bright)
        case 46: return metal(0.35, bright)
        case 41, 43, 45, 47, 48, 50: let f = [41: 85.0, 43: 105, 45: 125, 47: 150, 48: 180, 50: 215][key]!; return body(f * 1.6, f, 0.05, 0.3, noise: 0.08, 0.03, tone: 0.75)
        case 49, 52, 55, 57: return metal(1.3, bright)
        case 51, 53, 59: return metal(0.7, bright * 0.7)
        case 54, 69, 70, 82: return metal(0.07, bright)
        case 56: return body(560, 545, 0.02, 0.18, noise: 0, 0.01, tone: 0.5)
        case 75, 76, 77: return body(key == 77 ? 900 : 1300, key == 77 ? 890 : 1290, 0.01, 0.06, noise: 0, 0.01, tone: 0.6)
        default: let f = 180.0 + Double(key % 12) * 25; return body(f * 1.3, f, 0.03, 0.16, noise: 0.1, 0.03, tone: 0.55)
        }
    }
    private struct Dice { var s: UInt32 = 12345; mutating func roll() -> Double { s = s &* 1_664_525 &+ 1_013_904_223; return Double(s >> 8) / 8_388_608 - 1 } }
    /// 始まりと終わりをなめらかにする
    private static func ends(_ i: Int, _ n: Int, _ rise: Double) -> Double { let a: Double = rise > 0 ? min(1.0, Double(i) / rise) : 1, b: Double = min(1.0, Double(n - i) / 200); return a * b }
    private static func body(_ from: Double, _ to: Double, _ drop: Double, _ len: Double, noise: Double, _ hiss: Double, tone: Double) -> [Float] {
        let n = Int((max(len, hiss) * 1.6 + 0.02) * sampleRate); var p = 0.0, d = Dice(), last = 0.0
        return (0..<n).map { (i: Int) -> Float in
            let t = Double(i) / sampleRate, f = to + (from - to) * exp(-t / drop); p += f / sampleRate
            let w = d.roll(), high = w - last; last = w
            let hum: Double = sin(2 * Double.pi * p) * tone * exp(-t / len * 4), air: Double = high * noise * exp(-t / hiss * 4), y: Double = hum + air
            return Float(y * ends(i, n, 24) * 0.55)
        }
    }
    private static func metal(_ len: Double, _ bright: Double) -> [Float] {
        let n = Int((len * 1.5 + 0.02) * sampleRate), tones = [2050.0, 3070, 3690, 4110, 5210, 6430]; var d = Dice(), a = 0.0, b = 0.0
        return (0..<n).map { (i: Int) -> Float in
            let t = Double(i) / sampleRate; var y = d.roll() * 0.7
            for f in tones { y += (f * t).truncatingRemainder(dividingBy: 1) < 0.5 ? 0.12 : -0.12 }
            // 低い所を2回削る
            let h1 = y - a; a += h1 * 0.55; let h2 = h1 - b; b += h2 * 0.45
            let e: Double = exp(-t / len * 4), g: Double = 0.2 + 0.2 * bright
            return Float(h2 * e * ends(i, n, 0) * g)
        }
    }
    private static func clap() -> [Float] {
        let n = Int(0.3 * sampleRate); var d = Dice(), a = 0.0
        return (0..<n).map { (i: Int) -> Float in
            let t = Double(i) / sampleRate, y = d.roll(); a += (y - a) * 0.25; let h = y - a
            var e = 0.0
            for s in [0.0, 0.011, 0.022] where t >= s { e += exp((s - t) * 350) }
            if t > 0.022 { e += exp((0.022 - t) * 28) * 0.7 }
            return Float(h * e * ends(i, n, 0) * 0.35)
        }
    }
}

/// 音符をシンセで鳴らしたトラック
func synthesize(_ t: Track, _ p: Project) -> Stem {
    var stem = Stem()
    struct Key: Hashable { var pitch: Int; var length: Int }
    let notes = t.notes.sorted { $0.beat < $1.beat }; var cache: [Key: [Float]] = [:], kept = 0
    for (i, a) in notes.enumerated() {
        let at = Int(p.seconds(a.beat) * sampleRate), pitch = t.synth.tone == .drums ? a.pitch : a.pitch + t.transpose
        var len = Int(p.seconds(a.beat + a.length) * sampleRate) - at
        if t.choke, let n = notes[(i + 1)...].first(where: { $0.beat > a.beat + 1e-6 }) { len = min(len, Int(p.seconds(n.beat) * sampleRate) - at) }
        guard at >= 0, len > 0 else { continue }
        let key = Key(pitch: pitch, length: t.synth.tone == .drums ? 0 : len / 48)          // 1ms以内の違いは同じ音を使う
        let wave: [Float]
        if let c = cache[key] { wave = c } else {
            wave = t.synth.note(Double(pitch), held: Double(max(1, len / 48)) / 1000)
            kept += wave.count; if kept > 10_000_000 { cache = [:]; kept = wave.count }
            cache[key] = wave
        }
        if stem.l.count < at + wave.count { stem.l += [Float](repeating: 0, count: at + wave.count - stem.l.count) }
        let g = Float(a.velocity)
        let (fi, fo) = fitted(t.fadeIn, t.fadeOut, Double(wave.count) / sampleRate)
        stem.l.withUnsafeMutableBufferPointer { o in for k in wave.indices {
            let e: Float = t.fadeOn ? Float(fadeGain(Double(k) / sampleRate, Double(wave.count) / sampleRate, fi, fo)) : 1
            o[at + k] += wave[k] * g * e
        } }
    }
    return stem
}
