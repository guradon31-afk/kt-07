import Foundation

enum Typeface: String, Codable, CaseIterable, Identifiable {
    case gothic, bold, rounded, serif
    var id: String { rawValue }
    var label: String { switch self { case .gothic: return "ゴシック"; case .bold: return "極太ゴシック"; case .rounded: return "丸ゴシック"; case .serif: return "明朝" } }
}
struct Paint: Codable, Hashable { var r = 1.0, g = 1.0, b = 1.0 }
/// 複数行の文字のそろえ方
enum Lineup: String, Codable, CaseIterable, Identifiable {
    case left, center, right
    var id: String { rawValue }
    var icon: String { switch self { case .left: return "text.alignleft"; case .center: return "text.aligncenter"; case .right: return "text.alignright" } }
}
/// 縁の外側にもう1本つける縁
struct Rim: Codable, Hashable { var on = false, color = Paint(), width = 0.08 }
/// 影。長さはどれも文字の大きさに対する割合
struct Shade: Codable, Hashable {
    var on = false, color = Paint(r: 0, g: 0, b: 0)
    var x = 0.06, y = 0.06, blur = 0.06, opacity = 0.7
}
/// 1文字ずつ出す
struct Typing: Codable, Hashable {
    enum Style: String, Codable, CaseIterable, Identifiable {
        case cut, fade, rise, fall, pop, slam
        var id: String { rawValue }
        var label: String {
            switch self {
            case .cut: return "ぱっと出す"
            case .fade: return "ふわっと出す"
            case .rise: return "下から"
            case .fall: return "上から"
            case .pop: return "小さい状態から弾む"
            case .slam: return "大きい状態から"
            }
        }
    }
    var on = false
    var style = Style.cut
    var each = 0.08                 // 次の文字が出るまで（秒）
    var fade = 0.2                  // 1文字が出きるまで（秒）
    var skip = 0.0                  // 分割した後ろ側で、すでに過ぎている時間

    private var span: Double { style == .cut ? 0 : Swift.max(0.001, fade) }
    func total(_ letters: Int) -> Double { Double(Swift.max(0, letters - 1)) * Swift.max(0, each) + span }
    /// 出始めてからの時刻。同じ絵になる時刻はまとめる。全部出ていればnil
    func reveal(_ t: Double, _ letters: Int) -> Double? {
        guard on, letters > 0 else { return nil }
        let t = Swift.max(0, t) + skip
        guard t + 1e-6 < total(letters) else { return nil }
        if style == .cut { return Double(Int(t / each + 1e-6)) }          // 何文字目まで出たか
        return (t * 60).rounded() / 60
    }
    struct Pose: Equatable { var opacity = 1.0, scale = 1.0, y = 0.0; var still: Bool { scale == 1 && y == 0 } }
    /// i文字目の様子。まだ出ていなければnil。yは文字の大きさに対する割合（下が正）
    func pose(_ i: Int, _ at: Double) -> Pose? {
        if style == .cut { return Double(i) <= at ? Pose() : nil }
        let p = (at - Double(i) * Swift.max(0, each)) / span
        if p >= 1 { return Pose() }
        if p <= 0 { return nil }
        let k = 1 - pow(1 - p, 3), o = min(1, p * 2)
        switch style {
        case .cut, .fade: return Pose(opacity: p)
        case .rise: return Pose(opacity: o, y: 0.5 * (1 - k))
        case .fall: return Pose(opacity: o, y: -0.5 * (1 - k))
        case .pop: let q = p - 1; return Pose(opacity: o, scale: Swift.max(0.05, 1 + 2.70158 * q * q * q + 1.70158 * q * q))
        case .slam: return Pose(opacity: o, scale: 1 + 1.2 * (1 - k))
        }
    }
    /// 動きがはみ出す分の余白（横、縦）
    var room: (Double, Double) {
        guard on else { return (0, 0) }
        switch style { case .cut, .fade: return (0, 0); case .rise, .fall: return (0, 0.5); case .pop: return (0.08, 0.08); case .slam: return (0.6, 0.6) }
    }
}
struct Caption: Codable, Hashable {
    var text = "テキスト"
    var face = Typeface.bold
    var font: String?               // 入れたフォントなどの名前。見つからないときはfaceで描く
    var size = 0.12                 // 画面の高さに対する文字の大きさ
    var color = Paint(), edge = Paint(r: 0, g: 0, b: 0)
    var width = 0.12                // 縁の太さ（文字の大きさに対する割合）
    var spacing = 0.0
    var lineup = Lineup.center
    var leading = 0.1               // 行の間（文字の大きさに対する割合）
    var tall = false                // 縦書き
    var rim = Rim(), shade = Shade(), typing = Typing()
}
extension Caption {
    /// 1文字ずつ出すときに数える文字。空白と改行は待たずに飛ばす
    var letters: [Range<String.Index>] {
        text.indices.filter { !text[$0].isWhitespace }.map { $0..<text.index(after: $0) }
    }
}
