import Foundation

/// 曲の拍の並び。秒と拍を行き来する
struct BeatGrid: Equatable, Codable {
    var beats: [Double]          // 拍の時刻（秒）。抜けや重なりは直してある
    var perBar = 4
    var phase = 0                // 小節頭になる最初の拍の番号
    var steady = true            // テンポが一定とみなせるか
    var bpm = 120.0
    var origin = 0.0             // 一定テンポのときの0拍目の時刻
    var delay = 0.0              // 聞き取った音が拍より遅れている分（秒）
    var division = 4             // 音符の細かさ（1拍の分割数）

    init?(beat: [Float], down: [Float], seconds: Double) {
        let b = BeatGrid.peaks(beat).map { $0 / 50 }
        guard !b.isEmpty else { return nil }
        let d = Set(BeatGrid.peaks(down).map { v in b.min { abs($0 - v / 50) < abs($1 - v / 50) }! }).sorted()
        self.init(beats: b, downs: d, seconds: seconds)
    }
    init?(beats raw: [Double], downs: [Double], seconds: Double) {
        beats = BeatGrid.tidy(raw)
        guard beats.count >= 8 else { return nil }
        let spots = downs.map { d in beats.indices.min { abs(beats[$0] - d) < abs(beats[$1] - d) }! }
        perBar = BeatGrid.meter(spots)
        // 1か所の間違いに引っ張られないよう、多数決で小節頭を決める
        var votes = [Int](repeating: 0, count: perBar)
        for s in spots { votes[s % perBar] += 1 }
        phase = votes.indices.max { (votes[$0], -$0) < (votes[$1], -$1) }!
        fit(seconds)
    }
    /// 手で決めた一定テンポ
    init(bpm: Double, first: Double, perBar: Int, seconds: Double) {
        let b = max(20, min(400, bpm)), step = 60 / b
        self.bpm = b; self.perBar = max(1, perBar); origin = first
        beats = (0..<max(2, Int(seconds / step) + 2)).map { first + Double($0) * step }
    }

    /// プロジェクトの拍をそのまま使う。t=0 はタイムラインの start 秒
    init(_ p: Project, start: Double, seconds: Double) {
        let a = Int(p.beat(max(0, start)).rounded(.down)), b = max(a + 2, Int(p.beat(max(0, start) + seconds).rounded(.up)) + 1)
        beats = (a...b).map { p.seconds(Double($0)) - start }
        steady = p.tempo.count == 1; bpm = p.tempo.last { $0.beat <= Double(a) }?.bpm ?? p.tempo[0].bpm
        perBar = max(1, p.meter.first?.num ?? 4); origin = beats[0]
    }

    private static func peaks(_ x: [Float]) -> [Double] {
        var out: [Double] = [], c = 0.0, last = -10.0
        for i in x.indices where x[i] > 0 && x[max(0, i - 3)...min(x.count - 1, i + 3)].allSatisfy({ $0 <= x[i] }) {
            if Double(i) - last <= 1 { c += 1; last += (Double(i) - last) / c; out[out.count - 1] = last } else { last = Double(i); c = 1; out.append(last) }
        }
        return out
    }
    /// 抜けた拍を足し、余計な拍を除く
    private static func tidy(_ b: [Double]) -> [Double] {
        guard b.count >= 3 else { return b }
        let gaps = zip(b.dropFirst(), b).map { $0 - $1 }.sorted()
        let mid = gaps.count % 2 == 1 ? gaps[gaps.count / 2] : (gaps[gaps.count / 2] + gaps[gaps.count / 2 - 1]) / 2
        guard mid > 0 else { return b }
        var out = [b[0]]
        for v in b.dropFirst() {
            let from = out.last!, apart = (v - from) / mid
            if apart < 0.7 { continue }
            let n = max(1, Int(apart.rounded()))
            for i in 1..<max(2, n) where i < n { out.append(from + (v - from) * Double(i) / Double(n)) }
            out.append(v)
        }
        return out
    }
    private static func meter(_ spots: [Int]) -> Int {
        var tally: [Int: Int] = [:]
        for (a, b) in zip(spots.dropFirst(), spots) where a - b >= 2 { tally[a - b, default: 0] += 1 }
        guard let best = tally.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) }) else { return 4 }
        if best.key == 2 || best.key == 8 || best.key > 12 { return 4 }
        return Double(best.value) >= 0.6 * Double(tally.values.reduce(0, +)) ? best.key : 4
    }
    /// 全部の拍に1本の直線を当てて、テンポを細かい桁まで出す
    private mutating func fit(_ seconds: Double) {
        let n = Double(beats.count), mx = (n - 1) / 2, my = beats.reduce(0, +) / n
        var xy = 0.0, xx = 0.0
        for (i, b) in beats.enumerated() { let d = Double(i) - mx; xy += d * (b - my); xx += d * d }
        var step = xy / xx
        let off = my - step * mx
        let err = sqrt(beats.enumerated().reduce(0) { $0 + pow($1.element - off - step * Double($1.offset), 2) } / n)
        steady = err <= 0.05 * step
        let round = (60 / step).rounded()
        // 最後まで流しても15ms以内のずれなら、きりのいいテンポとみなす
        if steady, round > 0, abs(60 / round - step) * n < 0.015 { step = 60 / round }
        bpm = 60 / step; origin = my - step * mx
    }

    /// 拍の番号（小数）。最初の小節線より前は、足りない分だけ小節を足して0以上にする
    private func index(_ t: Double) -> Double {
        if steady { return (t - origin) * bpm / 60 }
        let a = anchors
        var i = a.count - 2
        while i > 0, t < a[i].1 { i -= 1 }
        return a[i].0 + (t - a[i].1) * (a[i + 1].0 - a[i].0) / (a[i + 1].1 - a[i].1)
    }
    /// 揺れる曲は、小節ごとの区切りをつないでテンポの変化にする
    private var anchors: [(Double, Double)] {
        var k = Array(stride(from: phase, to: beats.count, by: perBar))
        if k.count < 2 { k = [0, beats.count - 1] }
        return k.map { (Double($0), beats[$0]) }
    }
    private var lead: Double {
        let bar = Double(perBar), p = Double(phase)
        return ((p - index(0) - 1e-6) / bar).rounded(.up) * bar - p
    }
    func position(_ t: Double) -> Double { index(t) + lead }

    var tempo: [TempoEvent] {
        if steady { return [TempoEvent(beat: 0, bpm: bpm)] }
        let a = anchors, l = lead
        return a.indices.dropLast().map { i in
            TempoEvent(beat: i == 0 ? 0 : a[i].0 + l, bpm: max(20, min(400, (a[i + 1].0 - a[i].0) * 60 / (a[i + 1].1 - a[i].1))))
        }
    }

    /// 倍のテンポで数え直す
    mutating func double() {
        var b: [Double] = []
        for i in beats.indices { b.append(beats[i]); if i + 1 < beats.count { b.append((beats[i] + beats[i + 1]) / 2) } }
        beats = b; phase = phase * 2 % perBar; bpm *= 2
    }
    mutating func halve() {
        guard beats.count >= 6 else { return }
        let odd = phase % 2
        beats = stride(from: odd, to: beats.count, by: 2).map { beats[$0] }
        origin += Double(odd) * 60 / bpm; bpm /= 2; phase = (phase - odd) / 2 % perBar
    }
    mutating func nudge(_ n: Int) { phase = ((phase + n) % perBar + perBar) % perBar }

    /// 音の出だしが拍のどこに集まるかを調べ、全体の遅れと細かさを決める。拍と合っていれば true
    @discardableResult
    mutating func measure(_ notes: [Heard]) -> Bool {
        let at = Set(notes.map { ($0.start * 1000).rounded() }).map { $0 / 1000 }.filter { $0 >= beats[0] && $0 <= beats.last! }
        delay = 0; division = 4
        guard at.count >= 40 else { return false }
        let period = 60 / bpm
        var best = (0.0, 0.0, 0)
        for s in [1, 2, 3, 4, 6, 8, 12, 16] where period / Double(2 * s) >= 0.04 {
            var x = 0.0, y = 0.0
            for t in at { let a = 2 * Double.pi * index(t) * Double(s); x += cos(a); y += sin(a) }
            let r = sqrt(x * x + y * y) / Double(at.count)
            if r > best.0 { best = (r, atan2(y, x) / (2 * .pi * Double(s)) * period, s) }
        }
        guard best.0 >= 0.5 else { return false }
        if abs(best.1) <= 0.04 { delay = best.1 }
        division = [1: 4, 2: 4, 3: 6, 4: 4, 6: 6, 8: 8, 12: 12, 16: 8][best.2] ?? 4
        return true
    }
}

/// ドラムの音番号を、素材を割り当てやすい種類にまとめる
func drumKind(_ p: Int) -> String {
    switch p {
    case 35, 36: return "キック"
    case 37, 38, 40: return "スネア"
    case 39: return "クラップ"
    case 42, 44: return "ハイハット（閉）"
    case 46: return "ハイハット（開）"
    case 41, 43, 45, 47, 48, 50: return "タム"
    case 49, 52, 55, 57: return "クラッシュ"
    case 51, 53, 59: return "ライド"
    default: return "その他の打楽器"
    }
}

/// 聞き取った音を、楽器ごとの音符にする。snap は1拍の分割数（0ならずれを残す）
func score(_ heard: [Heard], _ g: BeatGrid, snap: Int, splitDrums: Bool) -> MidiSong {
    score(heard, delay: g.delay, snap: snap, splitDrums: splitDrums, tempo: g.tempo, meter: [MeterEvent(beat: 0, num: g.perBar, den: 4)]) { g.position($0) }
}
/// at は、曲の中の秒から拍を求める式
func score(_ heard: [Heard], delay: Double, snap: Int, splitDrums: Bool, tempo: [TempoEvent], meter: [MeterEvent], at: (Double) -> Double) -> MidiSong {
    var groups: [String: MidiPart] = [:]
    for h in heard {
        let drum = h.program == 128
        let name = drum ? (splitDrums ? drumKind(h.pitch) : "ドラム") : Voicing.name(h.program)
        var a = max(0, at(h.start - delay)), b = drum ? a + 0.25 : max(a, at(h.end - delay))
        if snap > 0 {
            let s = Double(snap); a = (a * s).rounded() / s; b = max(a + 1 / s, (b * s).rounded() / s)
        } else { b = max(b, a + 0.05) }
        groups[name, default: MidiPart(name: name, channel: drum ? 9 : 0, notes: [])].notes.append(Note(beat: a, length: b - a, pitch: h.pitch))
    }
    let parts = groups.values.map { p -> MidiPart in
        var p = p, last: [Int: Int] = [:], out: [Note] = []
        for n in p.notes.sorted(by: { ($0.beat, $0.pitch, -$0.length) < ($1.beat, $1.pitch, -$1.length) }) {
            if let i = last[n.pitch] {
                if n.beat - out[i].beat < 1e-6 { continue }             // 寄せた結果、同じ所に重なった音は1つにする
                out[i].length = min(out[i].length, n.beat - out[i].beat)
            }
            last[n.pitch] = out.count; out.append(n)
        }
        p.notes = out
        return p
    }
    return MidiSong(parts: parts.sorted { (($0.isDrum ? 1 : 0), -$0.notes.count, $0.name) < (($1.isDrum ? 1 : 0), -$1.notes.count, $1.name) },
                    tempo: tempo, meter: meter)
}
