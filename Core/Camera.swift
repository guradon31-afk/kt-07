import Foundation

/// カメラの設定。位置は置いたもの自身の位置と奥行きを使う。長さは、画面の短い方を1080としたときの画素で数える
struct Lens: Codable, Equatable {
    var aimX = 0.0, aimY = 0.0, aimZ = 0.0      // 見ている点
    var roundX = 0.0, roundY = 0.0              // 見ている点を中心に、上下・左右へ回り込む角度（度）
    var target = 0                  // 見る相手のレイヤー。0なら画面の中央が基準
    var fov = 0.0                   // 視野角（度）。0なら標準
    var haze = 0.0                  // 見ている点から前後に離れたもののぼけ
    var count = 0                   // 何レイヤー先まで映すか。0なら手前の全部
    var near = true                 // 近いものを手前に描く
    var tracks = true               // 音に合わせて映る映像トラックも映す
}
/// 3×3の行列。行の順に並べる
struct Grid3: Equatable {
    var m: [Double] = [1, 0, 0, 0, 1, 0, 0, 0, 1]
    static func * (a: Grid3, b: Grid3) -> Grid3 {
        var o = Grid3(); for i in 0..<3 { for j in 0..<3 { var s = 0.0; for k in 0..<3 { s += a.m[i * 3 + k] * b.m[k * 3 + j] }; o.m[i * 3 + j] = s } }
        return o
    }
    func at(_ p: [Double]) -> [Double] {
        let x: Double = m[0] * p[0] + m[1] * p[1] + m[2] * p[2], y: Double = m[3] * p[0] + m[4] * p[1] + m[5] * p[2], z: Double = m[6] * p[0] + m[7] * p[1] + m[8] * p[2]
        return [x, y, z]
    }
    func column(_ j: Int) -> [Double] { [m[j], m[3 + j], m[6 + j]] }
    static func scale(_ x: Double, _ y: Double, _ z: Double) -> Grid3 { Grid3(m: [x, 0, 0, 0, y, 0, 0, 0, z]) }
    /// X軸、Y軸、Z軸の回転（度）を重ねたもの。Z軸が一番内側にかかる
    static func turn(_ x: Double, _ y: Double, _ z: Double) -> Grid3 {
        let k = Double.pi / 180
        let ca: Double = cos(x * k), sa: Double = sin(x * k), cb: Double = cos(y * k), sb: Double = sin(y * k), cc: Double = cos(z * k), sc: Double = sin(z * k)
        let p: [Double] = [1, 0, 0, 0, ca, -sa, 0, sa, ca], q: [Double] = [cb, 0, sb, 0, 1, 0, -sb, 0, cb], r: [Double] = [cc, -sc, 0, sc, cc, 0, 0, 0, 1]
        return Grid3(m: p) * Grid3(m: q) * Grid3(m: r)
    }
    var inverse: Grid3? {
        let a = m
        func c(_ i: Int, _ j: Int, _ k: Int, _ l: Int) -> Double { let p: Double = a[i] * a[j], q: Double = a[k] * a[l]; return p - q }
        let c0 = c(4, 8, 5, 7), c1 = c(5, 6, 3, 8), c2 = c(3, 7, 4, 6), d: Double = a[0] * c0 + a[1] * c1 + a[2] * c2
        guard abs(d) > 1e-12 else { return nil }
        let r: [Double] = [c0, c(2, 7, 1, 8), c(1, 5, 2, 4), c1, c(0, 8, 2, 6), c(2, 3, 0, 5), c2, c(1, 6, 0, 7), c(0, 4, 1, 3)]
        return Grid3(m: r.map { $0 / d })
    }
}

extension VideoSettings {
    /// 画面の高さを、カメラの長さの単位で数えたもの
    var tall: Double { 1080 * Double(height) / Double(Swift.max(1, Swift.min(width, height))) }
}
extension VisualObject {
    /// X軸・Y軸の回転を使っているか
    var tilts: Bool { tiltX != 0 || tiltY != 0 || keys.contains { $0.part == .tilt && ($0.pose.tiltX != 0 || $0.pose.tiltY != 0) } }
}
extension Stage {
    private var wide: Double { Double(settings.width) / Double(Swift.max(1, settings.height)) }
    private var unit: Double { settings.tall }

    /// そのものを映しているカメラ。重なっていれば、手前のものを使う
    func camera(_ r: Row, _ t: Double) -> (Row, Cue)? {
        if cameras.isEmpty || r.object?.flat == true { return nil }
        for c in cameras.reversed() {
            guard let g = c.object?.lens, let q = cue(c, t) else { continue }
            let own = c.video.order
            if r.object == nil ? g.tracks : own < r.video.order && (g.count <= 0 || r.video.order <= own + g.count) { return (c, q) }
        }
        return nil
    }
    /// 立体の中での置き方。板の上の点 q は a·(q − center) + p に来る
    private func world(_ r: Row, _ c: Cue, _ owners: [(Row, Cue)], _ t: Double) -> (layer: Layer, a: Grid3, center: [Double], p: [Double], root: [Double]) {
        var l = form(r, c, t, solid: true)
        let v = l.video, s = unit, px: Double = v.x + v.w / 2 + l.dx * v.w - 0.5, py: Double = v.y + v.h / 2 + l.dy * v.h - 0.5, at: [Double] = [px * wide * s, py * s, 0]
        var a = Grid3.turn(l.tiltX, l.tiltY, 0), p = [at[0], at[1], l.z], root = p
        for (gr, gc) in owners {
            let g = form(gr, gc, Swift.max(gc.start, t), solid: true), h = g.hull, k = h.scale
            let m = Grid3.turn(g.tiltX, g.tiltY, h.turn) * Grid3.scale(h.flipX ? -k : k, h.flipY ? -k : k, k)
            root = [h.x * wide * s, h.y * s, g.z]; a = m * a; p = zip(m.at(p), root).map(+)
            l.opacity *= h.opacity; l.video.look.blur += h.blur
            if !h.filters.isEmpty { l.video.look.filters = l.video.look.chain + h.filters; if l.age == 0, l.rest == 0 { l.age = h.age; l.rest = h.rest } }
        }
        return (l, a, at, p, root)
    }
    /// カメラの向き（右・下・奥の順の行）と位置、画面までの距離、見ている点までの距離
    func look(_ r: Row, _ c: Cue, _ t: Double) -> (turn: Grid3, at: [Double], focal: Double, focus: Double) {
        let o = r.object ?? VisualObject(), g = o.lens ?? Lens(), p = r.pose(t), s = unit
        let px: Double = o.video.x + o.video.w / 2 + p.x - 0.5, py: Double = o.video.y + o.video.h / 2 + p.y - 0.5, at: [Double] = [px * wide * s, py * s, o.z + p.z]
        var to = [g.aimX + p.aimX, g.aimY + p.aimY, g.aimZ + p.aimZ]
        if g.target == r.video.order { to = zip(to, at).map(+) }
        else if g.target > 0 {
            for q in rows + groups where q.video.order == g.target && q.object != nil && q.object?.kind != .cross {
                guard let k = cue(q, t) else { continue }
                to = zip(to, world(q, k, owners(g.target, track: false, t), t).p).map(+); break
            }
        }
        var f = zip(to, at).map(-); let far = Swift.max(1e-6, sqrt(f.map { $0 * $0 }.reduce(0, +)))
        f = far < 1e-5 ? [0, 0, 1] : f.map { $0 / far }
        func cross(_ a: [Double], _ b: [Double]) -> [Double] { let x: Double = a[1] * b[2] - a[2] * b[1], y: Double = a[2] * b[0] - a[0] * b[2], z: Double = a[0] * b[1] - a[1] * b[0]; return [x, y, z] }
        var right = cross([0, 1, 0], f); let n = sqrt(right.map { $0 * $0 }.reduce(0, +))
        right = n < 1e-6 ? [1, 0, 0] : right.map { $0 / n }
        let down = cross(f, right), fov = Swift.max(0, Swift.min(170, g.fov + p.fov))
        // 見ている点を中心に、カメラごと回す。真上や真後ろを越えても向きは途切れない
        let spin = Grid3.turn(0, g.roundY + p.roundY, 0) * Grid3.turn(g.roundX + p.roundX, 0, 0), spot = zip(to, spin.at(zip(at, to).map(-))).map(+)
        func round(_ v: [Double]) -> [Double] { spin.at(v) }
        return (Grid3.turn(0, 0, o.turn + p.turn) * Grid3(m: round(right) + round(down) + round(f)), spot, fov > 0.1 ? s / 2 / tan(fov * .pi / 360) : 1024, far)
    }
    /// 傾いたものや、カメラで映すものの置き方
    func solid(_ r: Row, _ c: Cue, _ owners: [(Row, Cue)], _ cam: (Row, Cue)?, _ t: Double) -> Layer {
        let n = world(r, c, owners, t), a = n.a, q = n.center, p = n.p, root = n.root; var l = n.layer; let s = unit, back = zip(p, a.at(q)).map(-); var h: Grid3
        /// 板から、表と裏の向き e だけずらした面を画面に映す式
        var show: ([Double]) -> Grid3
        if let (cr, cc) = cam {
            let v = look(cr, cc, Swift.max(cc.start, t)), x = v.turn.at(a.column(0)), y = v.turn.at(a.column(1)), o = v.turn.at(zip(back, v.at).map(-)), z = v.turn.at(zip(p, v.at).map(-))[2]
            show = { e in let d = v.turn.at(e), k: [Double] = [x[0], y[0], o[0] + d[0], x[1], y[1], o[1] + d[1], x[2], y[2], o[2] + d[2]]; return Grid3.scale(v.focal, v.focal, 1) * Grid3(m: k) }
            l.far = z; l.gain = v.focal / Swift.max(24, z)
            let g = cr.object?.lens ?? Lens(), haze = Swift.max(0, g.haze + cr.pose(Swift.max(cc.start, t)).haze)
            if haze > 0 { l.video.look.blur += haze * abs(z - v.focus) / 1000 / s / l.gain }
        } else {
            // カメラがないときは、一番外側の基準の点に向かって遠ざかる
            let f = depth(root[2]), x = a.column(0), y = a.column(1), o = [back[0] - root[0], back[1] - root[1], back[2] + 1024]
            show = { e in let k: [Double] = [x[0], y[0], o[0] + e[0], x[1], y[1], o[1] + e[1], x[2], y[2], o[2] + e[2]]; return Grid3(m: [1024, 0, root[0] * f, 0, 1024, root[1] * f, 0, 0, 1]) * Grid3(m: k) }
            l.far = p[2] + 1024; l.gain = depth(p[2])
        }
        func lens(_ g: Grid3) -> [Double]? { g.inverse.map { (Grid3.scale(1 / s, 1 / s, 1) * $0 * Grid3.scale(s, s, 1)).m } }
        h = show([0, 0, 0]); l.lens = lens(h)
        if let b = l.video.look.solid, b.on, b.depth > 0 {
            // 裏へ向かう向き。大きさを変えると厚みも同じだけ変わる
            let n = a.column(2), k = b.depth * l.scale, sun = b.sun, e = b.front ? 0 : -k / 2
            func unit(_ v: [Double]) -> Double { let m = Swift.max(1e-9, sqrt(v.map { $0 * $0 }.reduce(0, +))); return zip(v, sun).map { $0 * $1 }.reduce(0, +) / m }
            /// 面がちょうどカメラを通ると式が決まらないので、わずかにずらす
            func plane(_ at: Double) -> [Double]? { lens(show(n.map { $0 * at })) ?? lens(show(n.map { $0 * (at + 0.003) })) }
            if let x = plane(e), let y = plane(e + k) { l.block = Block(near: x, rear: y, light: [unit(a.column(0)), unit(a.column(1)), -unit(n)], solid: b); l.lens = l.lens ?? x }
        }
        if l.lens == nil || l.far < -4 * s { l.opacity = 0 }
        return l
    }
    /// 3Dモデルの置き方。画面いっぱいの1枚の絵として描くので、効果は画面に対してかかる
    func model(_ r: Row, _ c: Cue, _ owners: [(Row, Cue)], _ cam: (Row, Cue)?, _ t: Double) -> Layer {
        let n = world(r, c, owners, t), s = unit, root = n.root, p = n.p; var l = n.layer; let v = l.video, look = r.object?.statue ?? Statue()
        // 枠の短い方に、モデルの一番長い辺を合わせる。モデルは上と手前が正、画面は下と奥が正
        let k: Double = Swift.min(v.w * wide, v.h) * s * l.scale * v.zoom
        var a = n.a * Grid3.turn(0, 0, l.turn) * Grid3.scale(l.flipX ? -k * l.wide : k * l.wide, l.flipY ? k : -k, -k), at: [Double], focal = 1024.0, x = 0.0, y = 0.0
        if look.zUp { a = a * Grid3(m: [1, 0, 0, 0, 0, 1, 0, -1, 0]) }
        var sun = Solid(lightX: look.lightX, lightY: look.lightY).sun
        if let (cr, cc) = cam {
            let w = self.look(cr, cc, Swift.max(cc.start, t)); a = w.turn * a; at = w.turn.at(zip(p, w.at).map(-)); focal = w.focal; sun = w.turn.at(sun)
            let g = cr.object?.lens ?? Lens(), haze = Swift.max(0, g.haze + cr.pose(Swift.max(cc.start, t)).haze)
            if haze > 0 { l.video.look.blur += haze * abs(at[2] - w.focus) / 1000 / s }
        } else {
            let f = depth(root[2]); x = root[0] * f; y = root[1] * f; at = [p[0] - root[0], p[1] - root[1], p[2] + 1024]
        }
        l.far = at[2]; l.gain = 1
        var m: [Double] = []; for i in 0..<3 { m += a.m[(i * 3)..<(i * 3 + 3)]; m.append(at[i]) }
        l.stand = Stand(m: m, focal: focal, x: x, y: y, tall: s, sun: sun, look: look)
        var full = TrackVideo(); full.look = l.video.look; full.look.solid = nil; full.x = 0; full.y = 0; full.w = 1; full.h = 1; full.fill = true; full.flip = .none; full.order = l.video.order
        l.video = full; l.dx = 0; l.dy = 0; l.scale = 1; l.turn = 0; l.wide = 1; l.skewX = 0; l.skewY = 0; l.flipX = false; l.flipY = false
        return l
    }
    /// 同じカメラで続けて映すものを、遠い順に並べ替える
    func sorted(_ all: [(layer: Layer, camera: UUID?)]) -> [Layer] {
        if cameras.isEmpty { return all.map(\.layer) }
        var out: [Layer] = [], i = 0
        while i < all.count {
            var j = i + 1; while j < all.count, all[j].camera == all[i].camera { j += 1 }
            let part = all[i..<j].map(\.layer)
            if let c = all[i].camera, cameras.first(where: { $0.id == c })?.object?.lens?.near == true {
                out += part.enumerated().sorted { abs($0.element.far - $1.element.far) > 0.01 ? $0.element.far > $1.element.far : $0.offset < $1.offset }.map(\.element)
            } else { out += part }
            i = j
        }
        return out
    }
}
extension Layer {
    /// 画面の点を、置いた板の上の点へ移す式。どちらも画素で数える
    func flat(_ cw: Double, _ ch: Double) -> Grid3? {
        guard let g = lens else { return nil }
        let out: [Double] = [ch, 0, cw / 2, 0, ch, ch / 2, 0, 0, 1], k = 1 / ch, into: [Double] = [k, 0, -cw / 2 * k, 0, k, -0.5, 0, 0, 1]
        return Grid3(m: out) * Grid3(m: g) * Grid3(m: into)
    }
}
extension Project {
    /// 一番後ろのキーまでのコマ数。そこで始めと同じ絵に戻る動きなら、ちょうど切れ目なくくり返せる
    var lastKey: Int? {
        let t = objects.filter { !$0.hidden }.flatMap { o in o.keys.filter { $0.at <= o.length + 1e-6 }.map { seconds(o.beat + $0.at) } }.max()
        return t.flatMap { $0 > 0 ? Swift.max(1, Int(($0 * Double(video.fps)).rounded())) : nil }
    }
    /// 立体に置いたものの、画面に見える4つの角（画面に対する割合）と見た目の倍率。平らに置いたものなら nil
    func outline(_ o: VisualObject, at t: Double) -> (points: [(x: Double, y: Double)], scale: Double)? {
        let help = objects.filter { $0.kind == .group || $0.kind == .camera }, aims = Set(help.compactMap { $0.lens?.target })
        guard o.kind != .camera, o.kind != .cross, !help.isEmpty || (o.kind != .model && o.tilts) || o.video.look.solid?.on == true else { return nil }
        var p = Project(name: ""); p.tempo = tempo; p.video = video; p.media = media; p.objects = help.filter { $0.id != o.id } + objects.filter { aims.contains($0.layer) && $0.kind != .group && $0.kind != .camera && $0.id != o.id }
        // グループの枠も見られるように、ただの板として置く
        // モデルの枠は、いつも正面を向けて見せる
        var q = o; if o.kind == .model { q.tiltX = 0; q.tiltY = 0; q.turn = 0; q.keys.removeAll { $0.part == .tilt || $0.part == .turn }; q.video.look.solid = nil }
        q.hidden = false; q.kind = .shape; q.group = nil; p.objects.append(q)
        let s = Stage(p); guard let r = s.rows.first(where: { $0.id == o.id }), let c = s.cue(r, t) else { return nil }
        let l = s.placed(r, c, s.owners(o.layer, track: false, t), s.camera(r, t), t), w = Double(video.width), h = Double(video.height)
        guard let g = l.flat(w, h)?.inverse, let m = l.place(l.video.w * w, l.video.h * h, w, h), let b = Grid3(m: m.m + [0, 0, 1]).inverse else { return nil }
        var out: [(x: Double, y: Double)] = []
        for (x, y) in [(0.0, 0.0), (1, 0), (1, 1), (0, 1)] {
            let u = g.at(b.at([x * l.video.w * w, y * l.video.h * h, 1])); guard u[2] > 1 else { return nil }
            out.append((u[0] / u[2] / w, u[1] / u[2] / h))
        }
        return (out, l.gain)
    }
    mutating func addCamera(_ from: Double, _ to: Double) -> UUID {
        var o = VisualObject(name: "カメラ制御", kind: .camera); o.lens = Lens(); o.z = -1024
        o.beat = from; o.length = to - from; o.layer = 1; o.video.flip = .none; o.video.fill = false
        makeRoom(from, to); objects.append(o)
        return o.id
    }
    /// 一番奥のレイヤーを空ける
    mutating func makeRoom(_ from: Double, _ to: Double) {
        if objects.contains(where: { $0.layer == 1 && $0.beat < to - 1e-6 && $0.beat + $0.length > from + 1e-6 }) {
            for i in objects.indices { objects[i].layer = Swift.min(100, objects[i].layer + 1); if let t = objects[i].lens?.target, t > 0 { objects[i].lens?.target = Swift.min(100, t + 1) } }
        }
    }
}
/// カメラの動きの見本。始めの状態を決め、終わりは今の置き方にする
enum Shot: String, CaseIterable, Identifiable {
    case push, pull, orbit, crane, spin, dive, around
    var id: String { rawValue }
    var label: String {
        switch self { case .push: return "ゆっくり寄る"; case .pull: return "近くから引く"; case .orbit: return "横から回り込む"; case .crane: return "上から降りてくる"; case .spin: return "回りながら寄る"; case .dive: return "遠くから飛び込む"; case .around: return "まわりを1周する" }
    }
    fileprivate var start: Pose {
        switch self {
        case .push: return Pose(z: -500)
        case .pull: return Pose(z: 600)
        case .orbit: return Pose(x: 0.55, z: 250)
        case .crane: return Pose(y: -0.9, z: 200)
        case .spin: return Pose(turn: -90, z: -900)
        case .dive: return Pose(z: -6000)
        case .around: return Pose(roundY: -360)
        }
    }
}
extension VisualObject {
    mutating func film(_ s: Shot) {
        keys.removeAll { $0.part == .move || $0.part == .turn || $0.part == .round }
        let e = s == .around ? Ease(kind: .linear) : s == .push ? Ease(kind: .sine, side: .both) : Ease(kind: s == .dive ? .expo : .cubic, side: .out)
        for p in s == .around ? [Part.round] : s.start.turn == 0 ? [Part.move] : [.move, .turn] { keys += [KeyFrame(at: 0, part: p, pose: s.start.only(p), ease: e), KeyFrame(at: length, part: p, pose: Pose(), ease: e)] }
        keys.sort { $0.at < $1.at }
    }
}
