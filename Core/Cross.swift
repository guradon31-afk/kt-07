import Foundation
#if canImport(Net)
import Net
#endif

/// 場面の切り替え。下のレイヤーの映像をまとめてゆがませ、切り替わる瞬間を隠す
struct Cross: Codable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case lens, zoom, spin
        var id: String { rawValue }
        var label: String { switch self { case .lens: return "レンズズーム"; case .zoom: return "ズームブラー"; case .spin: return "回転" } }
        var note: String {
            switch self {
            case .lens: return "端ほど強く引き伸ばされながら吸い込まれ、次の映像が放射状のブラーから戻ります"
            case .zoom: return "寄っていき、次の映像も同じ向きに寄りながら止まります"
            case .spin: return "回りながら切り替わり、次の映像も同じ向きに回って止まります"
            }
        }
    }
    var kind = Kind.lens
    var cut = 0.5               // 全体のどこで切り替わるか
    var power = 1.0             // 動きの強さ
    var blur = 1.0, dim = 1.0   // ブラーと、切り替わった直後の暗さ
    var x = 0.5, y = 0.5        // 中心
    var back = false            // 向きを逆にする

    /// u は全体の進み具合（0〜1）
    func warp(_ u: Double) -> Warp {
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
        }
        if !before { w.gain = 1 - 0.23 * Swift.max(0, 1 - x1 / 0.65) * dim }
        return w
    }
}
struct Warp: Equatable {
    var cx = 0.5, cy = 0.5, lens = 0.0, shrink = 1.0, turn = 0.0, blur = 0.0, swirl = 0.0, gain = 1.0
    var idle: Bool { lens < 0.002 && abs(shrink - 1) < 0.0005 && abs(turn) < 0.0005 && blur < 0.002 && abs(swirl) < 0.002 && abs(gain - 1) < 0.002 }
}

extension Still {
    /// 画面全体をゆがませる
    func bend(_ k: Warp, threads: Int) {
        if k.idle { return }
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
