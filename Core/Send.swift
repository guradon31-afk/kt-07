import Foundation

/// 別のトラックへ送るもの
struct Send: Codable, Equatable, Identifiable {
    var id = UUID()
    var to: UUID
    var midi = false            // 音符
    var transpose = 0           // 音符を送るときの移調
    var audio = false           // 音
    var volume = 0.0, pan = 0.0
    var pre = false             // フェーダーの前から送る
    var mute = false
}
/// トラックが受け取るもの
struct Feed {
    var notes: [SentNote] = []
    var sounds: [(bank: Bank, l: Float, r: Float)] = []
}

/// 受け取った音を混ぜてから効果をかける
func finish(_ stem: Stem, _ t: Track, _ feed: Feed) -> Stem {
    var s = stem
    let n = max(s.l.count, feed.sounds.map { $0.bank.count }.max() ?? 0)
    if !feed.sounds.isEmpty, n > 0 {
        let more = [Float](repeating: 0, count: n - s.l.count)
        s.l += more
        if s.r != nil { s.r! += more } else if feed.sounds.contains(where: { $0.bank.channels == 2 || $0.l != $0.r }) { s.r = s.l }
        var spare = s.r ?? [Float](repeating: 0, count: n)
        s.l.withUnsafeMutableBufferPointer { l in spare.withUnsafeMutableBufferPointer { r in
            for f in feed.sounds { _ = f.bank.mix(l.baseAddress!, r.baseAddress!, at: 0, frames: n, f.l, f.r) }
        } }
        if s.r != nil { s.r = spare }
    }
    t.fx.apply(&s.l, &s.r, feed.notes)
    return s
}

extension Track {
    var sings: Bool { mode != .items && mode != .song }
    /// 音の高さに意味があるか
    var melodic: Bool { mode == .tune || mode == .speed || (mode == .synth && synth.tone != .drums) }
}

extension Project {
    private func reach(_ from: Set<UUID>, back: Bool) -> Set<UUID> {
        var seen = from, todo = Array(from)
        while let x = todo.popLast() {
            for t in tracks { for s in t.sends where s.audio && !s.mute {
                let a = back ? s.to : t.id, b = back ? t.id : s.to
                if a == x, seen.insert(b).inserted { todo.append(b) }
            } }
        }
        return seen
    }
    /// from から to へ音を送っても、輪にならないか
    func canSend(_ from: UUID, _ to: UUID) -> Bool {
        if from == to { return false }
        var seen: Set<UUID> = [to], todo = [to]
        while let x = todo.popLast() {
            if x == from { return false }
            for s in tracks.first(where: { $0.id == x })?.sends ?? [] where s.audio && seen.insert(s.to).inserted { todo.append(s.to) }
        }
        return true
    }
    /// 送り元が先になる順番
    var renderOrder: [Track] {
        var out: [Track] = [], state: [UUID: Int] = [:]
        func visit(_ t: Track) {
            if state[t.id] != nil { return }
            state[t.id] = 1
            for s in tracks where s.sends.contains(where: { $0.audio && $0.to == t.id }) { visit(s) }
            out.append(t)
        }
        for t in tracks { visit(t) }
        return out
    }
    /// ミュートとソロを合わせて、鳴らすべきか
    func audible() -> [Bool] {
        let solo = Set(tracks.filter(\.solo).map(\.id)), down = reach(solo, back: false)
        return tracks.map { !$0.mute && (solo.isEmpty || down.contains($0.id)) }
    }
    /// 音を送ってくるトラックと、その大きさ
    func sources(_ id: UUID) -> [(from: UUID, l: Float, r: Float)] {
        guard tracks.contains(where: { $0.sends.contains { $0.audio && $0.to == id } }) else { return [] }
        let solo = Set(tracks.filter(\.solo).map(\.id)), down = reach(solo, back: false), up = reach(solo, back: true)
        var out: [(UUID, Float, Float)] = []
        for t in tracks where !t.mute { for s in t.sends where s.audio && !s.mute && s.to == id && (solo.isEmpty || down.contains(t.id) || up.contains(id)) {
            let db: Double = s.pre ? s.volume : s.volume + t.volume, g: Double = pow(10, db / 20), p: Double = s.pre ? 0 : t.pan
            let l: Double = g * min(1, 1 - s.pan) * min(1, 1 - p), r: Double = g * min(1, 1 + s.pan) * min(1, 1 + p)
            out.append((t.id, Float(l), Float(r)))
        } }
        return out
    }
    /// 送られてくる音符。送り元を消音していても届く
    func notes(to id: UUID) -> [SentNote] {
        var out: [SentNote] = []
        for t in tracks where t.sings { for s in t.sends where s.midi && !s.mute && s.to == id {
            for n in t.notes { out.append(SentNote(start: seconds(n.beat), end: seconds(n.beat + n.length), pitch: Double(n.pitch + t.transpose + s.transpose))) }
        } }
        return out
    }
    /// 音符の送り元を1つに決める
    mutating func setNotes(from: UUID?, to id: UUID) {
        for i in tracks.indices {
            let mine = tracks[i].id == from
            if mine, let k = tracks[i].sends.firstIndex(where: { $0.to == id }) { tracks[i].sends[k].midi = true; tracks[i].sends[k].mute = false }
            else if mine { tracks[i].sends.append(Send(to: id, midi: true)) }
            else { for k in tracks[i].sends.indices where tracks[i].sends[k].to == id { tracks[i].sends[k].midi = false }; tracks[i].sends.removeAll { $0.to == id && !$0.midi && !$0.audio } }
        }
    }
    /// 送り先が消えたセンドを片付ける
    mutating func tidySends() {
        guard tracks.contains(where: { !$0.sends.isEmpty }) else { return }
        let ids = Set(tracks.map(\.id))
        for i in tracks.indices where tracks[i].sends.contains(where: { !ids.contains($0.to) || $0.to == tracks[i].id }) { let own = tracks[i].id; tracks[i].sends.removeAll { !ids.contains($0.to) || $0.to == own } }
    }
}
