import Foundation

/// 数字で直すときの位置と大きさ。画面の画素で数え、位置は画面の中央からの距離
struct Spot: Equatable {
    var x = 0.0, y = 0.0, z = 0.0
    var w = 0.0, h = 0.0
    var turn = 0.0, skewX = 0.0, skewY = 0.0
    var opacity = 1.0
    var tiltX = 0.0, tiltY = 0.0
    var aimX = 0.0, aimY = 0.0, aimZ = 0.0
}
/// 奥行きによる縮み。手前（負）ほど大きい
func depth(_ z: Double) -> Double { 1024 / max(24, 1024 + z) }

extension VisualObject {
    /// b 拍目の状態
    func spot(_ b: Double, _ s: VideoSettings) -> Spot {
        let p = pose(b), sw = Double(s.width), sh = Double(s.height)
        return Spot(x: (video.x + video.w / 2 + p.x - 0.5) * sw, y: (video.y + video.h / 2 + p.y - 0.5) * sh, z: z + p.z,
                    w: video.w * p.scale * p.wide * sw, h: video.h * p.scale * sh,
                    turn: turn + p.turn, skewX: skewX + p.skewX, skewY: skewY + p.skewY, opacity: video.opacity * p.opacity,
                    tiltX: tiltX + p.tiltX, tiltY: tiltY + p.tiltY, aimX: (lens?.aimX ?? 0) + p.aimX, aimY: (lens?.aimY ?? 0) + p.aimY, aimZ: (lens?.aimZ ?? 0) + p.aimZ)
    }
    /// b 拍目の状態を変える。キーがあれば、その時刻のキーに書く。大きさは中心を動かさずに変わる
    mutating func setSpot(_ b: Double, _ s: VideoSettings, _ change: (inout Spot) -> Void) {
        let old = spot(b, s), sw = Double(s.width), sh = Double(s.height); var n = old; change(&n)
        guard n != old else { return }
        n.w = max(1, min(sw * 20, n.w)); n.h = max(1, min(sh * 20, n.h)); n.z = max(kind == .camera ? -100_000 : -1000, min(100_000, n.z))
        n.skewX = max(-85, min(85, n.skewX)); n.skewY = max(-85, min(85, n.skewY)); n.opacity = max(0, min(1, n.opacity))
        let kw = n.w / max(1e-6, old.w), kh = n.h / max(1e-6, old.h)
        let at = max(0, min(length, b))
        /// キーのある項目だけ、その時刻のキーに書く
        func key(_ p: Part) -> Int? { has(p) ? addKey(at, p) : has(.all) ? addKey(at, .all) : nil }
        if kw != 1 || kh != 1 {
            if let i = key(.size) { keys[i].pose.scale *= kh; keys[i].pose.wide *= kw / kh }
            else if kind == .text { resize(kw != 1 ? kw : kh) }
            else if kind == .group { let k = kw != 1 ? kw : kh; video.x -= video.w * (k - 1) / 2; video.y -= video.h * (k - 1) / 2; video.w *= k; video.h *= k }
            else { video.x -= video.w * (kw - 1) / 2; video.w *= kw; video.y -= video.h * (kh - 1) / 2; video.h *= kh }
        }
        if n.x != old.x || n.y != old.y || n.z != old.z {
            if let i = key(.move) { keys[i].pose.x += (n.x - old.x) / sw; keys[i].pose.y += (n.y - old.y) / sh; keys[i].pose.z += n.z - old.z }
            else { video.x += (n.x - old.x) / sw; video.y += (n.y - old.y) / sh; z = n.z }
        }
        if n.turn != old.turn { if let i = key(.turn) { keys[i].pose.turn += n.turn - old.turn } else { turn = n.turn } }
        if n.tiltX != old.tiltX || n.tiltY != old.tiltY {
            if let i = key(.tilt) { keys[i].pose.tiltX += n.tiltX - old.tiltX; keys[i].pose.tiltY += n.tiltY - old.tiltY } else { tiltX = n.tiltX; tiltY = n.tiltY }
        }
        if kind == .camera, n.aimX != old.aimX || n.aimY != old.aimY || n.aimZ != old.aimZ {
            if let i = key(.aim) { keys[i].pose.aimX += n.aimX - old.aimX; keys[i].pose.aimY += n.aimY - old.aimY; keys[i].pose.aimZ += n.aimZ - old.aimZ } else { lens?.aimX = n.aimX; lens?.aimY = n.aimY; lens?.aimZ = n.aimZ }
        }
        if n.skewX != old.skewX || n.skewY != old.skewY {
            if let i = key(.skew) { keys[i].pose.skewX += n.skewX - old.skewX; keys[i].pose.skewY += n.skewY - old.skewY } else { skewX = n.skewX; skewY = n.skewY }
        }
        if n.opacity != old.opacity {
            if let i = key(.clear) {
                // もとが透明だと割合で表せないので、もとの方を戻す
                if video.opacity < 0.001 { video.opacity = 1; for k in keys.indices { keys[k].pose.opacity = 0 } }
                keys[i].pose.opacity = max(0, min(1, n.opacity / video.opacity))
            } else { video.opacity = n.opacity }
        }
    }
}
extension Project {
    /// 置いたものの始まりと長さを、コマの番号にそろえて変える
    func frame(_ beat: Double) -> Int { Int((seconds(beat) * Double(video.fps)).rounded()) }
    func beat(frame: Int) -> Double { beat(Double(frame) / Double(Swift.max(1, video.fps))) }
}

extension VisualObject {
    /// b 拍目に見える中心（画面に対する割合）
    func center(_ b: Double) -> (x: Double, y: Double) { let v = shown(b); return (v.x + v.w / 2, v.y + v.h / 2) }
    /// 最初のキーから最後のキーまでに中心が通る道。動かないなら空
    func trail() -> [(x: Double, y: Double)] {
        let keys = has(.move) ? keys(.move) : keys(.all)
        guard keys.count > 1 else { return [] }
        var out = [center(keys[0].at)]
        for i in 1..<keys.count { let a = keys[i - 1].at, b = keys[i].at; for k in 1...24 { out.append(center(a + (b - a) * Double(k) / 24)) } }
        let f = out[0]
        return out.contains { abs($0.x - f.x) > 0.001 || abs($0.y - f.y) > 0.001 } ? out : []
    }
}
