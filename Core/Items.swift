import Foundation
#if canImport(Stretch)
import Stretch
#endif

// MARK: フェード

enum FadeShape: Int, Codable, CaseIterable, Identifiable {
    case linear, fast, slow, fastSteep, slowSteep, s, sSteep
    var id: Int { rawValue }
    var label: String { ["直線", "早く立ち上がる", "ゆっくり立ち上がる", "急に立ち上がる", "最後に立ち上がる", "S字", "急なS字"][rawValue] }
}

struct Fade: Codable, Hashable {
    var length = 0.01           // 秒
    var shape = FadeShape.linear
    var curve = 0.0             // -1（へこむ）〜 1（ふくらむ）

    /// 進み具合0〜1に対する音量0〜1
    func gain(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        let u = curve == 0 ? x : pow(x, pow(4, -curve))
        switch shape {
        case .linear: return u
        case .fast: return sin(u * .pi / 2)
        case .slow: return 1 - cos(u * .pi / 2)
        case .fastSteep: return 1 - pow(1 - u, 4)
        case .slowSteep: return pow(u, 4)
        case .s: return u * u * (3 - 2 * u)
        case .sSteep: return u < 0.5 ? 8 * pow(u, 4) : 1 - 8 * pow(1 - u, 4)
        }
    }
}

/// アイテムより長いフェードは比率を保って縮める
func fitted(_ i: Fade, _ o: Fade, _ length: Double) -> (Fade, Fade) {
    var a = i, b = o
    a.length = max(0, a.length); b.length = max(0, b.length)
    let sum = a.length + b.length
    if sum > length, sum > 0 { a.length *= length / sum; b.length *= length / sum }
    return (a, b)
}
func fadeGain(_ t: Double, _ length: Double, _ i: Fade, _ o: Fade) -> Double {
    (t < i.length ? i.gain(t / i.length) : 1) * (length - t < o.length ? o.gain((length - t) / o.length) : 1)
}

// MARK: アイテム

enum ChannelMode: String, Codable, CaseIterable, Identifiable {
    case normal, swap, mono, left, right
    var id: String { rawValue }
    var label: String {
        switch self {
        case .normal: return "通常"; case .swap: return "左右入れ替え"; case .mono: return "モノラル（混ぜる）"
        case .left: return "モノラル（左）"; case .right: return "モノラル（右）"
        }
    }
}
enum PitchMethod: String, Codable, CaseIterable, Identifiable {
    case voice, speech, peak, music, light, band, fine, touch, window, sift, tape
    var id: String { rawValue }
    var label: String {
        switch self {
        case .voice: return "ソロ：歌・単音"
        case .speech: return "ソロ：話し声"
        case .peak: return "曲・和音（くっきり）"
        case .music: return "曲・和音（なめらか）"
        case .light: return "曲・和音（軽量）"
        case .band: return "Rubber Band（標準）"
        case .fine: return "Rubber Band（高音質）"
        case .touch: return "SoundTouch"
        case .window: return "単純窓（機械っぽい音）"
        case .sift: return "細切れ重ね（揺れのある音）"
        case .tape: return "速さで変える（テープ式）"
        }
    }
    var note: String {
        switch self {
        case .voice: return "声質を保ちます。1人の声や単音の楽器に。和音には向きません（30秒まで）"
        case .speech: return "子音はそのままの速さで残し、母音だけを伸縮します。セリフの伸縮に（30秒まで）"
        case .peak: return "出だしがにじまず、和音も濁りにくい方式です。曲・ドラム・声が混ざった素材や、大きく伸ばすときに。声質を保つかどうかを選べます"
        case .music: return "和音や曲、複数の声に。出だしは少しやわらかくなります。声質を保つかどうかを選べます"
        case .light: return "アタックがはっきり残ります。ドラムや短い音に"
        case .band: return "本物のRubber Band（R2）です。アタックを残しやすく、曲やリズムに"
        case .fine: return "本物のRubber Band（R3）です。声や和音がきれいですが、計算に時間がかかります"
        case .touch: return "本物のSoundTouchです。軽くて、話し声に向きます。和音や大きな伸縮では揺れやすくなります"
        case .window: return "窓を短くするほどロボットのような音になります"
        case .sift: return "短い粒を半分ずつ重ねます。声が二重になったような揺れが出ます。粒を長くするとゆったり、短くすると濁ります"
        case .tape: return "音程を上げると短く、下げると長くなります"
        }
    }
    var solo: Bool { self == .voice || self == .speech }
    /// 公開されているライブラリをそのまま使う方式
    var library: Bool { self == .band || self == .fine || self == .touch }
}
enum Timebase: String, Codable, CaseIterable, Identifiable {
    case time, position, beats
    var id: String { rawValue }
    var label: String {
        switch self {
        case .time: return "時間"; case .position: return "拍（位置のみ）"; case .beats: return "拍（位置・長さ・速度）"
        }
    }
}
enum Overlap: String, Codable, CaseIterable, Identifiable {
    case crossfade, mix, cut
    var id: String { rawValue }
    var label: String {
        switch self {
        case .crossfade: return "自動クロスフェード"; case .mix: return "そのまま混ぜる"; case .cut: return "後の音で前を切る"
        }
    }
}

enum StretchMode: String, Codable, CaseIterable, Identifiable {
    case auto, attack, smooth, loop, grain, smear
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: return "ピッチの方式に合わせる"
        case .attack: return "アタックを守る"
        case .smooth: return "なめらか（持続音）"
        case .loop: return "一部を繰り返す"
        case .grain: return "細切れ（グリッチ）"
        case .smear: return "極端に伸ばす（溶ける音）"
        }
    }
    var note: String {
        switch self {
        case .auto: return "ピッチと同じ方式で、全体を均等に伸縮します"
        case .attack: return "音の出だしは元のまま残し、間だけを伸縮します。リズムや打楽器に"
        case .smooth: return "揺れの少ない長い音に。出だしは少しぼやけます"
        case .loop: return "安定した部分だけを繰り返して伸ばします。出だしと終わりは元の音のまま。縮めるときは均等になります"
        case .grain: return "窓の長さごとに切ってつなぎます。窓は単純窓の設定を使います"
        case .smear: return "何倍にも伸ばす用。声や曲が、パッドのような持続音になります"
        }
    }
}

struct Take: Codable, Hashable, Identifiable {
    var id = UUID()
    var name = ""
    var clip: UUID?             // 切り出した素材、またはmediaのどちらか
    var media: UUID?
    var offset = 0.0            // ソース内の開始位置（秒）
    var rate = 1.0
    var keepPitch = true
    var pitch = 0.0             // 半音
    var method = PitchMethod.voice
    var flatten = false
    var formant = 0.0
    var keepFormant = false     // 曲・和音で声質を保つ
    var stretch = StretchMode.auto
    var window = 50.0, windowFade = 25.0    // ミリ秒
    var grain: Double?, scatter: Double?    // 細切れ重ね：粒のつなぎ（ミリ秒、nilは48）とばらつき（%）
    var volume = 0.0, pan = 0.0
    var channels = ChannelMode.normal
    var invert = false, reverse = false
    var section = false
    var sectionStart = 0.0, sectionLength = 1.0, sectionFade = 0.01

    /// 再生1秒あたりに使うソースの秒数
    var speed: Double { rate * (method == .tape ? pow(2, pitch / 12) : 1) }
    /// 音量・名前など、波形の計算に関係しないものを除いた形
    var soundOnly: Take {
        var t = self
        t.id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        t.name = ""; t.volume = 0; t.pan = 0; t.invert = false
        return t
    }
}

struct Item: Codable, Hashable, Identifiable {
    var id = UUID()
    var beat: Double
    var length: Double          // 拍
    var takes = [Take()]
    var active = 0
    var fadeIn = Fade(), fadeOut = Fade()
    var snapOffset = 0.0        // 秒
    var loop = false, mute = false, lock = false, noAutoFade = false, playAll = false
    var timebase: Timebase?     // nilはプロジェクトの設定
    var overlap: Overlap?
    var volume = 0.0
    var fx: Effects?            // このアイテムだけの効果
    var sung: Sung?             // 歌詞から並べたもの
    var voice: VoiceKeep?       // 声を加工した控え

    var take: Take {
        get { takes[min(max(0, active), takes.count - 1)] }
        set { takes[min(max(0, active), takes.count - 1)] = newValue }
    }
    var isEmpty: Bool { take.clip == nil && take.media == nil }
}

/// 重なりとトラック共通フェードを反映した、実際に鳴る形
struct Placed { var item: Item; var start: Double; var length: Double; var fadeIn: Fade; var fadeOut: Fade }

struct Region { var media: UUID; var start: Double; var length: Double }

extension Project {
    func placed(_ t: Track) -> [Placed] {
        var out = t.items.sorted { $0.beat < $1.beat }.map { i -> Placed in
            let s = seconds(i.beat)
            return Placed(item: i, start: s, length: Swift.max(0, seconds(i.beat + i.length) - s),
                          fadeIn: t.fadeOn ? t.fadeIn : i.fadeIn, fadeOut: t.fadeOn ? t.fadeOut : i.fadeOut)
        }
        for k in out.indices.dropFirst() {
            let mode = out[k].item.overlap ?? overlap
            let gap = out[k - 1].start + out[k - 1].length - out[k].start
            guard mode != .mix, gap > 1e-6, !out[k].item.mute, !out[k - 1].item.mute else { continue }
            if mode == .cut { out[k - 1].length -= gap; continue }
            // 完全に内側へ入ったものはクロスフェードにならない
            guard gap < out[k].length, gap < out[k - 1].length else { continue }
            if !out[k - 1].item.noAutoFade { out[k - 1].fadeOut.length = gap }
            if !out[k].item.noAutoFade { out[k].fadeIn.length = gap }
        }
        for k in out.indices { (out[k].fadeIn, out[k].fadeOut) = fitted(out[k].fadeIn, out[k].fadeOut, out[k].length) }
        return out
    }

    /// テイクが使うソースの範囲
    func region(_ t: Take) -> Region? {
        var r: Region
        if let c = clips.first(where: { $0.id == t.clip }) { r = Region(media: c.media, start: c.start, length: c.end - c.start) }
        else if let m = media.first(where: { $0.id == t.media }) { r = Region(media: m.id, start: 0, length: m.duration) }
        else { return nil }
        if t.section {
            let s = Swift.max(0, min(t.sectionStart, r.length))
            r.start += s; r.length = Swift.max(0, min(t.sectionLength, r.length - s))
        }
        return r.length > 0.001 ? r : nil
    }

    /// テンポを変え、アイテムを時間基準の設定どおりに置き直す
    mutating func setTempo(_ new: [TempoEvent]) {
        let old = self
        tempo = new
        for t in tracks.indices { for i in tracks[t].items.indices {
            let was = tracks[t].items[i], base = was.timebase ?? timebase
            let s = old.seconds(was.beat), len = old.seconds(was.beat + was.length) - s
            if base == .time { tracks[t].items[i].beat = beat(s) }
            if base != .beats {
                let b = tracks[t].items[i].beat
                tracks[t].items[i].length = beat(seconds(b) + len) - b
            } else {
                let now = seconds(was.beat + was.length) - seconds(was.beat)
                if now > 0 { for k in was.takes.indices { tracks[t].items[i].takes[k].rate *= len / now } }
            }
        } }
    }

    /// アイテムを2つに分ける。音はつながったままになる
    func split(_ i: Item, at b: Double) -> (Item, Item)? {
        guard b > i.beat + 1e-6, b < i.beat + i.length - 1e-6 else { return nil }
        var l = i, r = i
        l.length = b - i.beat; r.id = UUID(); r.beat = b; r.length = i.beat + i.length - b
        let sec = seconds(b) - seconds(i.beat)
        for k in r.takes.indices { r.takes[k].id = UUID(); r.takes[k].offset += sec * r.takes[k].speed }
        l.fadeOut = Fade(length: 0); r.fadeIn = Fade(length: 0); r.snapOffset = 0
        return (l, r)
    }

    /// 中身を失わずに端を広げられる限界（拍）。空・ループのものは制限なし
    func limits(_ i: Item) -> (start: Double, end: Double) {
        guard !i.loop, let g = region(i.take), i.take.speed > 0 else { return (0, .infinity) }
        let s = seconds(i.beat), end = i.beat + i.length
        let a = beat(Swift.max(0, s - Swift.max(0, i.take.offset) / i.take.speed))
        let b = beat(s + Swift.max(0, g.length - i.take.offset) / i.take.speed)
        return (min(a, i.beat), Swift.max(b, end))
    }

    /// 位置と長さはそのままで、鳴り始める場所を素材の中でずらす（秒、正で後ろへ）
    func slipped(_ i: Item, by d: Double) -> Item {
        guard let g = region(i.take) else { return i }
        var n = i
        let o = i.take.offset + d
        // 素材の外へは出さない。すでに外にあるときは、さらに離れる向きにだけ止める
        n.take.offset = i.loop ? o : Swift.max(min(0, i.take.offset), min(Swift.max(g.length - 0.01, i.take.offset), o))
        return n
    }

    /// 端を動かして中身ごと伸縮する。音程は変えない
    func stretched(_ i: Item, start: Double? = nil, end: Double? = nil) -> Item {
        let s0 = i.beat, e0 = i.beat + i.length
        let s = Swift.max(0, min(start ?? s0, e0 - 0.01)), e = Swift.max(end ?? e0, s + 0.01)
        let old = seconds(e0) - seconds(s0), new = seconds(e) - seconds(s)
        guard old > 0, new > 0 else { return i }
        let k = old / new
        guard i.takes.allSatisfy({ (0.05...20).contains($0.rate * k) }) else { return i }
        var n = i
        n.beat = s; n.length = e - s; n.snapOffset /= k
        for t in n.takes.indices { n.takes[t].rate *= k }
        return n
    }

    /// 削った範囲を元に戻す。鳴っている部分の位置は動かさない
    func restored(_ i: Item, wholeFile: Bool = false) -> Item {
        var n = i
        if wholeFile, let g = region(i.take), let m = media.first(where: { $0.id == g.media }) {
            // 素材の切り出し範囲も外して、元ファイル全体を使う
            let before = i.take.reverse ? m.duration - g.start - g.length : g.start
            n.take.offset += before
            n.take.clip = nil; n.take.media = m.id; n.take.section = false
        }
        guard let g = region(n.take), n.take.speed > 0 else { return i }
        let sp = n.take.speed, s = seconds(n.beat) - n.take.offset / sp
        // 曲の先頭より前へはみ出す分は、入らないので削ったままにする
        let start = Swift.max(0, s)
        n.take.offset = (start - s) * sp
        n.beat = beat(start); n.length = beat(s + g.length / sp) - n.beat
        return n.length > 0 ? n : i
    }

    /// アイテムのfrom〜to拍で鳴っている部分が、元ファイルの何秒から何秒か
    func sourceRange(_ i: Item, _ from: Double, _ to: Double) -> (media: UUID, start: Double, end: Double)? {
        guard let g = region(i.take) else { return nil }
        let lo = Swift.max(from, i.beat), hi = min(to, i.beat + i.length)
        guard hi > lo else { return nil }
        let zero = seconds(i.beat)
        var a = i.take.offset + (seconds(lo) - zero) * i.take.speed
        let len = (seconds(hi) - seconds(lo)) * i.take.speed
        if i.loop { a = a.truncatingRemainder(dividingBy: g.length); if a < 0 { a += g.length } }
        let s = Swift.max(0, a), e = min(g.length, a + len)
        guard e - s > 0.01 else { return nil }
        return i.take.reverse ? (g.media, g.start + g.length - e, g.start + g.length - s) : (g.media, g.start + s, g.start + e)
    }

    /// 指定した拍すべてでアイテムを分ける
    func pieces(_ i: Item, at beats: [Double]) -> [Item] {
        var out = [i]
        for b in beats.sorted() { if let (l, r) = split(out[out.count - 1], at: b) { out[out.count - 1] = l; out.append(r) } }
        return out
    }

    /// 左端を動かす（中身の位置は変えない）
    func trimmedStart(_ i: Item, to b: Double) -> Item {
        var n = i
        n.beat = Swift.max(0, min(b, i.beat + i.length - 0.01)); n.length = i.beat + i.length - n.beat
        let sec = seconds(n.beat) - seconds(i.beat)
        for k in n.takes.indices { n.takes[k].offset += sec * n.takes[k].speed }
        return n
    }
}

// MARK: MIDIからアイテムへ

struct NoteSplit {
    var drum = false            // 音程ごとに1トラック
    var clip: UUID?
    var base = 60.0             // この音のときピッチ0
    var velocity = true
    var fadeIn = Fade(), fadeOut = Fade()
    var method = PitchMethod.voice
    var flatten = true
    var loop = false
    var fit = false             // 短い素材を音符の長さまで伸ばす
    var stretch = StretchMode.auto
}

/// 音符と同じ位置・長さのアイテムを作る。和音は重ならないように別トラックへ分ける
func itemTracks(from t: Track, _ o: NoteSplit, in p: Project? = nil) -> [Track] {
    let source = p?.clips.first { $0.id == o.clip }.map { $0.end - $0.start }
    let notes = t.notes.sorted { ($0.beat, -$0.pitch) < ($1.beat, -$1.pitch) }
    var rows: [(key: Int, end: Double, items: [Item])] = []
    for n in notes {
        var take = Take(clip: o.clip, method: o.method, flatten: o.flatten && !o.drum)
        take.stretch = o.stretch
        if o.fit, !o.loop, let p, let source {
            let need = p.seconds(n.beat + n.length) - p.seconds(n.beat)
            if need > source { take.rate = max(0.05, source / need) }
        }
        take.pitch = o.drum ? 0 : Double(n.pitch + t.transpose) - o.base
        var item = Item(beat: n.beat, length: n.length, takes: [take], fadeIn: o.fadeIn, fadeOut: o.fadeOut)
        item.loop = o.loop
        if o.velocity { item.volume = 20 * log10(max(0.01, n.velocity)) }
        let k = o.drum ? rows.firstIndex { $0.key == n.pitch } : rows.firstIndex { $0.end <= n.beat + 1e-6 }
        if let k { rows[k].items.append(item); rows[k].end = n.beat + n.length }
        else { rows.append((n.pitch, n.beat + n.length, [item])) }
    }
    if o.drum { rows.sort { $0.key < $1.key } }
    return rows.enumerated().map { i, r in
        var n = Track(name: o.drum ? "\(t.name) \(noteName(r.key))" : rows.count > 1 ? "\(t.name) \(i + 1)" : t.name, mode: .items)
        n.items = r.items; n.volume = t.volume; n.pan = t.pan; n.fx = t.fx
        return n
    }
}

// MARK: 音作り

/// 4点補間で読み直す。speed倍の速さになる
func resample(_ x: [Float], _ speed: Double, _ n: Int) -> [Float] {
    var out = [Float](repeating: 0, count: max(0, n))
    guard !x.isEmpty, n > 0 else { return out }
    // 速くするときは、折り返して濁る高い音を先に除く
    let cut = min(1, 1 / speed), half = Sinc.half / cut, step = cut * Double(Sinc.fine)
    x.withUnsafeBufferPointer { p in
        Sinc.table.withUnsafeBufferPointer { h in
            for i in 0..<n {
                let s = Double(i) * speed, k = Int(s), f = s - Double(k)
                if k > p.count + Int(half) { break }
                if f < 1e-9, cut == 1 { out[i] = k < p.count ? p[k] : 0; continue }
                let a = max(0, Int((s - half).rounded(.up))), b = min(p.count - 1, Int((s + half).rounded(.down)))
                guard a <= b else { continue }
                var v: Float = 0
                for j in a...b {
                    let u = abs(s - Double(j)) * step, q = Int(u), g = Float(u - Double(q))
                    v += p[j] * (h[q] * (1 - g) + h[q + 1] * g)
                }
                out[i] = v * Float(cut)
            }
        }
    }
    return out
}
/// 帯域を保つ補間の形（窓をかけたsinc）
private enum Sinc {
    static let half = 24.0, fine = 512
    static let table: [Float] = {
        let n = Int(half) * fine
        return (0..<(n + 2)).map { i in
            let u = Double(i) / Double(fine), w = min(1, u / half)
            let win = 0.35875 + 0.48829 * cos(.pi * w) + 0.14128 * cos(2 * .pi * w) + 0.01168 * cos(3 * .pi * w)
            return Float((i == 0 ? 1 : sin(.pi * u) / (.pi * u)) * win)
        }
    }()
}

/// 音程を保って長さを変える（WSOLA）。左右で同じ切れ目を使う
func stretch(_ l: [Float], _ r: [Float], speed: Double, _ n: Int) -> ([Float], [Float]) {
    let N = 2048, hop = 1024, seek = 512
    var ol = [Float](repeating: 0, count: n + N), or = ol
    let mono = zip(l, r).map { $0 + $1 } + [Float](repeating: 0, count: N * 2)
    let win: [Float] = (0..<N).map { (i: Int) -> Float in let a: Double = 2 * Double.pi * Double(i) / Double(N); return Float(0.5 - 0.5 * cos(a)) }
    var prev = 0, out = 0, first = true
    while out < n {
        let want = Int(Double(out) * speed)
        if want >= l.count { break }
        var at = want
        if !first {
            let ref = prev + hop
            var best = -Float.infinity
            if ref + hop < mono.count {
                mono.withUnsafeBufferPointer { m in
                    var c = max(0, want - seek)
                    while c <= want + seek, c + hop < m.count {
                        var dot: Float = 0, e: Float = 1e-9, j = 0
                        while j < hop { dot += m[ref + j] * m[c + j]; e += m[c + j] * m[c + j]; j += 4 }
                        let v = dot / e.squareRoot()
                        if v > best { best = v; at = c }
                        c += 2
                    }
                }
            }
        }
        for j in 0..<N where at + j < l.count {
            let w = first && j < hop ? 1 : win[j]
            ol[out + j] += l[at + j] * w; or[out + j] += r[at + j] * w
        }
        prev = at; out += hop; first = false
    }
    return (Array(ol[0..<n]), Array(or[0..<n]))
}

/// 決まった長さで切ってつなぐだけの方式
func chop(_ x: [Float], speed: Double, window: Int, fade: Int, _ n: Int) -> [Float] {
    let W = max(64, window), F = max(8, min(W / 2, fade)), hop = W - F
    var out = [Float](repeating: 0, count: n + W), at = 0
    while at < n {
        let s = Int(Double(at) * speed)
        if s >= x.count { break }
        for j in 0..<W where s + j < x.count {
            let up = at == 0 ? 1 : min(1, Float(j) / Float(F)), down = min(1, Float(W - j) / Float(F))
            out[at + j] += x[s + j] * min(up, down)
        }
        at += hop
    }
    return Array(out[0..<n])
}

typealias SourceLoader = (_ media: UUID, _ from: Double, _ to: Double) async throws -> Stereo

struct ItemCache {
    struct WaveKey: Hashable { var take: Take; var clip: Clip?; var n: Int; var loop: Bool }
    struct SourceKey: Hashable { var media: UUID; var start: Double; var length: Double }
    var waves: [WaveKey: Stem] = [:]
    var sources: [SourceKey: Stereo] = [:]
    private(set) var samples = 0
    private static let limit = 20_000_000                       // 約80MB
    mutating func keep(_ k: WaveKey, _ s: Stem) { room(s.l.count * 2); waves[k] = s }
    mutating func keep(_ k: SourceKey, _ s: Stereo) { room(s.l.count * 2); sources[k] = s }
    /// 上限を超えるときは、いったん全部捨てる
    private mutating func room(_ n: Int) {
        if samples + n > Self.limit { self = ItemCache() }
        samples += n
    }
}

private let shortSource = 30.0      // 秒。これより長いソースは必要な所だけ読む

func renderTake(_ t: Take, loop: Bool, _ n: Int, _ p: Project, _ cache: inout ItemCache, _ load: SourceLoader) async throws -> Stem? {
    guard n > 0, t.rate > 0, let reg = p.region(t) else { return nil }
    let clip = p.clips.first { $0.id == t.clip }
    let key = ItemCache.WaveKey(take: t.soundOnly, clip: clip, n: n, loop: loop)
    if let w = cache.waves[key] { return w }
    let R = Int(reg.length * sampleRate), m = Int(Double(n) * t.speed) + 4, o = Int((t.offset * sampleRate).rounded())
    guard R > 0 else { return nil }
    if !loop, o >= R || o + m <= 0 { return nil }
    let whole = reg.length <= shortSource || (loop && (o < 0 || o + m > R))
    // 逆再生は「再生する向き」で数えた位置を裏返して読む
    let a = whole ? 0 : max(0, o), b = whole ? R : min(R, o + m)
    let lo = t.reverse ? R - b : a, hi = t.reverse ? R - a : b
    let sk = ItemCache.SourceKey(media: reg.media, start: reg.start + Double(lo) / sampleRate, length: Double(hi - lo) / sampleRate)
    let src: Stereo
    if let c = cache.sources[sk] { src = c } else {
        src = try await load(reg.media, sk.start, sk.start + sk.length)
        if reg.length <= shortSource { cache.keep(sk, src) }
    }
    let sr = src.r ?? src.l, edge = t.section ? Int(t.sectionFade * sampleRate) : 0
    var l = [Float](repeating: 0, count: m), r = l
    for i in 0..<m {
        var q = o + i
        if loop { q %= R; if q < 0 { q += R } } else if q < 0 || q >= R { continue }
        var g: Float = 1
        if edge > 0 { g = min(1, Float(q + 1) / Float(edge), Float(R - q) / Float(edge)) }
        let k = (t.reverse ? R - 1 - q : q) - lo
        if k >= 0, k < src.l.count { l[i] = src.l[k] * g; r[i] = sr[k] * g }
    }
    switch t.channels {
    case .normal: break
    case .swap: swap(&l, &r)
    case .mono: for i in 0..<m { l[i] = (l[i] + r[i]) / 2 }; r = l
    case .left: r = l
    case .right: l = r
    }
    let ratio = pow(2, t.pitch / 12)
    if t.method == .tape { l = resample(l, t.speed, n); r = resample(r, t.speed, n) }
    else {
        var rate = t.rate
        if !t.keepPitch, rate != 1 { l = resample(l, rate, n + 4); r = resample(r, rate, n + 4); rate = 1 }
        if t.stretch != .auto, abs(rate - 1) > 1e-9 {
            // 先に長さだけを変え、そのあと音程を変える
            (l, r) = lengthen(l, r, t, rate: rate, n)
            rate = 1
        }
        let voice = t.method.solo && Double(l.count) / sampleRate <= shortSource
        if voice, t.flatten || t.formant != 0 || ratio != 1 || rate != 1 {
            // 無音まで解析しないよう、音のある所までにする
            let used = min(l.count, max(1, loop || rate != t.rate ? l.count : R - o))
            let cl = Array(l[0..<used]), cr = Array(r[0..<used])
            let mono = zip(cl, cr).map { ($0 + $1) / 2 }
            let root = clip?.root ?? analyze(mono).root
            let v = Voice(mono, vowelSeconds: 0, root: root ?? 60)
            let flat = t.flatten ? root.map { hz($0 + t.pitch + (t.keepPitch ? 0 : 12 * log2(t.rate))) } : nil
            let same = cl == cr
            let run = t.method == .speech ? v.speech : v.shifted
            l = run(cl, n, ratio, rate, flat, t.formant)
            r = same ? l : run(cr, n, ratio, rate, flat, t.formant)
        } else if t.method.library {
            if ratio != 1 || rate != 1 || (t.method == .fine && t.formant != 0) {
                let used = min(l.count, max(1, Int((Double(n) * rate).rounded())))
                var a = [Float](repeating: 0, count: n), b = a
                if t.method == .touch { ks_touch(l, r, Int32(used), &a, &b, Int32(n), Float(sampleRate), Float(ratio)) }
                else { ks_band(l, r, Int32(used), &a, &b, Int32(n), Float(sampleRate), Float(ratio), Float(pow(2, t.formant / 12)), t.keepFormant ? 1 : 0, t.method == .fine ? 1 : 0) }
                l = a; r = b
            }
        } else if t.method != .light, t.method != .window, t.method != .sift, ratio != 1 || rate != 1 || t.formant != 0 {
            let used = min(l.count, max(1, Int((Double(n) * rate).rounded())))
            var a = [Float](repeating: 0, count: n), b = a
            let shape = Float(pow(2, t.formant / 12)), keep: Int32 = t.keepFormant || t.method.solo ? 1 : 0
            if t.method == .peak { ks_peak(l, r, Int32(used), &a, &b, Int32(n), Float(sampleRate), Float(ratio), shape, keep) }
            else { ks_stretch(l, r, Int32(used), &a, &b, Int32(n), Float(sampleRate), Float(ratio), shape, keep, 0) }
            l = a; r = b
        } else if ratio != 1 || rate != 1 {
            let len = Int(Double(n) * ratio) + 4
            if t.method == .window {
                let w = Int(t.window / 1000 * sampleRate), f = Int(t.windowFade / 1000 * sampleRate)
                l = windowed(l, ratio: ratio, rate: rate, window: w, fade: f, n); r = windowed(r, ratio: ratio, rate: rate, window: w, fade: f, n)
            } else if t.method == .sift {
                let f = Int((t.grain ?? 48) / 1000 * sampleRate), v = t.scatter ?? 0
l = sifted(l, ratio: ratio, rate: rate, fade: f, scatter: v, n); r = sifted(r, ratio: ratio, rate: rate, fade: f, scatter: v, n)
            } else { (l, r) = stretch(l, r, speed: rate / ratio, len) }
            if ratio != 1, t.method != .window, t.method != .sift { l = resample(l, ratio, n); r = resample(r, ratio, n) }
        }
        l = Array(l.prefix(n)); r = Array(r.prefix(n))
    }
    let s = Stem(l: l, r: r)
    if Double(n) / sampleRate < 15 { cache.keep(key, s) }
    return s
}

func renderItems(_ t: Track, _ p: Project, _ cache: inout ItemCache, feed: Feed = Feed(), _ load: SourceLoader) async throws -> Stem {
    var l: [Float] = [], r: [Float] = []
    for x in p.placed(t) where !x.item.mute {
        try Task.checkCancellation()
        let n = Int(x.length * sampleRate), at = Int(x.start * sampleRate)
        guard n > 0, at >= 0 else { continue }
        for take in x.item.playAll ? x.item.takes : [x.item.take] {
            guard let s = try await renderTake(take, loop: x.item.loop, n, p, &cache, load), let sr = s.r else { continue }
            let c = min(n, s.l.count, sr.count)
            if l.count < at + c {
                let more = [Float](repeating: 0, count: at + c - l.count)
                l += more; r += more
            }
            let g = Float(pow(10, (take.volume + x.item.volume) / 20)) * (take.invert ? -1 : 1)
            let gl = g * Float(min(1, 1 - take.pan)), gr = g * Float(min(1, 1 + take.pan))
            if let fx = x.item.fx, fx.active {
                // 残響が切れないよう、後ろに余白を足してから掛ける
                let tail = fx.reverb.on ? Int(3 * sampleRate) : fx.chorus.on ? Int(0.2 * sampleRate) : 0
                var a = Array(s.l[0..<c]) + [Float](repeating: 0, count: tail); var b: [Float]? = Array(sr[0..<c]) + [Float](repeating: 0, count: tail)
                for i in 0..<c { let f = Float(fadeGain(Double(i) / sampleRate, x.length, x.fadeIn, x.fadeOut)); a[i] *= f; b![i] *= f }
                fx.apply(&a, &b)
                if l.count < at + a.count { let more = [Float](repeating: 0, count: at + a.count - l.count); l += more; r += more }
                for i in a.indices { l[at + i] += a[i] * gl; r[at + i] += b![i] * gr }
                continue
            }
            let i0 = min(c, Int(x.fadeIn.length * sampleRate) + 1), o0 = max(0, c - Int(x.fadeOut.length * sampleRate) - 1)
            for i in 0..<c {
                let f: Float = i < i0 || i >= o0 ? Float(fadeGain(Double(i) / sampleRate, x.length, x.fadeIn, x.fadeOut)) : 1
                l[at + i] += s.l[i] * gl * f; r[at + i] += sr[i] * gr * f
            }
        }
    }
    return finish(Stem(l: l, r: r), t, feed)
}

// MARK: 保存形式

/// 写真から読み込んだときに付いていた長い識別番号を名前から外す
func cleanName(_ s: String) -> String {
    guard let r = s.range(of: "^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}-", options: .regularExpression), r.upperBound < s.endIndex else { return s }
    return String(s[r.upperBound...])
}

/// 古い版で保存したファイルに足りない項目を、今の初期値で補って読む
func decodeProject(_ data: Data) throws -> Project {
    func object<T: Encodable>(_ v: T) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) as? [String: Any] ?? [:]
    }
    func fill(_ list: Any?, _ base: [String: Any]) -> [[String: Any]] {
        (list as? [[String: Any]] ?? []).map { $0.merging(base) { a, _ in a } }
    }
    /// 入れ子の設定も、足りない項目だけを補う
    func deep(_ a: Any?, _ base: [String: Any]) -> [String: Any] {
        guard let a = a as? [String: Any] else { return base }
        return a.merging(base) { x, y in (y as? [String: Any]).map { deep(x, $0) } ?? x }
    }
    guard var p = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
    p.merge(try object(Project(name: ""))) { a, _ in a }
    p["video"] = deep(p["video"], try object(VideoSettings()))
    /// 前の版のイコライザーの値を、点の形に直す
    func modern(_ fx: [String: Any]) throws -> [String: Any] { var f = fx; if f["eq"] == nil, let e = EQ(old: f) { f["eq"] = try object(e) }; return f }
    let fxBase = try object(Effects()), videoBase = try object(TrackVideo())
    let synthBase = try object(Synth())
    let sendBase = try object(Send(to: UUID()))
    let takeBase = try object(Take()), itemBase = try object(Item(beat: 0, length: 1))
    p["media"] = fill(p["media"], ["made": false, "still": false, "silent": false])
    let objectBase = try object(VisualObject()), keyBase = try object(KeyFrame())
    let lensBase = try object(Lens())
    let placedObjects = p["objects"] as? [[String: Any]] ?? []
    p["objects"] = placedObjects.map { (o: [String: Any]) -> [String: Any] in deep(o["lens"] is [String: Any] ? o.merging(["lens": deep(o["lens"], lensBase)]) { _, b in b } : o, objectBase).merging(["keys": (o["keys"] as? [[String: Any]] ?? []).map { (k: [String: Any]) -> [String: Any] in deep(k, keyBase) }]) { _, b in b } }
    p["tracks"] = try fill(p["tracks"], try object(Track(name: ""))).map { t -> [String: Any] in
        var t = t
        if var fx = t["fx"] as? [String: Any] {
            // 前の版の「音圧アップを先に」を、順番の設定に置き換える
            if fx["order"] == nil, fx["loudFirst"] as? Bool == true { fx["order"] = FX.voice.map(\.rawValue) }
            t["fx"] = deep(try modern(fx), fxBase)
        }
        t["synth"] = deep(t["synth"], synthBase); t["sends"] = fill(t["sends"], sendBase); t["video"] = deep(t["video"], videoBase)
        t["items"] = try fill(t["items"], itemBase).map { i -> [String: Any] in
            var i = i; i["takes"] = fill(i["takes"], takeBase); if let f = i["fx"] as? [String: Any] { i["fx"] = deep(try modern(f), fxBase) }; return i
        }
        return t
    }
    var out = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: p))
    for i in out.objects.indices { out.objects[i].adopt() }
    for i in out.media.indices { out.media[i].name = cleanName(out.media[i].name) }
    for t in out.tracks.indices { for i in out.tracks[t].items.indices { for k in out.tracks[t].items[i].takes.indices {
        out.tracks[t].items[i].takes[k].name = cleanName(out.tracks[t].items[i].takes[k].name)
    } } }
    return out
}
