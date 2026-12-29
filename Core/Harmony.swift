import Foundation

struct MusicKey: Hashable {
    var root: Int               // 0=C
    var minor: Bool
    var label: String { ["C", "C#", "D", "E♭", "E", "F", "F#", "G", "A♭", "A", "B♭", "B"][root] + (minor ? "マイナー" : "メジャー") }
    static let all = (0..<24).map { MusicKey(root: $0 % 12, minor: $0 >= 12) }
    var scale: [Int] { (minor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11]).map { ($0 + root) % 12 } }

    /// 音の長さの合計から調を推定する（Krumhansl-Schmuckler法）
    static func detect(_ notes: [(pitch: Int, weight: Double)]) -> MusicKey? {
        var h = [Double](repeating: 0, count: 12)
        for n in notes { h[((n.pitch % 12) + 12) % 12] += n.weight }
        guard h.filter({ $0 > 0 }).count >= 3 else { return nil }
        let major = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88], minor = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        func fit(_ k: MusicKey) -> Double {
            let p = k.minor ? minor : major, mp = p.reduce(0, +) / 12, mh = h.reduce(0, +) / 12
            var a = 0.0, b = 0.0, c = 0.0
            for i in 0..<12 { let x = h[(i + k.root) % 12] - mh, y = p[i] - mp; a += x * y; b += x * x; c += y * y }
            return a / (b * c).squareRoot()
        }
        return all.max { fit($0) < fit($1) }
    }

    /// 音階の上でsteps段ずらしたときの半音数
    func shift(_ pitch: Int, _ steps: Int) -> Int {
        let s = scale.sorted(), pc = ((pitch % 12) + 12) % 12
        if abs(steps) == 7 { return steps > 0 ? 12 : -12 }
        if let i = s.firstIndex(of: pc) {
            let j = i + steps, w = Int((Double(j) / 7).rounded(.down))
            return s[j - w * 7] + 12 * w - pc
        }
        // 音階にない音は、いちばん近い自然な幅のうち、行き先が音階に入るものを選ぶ
        let up = steps > 0 ? 1 : -1, wide = [2: [3, 4], 4: [7, 6], 5: [8, 9]][abs(steps)] ?? [abs(steps)]
        let hit = wide.first { s.contains((((pc + up * $0) % 12) + 12) % 12) } ?? wide[0]
        return up * hit
    }
}

struct HarmonyPlan {
    enum Part: Int, CaseIterable, Identifiable {
        case third = 2, lowThird = -2, sixth = 5, lowSixth = -5, fifth = 4, octave = 7, lowOctave = -7
        var id: Int { rawValue }
        var label: String { [2: "3度上", -2: "3度下", 5: "6度上", -5: "6度下", 4: "5度上", 7: "1オクターブ上", -7: "1オクターブ下"][rawValue]! }
    }
    var parts: [Part] = [.third, .lowThird]
    var key: MusicKey?          // nilなら自動
    var chords = true           // 伴奏の和音とぶつかる音を避ける
    var volume = -8.0           // 元のトラックとの差（dB）
    var spread = 40.0           // 左右への振り分け（%）
}

extension Project {
    /// アイテムが実際に鳴らしている音の高さ。素材の音程が分からないときはnil
    func sounding(_ i: Item) -> Double? {
        guard let c = clips.first(where: { $0.id == i.take.clip }) else { return nil }
        return c.root + i.take.pitch + (i.take.method == .tape || !i.take.keepPitch ? 12 * log2(Swift.max(0.01, i.take.rate)) : 0)
    }
    /// 曲の調。MIDIがあればMIDIから、なければ音声の音程から推定する
    func guessKey() -> MusicKey? {
        var written: [(pitch: Int, weight: Double)] = [], heard = written
        for t in tracks {
            if t.mode == .tune || t.mode == .speed { for n in t.notes { written.append((n.pitch + t.transpose, n.length)) } }
            if t.mode == .items { for i in t.items { if let h = sounding(i) { heard.append((Int(h.rounded()), i.length)) } } }
        }
        return MusicKey.detect(written) ?? MusicKey.detect(heard)
    }

    func harmonies(_ t: Track, _ plan: HarmonyPlan) -> [Track] {
        guard let key = plan.key ?? guessKey(), t.mode != .song, t.mode != .oneShot else { return [] }
        // 同じ時刻に鳴る伴奏の音（自分自身とドラムは除く）
        var backing: [(from: Double, to: Double, pc: Int)] = []
        if plan.chords {
            for b in tracks where b.id != t.id && (b.mode == .tune || b.mode == .speed) {
                for n in b.notes { backing.append((n.beat, n.beat + n.length, (((n.pitch + b.transpose) % 12) + 12) % 12)) }
            }
            backing.sort { $0.from < $1.from }
        }
        func chord(_ beat: Double, _ length: Double) -> Set<Int> {
            var held = [Double](repeating: 0, count: 12)
            for b in backing {
                if b.from >= beat + length { break }
                held[b.pc] += Swift.max(0, min(b.to, beat + length) - Swift.max(b.from, beat))
            }
            return Set(held.indices.filter { held[$0] >= length * 0.5 })
        }
        func move(_ pitch: Int, _ part: HarmonyPlan.Part, _ beat: Double, _ length: Double) -> Int {
            let d = key.shift(pitch, part.rawValue)
            guard plan.chords, abs(part.rawValue) != 7 else { return d }
            let c = chord(beat, length)
            func pc(_ d: Int) -> Int { (((pitch + d) % 12) + 12) % 12 }
            // 和音と言えるだけの音が鳴っていて、半音でぶつかるときだけ動かす
            guard c.count >= 3, !c.contains(pc(d)), c.contains(where: { let g = abs($0 - pc(d)); return g == 1 || g == 11 }) else { return d }
            let near = [d - 1, d + 1, d - 2, d + 2].filter { abs($0) >= 3 && $0.signum() == d.signum() && c.contains(pc($0)) }
            return near.first { key.scale.contains(pc($0)) } ?? near.first ?? d
        }
        return plan.parts.enumerated().map { n, part in
            var h = t
            h.id = UUID(); h.name = "\(t.name) \(part.label)"; h.solo = false; h.sends = []; h.voiceOf = nil
            h.volume = Swift.max(-48, t.volume + plan.volume)
            let side = plan.parts.count == 1 ? 0 : (n % 2 == 0 ? -1.0 : 1.0) * plan.spread / 100
            h.pan = Swift.max(-1, min(1, t.pan + side))
            for k in h.notes.indices {
                let a = h.notes[k]
                h.notes[k].id = UUID()
                h.notes[k].pitch = Swift.max(0, min(127, a.pitch + move(a.pitch + t.transpose, part, a.beat, a.length)))
            }
            for k in h.items.indices {
                let a = h.items[k]
                h.items[k].id = UUID()
                // 音程の分からない素材は、いちばんよく使う幅で動かす
                let plain: [Int: Int] = [2: 4, -2: -3, 5: 9, -5: -8, 4: 7, 7: 12, -7: -12]
                var d = Double(plain[part.rawValue]!)
                if let h = sounding(a) { d = Double(move(Int(h.rounded()), part, a.beat, a.length)) }
                for j in h.items[k].takes.indices {
                    h.items[k].takes[j].id = UUID()
                    h.items[k].takes[j].pitch = Swift.max(-60, min(60, h.items[k].takes[j].pitch + d))
                    if h.items[k].takes[j].method == .music { h.items[k].takes[j].keepFormant = true }
                }
            }
            return h
        }
    }
}

extension VoiceEdit {
    /// 歌っている声の1音ごとに、音階に合わせてずらす。ビブラートやしゃくりは残る
    mutating func harmonize(_ f0: [Double], key: MusicKey, steps: Int) {
        let now = current(f0)
        var move = [Double?](repeating: nil, count: now.count), last: Int?
        for k in now.indices where now[k] > 0 {
            // 前後75msの中央値を、今歌っている音とみなす
            let near = now[max(0, k - 15)...min(now.count - 1, k + 15)].filter { $0 > 0 }.sorted(), m = near[near.count / 2]
            // 音の境目で行き来しないよう、前の音から十分離れたときだけ切り替える
            if last == nil || abs(m - Double(last!)) > 0.65 { last = Int(m.rounded()) }
            move[k] = Double(key.shift(last!, steps))
        }
        for k in now.indices where now[k] > 0 && k < pitch.count {
            let w = move[max(0, k - 3)...min(move.count - 1, k + 3)].compactMap { $0 }
            pitch[k] = Float(now[k] + w.reduce(0, +) / Double(w.count))
        }
    }
}
