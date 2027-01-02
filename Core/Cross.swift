import Foundation
#if canImport(Net)
import Net
#endif

/// 場面の切り替え。下のレイヤーの映像をまとめてゆがませ、切り替わる瞬間を隠す
struct Cross: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case lens, zoom, spin, glitch, rush
        var id: String { rawValue }
        var label: String { switch self { case .lens: return "レンズズーム"; case .zoom: return "ズームブラー"; case .spin: return "回転"; case .glitch: return "グリッチ"; case .rush: return "ワープグリッチ" } }
        var note: String {
            switch self {
            case .lens: return "端ほど強く引き伸ばされながら吸い込まれ、次の映像が放射状のブラーから戻ります"
            case .zoom: return "寄っていき、次の映像も同じ向きに寄りながら止まります"
            case .spin: return "回りながら切り替わり、次の映像も同じ向きに回って止まります"
            case .glitch: return "細い横の帯と赤・緑・青がばらばらにずれ、切り替わりに向けて激しくなってから戻ります"
            case .rush: return "色の破片と帯のずれが出ながら横へ加速して流れ、レンズで1点まで吸い込まれます。次の映像は、強い色ずれのまま滑り込んで落ち着きます"
            }
        }
        /// 置いたときの長さの半分（秒）
        var half: Double { switch self { case .lens: return 1; case .glitch: return 1.0 / 3; case .rush: return 44.0 / 60; default: return 0.5 } }
    }
    var kind = Kind.lens
    var cut = 0.5               // 全体のどこで切り替わるか
    var power = 1.0             // 動きの強さ
    var blur = 1.0, dim = 1.0   // ブラーと、切り替わった直後の暗さ
    var x = 0.5, y = 0.5        // 中心
    var back = false            // 向きを逆にする
    var flash: Bool?            // ワープグリッチで、一瞬だけ前の映像に戻る（nilは入）

    /// 手本（60分の1秒きざみ）の何コマ目か。20で始まり、55で一番吸い込まれ、66で切り替わり、108で終わる
    private func frame(_ u: Double) -> Double { let c = Swift.max(0.05, min(0.95, cut)); return u < c ? 66 - 46 * (c - u) / c : 66 + 42 * (u - c) / (1 - c) }
    /// 始まってから sec 秒の今、前の映像を見せるか。見せるなら、切り替わる時刻（秒）を返す
    func glance(_ sec: Double, length: Double, fps: Double) -> Double? {
        guard kind == .rush, flash != false, length > 0 else { return nil }
        let c = Swift.max(0.05, min(0.95, cut)) * length, a = c + (length - c) * 8 / 42
        return sec >= a && sec < a + Swift.max(1.0 / 30, 1 / Swift.max(1, fps)) - 1e-6 ? c : nil
    }

    /// u は全体の進み具合（0〜1）、at は始まってからの秒
    func warp(_ u: Double, at sec: Double = 0) -> Warp {
        let c = Swift.max(0.05, min(0.95, cut)), before = u < c
        // 切り替わりから離れるほど1に近い
        let x1: Double = Swift.max(0.004, min(1, before ? (c - u) / c : (u - c) / (1 - c))), near: Double = 1 - x1
        var w = Warp(cx: x, cy: y)
        switch kind {
        case .lens where before != back:
            // 手本の動画を測った値に合わせた曲線
            w.lens = 0.42 * (1 / x1 - x1 * x1) * power
            w.shrink = 1 / (1 + 0.68 * pow(near, 1.35) * power)
            w.blur = Swift.max(0, 0.05 - x1) * 24 * blur
        case .lens:
            w.lens = 0.6 * (pow(x1, -1.15) - x1) * power
            let pull: Double = pow(w.lens, 0.8)
            w.shrink = 1 + 0.28 * pull; w.blur = min(1.5, 0.026 * pull) * blur
        case .zoom:
            let k: Double = near * near * near * power
            w.shrink = exp((before != back ? -1.6 : 1.1) * k); w.blur = 0.45 * near * near * blur * Swift.min(1, power)
        case .spin:
            let k: Double = near * near * near * power, side: Double = (before ? 1 : -1) * (back ? -1 : 1)
            w.turn = -side * k * .pi / 2; w.swirl = 0.5 * near * near * blur * (back ? -1 : 1) * Swift.min(1, power); w.shrink = 1 / (1 + 0.35 * near * near)
        case .glitch:
            // 手本を測った値。ずれの散らばりは画面の幅の約2%から7.5%まで増える。模様は1/30秒ごとに変わる
            if near > 1e-6 { w.glitch = Glitch(spread: (0.012 + 0.065 * pow(near, 0.6)) * power, tint: (0.6 + 0.4 * near) * blur, seed: Int((sec * 30).rounded(.down))) }
            return w
        case .rush: return rush(frame(Swift.max(0, Swift.min(1, u))))
        }
        if !before { w.gain = 1 - 0.23 * Swift.max(0, 1 - x1 / 0.65) * dim }
        return w
    }
    private func rush(_ f: Double) -> Warp {
        var w = Warp(cx: x, cy: y); guard f > 20.5, f < 107.5 else { return w }
        let p = (f - 20) / 35, d = f - 55, first = d < 0, side: Double = back ? -1 : 1, fade = Swift.min(1, (108 - f) / 10), late = Swift.max(0, f - 66)
        // 横への流れ。だんだん速くなり、次の映像は反対側から入って止まる
        let go: Double = first ? 0.42 * pow(p, 2.2) + 0.12 * pow(p, 8) : -0.33 * exp(-(f - 66) / 6.6) * fade
        let smear: Double = first ? 0.1 * pow(p, 4) : 0.055 * exp(-late / 3)
        let split: Double = first ? 0.022 * pow(p, 3) : 0.035 * exp(-Swift.max(0, f - 78) / 6.5) * fade
        let looks: [[Double]] = [[1, 0, -1], [-0.5, 0.8, -0.5], [-0.5, 0.8, -0.5], [1, -0.6, -0.6], [1, 0.9, -1], [1, 0, -1], [-1, 0.2, 0.8]]
        let t = looks[f < 66 ? 0 : 1 + Int(late / 4) % (looks.count - 1)].map { Float($0 * split * blur) }
        w.slide = Slide(shift: go * side * power, spread: smear * blur, tint: t)
        // 画面いっぱいに広がるレンズ
        let pull = first ? 18 / (d * d) - 0.25 : 65 / (d * d) - 0.25
        w.lens = abs(d) < 1.6 ? 400 : Swift.max(0, pull) * power; w.blur = Swift.min(0.35, w.lens * 0.06) * blur
        // 帯のずれ。動かない帯を多く残す
        let wild: Double = first ? 0.05 * pow(Swift.max(0, p - 0.2), 1.2) : 0.05 * exp(-Swift.max(0, f - 80) / 8) * fade
        if wild > 0.0005, abs(d) > 3 { w.glitch = Glitch(spread: wild * power, tint: 0, seed: first ? 7000 + Int(f / 8) : 7100 + Int(f / 4), calm: first ? 0.75 : 0.7) }
        w.streaks = Shard.streaks(f, dim)
        w.shards = Shard.set(f, dim)
        return w
    }
}
/// 横への流れと、赤・緑・青のずれ。画面の幅に対する割合
struct Slide: Equatable { var shift: Double, spread: Double, tint: [Float] }
/// あざやかな一色の細い四角
struct Shard: Equatable {
    var x: Double, y: Double, w: Double, h: Double, r: Double, g: Double, b: Double
    /// 手本の何コマ目かで、出ているものを決める。多さは1が手本と同じ
    /// 横へ引き伸ばす筋。下の方ほど多い
    static func streaks(_ f: Double, _ much: Double) -> [Shard] {
        let first = f < 55, n: Double = first ? 46 * Swift.max(0, Swift.min(1, (f - 27) / 17)) : 14 * Swift.max(0, Swift.min(1, (96 - f) / 20))
        var z: UInt64 = (first ? 21 : 22 + UInt64(Swift.max(0, f - 55) / 8)) &* 0x9E37_79B9_7F4A_7C15
        func next() -> Double { z ^= z << 13; z ^= z >> 7; z ^= z << 17; return Double(z >> 11) / 9_007_199_254_740_992 }
        for _ in 0..<4 { _ = next() }
        return (0..<Int((n * Swift.max(0, much)).rounded())).map { _ in
            let y = 1 - pow(next(), 1.5), w = 0.04 + 0.3 * pow(next(), 1.5) * (first ? Swift.min(1, f / 44) : 0.7), h = 0.003 + 0.016 * pow(next(), 1.6), x = next() * 1.1 - 0.1
            return Shard(x: Swift.max(0, x), y: y, w: w, h: h, r: 0, g: 0, b: 0)
        }
    }
    static func set(_ f: Double, _ much: Double) -> [Shard] {
        let sets: [(Double, Double, Int, UInt64)] = [(20, 32, 19, 11), (32, 44, 17, 12), (44, 53, 8, 13), (57, 108, 18, 14)]
        guard let s = sets.first(where: { f >= $0.0 && f < $0.1 }) else { return [] }
        var z = s.3 &* 0x9E37_79B9_7F4A_7C15
        func next() -> Double { z ^= z << 13; z ^= z >> 7; z ^= z << 17; return Double(z >> 11) / 9_007_199_254_740_992 }
        for _ in 0..<4 { _ = next() }
        let paints: [(Double, Double, Double)] = [(1, 1, 1), (1, 1, 1), (1, 1, 1), (0.05, 1, 0.1), (0.1, 0.95, 1), (0.05, 0.05, 0.9), (0.95, 0.9, 0.05), (1, 0.1, 0.85), (0.95, 0.05, 0.2), (0.45, 0.1, 1)]
        var out: [Shard] = []
        for _ in 0..<Int((Double(s.2) * Swift.max(0, much)).rounded()) {
            let x = next(), y = next(), w = 0.008 + 0.06 * pow(next(), 1.6), h = 0.004 + 0.018 * pow(next(), 2), c = paints[Int(next() * 9.999)], stay = next(), twin = next()
            // 最後の組は、少しずつ消えていく
            if s.3 == 14, f > 76 + 31 * stay { continue }
            let grow = 1 + 0.4 * (f - s.0) / 12 * (s.3 == 14 ? 0 : 1)
            out.append(Shard(x: x, y: y, w: w * grow, h: h, r: c.0, g: c.1, b: c.2))
            if twin < 0.25 { out.append(Shard(x: x + w * grow * 1.25, y: y + h * 0.5, w: w * 0.6, h: h, r: c.0, g: c.1, b: c.2)) }
        }
        return out
    }
}
struct Warp: Equatable {
    var cx = 0.5, cy = 0.5, lens = 0.0, shrink = 1.0, turn = 0.0, blur = 0.0, swirl = 0.0, gain = 1.0
    var glitch: Glitch?, slide: Slide?, shards: [Shard] = [], streaks: [Shard] = []
    var idle: Bool { glitch == nil && streaks.isEmpty && slide == nil && shards.isEmpty && flat }
    /// ゆがみがない
    var flat: Bool { lens < 0.002 && abs(shrink - 1) < 0.0005 && abs(turn) < 0.0005 && blur < 0.002 && abs(swirl) < 0.002 && abs(gain - 1) < 0.002 }
}

/// 横の帯ずれと色ずれ
struct Glitch: Equatable {
    static let rows = 540, across = 40, down = 60
    var spread: Double, tint: Double, seed: Int
    var calm = 0.0              // 動かない帯の割合
    /// 段ごとのずれ、四角ごとのずれ、赤・緑・青のずれ。同じ seed なら、いつでも同じ模様になる
    func table() -> (rows: [Float], cells: [Float], tint: [Float]) {
        var s = UInt64(bitPattern: Int64(seed)) &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1
        func next() -> Double { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992 }
        func bell() -> Double { (next() + next() + next() + next() - 2) * 1.732 }        // 散らばりが1の釣り鐘形
        var r = [Float](repeating: 0, count: Self.rows), c = [Float](repeating: 0, count: Self.across * Self.down)
        // 大きい帯の中に、細かい帯が重なる
        for (tall, k) in calm > 0 ? [(52.0, 1.3), (13.0, 1.0)] : [(34.0, 0.6), (9.0, 0.6), (2.6, 0.53)] {
            var y = 0
            while y < r.count { let n = max(1, Int(-log(max(1e-6, next())) * tall)), v = Float(bell() * k * spread) * (calm > 0 && next() < calm ? 0 : 1); for i in y..<min(r.count, y + n) { r[i] += v }; y += n }
        }
        for _ in 0..<Int(26 * min(1, spread / 0.07)) {
            let x = Int(next() * Double(Self.across)), y = Int(next() * Double(Self.down)), w = 1 + Int(next() * 3), h = 1 + Int(next() * 2.5), v = Float(bell() * spread * 1.6)
            for j in y..<min(Self.down, y + h) { for i in x..<min(Self.across, x + w) { c[j * Self.across + i] = v } }
        }
        func side() -> Double { (next() < 0.5 ? -1 : 1) * (0.006 + 0.03 * next()) * tint }
        let a = side(), b = side(), g = next() < 0.35 ? side() : 0
        return (r, c, [Float(a), Float(g), Float(next() < 0.3 ? 0 : b)])
    }
}

extension Still {
    func glitch(_ k: Glitch, threads: Int) {
        let o = Still(w, h), t = k.table(), from = image, to = o.image
        t.rows.withUnsafeBufferPointer { r in t.cells.withUnsafeBufferPointer { c in t.tint.withUnsafeBufferPointer { q in
            nonisolated(unsafe) let r = r.baseAddress!, c = c.baseAddress!, q = q.baseAddress!
            DispatchQueue.concurrentPerform(iterations: threads) { n in kp_glitch(from, r, Int32(Glitch.rows), c, Int32(Glitch.across), Int32(Glitch.down), q, to, Int32(n), Int32(threads)) }
        } } }
        memcpy(bytes, o.bytes, w * h * 3 / 2)
    }
    /// 画面全体をゆがませる
    func bend(_ k: Warp, threads: Int) {
        if k.idle { return }
        if let g = k.glitch { glitch(g, threads: threads) }
        for s in k.streaks { kp_streak(image, s.x, s.y, s.x + s.w, s.y + s.h) }
        for s in k.shards {
            let y = 0.2126 * s.r + 0.7152 * s.g + 0.0722 * s.b
            kp_patch(image, s.x, s.y, s.x + s.w, s.y + s.h, Int32(16 + 219 * y), Int32(128 + 224 * (s.b - y) / 1.8556), Int32(128 + 224 * (s.r - y) / 1.5748))
        }
        if let s = k.slide, abs(s.shift) * Double(w) > 0.02 || s.spread * Double(w) > 1 || s.tint.contains(where: { abs($0) * Float(w) >= 0.5 }) {
            let o = Still(w, h), from = image, to = o.image
            DispatchQueue.concurrentPerform(iterations: threads) { n in s.tint.withUnsafeBufferPointer { kp_slide(from, s.shift, s.spread, $0.baseAddress!, to, Int32(n), Int32(threads)) } }
            memcpy(bytes, o.bytes, w * h * 3 / 2)
        }
        if k.flat { return }
        var q = kp_warp(cx: k.cx, cy: k.cy, lens: k.lens, shrink: k.shrink, turn: k.turn, blur: k.blur, swirl: k.swirl, gain: k.gain)
        let o = Still(w, h), twice = kp_smears(&q) != 0
        func run(_ s: kp_image, _ d: kp_image, _ step: Int32) {
            let p = q
            DispatchQueue.concurrentPerform(iterations: threads) { n in var p = p; kp_bend(s, &p, step, d, Int32(n), Int32(threads)) }
        }
        run(image, o.image, 0)
        if twice { run(o.image, image, 1) } else { memcpy(bytes, o.bytes, w * h * 3 / 2) }
    }
}

extension Project {
    /// b 拍に一番近い、映像の切り替わり目。離れていれば nil
    func seam(_ b: Double, within: Double) -> Double? {
        let t = seconds(b); var all = objects.filter { $0.kind != .cross && !$0.hidden }.flatMap { [seconds($0.beat), seconds($0.beat + $0.length)] }
        for k in tracks where k.video.on && hasFilm(k) { all += cues(k).map(\.start) }
        guard let n = all.filter({ $0 > 0.01 }).min(by: { abs($0 - t) < abs($1 - t) }), abs(n - t) <= within else { return nil }
        return beat(n)
    }
    /// 選んだ音声だけが鳴るプロジェクト。音符を送るMIDIは残す
    func only(_ ids: Set<UUID>) -> Project {
        var p = self
        for i in p.tracks.indices {
            p.tracks[i].solo = false
            if p.tracks[i].items.contains(where: { ids.contains($0.id) }) { p.tracks[i].items.removeAll { !ids.contains($0.id) } } else { p.tracks[i].toMaster = false }
        }
        return p
    }
}
