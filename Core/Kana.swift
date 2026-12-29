import Foundation

/// 1拍分の音（「きょ」「っ」「ん」など）
struct Mora: Equatable {
    var kana: String
    var head: String            // 子音の種類。母音だけなら空
    var vowel: String           // a i u e o、「ん」は n、「っ」は空

    static let order = Array("あいうえおかきくけこがぎぐげごさしすせそざじずぜぞたちつてとだぢづでどなにぬねのはひふへほばびぶべぼぱぴぷぺぽまみむめもやゆよらりるれろわゐゑをんゔ").map(String.init)
    private static let rows: [(String, String)] = [("", "あいうえお"), ("k", "かきくけこ"), ("g", "がぎぐげご"), ("s", "さしすせそ"), ("z", "ざじずぜぞ"), ("t", "たちつてと"), ("d", "だぢづでど"), ("n", "なにぬねの"),
        ("h", "はひふへほ"), ("b", "ばびぶべぼ"), ("p", "ぱぴぷぺぽ"), ("m", "まみむめも"), ("r", "らりるれろ")]
    private static let table: [Character: (String, String)] = {
        var t: [Character: (String, String)] = [:]
        for (h, r) in rows { for (c, v) in zip(r, "aiueo") { t[c] = (h, String(v)) } }
        t["や"] = ("y", "a"); t["ゆ"] = ("y", "u"); t["よ"] = ("y", "o"); t["わ"] = ("w", "a"); t["ゐ"] = ("", "i"); t["ゑ"] = ("", "e"); t["を"] = ("", "o"); t["ん"] = ("", "n"); t["っ"] = ("q", ""); t["ゔ"] = ("b", "u")
        t["し"] = ("sh", "i"); t["ち"] = ("ch", "i"); t["つ"] = ("ts", "u"); t["ふ"] = ("h", "u"); t["ぢ"] = ("z", "i"); t["づ"] = ("z", "u")
        return t
    }()
    private static let small: [Character: String] = ["ゃ": "a", "ゅ": "u", "ょ": "o", "ぁ": "a", "ぃ": "i", "ぅ": "u", "ぇ": "e", "ぉ": "o", "ゎ": "a"]

    /// ひらがな・カタカナの文を1拍ずつに分ける。読めない文字は飛ばす
    static func split(_ text: String) -> [Mora] {
        var out: [Mora] = []
        for u in text.unicodeScalars {
            // カタカナをひらがなに直す
            let c = Character((0x30A1...0x30F4).contains(u.value) ? Unicode.Scalar(u.value - 0x60)! : u)
            if c == "ー" || c == "〜" { if let l = out.last, !l.vowel.isEmpty { out.append(Mora(kana: vowels[l.vowel] ?? "ん", head: "", vowel: l.vowel)) } }
            else if let v = small[c] {
                if let l = out.last, !l.head.isEmpty || l.vowel == "u", l.head != "q", l.kana.count == 1 { out[out.count - 1].kana += String(c); out[out.count - 1].vowel = v; if l.head.isEmpty { out[out.count - 1].head = "w" } }
                else { out.append(Mora(kana: vowels[v]!, head: "", vowel: v)) }
            } else if let (h, v) = table[c] { out.append(Mora(kana: String(c), head: h, vowel: v)) }
        }
        return out
    }
    static let vowels = ["a": "あ", "i": "い", "u": "う", "e": "え", "o": "お", "n": "ん"]
    /// 一覧に並べる順番
    var rank: Int { (Self.order.firstIndex(of: String(kana.prefix(1))) ?? 99) * 2 + (kana.count > 1 ? 1 : 0) }

    /// 口の形や音の出方が近いものをまとめた種類
    fileprivate var sounds: [Sound] {
        var s: [Sound] = []
        switch head {
        case "": break
        case "k", "t", "p": s += [.hush, .burst]
        case "ch", "ts": s += [.hush, .hiss]
        case "s", "sh": s += [.hiss]
        case "h": s += [.breath]
        case "q": s += [.hush]
        case "z": s += [.buzz]
        case "g", "d", "b": s += [.voiced]
        case "m", "n": s += [.nose]
        default: s += [.glide]
        }
        switch vowel { case "a": s.append(.a); case "i": s.append(.i); case "u": s.append(.u); case "e": s.append(.e); case "o": s.append(.o); case "n": s.append(.nose); default: break }
        return s
    }
}
enum Sound: Int, CaseIterable {
    case a, i, u, e, o, nose, hush, burst, hiss, breath, buzz, voiced, glide
    var isVowel: Bool { rawValue <= Sound.o.rawValue }
    /// 最短と、ふつうの長さ（コマ数。1コマ5ms）
    var least: Int { isVowel ? 6 : self == .nose ? 5 : self == .burst ? 1 : 2 }
    var usual: Double { switch self { case .hush: return 10; case .burst: return 4; case .hiss: return 16; case .breath: return 11; case .buzz: return 13; case .nose: return 13; case .voiced: return 9; case .glide: return 8; default: return 18 } }
}

struct KanaPiece: Equatable { var mora: Mora; var start: Double; var vowel: Double; var end: Double; var score = 0.0 }
/// 認識した言葉ひとまとまり。時刻は秒
struct Phrase: Equatable, Identifiable { var id = UUID(); var start: Double; var end: Double; var kana: String }

/// 5msごとの音の特徴
struct Voiceprint {
    static let size = 15, rate = 16_000.0, hop = 80
    var frames: [[Float]] = []

    init(_ x: [Float]) {
        let N = 512, bands = 22, n = x.count / Self.hop
        guard n > 0 else { return }
        // 人の耳に近い間隔の帯域
        func mel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        func hertz(_ m: Double) -> Double { 700 * (pow(10, m / 2595) - 1) }
        let lo = mel(90), hi = mel(7600)
        let edge = (0..<(bands + 2)).map { (i: Int) -> Double in hertz(lo + (hi - lo) * Double(i) / Double(bands + 1)) / Self.rate * Double(N) }
        let win = (0..<400).map { (i: Int) -> Float in let a: Double = 2 * Double.pi * Double(i) / 399; return Float(0.54 - 0.46 * cos(a)) }
        var cs = [Float](repeating: 0, count: N / 2), sn = cs
        for i in 0..<(N / 2) { let a = -2 * Double.pi * Double(i) / Double(N); cs[i] = Float(cos(a)); sn[i] = Float(sin(a)) }
        var re = [Float](repeating: 0, count: N), im = re, level = [Float](repeating: 0, count: n)
        frames.reserveCapacity(n)
        for f in 0..<n {
            for i in 0..<N { re[i] = 0; im[i] = 0 }
            let s = f * Self.hop + Self.hop / 2 - 200
            var e: Float = 0
            for i in 0..<400 where s + i > 0 && s + i < x.count { let v = x[s + i]; e += v * v; re[i] = (v - 0.95 * x[s + i - 1]) * win[i] }
            level[f] = 10 * log10(e / 400 + 1e-9)
            Self.fft(&re, &im, cs, sn)
            var b = [Float](repeating: 0, count: bands), low: Float = 0, high: Float = 0
            for k in 1..<(N / 2) {
                let p = re[k] * re[k] + im[k] * im[k], q = Double(k)
                if k < 26 { low += p } else if k > 96 { high += p }
                for j in 0..<bands where q > edge[j] && q < edge[j + 2] { b[j] += p * Float(q < edge[j + 1] ? (q - edge[j]) / (edge[j + 1] - edge[j]) : (edge[j + 2] - q) / (edge[j + 2] - edge[j + 1])) }
            }
            for j in 0..<bands { b[j] = log(b[j] + 1e-7) }
            var c = [Float](repeating: 0, count: Self.size)
            for k in 1...12 { var s: Float = 0; for j in 0..<bands { s += b[j] * Float(cos(Double.pi * Double(k) * (Double(j) + 0.5) / Double(bands))) }; c[k - 1] = s / Float(bands) * 2 }
            c[13] = log((low + 1e-7) / (high + 1e-7)) * 0.35
            frames.append(c)
        }
        let loud = level.sorted()[max(0, n * 95 / 100 - 1)]
        for f in 0..<n { frames[f][12] = max(-6, (level[f] - loud) / 8); let a = level[max(0, f - 2)], b = level[min(n - 1, f + 2)]; frames[f][14] = max(-2, min(2, (b - a) / 8)) }
    }
    private static func fft(_ x: inout [Float], _ y: inout [Float], _ c: [Float], _ s: [Float]) {
        let n = x.count; var j = 0
        for i in 1..<n { var b = n >> 1; while j & b != 0 { j ^= b; b >>= 1 }; j |= b; if i < j { x.swapAt(i, j); y.swapAt(i, j) } }
        var h = 1
        while h < n {
            let step = n / (2 * h); var a = 0
            while a < n { for k in 0..<h { let i = a + k, m = i + h, wc = c[k * step], ws = s[k * step], p = x[m] * wc - y[m] * ws, q = x[m] * ws + y[m] * wc; x[m] = x[i] - p; y[m] = y[i] - q; x[i] += p; y[i] += q }; a += 2 * h }
            h *= 2
        }
    }
}

/// 言葉の中の、1文字ずつの境目を探す。その声の母音や子音の響きを、何度か当てはめ直しながら覚えていく
func align(_ x: [Float], _ phrases: [Phrase]) -> [KanaPiece] {
    let v = Voiceprint(x).frames, D = Voiceprint.size
    guard !v.isEmpty else { return [] }
    struct Job { var a: Int; var b: Int; var moras: [Mora]; var states: [(Sound, Int)] }       // 状態と、何番目の文字か
    let jobs = phrases.compactMap { p -> Job? in
        let m = Mora.split(p.kana), a = max(0, Int(p.start * 200) - 6), b = min(v.count, Int(p.end * 200) + 6)
        let s = m.enumerated().flatMap { (i, m) in m.sounds.map { ($0, i) } }
        return m.isEmpty || b - a < s.reduce(0, { $0 + $1.0.least }) + 2 ? nil : Job(a: a, b: b, moras: m, states: s)
    }
    guard !jobs.isEmpty else { return [] }
    // 全体のばらつき
    var mean = [Double](repeating: 0, count: D), vary = mean, count = 0.0
    for j in jobs { for f in j.a..<j.b { count += 1; for d in 0..<D { mean[d] += Double(v[f][d]) } } }
    for d in 0..<D { mean[d] /= count }
    for j in jobs { for f in j.a..<j.b { for d in 0..<D { vary[d] += pow(Double(v[f][d]) - mean[d], 2) } } }
    for d in 0..<D { vary[d] = max(0.02, vary[d] / count) }
    // 最初の見当。大きさと、低い音・高い音の割合だけで決める
    let S = Sound.allCases.count
    var center = [[Double]](repeating: mean, count: S)
    var spread = [[Double]](repeating: vary.map { $0 * 1.5 }, count: S)
    for s in Sound.allCases {
        let sd = { (d: Int) in vary[d].squareRoot() }
        switch s {
        case .hush: center[s.rawValue][12] -= 1.6 * sd(12); center[s.rawValue][13] -= 0.3 * sd(13)
        case .burst, .breath: center[s.rawValue][12] -= 0.7 * sd(12); center[s.rawValue][13] -= 0.9 * sd(13)
        case .hiss: center[s.rawValue][12] -= 0.4 * sd(12); center[s.rawValue][13] -= 1.8 * sd(13)
        case .buzz: center[s.rawValue][12] -= 0.4 * sd(12); center[s.rawValue][13] -= 0.8 * sd(13)
        case .nose, .voiced, .glide: center[s.rawValue][12] -= 0.2 * sd(12); center[s.rawValue][13] += 0.4 * sd(13)
        default: center[s.rawValue][12] += 0.6 * sd(12); center[s.rawValue][13] += 0.4 * sd(13)
        }
    }
    let quiet = v.map { Double($0[12]) }.sorted()[v.count / 50]

    /// 状態の並びに一番合う分け方。両端の無音も許す
    func path(_ j: Job, _ warm: Bool) -> (ends: [Int], cost: [Double]) {
        let T = j.b - j.a, K = j.states.count + 2
        var cost = [[Double]](repeating: [Double](repeating: 0, count: T + 1), count: K)        // 頭からの合計
        for k in 0..<K { var sum = 0.0
            for t in 0..<T { let f = v[j.a + t]; var c = 0.0
                if k == 0 || k == K - 1 { c = 9 + max(0, Double(f[12]) - quiet - 0.6) * 9 }
                else { let s = j.states[k - 1].0.rawValue
                    for d in 0..<D { let e = Double(f[d]) - center[s][d]; c += (warm || d >= 12 ? 1.0 : 0.15) * (e * e / spread[s][d] + log(spread[s][d] / vary[d])) } }
                sum += c * 0.5; cost[k][t + 1] = sum } }
        // ふつうの長さから大きく外れるほど損にする
        let total = j.states.reduce(0) { $0 + $1.0.usual }, pace = max(0.5, min(4, Double(T - 12) / total))
        var best = [[Double]](repeating: [Double](repeating: .infinity, count: T + 1), count: K + 1), back = [[Int]](repeating: [Int](repeating: 0, count: T + 1), count: K + 1)
        best[0][0] = 0
        for k in 0..<K {
            let edge = k == 0 || k == K - 1, least = edge ? 0 : j.states[k - 1].0.least, want = edge ? 0 : j.states[k - 1].0.usual * pace
            for t in 0...T where best[k][t] < .infinity {
                let top = edge ? T : min(T, t + max(least, Int(want * 5) + 10))
                if t + least > top { continue }
                for e in (t + least)...top {
                    var c = best[k][t] + cost[k][e] - cost[k][t]
                    if !edge { let r = log((Double(e - t) + 0.5) / want); c += r * r * (warm ? 5 : 9) }
                    if c < best[k + 1][e] { best[k + 1][e] = c; back[k + 1][e] = t }
                }
            }
        }
        guard best[K][T] < .infinity else { return ([], []) }
        var ends = [Int](repeating: 0, count: K), t = T
        for k in stride(from: K - 1, through: 0, by: -1) { ends[k] = t; t = back[k + 1][t] }
        return (ends, (0..<K).map { k in let a = k == 0 ? 0 : ends[k - 1]; return ends[k] > a ? (cost[k][ends[k]] - cost[k][a]) / Double(ends[k] - a) : 0 })
    }
    for round in 0..<6 {
        var n = [Double](repeating: 0, count: S), sum = [[Double]](repeating: [Double](repeating: 0, count: D), count: S), sq = sum
        for j in jobs {
            let (e, _) = path(j, round > 0)
            guard !e.isEmpty else { continue }
            for k in 1..<(e.count - 1) { let s = j.states[k - 1].0.rawValue, a = e[k - 1], b = e[k], cut = j.states[k - 1].0.isVowel ? (b - a) / 6 : 0
                for t in (a + cut)..<max(a + cut, b - cut) { n[s] += 1; let f = v[j.a + t]; for d in 0..<D { let y = Double(f[d]); sum[s][d] += y; sq[s][d] += y * y } } }
        }
        for s in 0..<S where n[s] > 3 {
            let w = n[s] / (n[s] + 12)          // 出番が少ない音は、最初の見当を残す
            for d in 0..<D { let m = sum[s][d] / n[s], q = max(0, sq[s][d] / n[s] - m * m); center[s][d] = m * w + center[s][d] * (1 - w); spread[s][d] = max(vary[d] * 0.12, q * w + spread[s][d] * (1 - w)) }
        }
    }
    var out: [KanaPiece] = []
    for j in jobs {
        let (e, c) = path(j, true)
        guard !e.isEmpty else { continue }
        for (i, m) in j.moras.enumerated() {
            let ks = j.states.indices.filter { j.states[$0].1 == i }
            guard let f = ks.first, let l = ks.last else { continue }
            let at = { (t: Int) in Double(j.a + t) / 200 }, tone = j.states[l].0.isVowel || j.states[l].0 == .nose
            out.append(KanaPiece(mora: m, start: at(e[f]), vowel: at(tone ? e[l] : e[f]), end: at(e[l + 1]), score: c[l + 1]))
        }
    }
    return out
}
