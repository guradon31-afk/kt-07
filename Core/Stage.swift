import Foundation

// MARK: 動きの緩急

enum EaseKind: String, Codable, CaseIterable, Identifiable {
    case linear, sine, quad, cubic, quart, quint, expo, circ, back, elastic, bounce, curve
    var id: String { rawValue }
    var label: String {
        switch self {
        case .linear: return "一定"
        case .sine: return "Sine（弱い）"
        case .quad: return "Quad"
        case .cubic: return "Cubic"
        case .quart: return "Quart"
        case .quint: return "Quint"
        case .expo: return "Expo（強い）"
        case .circ: return "Circ"
        case .back: return "Back（行き過ぎて戻る）"
        case .elastic: return "Elastic（びよーん）"
        case .bounce: return "Bounce（跳ねる）"
        case .curve: return "自分で描く"
        }
    }
}
enum EaseSide: String, Codable, CaseIterable, Identifiable {
    case out, `in`, both
    var id: String { rawValue }
    var label: String { switch self { case .out: return "減速"; case .in: return "加速"; case .both: return "加速→減速" } }
}
struct Ease: Codable, Equatable {
    var kind = EaseKind.expo, side = EaseSide.out
    var x1 = 0.2, y1 = 0.9, x2 = 0.3, y2 = 1.0

    /// 進み具合 0〜1 を、動きの割合に直す
    func at(_ t: Double) -> Double {
        let t = max(0, min(1, t))
        if t == 0 || t == 1 || kind == .linear { return t }
        if kind == .curve { return bezier(t) }
        switch side {
        case .in: return rise(t)
        case .out: return 1 - rise(1 - t)
        case .both: return t < 0.5 ? rise(2 * t) / 2 : 1 - rise(2 - 2 * t) / 2
        }
    }
    private func rise(_ t: Double) -> Double {
        switch kind {
        case .sine: return 1 - cos(t * .pi / 2)
        case .quad: return t * t
        case .cubic: return t * t * t
        case .quart: return pow(t, 4)
        case .quint: return pow(t, 5)
        case .expo: return t <= 0 ? 0 : pow(2, 10 * t - 10)
        case .circ: return 1 - sqrt(max(0, 1 - t * t))
        case .back: return 2.70158 * t * t * t - 1.70158 * t * t
        case .elastic: return t <= 0 || t >= 1 ? t : -pow(2, 10 * t - 10) * sin((t * 10 - 10.75) * 2 * .pi / 3)
        case .bounce: return 1 - Ease.drop(1 - t)
        default: return t
        }
    }
    private static func drop(_ t: Double) -> Double {
        let n = 7.5625, d = 2.75
        if t < 1 / d { return n * t * t }
        if t < 2 / d { let u = t - 1.5 / d; return n * u * u + 0.75 }
        if t < 2.5 / d { let u = t - 2.25 / d; return n * u * u + 0.9375 }
        let u = t - 2.625 / d; return n * u * u + 0.984375
    }
    private func bezier(_ x: Double) -> Double {
        func b(_ a: Double, _ c: Double, _ s: Double) -> Double { let r = 1 - s; return 3 * r * r * s * a + 3 * r * s * s * c + s * s * s }
        let a = max(0, min(1, x1)), c = max(0, min(1, x2)); var lo = 0.0, hi = 1.0
        for _ in 0..<40 { let m = (lo + hi) / 2; if b(a, c, m) < x { lo = m } else { hi = m } }
        return b(y1, y2, (lo + hi) / 2)
    }
}

/// 音が鳴った瞬間の状態。ここから本来の位置へ戻る
struct Motion: Codable, Equatable {
    var on = false
    var seconds = 0.25
    var scale = 1.2
    var x = 0.0, y = 0.0            // 枠の大きさに対する割合
    var turn = 0.0                  // 度
    var opacity = 1.0
    var ease = Ease()
    static let presets: [(String, Motion)] = [
        ("拡大から戻る", Motion(on: true)),
        ("小さい状態から弾む", Motion(on: true, seconds: 0.35, scale: 0.6, ease: Ease(kind: .back))),
        ("下から跳ねる", Motion(on: true, seconds: 0.4, scale: 1, y: 0.25, ease: Ease(kind: .bounce))),
        ("横から滑り込む", Motion(on: true, seconds: 0.25, scale: 1, x: -1)),
        ("回りながら", Motion(on: true, seconds: 0.35, scale: 0.8, turn: -30)),
        ("ふわっと出す", Motion(on: true, seconds: 0.2, scale: 1, opacity: 0, ease: Ease(kind: .sine))),
    ]
}

// MARK: 映像の設定

enum Flip: String, Codable, CaseIterable, Identifiable {
    case none, sideways, upright, four
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "反転しない"
        case .sideways: return "左右を交互に"
        case .upright: return "上下を交互に"
        case .four: return "4方向を順に"
        }
    }
    func at(_ i: Int) -> (x: Bool, y: Bool) {
        switch self {
        case .none: return (false, false)
        case .sideways: return (i % 2 == 1, false)
        case .upright: return (false, i % 2 == 1)
        case .four: return [(false, false), (true, false), (true, true), (false, true)][i % 4]
        }
    }
}
enum Gap: String, Codable, CaseIterable, Identifiable {
    case hold, hide, flow
    var id: String { rawValue }
    var label: String { switch self { case .hold: return "最後のコマで止める"; case .hide: return "消す"; case .flow: return "続きを流す" } }
}
/// トラックごとの映像。位置と大きさは画面に対する割合
struct TrackVideo: Codable, Equatable {
    var on = true
    var evenMuted = false
    var x = 0.0, y = 0.0, w = 1.0, h = 1.0      // 枠（左上から）
    var fill = true                             // 枠いっぱいに広げる（はみ出しは切る）
    var zoom = 1.0, panX = 0.0, panY = 0.0      // 枠の中での寄りと位置
    var clip = false                            // 動いたとき枠の外へ出さない
    var opacity = 1.0
    var order = 0                               // 大きいほど手前
    var flip = Flip.sideways
    var gap = Gap.hold
    var shift = 0.0                             // 映像だけのずれ（秒）
    var motion = Motion()
    var look = Look()
}
struct Encoding: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable, Identifiable {
        case quality, bitrate, twoPass
        var id: String { rawValue }
        var label: String { switch self { case .quality: return "品質指定（CRF）"; case .bitrate: return "ビットレート（1pass）"; case .twoPass: return "ビットレート（2pass）" } }
    }
    var x264 = true
    var mode = Mode.quality
    var crf = 20.0
    var bitrate = 8000              // kbps
    var preset = "medium", tune = "なし", profile = "high"
    var keyint = 300, bframes = 3, ref = 0      // refは0でプリセットに従う
    var extra = ""
    var audio = 256                 // kbps
    static let presets = ["ultrafast", "superfast", "veryfast", "faster", "fast", "medium", "slow", "slower", "veryslow"]
    static let tunes = ["なし", "film", "animation", "grain", "stillimage", "fastdecode"]
    static let profiles = ["baseline", "main", "high"]
}
struct VideoSettings: Codable, Equatable {
    var width = 1920, height = 1080, fps = 30
    var red = 0.0, green = 0.0, blue = 0.0
    var encoding = Encoding()
    var clear: Bool?                // 背景を透明にする
    var output: Output?             // 書き出す形
    var gif: GifShape?
    var last: Int?                  // 最終フレーム（1から数える）。なければ映像と音の終わりまで
    var format: Output { output ?? .mp4 }
    /// 長さを、書き出すコマの数に直す。コマの真ん中の時刻が終わりを過ぎるものは数えない
    static func frames(_ seconds: Double, _ fps: Int) -> Int { max(1, Int((seconds * Double(fps) - 0.5 - 1e-6).rounded(.up))) }

    static let sizes: [(name: String, w: Int, h: Int)] = [
        ("横長 フルHD", 1920, 1080), ("横長 HD", 1280, 720), ("横長 2.5K", 2560, 1440), ("横長 4K", 3840, 2160),
        ("昔のテレビ 4:3", 1440, 1080), ("昔のテレビ 小", 960, 720), ("昔の動画サイト", 640, 480), ("縦長（ショート）", 1080, 1920), ("正方形", 1080, 1080),
    ]
    /// 大きさを、作れる範囲の偶数にそろえる
    static func even(_ v: Int) -> Int { max(16, min(4096, v)) / 2 * 2 }
    /// GIFにするときの大きさとコマ数
    var small: VideoSettings {
        var s = self; let g = gif ?? GifShape(), k = min(1, Double(g.width) / Double(max(1, width)))
        s.width = VideoSettings.even(Int((Double(width) * k).rounded())); s.height = VideoSettings.even(Int((Double(height) * k).rounded())); s.fps = g.fps
        return s
    }
}
enum Output: String, Codable, CaseIterable, Identifiable {
    case mp4, alpha, prores, gif
    var id: String { rawValue }
    var label: String { switch self { case .mp4: return "MP4"; case .alpha: return "透過MOV"; case .prores: return "ProRes"; case .gif: return "GIF" } }
    var file: String { switch self { case .mp4: return "mp4"; case .alpha, .prores: return "mov"; case .gif: return "gif" } }
}
struct GifShape: Codable, Equatable {
    var width = 480, fps = 20
    var dither = true, loop = true
    static let rates = [10, 15, 20, 25, 33, 50]
    /// i コマ目を見せる長さ（1/100秒）。端数は次へ繰り越し、全体の速さをずらさない
    static func delay(_ i: Int, _ fps: Int) -> Int32 { delay(i, step: 1 / Double(max(1, fps))) }
    static func delay(_ i: Int, step: Double) -> Int32 { let d = 100 * step; return Int32((Double(i + 1) * d).rounded() - (Double(i) * d).rounded()) }
}

// MARK: 音符から映像の出番を作る

struct Cue: Equatable {
    var start: Double, end: Double      // 映っている間（秒）
    var note: Double                    // 音が終わる時刻。holdではここで止まる
    var index: Int
    var media: UUID
    var from: Double                    // 元の動画の開始位置
    var speed: Double                   // 逆再生なら負
    var low: Double, high: Double       // 使ってよい範囲
    var loop = false
    var gap = Gap.hold

    func source(_ t: Double) -> Double {
        var s = from + (min(t, gap == .flow ? t : note) - start) * speed
        if loop, high > low { s = low + (s - low).truncatingRemainder(dividingBy: high - low); if s < low { s += high - low } }
        return max(low, min(high - 0.001, s))
    }
}
/// ある瞬間に描くもの1つ
struct Layer: Equatable {
    var track: UUID, media: UUID, time: Double
    var video: TrackVideo
    var object: VisualObject?       // 画像・文字・図形のとき
    var flipX = false, flipY = false
    var wide = 1.0
    var scale = 1.0, dx = 0.0, dy = 0.0, turn = 0.0, opacity = 1.0
    var skewX = 0.0, skewY = 0.0
    var reveal: Double?             // 1文字ずつ出している途中の時刻
    var age = 0.0, rest = 0.0       // 時間で変わる効果のための、始まってからと終わりまでの秒
    var path: [Layer] = [], fade: [Double] = [], ghost = false       // 動きの尾。新しい順の置き方と、それぞれの重さ
    var z = 0.0, tiltX = 0.0, tiltY = 0.0        // 立体に置くときの奥行きと回転
    var lens: [Double]?             // 画面の点を、置いた板の上の点へ移す式（3×3。画面の高さを1とし、中央が原点）
    var block: Block?               // 立体化
    var stand: Stand?               // 3Dモデル
    var clock: Double?, lived = 0.0 // 波形のための、曲の中の時刻と、始まってからの秒
    var gain = 1.0, far = 0.0       // 遠近による見た目の倍率と、カメラからの距離
    var warp: Warp?                 // 場面の切り替え。ここまでに描いた画面をゆがませる

    /// 画面全体を隙間なく覆っているか
    var covers: Bool {
        let v = video, e = 1e-6
        return object == nil && lens == nil && path.isEmpty && !v.look.opens && wide >= 1 && v.fill && v.zoom >= 1 && opacity >= 1 && scale >= 1 && dx == 0 && dy == 0 && turn == 0 && skewX == 0 && skewY == 0 && v.x <= e && v.y <= e && v.x + v.w >= 1 - e && v.y + v.h >= 1 - e
    }

    mutating func pose(_ p: Pose) {
        if video.w > 0, video.h > 0 { dx += p.x / video.w; dy += p.y / video.h }
        scale *= p.scale; wide *= p.wide; turn += p.turn; opacity *= p.opacity; skewX += p.skewX; skewY += p.skewY
        video.zoom *= p.zoom; video.panX = max(-1, min(1, video.panX + p.panX)); video.panY = max(-1, min(1, video.panY + p.panY)); video.look.blur += p.blur
    }
    /// 奥へ動かす。画面の中央に向かって縮む
    mutating func sink(_ z: Double) {
        guard z != 0, video.w > 0, video.h > 0 else { return }
        let f = depth(z)
        let cx: Double = video.x + video.w / 2 + dx * video.w - 0.5, cy: Double = video.y + video.h / 2 + dy * video.h - 0.5
        dx += cx * (f - 1) / video.w; dy += cy * (f - 1) / video.h
        scale *= f
    }
    /// 傾けたときの、中心からのずれ
    func lean(_ x: Double, _ y: Double) -> (Double, Double) {
        let (a, b) = slant; return (x - y * a, y + x * b)
    }
    private var slant: (Double, Double) { (tan(max(-85, min(85, skewX)) * .pi / 180), tan(max(-85, min(85, skewY)) * .pi / 180)) }
    /// 決めた動きを、割合 k だけかける
    mutating func shift(_ m: Motion, _ k: Double) {
        scale *= max(0.01, 1 + (m.scale - 1) * k); dx += m.x * k; dy += m.y * k; turn += m.turn * k
        opacity *= max(0, min(1, 1 + (m.opacity - 1) * k))
    }

    /// 画面の点を元の映像の点に移す式（x' = m0·x + m1·y + m2, y' = m3·x + m4·y + m5）と、映像のうち使う範囲
    func place(_ sw: Double, _ sh: Double, _ cw: Double, _ ch: Double) -> (m: [Double], box: [Double])? {
        let v = video, rw = v.w * cw, rh = v.h * ch
        guard sw > 0, sh > 0, rw > 0.5, rh > 0.5, scale > 0.001 else { return nil }
        let base = v.fill ? max(rw / sw, rh / sh) : min(rw / sw, rh / sh), s = base * max(0.05, v.zoom)
        let bw = min(sw, rw / s), bh = min(sh, rh / s)
        let mx = sw / 2 + v.panX * (sw - bw) / 2, my = sh / 2 + v.panY * (sh - bh) / 2
        let px = (v.x + v.w / 2) * cw + dx * rw, py = (v.y + v.h / 2) * ch + dy * rh
        let a = -turn * .pi / 180, k = 1 / (s * scale), c = cos(a) * k, n = sin(a) * k
        let fx = flipX ? -1.0 : 1, fy = flipY ? -1.0 : 1
        var m0 = fx * c / wide, m1 = -fx * n / wide, m3 = fy * n, m4 = fy * c
        if skewX != 0 || skewY != 0 {
            let (p, q) = slant, d = 1 + p * q
            guard abs(d) > 0.02 else { return nil }         // つぶれて線になる
            m0 = fx * (c + p * n) / d / wide; m1 = fx * (p * c - n) / d / wide; m3 = fy * (n - q * c) / d; m4 = fy * (c + q * n) / d
        }
        return ([m0, m1, mx - m0 * px - m1 * py, m3, m4, my - m3 * px - m4 * py], [mx - bw / 2 + bw * v.look.left, my - bh / 2 + bh * v.look.top, mx + bw / 2 - bw * v.look.right, my + bh / 2 - bh * v.look.bottom])
    }
    /// 描くのに必要な元映像の細かさ（元の何倍で表示されるか）
    func zoomFactor(_ sw: Double, _ sh: Double, _ cw: Double, _ ch: Double) -> Double {
        let v = video, a = v.w * cw / sw, b = v.h * ch / sh
        return (v.fill ? max(a, b) : min(a, b)) * v.zoom * max(1, gain)
    }
}

extension Project {
    /// 切り出しの範囲を、映像のある元の動画に読み替える
    private func film(_ c: Clip) -> (media: Media, start: Double, end: Double, ratio: Double)? {
        let id = c.raw?.media ?? c.media, a = c.raw?.start ?? c.start, b = c.raw?.end ?? c.end
        guard let own = media.first(where: { $0.id == id }), let m = own.hasVideo ? own : media.first(where: { $0.id == own.origin }), m.hasVideo, b > a, c.end > c.start else { return nil }
        return (m, a, b, (b - a) / (c.end - c.start))
    }

    /// 映像を出せる素材を使っているか
    func hasFilm(_ t: Track) -> Bool {
        func ok(_ id: UUID?) -> Bool { clips.first { $0.id == id }.map { film($0) != nil } ?? false }
        if t.mode == .synth { return false }
        if t.mode != .items { return ok(t.clip) }
        let own = Set(objects.map(\.id))
        return t.items.contains { i in !own.contains(i.id) && (ok((i.keep?.before ?? i.take).clip) || media.first { $0.id == (i.keep?.before ?? i.take).media }?.hasVideo == true) }
    }

    func cues(_ t: Track) -> [Cue] {
        var out: [Cue] = []
        let v = t.video
        switch t.mode {
        case .items:
            let own = Set(objects.map(\.id))       // レイヤーに置いた動画は、そちらで映す
            for i in placed(t) where !own.contains(i.item.id) && !i.item.mute && !i.item.isEmpty && i.length > 0 {
                var k = i.item.take, skip = 0.0, pace = 1.0
                if let v = i.item.keep {
                    // 声を加工した音は、加工前の映像を、長さの変化に合わせて映す
                    pace = v.seconds / Swift.max(0.01, v.edit.outLength) * k.speed; skip = k.offset * v.seconds / Swift.max(0.01, v.edit.outLength); k = v.before
                }
                guard let r = region(k) else { continue }
                var from = r.start, low = r.start, high = r.start + r.length, ratio = 1.0, id = r.media
                if let c = clips.first(where: { $0.id == k.clip }), let f = film(c) {
                    ratio = f.ratio; id = f.media.id
                    from = f.start + (r.start - c.start) * ratio; low = from; high = from + r.length * ratio
                }
                guard media.first(where: { $0.id == id })?.hasVideo == true else { continue }
                let at = (k.offset + skip * k.speed) * ratio, sp = k.speed * pace * ratio
                let f = k.reverse ? high - at : from + at
                out.append(Cue(start: i.start, end: i.start + i.length, note: i.start + i.length, index: 0, media: id, from: f, speed: k.reverse ? -sp : sp, low: low, high: high, loop: i.item.loop))
            }
        case .synth: return []
        case .song:
            guard let c = clips.first(where: { $0.id == t.clip }), let f = film(c) else { return [] }
            let s = Swift.max(0, t.offset), skip = Swift.max(0, -t.offset)
            out = [Cue(start: s, end: s + c.end - c.start - skip, note: s + c.end - c.start - skip, index: 0, media: f.media.id, from: f.start + skip * f.ratio, speed: f.ratio, low: f.start, high: f.end)]
        default:
            guard let c = clips.first(where: { $0.id == t.clip }), let f = film(c) else { return [] }
            for n in t.notes.sorted(by: { ($0.beat, -$0.length) < ($1.beat, -$1.length) }) {
                // 和音は1つの映像にまとめる
                if let l = out.last, abs(seconds(n.beat) - l.start) < 0.002 { continue }
                let s = seconds(n.beat), rate = t.mode == .speed ? pow(2, (Double(n.pitch + t.transpose) - c.root) / 12) : 1
                let len = t.mode == .oneShot ? c.end - c.start : seconds(n.beat + n.length) - s
                guard len > 0 else { continue }
                out.append(Cue(start: s, end: s + len, note: s + len, index: 0, media: f.media.id, from: f.start, speed: rate * f.ratio, low: f.start, high: f.end))
            }
        }
        out.sort { $0.start < $1.start }
        for i in out.indices {
            out[i].index = i; out[i].gap = v.gap
            out[i].start += v.shift; out[i].end += v.shift; out[i].note += v.shift
            let next = i + 1 < out.count ? out[i + 1].start + v.shift : .infinity
            if v.gap != .hide { out[i].end = next }
            else { out[i].end = min(out[i].end, next) }
            if v.gap == .flow, !out[i].loop, let m = media.first(where: { $0.id == out[i].media }) { out[i].low = 0; out[i].high = m.duration }
        }
        return out
    }
}

extension Stage.Row {
    /// 時刻 t（秒）のキーの状態
    func pose(_ t: Double) -> Pose {
        mixed(object?.keys ?? [], times, t)
    }
}

/// 描画用にまとめた台本。作ってからは変わらないので、裏の計算でも使える
struct Stage {
    struct Row: Equatable { var id: UUID; var video: TrackVideo; var cues: [Cue]; var object: VisualObject?; var times: [Double] = [] }
    var rows: [Row] = []
    var groups: [Row] = []      // グループ制御。奥から順
    var cameras: [Row] = []     // カメラ制御。奥から順
    var settings: VideoSettings
    var length: Double          // 最後の音が終わる時刻

    /// last を渡すと、変わっていないトラックの計算を省く
    init(_ p: Project, last: (Project, Stage)? = nil) {
        settings = p.video
        var ready: [UUID: (Track, [Cue])] = [:]
        if let (q, s) = last, q.tempo == p.tempo, q.media == p.media, q.clips == p.clips, q.overlap == p.overlap, q.objects.map(\.id) == p.objects.map(\.id) {
            for t in q.tracks { if let r = s.rows.first(where: { $0.id == t.id }) { ready[t.id] = (t, r.cues) } }
        }
        let on = p.audible()
        for (i, t) in p.tracks.enumerated() where t.video.on && (t.video.evenMuted || on[i]) {
            let c = ready[t.id].flatMap { $0.0 == t ? $0.1 : nil } ?? p.cues(t)
            if !c.isEmpty { rows.append(Row(id: t.id, video: t.video, cues: c)) }
        }
        for o in p.objects { if let c = p.cue(o) { var v = o.video; v.order = o.layer; rows.append(Row(id: o.id, video: v, cues: [c], object: o, times: o.keys.map { p.seconds(o.beat + $0.at) })) } }
        rows = rows.enumerated().sorted { ($0.element.video.order, $0.offset) < ($1.element.video.order, $1.offset) }.map(\.element)
        for i in rows.indices where rows[i].video.look.resting != nil || rows[i].video.look.added != nil { rows[i].video.look = rows[i].video.look.live }
        groups = rows.filter { $0.object?.kind == .group }; cameras = rows.filter { $0.object?.kind == .camera }; rows.removeAll { $0.object?.kind == .group || $0.object?.kind == .camera }
        length = rows.flatMap(\.cues).map(\.note).max() ?? 0
    }
    func cue(_ r: Row, _ t: Double) -> Cue? {
        var a = 0, b = r.cues.count
        while a < b { let m = (a + b) / 2; if r.cues[m].start <= t + 1e-9 { a = m + 1 } else { b = m } }
        guard a > 0 else { return nil }
        let c = r.cues[a - 1]
        return t < c.end ? c : nil
    }
    /// 奥から順に。完全に隠れるものは省く
    func layers(_ t: Double, smears: Int = 64) -> [Layer] {
        let all = every(t, smears)
        guard let k = all.lastIndex(where: \.covers) else { return all }
        return Array(all[k...])
    }
    private func every(_ t: Double, _ most: Int) -> [Layer] {
        // 一瞬だけ前の映像に戻る切り替えがあれば、それより下は切り替わる直前の姿にする
        let now = t; var back: (at: Double, under: Int)?
        for (i, r) in rows.enumerated() { if let o = r.object, o.kind == .cross, let c = cue(r, t), let k = o.cross.glance(t - c.start, length: c.end - c.start, fps: Double(settings.fps)) { back = (c.start + k - 0.02, i) } }
        return sorted(rows.enumerated().compactMap { i, r -> (layer: Layer, camera: UUID?)? in
            let t = back.map { i < $0.under ? $0.at : now } ?? now
            guard let c = cue(r, t) else { return nil }
            if r.object?.kind == .cross { return (form(r, c, t), nil) }
            let g = groups.isEmpty ? [] : owners(r.object?.layer ?? 0, track: r.object == nil, t)
            let cam = camera(r, t)
            var l = placed(r, c, g, cam, t)
            drag(&l, r, c, g, cam, t, most)
            return l.opacity > 0.002 || l.path.contains { $0.opacity > 0.002 } ? (l, cam?.0.id) : nil
        })
    }
    /// 時刻 t での形。グループの分は含まない
    func form(_ r: Row, _ c: Cue, _ t: Double, solid: Bool = false) -> Layer {
            var l = Layer(track: r.id, media: c.media, time: c.source(t), video: r.video)
            if let o = r.object, o.kind == .cross { l.object = o; l.warp = o.cross.warp((t - c.start) / max(1e-6, c.end - c.start), at: t - c.start); return l }
            (l.flipX, l.flipY) = r.video.flip.at(c.index)
            l.opacity = r.video.opacity
            let m = r.video.motion
            if m.on, m.seconds > 0, t - c.start < m.seconds { l.shift(m, 1 - m.ease.at((t - c.start) / m.seconds)) }
            if let o = r.object {
                l.flipX = o.flipX; l.flipY = o.flipY; l.turn += o.turn
                if o.kind != .movie { l.object = o }
                if o.kind == .wave { l.clock = t; l.lived = t - c.start }
                if o.kind == .text, o.caption.typing.on { l.reveal = o.caption.typing.reveal(t - c.start, o.caption.letters.count) }
                if o.leave.on, o.leave.seconds > 0, c.end - t < o.leave.seconds { l.shift(o.leave, o.leave.ease.at(1 - (c.end - t) / o.leave.seconds)) }
                l.skewX = o.skewX; l.skewY = o.skewY
                let p = r.pose(t); if !o.keys.isEmpty { l.pose(p) }
                if solid { l.z = o.z + p.z; l.tiltX = o.tiltX + p.tiltX; l.tiltY = o.tiltY + p.tiltY } else { l.sink(o.z + p.z) }
            }
            let chain = r.video.look.chain
            if !chain.isEmpty {
                let end = c.end.isFinite ? c.end : c.note, u = (t - c.start) / Swift.max(1e-6, end - c.start)
                l.video.look.filters = chain.map { $0.at(u) }
                if chain.contains(where: \.moves) { l.age = t - c.start; l.rest = Swift.max(0, end - t) }
            }
            let (sx, sy) = r.video.look.shake(t)
            if r.video.w > 0, r.video.h > 0 { l.dx += sx / r.video.w; l.dy += sy / r.video.h }
            return l
    }
}

extension Project {
    /// 映像のあるトラックを、画面いっぱいに等分して並べる
    mutating func tile(_ ids: [UUID]) {
        let n = ids.count
        guard n > 0 else { return }
        var cols = 1
        // 1マスの形が画面の形に一番近くなる列数を選ぶ
        for c in 1...n where abs(log(Double((n + c - 1) / c) / Double(c))) < abs(log(Double((n + cols - 1) / cols) / Double(cols))) - 1e-9 { cols = c }
        let lines = (n + cols - 1) / cols
        for (k, id) in ids.enumerated() {
            guard let i = tracks.firstIndex(where: { $0.id == id }) else { continue }
            let y = k / cols, across = y == lines - 1 ? n - y * cols : cols
            tracks[i].video.w = 1 / Double(across); tracks[i].video.h = 1 / Double(lines)
            tracks[i].video.x = Double(k - y * cols) / Double(across); tracks[i].video.y = Double(y) / Double(lines)
            tracks[i].video.clip = true; tracks[i].video.fill = true
        }
    }
}
