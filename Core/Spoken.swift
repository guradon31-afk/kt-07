import Foundation

/// 聞き取った言葉やセリフ。時刻は秒
struct Spoken: Equatable, Identifiable { var id = UUID(); var text: String; var start: Double; var end: Double }

/// 細かく分かれた言葉を、間の空いた所で区切ったセリフにまとめ、端を実際の声に合わせる
func lines(_ x: [Float], rate: Double, _ words: [Spoken], gap: Double = 0.4, most: Double = 15) -> [Spoken] {
    var out: [Spoken] = []
    for w in words.sorted(by: { $0.start < $1.start }) where w.end > w.start {
        let t = w.text.trimmingCharacters(in: .whitespacesAndNewlines); if t.isEmpty { continue }
        if let l = out.last {
            let stop = l.text.last.map { "。！？!?".contains($0) } ?? false
            if w.start - l.end < (stop ? gap / 2 : gap), w.end - l.start <= most { out[out.count - 1].text += t; out[out.count - 1].end = max(l.end, w.end); continue }
        }
        out.append(Spoken(text: t, start: w.start, end: w.end))
    }
    // 10ミリ秒ごとの大きさ
    let hop = max(1, Int(rate / 100)), n = x.count / hop; guard n > 0 else { return [] }
    let e = (0..<n).map { (i: Int) -> Float in var s: Float = 0; for k in (i * hop)..<(i * hop + hop) { s += x[k] * x[k] }; return (s / Float(hop)).squareRoot() }
    let floor = e.sorted()[n / 10], whole = Double(x.count) / rate, raw = out
    for i in out.indices {
        let a = max(0, min(n - 1, Int(raw[i].start * 100))), b = max(a + 1, min(n, Int((raw[i].end * 100).rounded(.up))))
        let peak = e[a..<b].max() ?? 0, line = max(peak * 0.05, min(peak * 0.3, floor * 2))
        // 隣のセリフとの真ん中より先へは広げない
        let low = i == 0 ? 0 : Int((raw[i - 1].end + raw[i].start) * 50), high = i + 1 == raw.count ? n : Int((raw[i].end + raw[i + 1].start) * 50)
        func loud(_ k: Int) -> Bool { k >= 0 && k < n && e[k] > line }
        var s = a, t = b
        // 声が続いていれば外へ、静かなら内へ。短い途切れ（っ など）は声の続きとみなす
        if (0..<4).contains(where: { loud(a + $0) }) { while s > max(low, a - 30), (1...6).contains(where: { loud(s - $0) }) { s -= 1 } }
        else { while s < min(b - 5, a + 50), !loud(s) { s += 1 } }
        if (1...4).contains(where: { loud(b - $0) }) { while t < min(high, b + 50), (0..<6).contains(where: { loud(t + $0) }) { t += 1 } }
        else { while t > max(s + 5, b - 50), !loud(t - 1) { t -= 1 } }
        out[i].start = max(0, Double(max(low, s - 3)) / 100); out[i].end = min(whole, Double(min(high, t + 5)) / 100)
    }
    return out.filter { $0.end - $0.start >= 0.08 }
}
