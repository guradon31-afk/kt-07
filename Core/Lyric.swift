import Foundation

/// 歌詞を1音ずつに分けたもの。「ー」は前の音を伸ばす、「っ」は詰まる、「・」は休み
enum Lyric {
    static let hold = "ー", stop = "っ", rest = "・"
    static func split(_ text: String) -> [String] {
        var out: [String] = [], part = ""
        func flush() { out += Mora.split(part).map(\.kana); part = "" }
        for c in text {
            if "ー〜～－".contains(c) { flush(); out.append(hold) } else if "・_＿".contains(c) { flush(); out.append(rest) } else { part.append(c) }
        }
        flush(); return out
    }
    /// 同じ音に読むもの
    static func sound(_ kana: String) -> String { ["を": "お", "ぢ": "じ", "づ": "ず", "ゐ": "い", "ゑ": "え"][kana] ?? kana }
    static func vowel(_ kana: String) -> String? { Mora.split(kana).last.flatMap { Mora.vowels[$0.vowel] } }

    /// 代わりに使うときの遠さ。nilなら代わりにならない
    static func distance(_ want: String, _ have: String) -> Int? {
        if sound(want) == sound(have) { return 0 }
        guard let a = Mora.split(want).last, let b = Mora.split(have).last, !a.vowel.isEmpty, a.vowel == b.vowel, a.vowel != "n" else { return nil }
        let groups: [Set<String>] = [["k", "g"], ["s", "sh", "z", "ts", "ch"], ["t", "d", "ch", "ts"], ["h", "b", "p"], ["m", "n", "b"], ["r", "d"], ["", "y", "w"]]
        if a.head == b.head || groups.contains(where: { $0.contains(a.head) && $0.contains(b.head) }) { return 1 }
        return b.head.isEmpty ? 2 : 3
    }
}

/// 切り出した声の強さを測ったもの
struct Vocal: Codable, Hashable {
    var loud = -90.0            // 母音の大きさ（dB）
    var clear = 0.0             // 声の高さがはっきりしている割合
    var seconds = 0.0           // はっきり鳴っている長さ
}
func weighVoice(_ x: [Float], vowel: Double) -> Vocal {
    let a = max(0, min(x.count, Int(vowel * sampleRate))), body = x.count - a >= 960 ? Array(x[a...]) : x
    guard body.count >= 480 else { return Vocal() }
    var levels: [Double] = []
    for s in stride(from: 0, to: body.count - 479, by: 480) { var e = 0.0; for i in s..<(s + 480) { e += Double(body[i] * body[i]) }; levels.append(10 * log10(e / 480 + 1e-12)) }
    let f = detectPitch(body).f0, on = f.filter { $0 > 0 }.count
    return Vocal(loud: levels.sorted()[levels.count * 7 / 10], clear: Double(on) / Double(max(1, f.count)), seconds: Double(on * PitchTrack.hop) / sampleRate)
}

/// 歌詞から並べたアイテムの控え
struct Sung: Codable, Hashable {
    var kana: String
    var pitch: Double           // 目標の音程
    var note: UUID?             // もとの音符と、その中の何番目か
    var part = 0
    var hold = false            // 「ー」。母音の途中から鳴らす
    var hand = false            // 手で選び直した
    var weak = false            // 弱い、代用、または音がない
    var span: Double?           // 並べたときの、もとの文字の長さ（秒）
}
struct SingOptions: Equatable {
    var folder: String?         // 使う素材のフォルダ。nilなら全部
    var rotate = false          // 強い順に使い回す
    var early = true            // 子音を拍より前に出し、母音を拍に合わせる
    var level = true            // 大きさをそろえる
    var substitute = true       // ない音は近い音で代用する
}

extension Clip {
    /// 名前が「か」「か2」のような1文字の素材なら、その文字
    var kana: String? {
        var s = name.trimmingCharacters(in: .whitespaces)
        while let c = s.last, c.isNumber || c == " " { s.removeLast() }
        guard !s.isEmpty, s.count <= 2, let m = Mora.split(s).first, m.kana.count == s.count, m.head != "q" else { return nil }
        return m.kana
    }
}

extension Track {
    /// 歌詞を付ける音符を時刻の順に。同時に鳴るものは、歌詞のある音、なければ一番高い音だけ。only を渡すとその中から選ぶ
    func melody(_ only: Set<UUID>? = nil) -> [Int] {
        var out: [Int] = [], head = -Double.infinity
        for i in notes.indices.filter({ only?.contains(notes[$0].id) ?? true }).sorted(by: { notes[$0].beat < notes[$1].beat }) {
            if notes[i].beat - head > 0.01 { out.append(i); head = notes[i].beat; continue }
            let was = notes[out[out.count - 1]], now = notes[i]
            if (now.lyric != nil ? 1 : 0, now.pitch) > (was.lyric != nil ? 1 : 0, was.pitch) { out[out.count - 1] = i }
        }
        return out
    }
    var melody: [Int] { melody() }
    /// 歌詞を頭から1音ずつ割り当てる。only を渡すと、その音符だけを書き換える。余った文字の数を返す（負なら音符が余った）
    @discardableResult
    mutating func setLyrics(_ text: String, stopTakesNote: Bool = false, only: Set<UUID>? = nil) -> Int {
        var cells: [String] = []
        for k in Lyric.split(text) { if k == Lyric.stop, !stopTakesNote, let l = cells.last, l != Lyric.rest { cells[cells.count - 1] = l + k } else { cells.append(k) } }
        for i in notes.indices where only?.contains(notes[i].id) ?? true { notes[i].lyric = nil }
        let m = melody(only)
        for (i, c) in zip(m, cells) {
            // 同時に鳴る別の音に付いていた歌詞は外す
            for k in notes.indices where k != i && abs(notes[k].beat - notes[i].beat) <= 0.01 { notes[k].lyric = nil }
            notes[i].lyric = c
        }
        return cells.count - m.count
    }
    /// n 番目の音符から後ろの歌詞を、1つ後ろへずらす（または前へ詰める）
    mutating func shiftLyrics(_ n: Int, later: Bool) {
        let m = melody; guard m.indices.contains(n) else { return }
        var l = m.map { notes[$0].lyric }
        if later { l.insert(nil, at: n); l.removeLast() } else { l.remove(at: n); l.append(nil) }
        for (i, v) in zip(m, l) { notes[i].lyric = v }
    }
    /// 今の歌詞。間の空いた音符は「・」にして、入れ直しても位置がずれないようにする
    func lyrics(_ only: Set<UUID>? = nil) -> String {
        var l = melody(only).map { notes[$0].lyric }
        while let x = l.last, x == nil { l.removeLast() }
        return l.map { $0 ?? Lyric.rest }.joined()
    }
}

extension Project {
    /// 素材ごとの強さ（0〜100）。大きさは、一番大きい声と比べて決める
    func strengths() -> [UUID: Double] {
        let all = clips.compactMap { c in c.vocal.map { (c.id, $0) } }, louds = all.map(\.1.loud).sorted()
        guard !louds.isEmpty else { return [:] }
        let top = louds[(louds.count - 1) * 9 / 10]
        var out: [UUID: Double] = [:]
        for (id, v) in all {
            let l: Double = Swift.max(0, min(1, 1 + (v.loud - top) / 25)), s: Double = min(1, v.seconds / 0.12)
            out[id] = 55 * l + 30 * min(1, v.clear) + 15 * s
        }
        return out
    }
    static let weakLine = 45.0
    struct Candidate: Identifiable { var clip: Clip; var strength: Double; var far: Int; var id: UUID { clip.id } }
    /// その文字に使える素材。同じ文字の強いものから、次に近い音
    func candidates(_ kana: String, _ power: [UUID: Double]? = nil, folder: String? = nil) -> [Candidate] {
        let power = power ?? strengths()
        return clips.filter { folder == nil || $0.folder == folder }.compactMap { c in c.kana.flatMap { Lyric.distance(kana, $0) }.map { Candidate(clip: c, strength: power[c.id] ?? 0, far: $0) } }
            .sorted { ($0.far, -$0.strength) < ($1.far, -$1.strength) }
    }

    /// 1音ぶんのアイテム。s〜e は母音を鳴らす時間（秒）
    func sing(_ g: Sung, _ clip: Clip?, _ s: Double, _ e: Double, room: Double, early: Bool, level: Bool) -> Item {
        var start = Swift.max(0, s)
        var t = Take(name: g.kana, clip: clip?.id, method: .speech, flatten: true), lead = 0.0
        if let c = clip {
            let len = c.end - c.start, soft = Swift.max(0, min(len * 0.8, c.vowel - c.start))
            if g.hold { t.offset = soft + (len - soft) * 0.25 }
            else if early { lead = Swift.max(0, min(soft, 0.15, room, start)); t.offset = soft - lead }
            start -= lead
            let have = len - t.offset, need = Swift.max(0.02, e - start)
            if need > have { t.rate = Swift.max(0.05, have / need) }
            t.pitch = g.pitch - c.root
            if level, let v = c.vocal { t.volume = Swift.max(-12, min(15, -20 - v.loud)) }
        }
        let b = beat(start)
        var i = Item(beat: b, length: Swift.max(0.001, beat(Swift.max(start + 0.02, e)) - b), takes: [t], fadeIn: Fade(length: 0.004), fadeOut: Fade(length: 0.02))
        i.snapOffset = lead; i.sung = g
        return i
    }

    /// 歌詞の付いた音符から、声を並べたトラックを作る。old を渡すと、手で選んだ音と設定を引き継ぐ
    func singing(_ t: Track, _ o: SingOptions, old: Track? = nil) -> (track: Track, missing: [String]) {
        struct Cell { var g: Sung; var s: Double; var e: Double; var volume: Double; var tail = false }
        var cells: [Cell] = []
        let m = t.melody
        for (n, i) in m.enumerated() {
            let a = t.notes[i], words = Lyric.split(a.lyric ?? "")
            guard !words.isEmpty else { continue }
            let s = seconds(a.beat); var e = seconds(a.beat + a.length)
            if n + 1 < m.count { e = min(e, seconds(t.notes[m[n + 1]].beat)) }
            // 1つの音符に何文字かあれば等分する。「っ」は短め
            func weight(_ w: String) -> Double { w == Lyric.stop ? 0.4 : 1 }
            let unit = (e - s) / words.reduce(0) { $0 + weight($1) }; var at = s
            for (k, w) in words.enumerated() {
                let end = at + unit * weight(w), pitch = Double(a.pitch + t.transpose), v = 20 * log10(Swift.max(0.01, a.velocity))
                defer { at = end }
                if w == Lyric.stop || w == Lyric.rest { continue }
                if w == Lyric.hold {
                    guard let l = cells.last, let vowel = Lyric.vowel(l.g.kana) else { continue }
                    if l.g.pitch == pitch, at - l.e < 0.05 { cells[cells.count - 1].e = end }
                    else { cells.append(Cell(g: Sung(kana: vowel, pitch: pitch, note: a.id, part: k, hold: true), s: at, e: end, volume: v)) }
                } else { cells.append(Cell(g: Sung(kana: w, pitch: pitch, note: a.id, part: k), s: at, e: end, volume: v)) }
            }
        }
        let power = strengths(); var used: [String: Int] = [:], missing: [String] = [], items: [Item] = [], known: [String: [Candidate]] = [:], last: Clip?
        for c in cells {
            var g = c.g; g.span = c.e - c.s
            let was = old?.items.first { $0.sung?.note == g.note && $0.sung?.part == g.part && $0.sung?.kana == g.kana && $0.sung?.hold == g.hold }
            var pick: Clip?
            // 声を手で加工した音は、高さと長さが同じならそのまま使う
            if let w = was, w.keep != nil, abs((w.sung?.pitch ?? 0) - g.pitch) < 0.01, abs((w.sung?.span ?? seconds(w.beat + w.length) - seconds(w.beat) - w.snapOffset) - (c.e - c.s)) < 0.03 {
                var i = w; i.beat = beat(Swift.max(0, c.s - w.snapOffset)); i.length = beat(seconds(i.beat) + seconds(w.beat + w.length) - seconds(w.beat)) - i.beat
                if !g.hold { last = clips.first { $0.id == w.keep!.before.clip } }
                if let p = items.indices.last, seconds(items[p].beat + items[p].length) > seconds(i.beat) + 0.015 { items[p].length = Swift.max(0.001, beat(seconds(i.beat) + 0.015) - items[p].beat) }
                i.sung?.span = g.span; items.append(i); continue
            }
            let list = known[g.kana] ?? candidates(g.kana, power, folder: o.folder); known[g.kana] = list
            if let w = was, w.sung?.hand == true, let k = clips.first(where: { $0.id == (w.keep?.before ?? w.take).clip }) { pick = k; g.hand = true; g.weak = false }
            else if g.hold, let l = last { pick = l; g.weak = (power[l.id] ?? 0) < Self.weakLine }
            else {
                let same = list.filter { $0.far == 0 }
                if let b = same.first {
                    let good = o.rotate ? same.filter { $0.strength >= b.strength - 25 } : [b], n = used[g.kana, default: 0]
                    used[g.kana] = n + 1; let x = good[n % good.count]; pick = x.clip; g.weak = x.strength < Self.weakLine
                } else {
                    if !missing.contains(g.kana) { missing.append(g.kana) }
                    g.weak = true; if o.substitute { pick = list.first?.clip }
                }
            }
            if !g.hold { last = pick }
            let room = items.last.map { (c.s - seconds($0.beat) - $0.snapOffset) / 2 } ?? 1
            var i = sing(g, pick, c.s, c.e, room: room, early: o.early, level: o.level)
            i.volume = c.volume
            if let w = was, g.hand { i.volume = w.volume; i.fx = w.fx; i.mute = w.mute }
            // 前の音は、次の子音が始まる所までにする
            if let p = items.indices.last, seconds(items[p].beat + items[p].length) > seconds(i.beat) + 0.015 { items[p].length = Swift.max(0.001, beat(seconds(i.beat) + 0.015) - items[p].beat) }
            items.append(i)
        }
        var out = old ?? Track(name: "\(t.name)の歌", mode: .items)
        out.items = items; out.voiceOf = t.id
        return (out, missing)
    }

    /// 並べた音を別の素材に替える。母音の位置・終わり・音程は変えない
    func swapped(_ i: Item, to c: Clip, by hand: Bool = true, power: [UUID: Double]? = nil) -> Item {
        guard var g = i.sung else { return i }
        let old = clips.first { $0.id == i.take.clip }, s = seconds(i.beat) + i.snapOffset, e = seconds(i.beat + i.length)
        if let o = old { g.pitch = i.take.pitch + o.root }
        let plain = old.map { $0.vowel - $0.start > 0.012 && i.snapOffset == 0 } ?? false          // 子音を前に出さない設定で並べたもの
        if hand { g.hand = true; g.weak = false } else { g.weak = ((power ?? strengths())[c.id] ?? 0) < Self.weakLine || Lyric.distance(g.kana, c.kana ?? "") != 0 }
        var n = sing(g, c, s, e, room: Swift.max(i.snapOffset, 0.08), early: !plain, level: old == nil || i.take.volume != 0)
        n.id = i.id; n.volume = i.volume; n.fx = i.fx; n.mute = i.mute; n.lock = i.lock; n.fadeIn = i.fadeIn; n.fadeOut = i.fadeOut; n.overlap = i.overlap; n.timebase = i.timebase
        n.take.formant = i.take.formant; n.take.pan = i.take.pan
        return n
    }
    /// 素材を直したとき、歌詞で並べた音も新しい切り出しに合わせ直す
    mutating func replaceClip(_ c: Clip) {
        guard let k = clips.firstIndex(where: { $0.id == c.id }) else { clips.append(c); return }
        var next = self; next.clips[k] = c
        for t in tracks.indices { for i in tracks[t].items.indices where tracks[t].items[i].sung != nil && tracks[t].items[i].take.clip == c.id {
            let g = tracks[t].items[i].sung!, old = tracks[t].items[i], root = clips[k].root
            var n = old; n.take.pitch += root - c.root           // 目標の音程を保つ
            n = next.swapped(n, to: c, by: false); n.sung?.hand = g.hand; n.sung?.weak = g.weak; next.tracks[t].items[i] = n
        } }
        self = next
    }
}
