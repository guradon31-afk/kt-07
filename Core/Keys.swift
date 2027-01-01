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
    var tiltX = 0.0, tiltY = 0.0
    var aimX = 0.0, aimY = 0.0, aimZ = 0.0, fov = 0.0, haze = 0.0        // カメラの見ている点・視野角・ぼけ
    var roundX = 0.0, roundY = 0.0          // カメラが、見ている点のまわりを回る角度
    func mix(_ o: Pose, _ k: Double) -> Pose {
        func m(_ a: Double, _ b: Double) -> Double { a + (b - a) * k }
        var n = Pose(x: m(x, o.x), y: m(y, o.y), scale: max(0.001, m(scale, o.scale)), wide: max(0.001, m(wide, o.wide)), turn: m(turn, o.turn), opacity: max(0, min(1, m(opacity, o.opacity))),
                    zoom: max(0.05, m(zoom, o.zoom)), panX: m(panX, o.panX), panY: m(panY, o.panY), blur: max(0, m(blur, o.blur)),
                    z: m(z, o.z), skewX: m(skewX, o.skewX), skewY: m(skewY, o.skewY))
        for f in [\Pose.tiltX, \.tiltY, \.aimX, \.aimY, \.aimZ, \.fov, \.haze, \.roundX, \.roundY] { n[keyPath: f] = m(self[keyPath: f], o[keyPath: f]) }
        return n
    }
}
/// キーを別々に打てる項目。all は前の版の、全部をまとめて持つキー
enum Part: String, Codable, CaseIterable, Identifiable {
    case all, move, size, turn, skew, clear, frame, blur, tilt, aim, lens, round
    var id: String { rawValue }
    static let each: [Part] = [.move, .size, .turn, .tilt, .skew, .clear, .frame, .blur]
    /// その種類のものに意味のある項目
    static func fit(_ k: ObjectKind?) -> [Part] { k == .camera ? [.move, .round, .aim, .turn, .lens] : k == .group ? [.move, .size, .turn, .tilt, .clear, .blur] : each }
    var label: String {
        switch self { case .all: return "全部"; case .move: return "位置"; case .size: return "大きさ"; case .turn: return "回転"; case .skew: return "傾斜"; case .clear: return "不透明度"; case .frame: return "枠の中"; case .blur: return "ぼかし"; case .tilt: return "立体回転"; case .aim: return "見る点"; case .lens: return "視野角・ぼけ"; case .round: return "まわりを回る" }
    }
    private static let fields: [Part: [WritableKeyPath<Pose, Double>]] = [
        .move: [\.x, \.y, \.z], .size: [\.scale, \.wide], .turn: [\.turn], .skew: [\.skewX, \.skewY], .clear: [\.opacity], .frame: [\.zoom, \.panX, \.panY], .blur: [\.blur],
        .tilt: [\.tiltX, \.tiltY], .aim: [\.aimX, \.aimY, \.aimZ], .lens: [\.fov, \.haze], .round: [\.roundX, \.roundY],
    ]
    var fields: [WritableKeyPath<Pose, Double>] { self == .all ? Part.each.flatMap(\.fields) : Part.fields[self]! }
}
extension Pose {
    /// その項目だけを写す
    mutating func take(_ p: Part, _ o: Pose) { if p == .all { self = o } else { for f in p.fields { self[keyPath: f] = o[keyPath: f] } } }
    func only(_ p: Part) -> Pose { var n = Pose(); n.take(p, self); return n }
}
struct KeyFrame: Codable, Equatable, Identifiable {
    var id = UUID()
    var at = 0.0                    // 置いたものの先頭からの拍
    var part = Part.all             // どの項目のキーか。poseのほかの項目は使わない
    var pose = Pose()
    var ease = Ease(kind: .linear)  // 次のキーまでの動き方
    var from = 0.0, to = 1.0        // 途中で分けたとき、動き方のどの部分を使うか

    func progress(_ u: Double) -> Double {
        let a = ease.at(from), b = ease.at(to)
        if abs(b - a) < 1e-9 { return u }
        return (ease.at(from + (to - from) * u) - a) / (b - a)
    }
}
/// 項目ごとに、時刻 t の状態を求めて合わせる。times は各キーの時刻
func mixed(_ keys: [KeyFrame], _ times: [Double], _ t: Double) -> Pose {
    var out = Pose()
    guard !keys.isEmpty, keys.count == times.count else { return out }
    for p in Part.allCases {
        var a: Int?, b: Int?                    // 直前と直後のキー
        for i in keys.indices where keys[i].part == p { if times[i] <= t { a = i } else { b = i; break } }
        if let a, let b { out.take(p, keys[a].pose.mix(keys[b].pose, keys[a].progress((t - times[a]) / max(1e-9, times[b] - times[a])))) }
        else if let i = a ?? b { out.take(p, keys[i].pose) }
    }
    return out
}

extension VisualObject {
    /// 先頭から b 拍目の状態
    func pose(_ b: Double) -> Pose { mixed(keys, keys.map(\.at), b) }
    func keys(_ p: Part) -> [KeyFrame] { keys.filter { $0.part == p } }
    func has(_ p: Part) -> Bool { keys.contains { $0.part == p } }
    /// b 拍目に、その項目のキーを用意して番号を返す。動きは変わらない
    @discardableResult
    mutating func addKey(_ b: Double, _ p: Part = .all) -> Int {
        let mine = keys.indices.filter { keys[$0].part == p }
        if let i = mine.first(where: { abs(keys[$0].at - b) < 0.02 }) { return i }
        var n = KeyFrame(at: b, part: p, pose: pose(b).only(p))
        let next = mine.first { keys[$0].at > b }, last = mine.last { keys[$0].at < b }
        if let l = last, let r = next {
            let u = (b - keys[l].at) / (keys[r].at - keys[l].at), m = keys[l].from + (keys[l].to - keys[l].from) * u
            n.ease = keys[l].ease; n.from = m; n.to = keys[l].to; keys[l].to = m
        } else if let k = last ?? next { n.ease = keys[k].ease }
        let i = keys.firstIndex { $0.at > b } ?? keys.count
        keys.insert(n, at: i)
        return i
    }
    /// 消す。項目の最後の1つなら、その状態を元の設定に残す
    mutating func removeKey(_ id: UUID) {
        guard let i = keys.firstIndex(where: { $0.id == id }) else { return }
        let k = keys.remove(at: i)
        if let l = keys.indices.last(where: { $0 < i && keys[$0].part == k.part }) { keys[l].from = 0; keys[l].to = 1 }
        if k.part != .all, !has(k.part) { fold(k.part, k.pose) }
    }
    /// 項目のキーを全部消し、b 拍目の状態を残す
    mutating func clearKeys(_ p: Part, at b: Double) {
        guard has(p) else { return }
        let now = pose(b); keys.removeAll { $0.part == p }; fold(p, now)
    }
    /// 動かない項目を、置いたもの自身の設定に移す
    private mutating func fold(_ part: Part, _ p: Pose) {
        switch part {
        case .all: break
        case .move: video.x += p.x; video.y += p.y; z += p.z
        case .size:
            let cx = video.x + video.w / 2, cy = video.y + video.h / 2
            video.w *= p.scale * p.wide; video.h *= p.scale; video.x = cx - video.w / 2; video.y = cy - video.h / 2; caption.size *= p.scale
        case .turn: turn += p.turn
        case .skew: skewX += p.skewX; skewY += p.skewY
        case .clear: video.opacity *= p.opacity
        case .frame: video.zoom *= p.zoom; video.panX = max(-1, min(1, video.panX + p.panX)); video.panY = max(-1, min(1, video.panY + p.panY))
        case .blur: video.look.blur += p.blur
        case .tilt: tiltX += p.tiltX; tiltY += p.tiltY
        case .aim: lens?.aimX += p.aimX; lens?.aimY += p.aimY; lens?.aimZ += p.aimZ
        case .lens: lens?.fov += p.fov; lens?.haze += p.haze
        case .round: lens?.roundX += p.roundX; lens?.roundY += p.roundY
        }
    }
    /// b 拍目に画面で見える枠
    func shown(_ b: Double) -> TrackVideo {
        if keys.isEmpty, z == 0 { return video }
        let p = pose(b); var v = video, cx = v.x + v.w / 2 + p.x, cy = v.y + v.h / 2 + p.y
        let f = depth(z + p.z); cx = 0.5 + (cx - 0.5) * f; cy = 0.5 + (cy - 0.5) * f
        v.w *= p.scale * p.wide * f; v.h *= p.scale * f; cx -= v.w / 2; cy -= v.h / 2; v.x = cx; v.y = cy
        return v
    }
    /// 前の版の「移動」と、全部をまとめたキーを、項目ごとのキーに直す
    mutating func adopt() {
        travelToKeys()
        let old = keys(.all)
        guard !old.isEmpty else { return }
        keys.removeAll { $0.part == .all }
        for p in Part.each where !has(p) {
            let moves = old.contains { $0.pose.only(p) != old[0].pose.only(p) }
            // 文字の横だけの伸びは、元の設定では表せない
            if !moves, !(p == .size && kind == .text && old[0].pose.wide != 1) { fold(p, old[0].pose); continue }
            for k in old { var n = k; n.id = UUID(); n.part = p; n.pose = k.pose.only(p); keys.append(n) }
        }
        keys.sort { $0.at < $1.at }
    }
    private mutating func travelToKeys() {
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
    var filters: [Filter]?                  // 上から順に重ねがけする効果
    var solid: Solid?                       // 立体化
    var smear: Smear?                       // 動きの尾（モーションブラー）
    var added: [Basic]?                     // 一覧に足した効果
    var resting: [Basic]?                   // 切ってある効果
    var chain: [Filter] { (filters ?? []).filter(\.on) }
    /// 画素の計算が要るか
    var paints: Bool { bright != 0 || contrast != 1 || saturation != 1 || hue != 0 || mono || blur > 0 || mosaic > 0 || key }
    /// 後ろが透けたり、隙間ができたりしうるか
    var opens: Bool { key || left > 0 || top > 0 || right > 0 || bottom > 0 || blend != .normal || shakeX != 0 || shakeY != 0 || !chain.isEmpty }
    func shake(_ t: Double) -> (Double, Double) {
        guard shakeX != 0 || shakeY != 0 else { return (0, 0) }
        var h = UInt64(bitPattern: Int64((t * max(1, shakeRate)).rounded(.down))) &* 0x9E37_79B9_7F4A_7C15
        h ^= h >> 31; h = h &* 0xBF58_476D_1CE4_E5B9; h ^= h >> 29
        return ((Double(h & 0xffff) / 32767.5 - 1) * shakeX, (Double(h >> 16 & 0xffff) / 32767.5 - 1) * shakeY)
    }
}
