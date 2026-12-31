import Foundation

/// 範囲の切り抜き方
enum Carve { case keep, erase, move, copy }

extension Track {
    /// 設定も中身も同じトラック
    func twin(_ suffix: String) -> Track {
        var n = self
        n.id = UUID(); n.name = name + suffix; n.solo = false; n.film = nil; n.voiceOf = nil
        for i in n.notes.indices { n.notes[i].id = UUID() }
        for i in n.items.indices { n.items[i].id = UUID(); for k in n.items[i].takes.indices { n.items[i].takes[k].id = UUID() } }
        for i in n.sends.indices { n.sends[i].id = UUID() }
        return n
    }
}
extension Project {
    /// トラックを丸ごと複製して、すぐ下に置く。受け取っているセンドも同じにする
    mutating func duplicateTrack(_ id: UUID) -> UUID? {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return nil }
        let n = tracks[i].twin(" 複製")
        for t in tracks.indices { for s in tracks[t].sends where s.to == id { var c = s; c.id = UUID(); c.to = n.id; tracks[t].sends.append(c) } }
        tracks.insert(n, at: i + 1)
        return n.id
    }

    /// 音符とアイテムを、範囲の内と外に分ける。境目にかかるものは2つに切る
    private func parted(_ t: Track, _ r: ClosedRange<Double>, _ only: Set<UUID>?) -> (inNotes: [Note], outNotes: [Note], inItems: [Item], outItems: [Item]) {
        let a = r.lowerBound, b = r.upperBound, e = 1e-6
        var x: [Note] = [], y: [Note] = [], u: [Item] = [], v: [Item] = []
        if t.sings {
            for n in t.notes {
                let end = n.beat + n.length, lo = Swift.max(a, n.beat), hi = min(b, end)
                guard hi - lo > e else { y.append(n); continue }
                var m = n; m.beat = lo; m.length = hi - lo; if lo > n.beat + e { m.lyric = nil }; x.append(m)
                if n.beat < a - e { var q = n; q.length = a - n.beat; if m.id == q.id { x[x.count - 1].id = UUID() }; y.append(q) }
                if end > b + e { var q = n; q.id = UUID(); q.beat = b; q.length = end - b; q.lyric = nil; y.append(q) }
            }
        } else if t.mode == .items {
            for i in t.items {
                guard !i.lock, only?.contains(i.id) ?? true, i.beat < b - e, i.beat + i.length > a + e else { v.append(i); continue }
                for q in pieces(i, at: [a, b]) { if q.beat >= a - e, q.beat + q.length <= b + e { u.append(q) } else { v.append(q) } }
            }
        }
        return (x, y, u, v)
    }
    /// 範囲を切り抜く。何も入っていなければ false。move と copy では新しいトラックの番号も返す
    mutating func carve(_ id: UUID, _ r: ClosedRange<Double>, _ how: Carve, only: Set<UUID>? = nil) -> (hit: Bool, made: UUID?) {
        guard let k = tracks.firstIndex(where: { $0.id == id }) else { return (false, nil) }
        let t = tracks[k], p = parted(t, r, only)
        guard !p.inNotes.isEmpty || !p.inItems.isEmpty else { return (false, nil) }
        switch how {
        case .keep:
            tracks[k].notes = p.inNotes
            // 選んでいないアイテムには触らない
            tracks[k].items = p.inItems + t.items.filter { $0.lock || !(only?.contains($0.id) ?? true) }
            if t.mode == .song { tracks[k].notes = t.notes }
            return (true, nil)
        case .erase: tracks[k].notes = p.outNotes; tracks[k].items = p.outItems; return (true, nil)
        case .move, .copy:
            var n = t; n.notes = p.inNotes; n.items = p.inItems; n = n.twin(" 切り抜き")
            if how == .move { tracks[k].notes = p.outNotes; tracks[k].items = p.outItems }
            for i in tracks.indices { for s in tracks[i].sends where s.to == id { var c = s; c.id = UUID(); c.to = n.id; tracks[i].sends.append(c) } }
            tracks.insert(n, at: k + 1)
            return (true, n.id)
        }
    }
    /// 範囲の中の音符だけを、まとめて前後に動かす
    mutating func moveNotes(_ id: UUID, _ r: ClosedRange<Double>, by d: Double) {
        guard let k = tracks.firstIndex(where: { $0.id == id }), tracks[k].sings else { return }
        let p = parted(tracks[k], r, nil), e = Swift.max(d, -(p.inNotes.map(\.beat).min() ?? 0))
        tracks[k].notes = p.outNotes + p.inNotes.map { var n = $0; n.beat += e; return n }
    }
    /// 線の位置で音符を2つに切る
    mutating func splitNotes(_ id: UUID, at beats: [Double]) -> Bool {
        guard let k = tracks.firstIndex(where: { $0.id == id }), tracks[k].sings else { return false }
        var hit = false
        for b in beats {
            for i in tracks[k].notes.indices where tracks[k].notes[i].beat < b - 1e-6 && tracks[k].notes[i].beat + tracks[k].notes[i].length > b + 1e-6 {
                var q = tracks[k].notes[i]; q.id = UUID(); q.length = q.beat + q.length - b; q.beat = b; q.lyric = nil
                tracks[k].notes[i].length = b - tracks[k].notes[i].beat; tracks[k].notes.append(q); hit = true
            }
        }
        return hit
    }
}

extension Project {
    /// トラックを、今の並びの gap 番目のすき間（0なら一番上）へ移す
    mutating func dropTrack(_ id: UUID, gap: Int) {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return }
        let t = tracks.remove(at: i); tracks.insert(t, at: Swift.max(0, min(tracks.count, gap > i ? gap - 1 : gap)))
    }
}

extension Project {
    /// 選んだ音声のフェードを消す。重なりで自動的に付く分も付かないようにする
    mutating func cutFades(_ ids: Set<UUID>, head: Bool, tail: Bool) {
        for k in tracks.indices where tracks[k].items.contains(where: { ids.contains($0.id) }) {
            unshareFades(k)
            let now = placed(tracks[k])
            for i in tracks[k].items.indices where ids.contains(tracks[k].items[i].id) {
                guard let p = now.first(where: { $0.item.id == tracks[k].items[i].id }) else { continue }
                var x = tracks[k].items[i]
                if (head && p.fadeIn.length > x.fadeIn.length + 1e-9) || (tail && p.fadeOut.length > x.fadeOut.length + 1e-9) {
                    // 自動フェードを切るので、残す側は今の長さを書き込んでおく
                    x.noAutoFade = true; x.fadeIn = p.fadeIn; x.fadeOut = p.fadeOut
                }
                if head { x.fadeIn.length = 0 }
                if tail { x.fadeOut.length = 0 }
                tracks[k].items[i] = x
            }
        }
    }
    /// 新しく置いたときと同じ、ごく短いフェードに戻す
    mutating func resetFades(_ ids: Set<UUID>) {
        for k in tracks.indices where tracks[k].items.contains(where: { ids.contains($0.id) }) {
            unshareFades(k)
            for i in tracks[k].items.indices where ids.contains(tracks[k].items[i].id) { tracks[k].items[i].fadeIn = Fade(); tracks[k].items[i].fadeOut = Fade(); tracks[k].items[i].noAutoFade = false }
        }
    }
    /// トラック全体のフェードを使っているときは、各音声に写してから1つずつ変えられるようにする
    private mutating func unshareFades(_ k: Int) {
        guard tracks[k].fadeOn else { return }
        for i in tracks[k].items.indices { tracks[k].items[i].fadeIn = tracks[k].fadeIn; tracks[k].items[i].fadeOut = tracks[k].fadeOut }
        tracks[k].fadeOn = false
    }
}

// MARK: 音声のコピーと貼り付け

/// コピーした音声。ほかのプロジェクトにも貼れるように、使っている素材の控えも持つ
struct Copied {
    struct Row { var down: Int; var from: UUID; var shell: Track; var items: [Item] }      // down は一番上のトラックから何段下か
    var rows: [Row], length: Double
    var media: [Media], clips: [Clip]
    var count: Int { rows.reduce(0) { $0 + $1.items.count } }
}
extension Project {
    /// 選んだ音声を写し取る。選んでいなければ、track の range の中だけを写し取る
    func copied(_ ids: Set<UUID>, track: UUID? = nil, range: ClosedRange<Double>? = nil) -> Copied? {
        var rows: [Copied.Row] = [], top: Int?, start = 0.0, end = 0.0
        for (k, t) in tracks.enumerated() {
            var list = t.items.filter { ids.contains($0.id) }
            if ids.isEmpty, let r = range, t.id == track { var open = t; for i in open.items.indices { open.items[i].lock = false }; list = parted(open, r, nil).inItems; start = r.lowerBound; end = r.upperBound }
            if list.isEmpty { continue }
            if top == nil { top = k }
            var shell = t; shell.items = []; shell.notes = []; shell.sends = []; shell.solo = false; shell.film = nil; shell.voiceOf = nil
            rows.append(Copied.Row(down: k - top!, from: t.id, shell: shell, items: list))
        }
        let all = rows.flatMap(\.items); guard !all.isEmpty else { return nil }
        if !ids.isEmpty { start = all.map(\.beat).min()!; end = all.map { $0.beat + $0.length }.max()! }
        for r in rows.indices { for i in rows[r].items.indices { rows[r].items[i].beat -= start } }
        // 使っている素材と、その元ファイル
        let takes = all.flatMap { $0.takes + ($0.voice.map { [$0.before] } ?? []) }, used = Set(takes.compactMap(\.clip)), parts = clips.filter { used.contains($0.id) }
        var need = Set(takes.compactMap(\.media)).union(all.compactMap { $0.voice?.raw.media }).union(sources(of: parts).map(\.id))
        need.formUnion(media.filter { need.contains($0.id) }.compactMap(\.origin))
        return Copied(rows: rows, length: end - start, media: media.filter { need.contains($0.id) }, clips: parts)
    }
    /// at 拍に貼り付ける。一番上の段は selected のトラックに入れ、ほかの段はその下へ。音声を置けない所は、元のトラックか新しいトラックに入れる。貼ったものの番号を返す
    mutating func paste(_ c: Copied, at: Double, selected: UUID?) -> Set<UUID> {
        let haveMedia = Set(media.map(\.id)), haveClips = Set(clips.map(\.id))
        media += c.media.filter { !haveMedia.contains($0.id) }; clips += c.clips.filter { !haveClips.contains($0.id) }
        let base = tracks.firstIndex { $0.id == selected } ?? c.rows.first.flatMap { r in tracks.firstIndex { $0.id == r.from } }
        var ids: Set<UUID> = [], taken: Set<UUID> = []
        for r in c.rows {
            func fits(_ k: Int) -> Bool { tracks.indices.contains(k) && tracks[k].mode == .items && !taken.contains(tracks[k].id) && (tracks[k].film == nil || tracks[k].id == r.from) }
            var k: Int
            if let b = base, fits(b + r.down) { k = b + r.down }
            else if let o = tracks.firstIndex(where: { $0.id == r.from }), fits(o) { k = o }
            else { tracks.append(r.shell.twin("")); k = tracks.count - 1 }
            taken.insert(tracks[k].id)
            tracks[k].items += r.items.map { i -> Item in
                // 歌詞との結び付きは外す。並べ直しても、貼ったものは消えない
                var n = i; n.id = UUID(); n.beat += at; n.sung = nil; n.lock = false
                for t in n.takes.indices { n.takes[t].id = UUID() }
                ids.insert(n.id); return n
            }
        }
        return ids
    }
}

// MARK: 素材のフォルダとライブラリ

struct Shelved: Identifiable { var folder: String?; var clips: [Clip]; var id: String { folder ?? "" } }

extension Project {
    var folders: [String] { Set(clips.compactMap(\.folder)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    /// フォルダごとの素材。フォルダに入っていないものは最後
    var shelves: [Shelved] {
        let d = Dictionary(grouping: clips, by: \.folder)
        return folders.map { Shelved(folder: $0, clips: d[$0] ?? []) } + (d[nil].map { [Shelved(folder: nil, clips: $0)] } ?? [])
    }
    mutating func file(_ ids: Set<UUID>, in folder: String?) {
        let f = folder?.trimmingCharacters(in: .whitespaces)
        for i in clips.indices where ids.contains(clips[i].id) { clips[i].folder = f?.isEmpty == false ? f : nil }
    }
    /// 素材を消し、使っていた所を空にする
    mutating func removeClips(_ ids: Set<UUID>) {
        clips.removeAll { ids.contains($0.id) }
        for t in tracks.indices {
            if let c = tracks[t].clip, ids.contains(c) { tracks[t].clip = nil }
            for i in tracks[t].items.indices { for k in tracks[t].items[i].takes.indices { if let c = tracks[t].items[i].takes[k].clip, ids.contains(c) { tracks[t].items[i].takes[k].clip = nil } } }
        }
    }
    /// 素材が使っている元のファイル（加工前の音と、映像の元も）
    func sources(of list: [Clip]) -> [Media] {
        var ids = Set(list.map(\.media)).union(list.compactMap { $0.raw?.media })
        ids.formUnion(media.filter { ids.contains($0.id) }.compactMap(\.origin))
        return media.filter { ids.contains($0.id) }
    }
    /// ほかのプロジェクト（やライブラリ）の素材を加える。同じ素材があれば、replace のとき新しい内容に替える。加えた数を返す
    mutating func absorb(_ ids: Set<UUID>, from o: Project, replace: Bool) -> Int {
        let list = o.clips.filter { ids.contains($0.id) }, have = Set(media.map(\.id))
        media += o.sources(of: list).filter { !have.contains($0.id) }
        var n = 0
        for c in list {
            if clips.contains(where: { $0.id == c.id }) { if replace { replaceClip(c); n += 1 } } else { clips.append(c); n += 1 }
        }
        return n
    }
    /// どの素材も使っていない元ファイルを外す
    mutating func pruneMedia() { let keep = Set(sources(of: clips).map(\.id)); media.removeAll { !keep.contains($0.id) } }
}
