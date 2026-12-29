import Foundation

/// ある時点での位置や大きさ。置いた場所からの差で持つ
struct Pose: Codable, Equatable {
    var x = 0.0, y = 0.0            // 画面に対する割合
    var scale = 1.0, wide = 1.0     // 大きさと、横だけの伸び
    var turn = 0.0
    var opacity = 1.0
    var zoom = 1.0, panX = 0.0, panY = 0.0
    var blur = 0.0
    var z = 0.0, skewX = 0.0, skewY = 0.0
    func mix(_ o: Pose, _ k: Double) -> Pose {
        func m(_ a: Double, _ b: Double) -> Double { a + (b - a) * k }
        return Pose(x: m(x, o.x), y: m(y, o.y), scale: max(0.001, m(scale, o.scale)), wide: max(0.001, m(wide, o.wide)), turn: m(turn, o.turn), opacity: max(0, min(1, m(opacity, o.opacity))),
                    zoom: max(0.05, m(zoom, o.zoom)), panX: m(panX, o.panX), panY: m(panY, o.panY), blur: max(0, m(blur, o.blur)),
                    z: m(z, o.z), skewX: m(skewX, o.skewX), skewY: m(skewY, o.skewY))
    }
}
struct KeyFrame: Codable, Equatable, Identifiable {
    var id = UUID()
    var at = 0.0                    // 置いたものの先頭からの拍
    var pose = Pose()
    var ease = Ease(kind: .linear)  // 次のキーまでの動き方
    var from = 0.0, to = 1.0        // 途中で分けたとき、動き方のどの部分を使うか

    func progress(_ u: Double) -> Double {
        let a = ease.at(from), b = ease.at(to)
        if abs(b - a) < 1e-9 { return u }
        return (ease.at(from + (to - from) * u) - a) / (b - a)
    }
}

extension VisualObject {
    /// 先頭から b 拍目の状態
    func pose(_ b: Double) -> Pose {
        guard let f = keys.first, let l = keys.last else { return Pose() }
        if b <= f.at { return f.pose }
        if b >= l.at { return l.pose }
        let i = keys.lastIndex { $0.at <= b }!, k = keys[i], n = keys[i + 1]
        return k.pose.mix(n.pose, k.progress((b - k.at) / max(1e-9, n.at - k.at)))
    }
    /// b 拍目にキーを用意して、その番号を返す。動きは変わらない
    @discardableResult
    mutating func addKey(_ b: Double) -> Int {
        if let i = keys.firstIndex(where: { abs($0.at - b) < 0.02 }) { return i }
        var n = KeyFrame(at: b, pose: pose(b))
        let i = keys.firstIndex { $0.at > b } ?? keys.count
        if i > 0, i < keys.count {
            let u = (b - keys[i - 1].at) / (keys[i].at - keys[i - 1].at), m = keys[i - 1].from + (keys[i - 1].to - keys[i - 1].from) * u
            n.ease = keys[i - 1].ease; n.from = m; n.to = keys[i - 1].to; keys[i - 1].to = m
        } else if i > 0 { n.ease = keys[i - 1].ease } else if let f = keys.first { n.ease = f.ease }
        keys.insert(n, at: i)
        return i
    }
    mutating func removeKey(_ id: UUID) {
        guard let i = keys.firstIndex(where: { $0.id == id }) else { return }
        keys.remove(at: i)
        if i > 0 { keys[i - 1].from = 0; keys[i - 1].to = 1 }
    }
    /// b 拍目に画面で見える枠
    func shown(_ b: Double) -> TrackVideo {
        if keys.isEmpty, z == 0 { return video }
        let p = pose(b); var v = video, cx = v.x + v.w / 2 + p.x, cy = v.y + v.h / 2 + p.y
        let f = depth(z + p.z); cx = 0.5 + (cx - 0.5) * f; cy = 0.5 + (cy - 0.5) * f
        v.w *= p.scale * p.wide * f; v.h *= p.scale * f; cx -= v.w / 2; cy -= v.h / 2; v.x = cx; v.y = cy
        return v
    }
    /// 前の版の「移動」をキーに直す
    mutating func adopt() {
        guard travel.on, keys.isEmpty else { return }
        keys = [KeyFrame(at: 0, ease: travel.ease), KeyFrame(at: length, pose: Pose(x: travel.x, y: travel.y, scale: travel.scale, turn: travel.turn, opacity: travel.opacity), ease: travel.ease)]
        travel = Travel()
    }
}

// MARK: 見た目の効果

enum Blend: String, Codable, CaseIterable, Identifiable {
    case normal, add, multiply, screen
    var id: String { rawValue }
    var number: Int32 { switch self { case .normal: return 0; case .add: return 1; case .multiply: return 2; case .screen: return 3 } }
    var label: String { switch self { case .normal: return "通常"; case .add: return "加算（光る）"; case .multiply: return "乗算（暗く重ねる）"; case .screen: return "スクリーン" } }
}
struct Look: Codable, Equatable {
    var bright = 0.0, contrast = 1.0, saturation = 1.0, hue = 0.0
    var mono = false, tone = Paint()
    var blur = 0.0, mosaic = 0.0            // 画面の高さに対する割合
    var key = false, keyColor = Paint(r: 0, g: 1, b: 0), keyRange = 0.3, keySoft = 0.1
    var left = 0.0, top = 0.0, right = 0.0, bottom = 0.0       // 切り落とす割合
    var blend = Blend.normal
    var shadow = false, shadowX = 0.012, shadowY = 0.02, shadowAlpha = 0.5
    var shakeX = 0.0, shakeY = 0.0, shakeRate = 20.0
    var across = 1, down = 1                // 並べる数
    /// 画素の計算が要るか
    var paints: Bool { bright != 0 || contrast != 1 || saturation != 1 || hue != 0 || mono || blur > 0 || mosaic > 0 || key }
    /// 後ろが透けたり、隙間ができたりしうるか
    var opens: Bool { key || left > 0 || top > 0 || right > 0 || bottom > 0 || blend != .normal || shakeX != 0 || shakeY != 0 }
    func shake(_ t: Double) -> (Double, Double) {
        guard shakeX != 0 || shakeY != 0 else { return (0, 0) }
        var h = UInt64(bitPattern: Int64((t * max(1, shakeRate)).rounded(.down))) &* 0x9E37_79B9_7F4A_7C15
        h ^= h >> 31; h = h &* 0xBF58_476D_1CE4_E5B9; h ^= h >> 29
        return ((Double(h & 0xffff) / 32767.5 - 1) * shakeX, (Double(h >> 16 & 0xffff) / 32767.5 - 1) * shakeY)
    }
}
