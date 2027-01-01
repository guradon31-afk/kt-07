import Foundation

/// 手前のレイヤーをまとめて動かす設定
struct Crew: Codable, Equatable {
    var count = 0                   // 何レイヤー先まで動かすか。0なら手前の全部
    var nested = true               // 自分より奥のグループの影響も受ける
    var tracks = false              // 音に合わせて映る映像トラックも動かす
}
/// 動きの尾。古いものほど薄く残す
struct Smear: Codable, Equatable {
    var on = false
    var span = 1.0                  // 残る長さの目安（コマ）
    var count = 24                  // 何枚重ねるか
    var ghost = false               // 今の絵ははっきり描き、後ろにだけ尾を引く

    /// 何コマ前を、どの重さで重ねるか。first は始まってからのコマ数で、それより前へはさかのぼらない
    func samples(_ first: Double, _ most: Int) -> [(age: Double, weight: Double)] {
        // 今の位置のすぐ手前からが尾になる
        let first = max(0, first), lag = min(0.07, first), rate = 1 / (0.06 + 0.28 * max(0.01, span)), far = min(5 / rate, first - lag), n = max(2, min(count, most))
        var out: [(age: Double, weight: Double)] = [], a = 0.0
        for j in 0..<n { let b = far * pow(Double(j + 1) / Double(n), 1.5); out.append((lag + (a + b) / 2, exp(-rate * a) - exp(-rate * b))); a = b }
        out.append((lag + far, exp(-rate * far)))
        return out
    }
}
/// グループが中身に与える変化。位置は画面の中央からの距離で、画面の幅と高さを1とする
struct Hull: Equatable {
    var x = 0.0, y = 0.0, scale = 1.0, turn = 0.0, opacity = 1.0, blur = 0.0
    var flipX = false, flipY = false
    var filters: [Filter] = [], age = 0.0, rest = 0.0
    var smear: Smear?

    /// 中の点が、画面のどこに来るか。wide は画面の幅÷高さ
    func carry(_ px: Double, _ py: Double, _ wide: Double) -> (x: Double, y: Double) {
        let a = turn * .pi / 180, c = cos(a) * scale, n = sin(a) * scale
        let u = px * wide * (flipX ? -1 : 1), v = py * (flipY ? -1 : 1)
        return (x + (u * c - v * n) / wide, y + u * n + v * c)
    }
    /// 自分が、さらに外側のグループに入っているとき
    func inside(_ o: Hull, _ wide: Double) -> Hull {
        var n = self
        (n.x, n.y) = o.carry(x, y, wide)
        n.scale *= o.scale; n.turn = (o.flipX != o.flipY ? -turn : turn) + o.turn; n.opacity *= o.opacity; n.blur += o.blur
        n.flipX = flipX != o.flipX; n.flipY = flipY != o.flipY
        n.filters += o.filters; if n.age == 0, n.rest == 0 { n.age = o.age; n.rest = o.rest }
        n.smear = smear ?? o.smear
        return n
    }
}
extension Layer {
    /// グループとして読んだとき
    var hull: Hull {
        Hull(x: video.x + video.w / 2 + dx * video.w - 0.5, y: video.y + video.h / 2 + dy * video.h - 0.5, scale: scale * video.w, turn: turn, opacity: opacity, blur: video.look.blur,
             flipX: flipX, flipY: flipY, filters: video.look.chain, age: age, rest: rest, smear: video.look.smear.flatMap { $0.on ? $0 : nil })
    }
    mutating func enter(_ g: Hull, _ wide: Double) {
        let v = video
        guard v.w > 0, v.h > 0 else { return }
        let p = g.carry(v.x + v.w / 2 + dx * v.w - 0.5, v.y + v.h / 2 + dy * v.h - 0.5, wide)
        dx = (p.x + 0.5 - v.x - v.w / 2) / v.w; dy = (p.y + 0.5 - v.y - v.h / 2) / v.h
        if g.flipX != g.flipY { turn = -turn; skewX = -skewX; skewY = -skewY }
        flipX = flipX != g.flipX; flipY = flipY != g.flipY
        scale *= g.scale; turn += g.turn; opacity *= g.opacity; video.look.blur += g.blur
        if !g.filters.isEmpty {
            video.look.filters = video.look.chain + g.filters
            if age == 0, rest == 0 { age = g.age; rest = g.rest }
        }
    }
    private func near(_ o: Layer) -> Bool {
        guard let p = lens, let q = o.lens else { return lens == nil && o.lens == nil }
        return zip(p, q).allSatisfy { abs($0 - $1) < 1e-7 * (1 + abs($0)) }
    }
    /// 置き方が同じか（絵の中身は見ない）
    func still(_ o: Layer) -> Bool {
        let e = 1e-5, a = video, b = o.video
        return abs(dx - o.dx) < e && abs(dy - o.dy) < e && abs(scale - o.scale) < e && abs(wide - o.wide) < e && abs(turn - o.turn) < 0.001 && abs(opacity - o.opacity) < 0.002
            && abs(skewX - o.skewX) < 0.001 && abs(skewY - o.skewY) < 0.001 && abs(a.zoom - b.zoom) < e && abs(a.panX - b.panX) < e && abs(a.panY - b.panY) < e && flipX == o.flipX && flipY == o.flipY && near(o)
    }
}
extension Stage {
    private var wide: Double { Double(settings.width) / Double(Swift.max(1, settings.height)) }

    /// そのレイヤーを動かしているグループを、内側から順に。tracks は音に合わせて映るもの
    func owners(_ layer: Int, track: Bool, _ t: Double) -> [(Row, Cue)] {
        var out: [(Row, Cue)] = [], at = layer, free = track
        for r in groups.reversed() {
            guard let g = r.object?.group, let c = cue(r, t) else { continue }
            let own = r.video.order
            guard free ? g.tracks : own < at && (g.count <= 0 || at <= own + g.count) else { continue }
            out.append((r, c)); at = own; free = false
            if !g.nested { break }
        }
        return out
    }
    func hull(_ all: [(Row, Cue)], _ t: Double) -> Hull? {
        var h: Hull?
        for (r, c) in all { let o = form(r, c, Swift.max(c.start, t)).hull; h = h?.inside(o, wide) ?? o }
        return h
    }
    /// 置き方だけを求める。グループの分も含む
    func placed(_ r: Row, _ c: Cue, _ owners: [(Row, Cue)], _ cam: (Row, Cue)?, _ t: Double) -> Layer {
        if r.object?.kind == .model { return model(r, c, owners, cam, t) }
        if cam != nil || r.video.look.solid?.on == true || r.object?.tilts == true || owners.contains(where: { $0.0.object?.tilts == true }) { return solid(r, c, owners, cam, t) }
        var l = form(r, c, t)
        if let h = hull(owners, t) { l.enter(h, wide) }
        return l
    }
    /// 動きの尾を付ける
    func drag(_ l: inout Layer, _ r: Row, _ c: Cue, _ owners: [(Row, Cue)], _ cam: (Row, Cue)?, _ t: Double, _ most: Int) {
        guard let k = r.video.look.smear.flatMap({ $0.on ? $0 : nil }) ?? hull(owners, t)?.smear, k.span > 0 else { return }
        let fps = Double(Swift.max(1, settings.fps)); var path: [Layer] = [], fade: [Double] = []
        for s in k.samples((t - c.start) * fps, most) where s.weight > 0 {
            let n = placed(r, c, owners, cam, t - s.age / fps)
            if let q = path.last, q.still(n) { fade[fade.count - 1] += s.weight } else { path.append(n); fade.append(s.weight) }
        }
        guard path.contains(where: { !$0.still(l) }) else { return }
        l.path = path; l.fade = fade; l.ghost = k.ghost
    }
}
extension Project {
    /// 選んだものの枠を画面に出すための、グループの分の変化
    func hull(_ o: VisualObject, at t: Double) -> Hull? {
        let g = objects.filter { $0.kind == .group }
        guard !g.isEmpty else { return nil }
        var p = Project(name: ""); p.tempo = tempo; p.video = video; p.objects = g
        let s = Stage(p)
        return s.hull(s.owners(o.layer, track: false, t), t)
    }
    /// グループを一番奥に置く。空いていなければ、ほかのレイヤーを1つずつ手前へずらす
    mutating func addGroup(_ from: Double, _ to: Double) -> UUID {
        var o = VisualObject(name: "グループ制御", kind: .group); o.group = Crew()
        o.beat = from; o.length = to - from; o.layer = 1; o.video.flip = .none; o.video.fill = false
        makeRoom(from, to)
        objects.append(o)
        return o.id
    }
}
