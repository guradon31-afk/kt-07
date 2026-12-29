import Foundation

extension Project {
    /// 音の計算に関わるものだけにした形。映像だけの変更なら同じになる
    var soundOnly: Project {
        var p = self
        p.objects = []; p.video = VideoSettings(); p.name = ""
        for i in p.tracks.indices { p.tracks[i].video = TrackVideo(); p.tracks[i].name = "" }
        return p
    }

    /// 音のあるレイヤーの動画と、配置画面のアイテムを同じ番号で結び、片方の変更をもう片方へ移す
    mutating func link(from old: Project?) {
        guard !objects.isEmpty || old?.objects.isEmpty == false else { return }
        struct Place { var t: Int; var i: Int }
        func places(_ p: Project) -> [UUID: Place] {
            var d: [UUID: Place] = [:]
            for t in p.tracks.indices { for i in p.tracks[t].items.indices { d[p.tracks[t].items[i].id] = Place(t: t, i: i) } }
            return d
        }
        let before = old.map(places) ?? [:]
        var was: [UUID: VisualObject] = [:]
        for o in old?.objects ?? [] { was[o.id] = o }
        func oldItem(_ id: UUID) -> Item? { before[id].map { old!.tracks[$0.t].items[$0.i] } }

        // レイヤーから消した動画の音を消す
        let alive = Set(objects.map(\.id)), gone = Set(was.keys).subtracting(alive)
        if !gone.isEmpty { for t in tracks.indices where tracks[t].items.contains(where: { gone.contains($0.id) }) { tracks[t].items.removeAll { gone.contains($0.id) } } }

        // 配置画面で分けたり複製したりした音に、映像も付ける
        var known = Set(objects.map(\.id))
        for t in tracks.indices { guard let layer = tracks[t].film else { continue }
            for i in tracks[t].items where !known.contains(i.id) && before[i.id] == nil {
                guard let m = media.first(where: { $0.id == i.take.media }), m.hasVideo else { continue }
                // 分ける前に、その場所にあった映像の設定を引き継ぐ
                let same = (old?.objects ?? []).filter { $0.media == m.id && oldItem($0.id) != nil }
                let base = same.first { $0.beat <= i.beat + 1e-6 && $0.beat + $0.length > i.beat + 1e-6 } ?? same.first
                var o = base ?? VisualObject(name: m.name, kind: .movie, media: m.id)
                if let b = base, b.beat <= i.beat, b.beat + b.length > i.beat { for k in o.keys.indices { o.keys[k].at -= i.beat - b.beat } }
                o.id = i.id; o.layer = layer; o.take(i); objects.append(o); known.insert(o.id)
            }
        }

        var now = places(self)
        for k in objects.indices {
            let o = objects[k]
            guard o.kind == .movie, let m = media.first(where: { $0.id == o.media }), !m.silent else { continue }
            if let at = now[o.id] {
                let p = was[o.id], item = tracks[at.t].items[at.i]
                if let p, !p.soundsDifferent(o), p.layer == o.layer {
                    if let q = oldItem(o.id), q != item { objects[k].take(item) }
                    if let l = tracks[at.t].film, l != o.layer, before[o.id].map({ old!.tracks[$0.t].id }) != tracks[at.t].id { objects[k].layer = l }
                } else {
                    var n = item; n.follow(o)
                    if let l = tracks[at.t].film, l != o.layer {
                        tracks[at.t].items.remove(at: at.i); let to = filmTrack(o.layer); tracks[to].items.append(n); now = places(self)
                    } else if n != item { tracks[at.t].items[at.i] = n }
                }
            } else if before[o.id] != nil, let p = was[o.id], !p.soundsDifferent(o) {
                objects[k].sound = false            // 配置画面で音だけ消した
            } else if o.sound {
                var n = Item(beat: o.beat, length: o.length, takes: [Take(name: o.name, media: m.id)])
                n.id = o.id; n.take.method = .music; n.overlap = .mix; n.noAutoFade = true; n.follow(o)
                let to = filmTrack(o.layer); tracks[to].items.append(n); now = places(self)
            }
        }
        if tracks.contains(where: { $0.film != nil && $0.items.isEmpty && !$0.fx.active }) { tracks.removeAll { $0.film != nil && $0.items.isEmpty && !$0.fx.active } }
    }
    private mutating func filmTrack(_ layer: Int) -> Int {
        if let i = tracks.firstIndex(where: { $0.film == layer }) { return i }
        var t = Track(name: "映像レイヤー\(layer)の音", mode: .items); t.film = layer
        tracks.append(t); return tracks.count - 1
    }
}

extension Item {
    fileprivate mutating func follow(_ o: VisualObject) {
        beat = o.beat; length = o.length; loop = o.loop; mute = !o.sound || o.hidden
        take.offset = o.offset; take.rate = o.speed; take.reverse = o.reverse; take.volume = o.volume
    }
}
extension VisualObject {
    fileprivate mutating func take(_ i: Item) {
        beat = i.beat; length = i.length; loop = i.loop; if !hidden { sound = !i.mute }
        offset = i.take.offset; speed = i.take.rate; reverse = i.take.reverse; volume = i.take.volume
    }
    fileprivate func soundsDifferent(_ o: VisualObject) -> Bool {
        beat != o.beat || length != o.length || loop != o.loop || sound != o.sound || hidden != o.hidden || offset != o.offset || speed != o.speed || reverse != o.reverse || volume != o.volume
    }
}
