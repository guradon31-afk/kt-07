import Foundation
#if canImport(Net)
import Net
#endif

/// 声から、いつどの音素に変わったかの手がかりを出す
final class Sayer {
    static let rate = 16_000.0, width = Int(KD_WIDTH)
    private let model: OpaquePointer
    init(_ url: URL) throws { guard let m = kd_open(url.path) else { throw EarError(message: "声を分ける部品を読めません") }; model = m }
    deinit { kd_close(model) }

    static let heads = ["ry", "r", "my", "m", "ny", "n", "j", "z", "by", "b", "dy", "d", "gy", "g", "ky", "k", "ch", "ts", "sh", "s", "hy", "h", "v", "f", "py", "p", "t", "y", "w"]
    static let phones = heads + ["a", "i", "u", "e", "o", "I", "U", "N", "cl", "pau"]
    static let number = Dictionary(uniqueKeysWithValues: phones.enumerated().map { ($1, $0) }), pause = phones.count - 1
    /// [前の音素×39＋次の音素] が何番目の手がかりか。ない並びは -1
    static let change: [Int] = {
        let v = ["a", "i", "u", "e", "o"]; var t = [Int](repeating: -1, count: phones.count * phones.count), n = 0
        func add(_ a: String, _ b: [String]) { for x in b { t[number[a]! * phones.count + number[x]!] = n; n += 1 } }
        for h in heads { add(h, v + ["I", "U"]) }
        for x in v { add(x, heads + v + ["N", "cl", "pau"]) }
        for x in ["I", "U"] { add(x, heads + ["pau"]) }
        add("N", heads + v + ["cl", "pau", "N"]); add("cl", heads + v + ["N", "pau"]); add("pau", heads + v + ["N", "cl"])
        return t
    }()

    /// 1秒100コマ。長い音は、前後を1秒ずつ重ねながら12秒ずつ調べる
    func clues(_ x: [Float], keep: (Double) -> Bool = { _ in true }) throws -> (v: [Float], n: Int) {
        guard x.count > 400 else { return ([], 0) }
        let n = Int(kd_frames(Int32(x.count))), W = Self.width, hop = 160, step = 1000, edge = 100
        var out = [Float](repeating: 0, count: n * W), at = 0
        while at < n {
            if !keep(Double(at) / Double(n)) { throw CancellationError() }
            let last = at + step + edge >= n, a = max(0, at - edge), b = last ? n : at + step + edge, to = last ? n : at + step
            let end = last ? x.count : min(x.count, b * hop), m = Int(kd_frames(Int32(end - a * hop)))
            var part = [Float](repeating: 0, count: m * W)
            x.withUnsafeBufferPointer { kd_run(model, $0.baseAddress! + a * hop, Int32(end - a * hop), &part) }
            for i in 0..<((min(to, a + m) - at) * W) { out[at * W + i] = part[(at - a) * W + i] }
            at = to
        }
        return (out, n)
    }
}

/// 読みのとおりに声を分ける。「は」と「わ」のように読み方が2つある文字は、実際の声に近い方を採る
func align(_ x: [Float], _ phrases: [Phrase], by s: Sayer, keep: (Double) -> Bool = { _ in true }) throws -> [KanaPiece] {
    let whole = Double(x.count) / Sayer.rate; var out: [KanaPiece] = []
    for (k, p) in phrases.enumerated() {
        if !keep(Double(k) / Double(phrases.count)) { throw CancellationError() }
        let m = Mora.split(p.kana); guard !m.isEmpty else { continue }
        // 認識の時刻は少しずれるので、隣の言葉にかからない範囲で広げる
        let left = phrases.map(\.end).filter { $0 <= p.start + 0.05 }.max().map { p.start - $0 } ?? 1, right = phrases.map(\.start).filter { $0 >= p.end - 0.05 }.min().map { $0 - p.end } ?? 1
        let wideL: Double = min(0.3, max(0.06, left / 2)), wideR: Double = min(0.3, max(0.06, right / 2))
        let from: Double = max(0, p.start - wideL), to: Double = min(whole, p.end + wideR)
        let a = Int(from * Sayer.rate), b = min(x.count, Int(to * Sayer.rate)); guard b - a > 800 else { continue }
        let y = Array(x[a..<b]); var best: (score: Double, pieces: [KanaPiece])?
        // 高い声は苦手なので、少し遅く低くした音も試して、一番よく合うものを採る
        for slow in [1, 1.2, 1.45] {
            let z = slow == 1 ? y : resample(y, 1 / slow, Int(Double(y.count) * slow)), c = try s.clues(z) { _ in keep(Double(k) / Double(phrases.count)) }
            if let r = trace(c.v, c.n, m), r.score > best?.score ?? -.infinity {
                best = (r.score, r.pieces.map { (g: KanaPiece) -> KanaPiece in
                    var g = g; g.start = from + g.start / slow; g.vowel = from + g.vowel / slow; g.end = min(from + g.end / slow, to); return g
                })
            }
        }
        if let g = best { out += g.pieces }
    }
    return out
}

/// 手がかりの上で、読みに一番合う道すじを探す
private func trace(_ v: [Float], _ T: Int, _ moras: [Mora]) -> (score: Double, pieces: [KanaPiece])? {
    struct Node { var mora: Int; var phone: Int; var from: [Int]; var kana: Mora? }
    let W = Sayer.width, P = Sayer.phones.count, least = 2, none: Float = -1e9
    guard T > moras.count * least + 2 else { return nil }
    var nodes = [Node(mora: -1, phone: Sayer.pause, from: [])], last = [0], sung: Set<String> = []
    for (i, m) in moras.enumerated() {
        var ways: [(Mora, [String])] = [(m, m.phones)]
        switch m.kana {
        case "は": ways.append((Mora.split("わ")[0], ["w", "a"]))
        case "へ": ways.append((Mora.split("え")[0], ["e"]))
        case "う" where sung.contains("o"): ways.append((Mora.split("お")[0], ["o"]))
        case "い" where sung.contains("e"): ways.append((Mora.split("え")[0], ["e"]))
        default: break
        }
        // 「す」「き」などは、母音が息だけになることがある
        if m.phones.count == 2, ["k", "ky", "ch", "ts", "sh", "s", "hy", "h", "f", "py", "p", "t"].contains(m.phones[0]), ["i", "u"].contains(m.phones[1]) { ways.append((m, [m.phones[0], m.phones[1].uppercased()])) }
        var heads = last, next: [Int] = []
        if i > 0 { nodes.append(Node(mora: -2, phone: Sayer.pause, from: last)); heads.append(nodes.count - 1) }       // 息継ぎがあってもよい
        for (k, w) in ways { var from = heads; for p in w { nodes.append(Node(mora: i, phone: Sayer.number[p]!, from: from, kana: k)); from = [nodes.count - 1] }; next += from }
        sung = Set(ways.compactMap { $0.1.last?.lowercased() }); last = next
    }
    nodes.append(Node(mora: -3, phone: Sayer.pause, from: last))
    var calm = [Float](repeating: 0, count: T + 1); for t in 0..<T { calm[t + 1] = calm[t] + v[t * W + W - 1] }
    var stay = [[Float]](repeating: [], count: nodes.count), came = [[UInt8]](repeating: [], count: nodes.count), fresh = [[Bool]](repeating: [], count: nodes.count)
    stay[0] = Array(calm[1...])
    for n in 1..<nodes.count {
        let d = nodes[n], age = d.mora == -3 ? 1 : least; var enter = [Float](repeating: none, count: T), who = [UInt8](repeating: 0, count: T), hold = [Float](repeating: none, count: T), new = [Bool](repeating: false, count: T)
        for (j, f) in d.from.enumerated() {
            let c = Sayer.change[nodes[f].phone * P + d.phone], gap: Float = d.mora == -2 ? 2 : 0; if c < 0 { continue }
            stay[f].withUnsafeBufferPointer { s in for t in 1..<T { let e = s[t - 1] + v[t * W + c] - gap; if e > enter[t] { enter[t] = e; who[t] = UInt8(j) } } }
        }
        for t in 0..<T {
            let a: Float = t > 0 ? hold[t - 1] + v[t * W + W - 1] : none, k: Int = t - age + 1
            let b: Float = k >= 0 ? enter[k] + (calm[t + 1] - calm[k + 1]) : none
            hold[t] = max(a, b); new[t] = b >= a
        }
        stay[n] = hold; came[n] = who; fresh[n] = new
        if n >= 24 { stay[n - 24] = [] }                 // もう使わない所を捨てる
    }
    let total = stay[nodes.count - 1][T - 1]; guard total > none / 2 else { return nil }
    var n = nodes.count - 1, t = T - 1, high = T, path: [(node: Int, a: Int, b: Int)] = []
    while n > 0 {
        while t > 0 && !fresh[n][t] { t -= 1 }
        let a = t - (nodes[n].mora == -3 ? 1 : least) + 1; guard a > 0 else { return nil }
        path.append((n, a, high)); high = a; n = nodes[n].from[Int(came[n][a])]; t = a - 1
    }
    path.reverse(); var out: [KanaPiece] = [], cost: [Float] = [], before = Sayer.pause
    for (n, a, b) in path {
        let q: Int = Sayer.change[before * P + nodes[n].phone], rest: Float = calm[b] - calm[a + 1], c: Float = v[a * W + q] + rest; before = nodes[n].phone
        guard let k = nodes[n].kana else { continue }
        let i = nodes[n].mora, second = path.first { nodes[$0.node].mora == i }!.node != n, breath: Float = nodes[n].phone == Sayer.number["I"] || nodes[n].phone == Sayer.number["U"] ? 6 : 0
        if second { out[out.count - 1].vowel = Double(a) / 100; out[out.count - 1].end = Double(b) / 100; cost[cost.count - 1] = (cost[cost.count - 1] - c) / 2 + breath }
        else { out.append(KanaPiece(mora: k, start: Double(a) / 100, vowel: Double(a) / 100, end: Double(b) / 100)); cost.append(-c) }
    }
    for i in out.indices { out[i].score = Double(cost[i]) }
    return (Double(total), out)
}

/// 言葉の意味に頼らず、音だけで聞き取る。叫び声や、辞書にない言葉向き
func sounds(_ x: [Float], by s: Sayer, keep: (Double) -> Bool = { _ in true }) throws -> [Phrase] {
    var best: (score: Float, out: [Phrase])?
    for (r, slow) in [1, 1.2, 1.45].enumerated() {
        let y = slow == 1 ? x : resample(x, 1 / slow, Int(Double(x.count) * slow)), c = try s.clues(y) { keep((Double(r) + $0) / 3) }
        let W = Sayer.width, P = Sayer.phones.count; guard c.n > 2 else { return [] }
        var links: [[(Int, Int)]] = []; for b in 0..<P { links.append((0..<P).compactMap { a in let k = Sayer.change[a * P + b]; return k < 0 ? nil : (a, k) }) }
        var now = [Float](repeating: -1e9, count: P), back = [Int8](repeating: -1, count: c.n * P); now[Sayer.pause] = 0
        for t in 0..<c.n {
            var next = now; for i in 0..<P { next[i] += c.v[t * W + W - 1] }
            for b in 0..<P { for (a, k) in links[b] { let e: Float = now[a] + c.v[t * W + k]; if e > next[b] { next[b] = e; back[t * P + b] = Int8(a) } } }
            now = next
        }
        guard let end = now.indices.max(by: { now[$0] < now[$1] }), now[end] > best?.score ?? -.infinity else { continue }
        var parts: [(Int, Double)] = [], k = end                   // 音素と、始まった時刻
        for t in stride(from: c.n - 1, through: 0, by: -1) where back[t * P + k] >= 0 { parts.append((k, Double(t) / 100 / slow)); k = Int(back[t * P + k]) }
        parts.reverse(); var out: [Phrase] = [], head = "", open: Phrase?, begun = 0.0
        for (p, t) in parts {
            let n = Sayer.phones[p]
            if p == Sayer.pause { if var o = open { o.end = t; out.append(o); open = nil }; head = ""; continue }
            if p < Sayer.heads.count { head = n; begun = t; continue }
            let kana = n == "cl" ? "っ" : n == "N" ? "ん" : Mora.spelled[head.isEmpty ? n.lowercased() : head + " " + n.lowercased()] ?? ""
            if open == nil { open = Phrase(start: head.isEmpty ? t : begun, end: t, kana: "") }
            open!.kana += kana; head = ""
        }
        if var o = open { o.end = Double(x.count) / Sayer.rate; out.append(o) }
        best = (now[end], out)
    }
    // 短い息継ぎでは区切らない
    var joined: [Phrase] = []
    for p in best?.out ?? [] where !p.kana.isEmpty {
        if let l = joined.last, p.start - l.end < 0.12, p.end - l.start < 4 { joined[joined.count - 1].kana += p.kana; joined[joined.count - 1].end = p.end } else { joined.append(p) }
    }
    return joined
}
