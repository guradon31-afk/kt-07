import Foundation

enum ObjectKind: String, Codable, CaseIterable { case movie, image, text, shape }
enum Figure: String, Codable, CaseIterable, Identifiable {
    case square, round
    var id: String { rawValue }
    var label: String { self == .square ? "四角" : "丸" }
}
enum Typeface: String, Codable, CaseIterable, Identifiable {
    case gothic, bold, rounded, serif
    var id: String { rawValue }
    var label: String { switch self { case .gothic: return "ゴシック"; case .bold: return "極太ゴシック"; case .rounded: return "丸ゴシック"; case .serif: return "明朝" } }
}
struct Paint: Codable, Hashable { var r = 1.0, g = 1.0, b = 1.0 }
struct Caption: Codable, Hashable {
    var text = "テキスト"
    var face = Typeface.bold
    var size = 0.12                 // 画面の高さに対する文字の大きさ
    var color = Paint(), edge = Paint(r: 0, g: 0, b: 0)
    var width = 0.12                // 縁の太さ（文字の大きさに対する割合）
    var spacing = 0.0
}
/// 始まりから終わりまでかけて変わる量
struct Travel: Codable, Equatable {
    var on = false
    var x = 0.0, y = 0.0            // 画面に対する割合
    var scale = 1.0, turn = 0.0, opacity = 1.0
    var ease = Ease(kind: .linear)
}

/// レイヤーに置くもの。音のトラックとは関係なく動く
struct VisualObject: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var kind = ObjectKind.movie
    var layer = 1                   // 大きいほど手前
    var beat = 0.0, length = 4.0    // 拍
    var hidden = false
    var media: UUID?
    var offset = 0.0, speed = 1.0   // 元の動画の開始位置（秒）と速さ
    var reverse = false, loop = false
    var sound = true, volume = 0.0  // 動画の音も鳴らす
    var video = TrackVideo()        // 位置と大きさ、出だしの動き
    var flipX = false, flipY = false, turn = 0.0
    var leave = Motion(scale: 1, opacity: 0, ease: Ease(kind: .sine, side: .in))        // 消えるときの動き
    var travel = Travel()
    var caption = Caption()
    var figure = Figure.square, color = Paint()
}

extension Project {
    static let voiceOver = UUID(uuid: (75, 105, 116, 101, 0, 0, 64, 0, 128, 0, 0, 0, 0, 0, 0, 1))

    /// レイヤーに置いた動画の音を、見えないトラックとして足したもの
    var sounding: Project {
        let list = objects.compactMap { o -> Item? in
            guard o.kind == .movie, o.sound, !o.hidden, o.length > 0, let m = media.first(where: { $0.id == o.media }), !m.silent else { return nil }
            var k = Take(name: o.name, media: m.id); k.method = .music; k.rate = o.speed; k.reverse = o.reverse; k.volume = o.volume
            k.offset = o.offset
            var i = Item(beat: o.beat, length: o.length, takes: [k]); i.id = o.id; i.loop = o.loop; i.overlap = .mix
            return i
        }
        guard !list.isEmpty else { return self }
        var p = self, t = Track(name: "動画の音", mode: .items)
        t.id = Self.voiceOver; t.items = list; p.tracks.append(t)
        return p
    }

    func cue(_ o: VisualObject) -> Cue? {
        let s = seconds(o.beat), e = seconds(o.beat + o.length)
        guard e > s, !o.hidden else { return nil }
        guard o.kind == .movie else { return Cue(start: s, end: e, note: e, index: 0, media: o.media ?? o.id, from: 0, speed: 0, low: 0, high: 1) }
        guard let m = media.first(where: { $0.id == o.media }), m.hasVideo else { return nil }
        let from = o.reverse ? m.duration - o.offset : o.offset
        return Cue(start: s, end: e, note: e, index: 0, media: m.id, from: from, speed: o.reverse ? -o.speed : o.speed, low: 0, high: m.duration, loop: o.loop)
    }

    /// 空いているレイヤーのうち、一番奥
    func freeLayer(_ from: Double, _ to: Double) -> Int {
        for l in 1...100 where !objects.contains(where: { $0.layer == l && $0.beat < to - 1e-6 && $0.beat + $0.length > from + 1e-6 }) { return l }
        return 100
    }

    /// その拍で2つに分ける。映像の位置も動きもつながったままにする
    func split(_ o: VisualObject, at b: Double) -> (VisualObject, VisualObject)? {
        guard b > o.beat + 1e-6, b < o.beat + o.length - 1e-6 else { return nil }
        var l = o, r = o
        l.length = b - o.beat; r.id = UUID(); r.beat = b; r.length = o.beat + o.length - b
        r.offset += (seconds(b) - seconds(o.beat)) * o.speed
        l.leave.on = false; r.video.motion.on = false
        if o.travel.on {
            let g = o.travel, whole = seconds(o.beat + o.length) - seconds(o.beat), e = g.ease.at((seconds(b) - seconds(o.beat)) / whole)
            let k = 1 + (g.scale - 1) * e, a = 1 + (g.opacity - 1) * e
            l.travel = Travel(on: true, x: g.x * e, y: g.y * e, scale: k, turn: g.turn * e, opacity: a, ease: g.ease)
            r.video.x += g.x * e; r.video.y += g.y * e; r.turn += g.turn * e; r.video.opacity *= a
            r.resize(Swift.max(0.01, k))
            r.travel = Travel(on: true, x: g.x * (1 - e), y: g.y * (1 - e), scale: g.scale / Swift.max(0.01, k), turn: g.turn * (1 - e), opacity: a > 0.001 ? g.opacity / a : 1, ease: g.ease)
        }
        return (l, r)
    }
}

extension VisualObject {
    /// 中心を動かさずに大きさを変える
    mutating func resize(_ k: Double) {
        video.x -= video.w * (k - 1) / 2; video.y -= video.h * (k - 1) / 2
        video.w *= k; video.h *= k; caption.size *= k
    }
    /// 元の形のまま、画面に収まる枠にする
    mutating func fit(_ sw: Double, _ sh: Double, _ s: VideoSettings) {
        guard sw > 0, sh > 0 else { return }
        let k = Swift.min(Double(s.width) / sw, Double(s.height) / sh)
        video.w = sw * k / Double(s.width); video.h = sh * k / Double(s.height)
        video.x = (1 - video.w) / 2; video.y = (1 - video.h) / 2
    }
}
