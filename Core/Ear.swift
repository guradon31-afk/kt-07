import Foundation
#if canImport(Net)
import Net
#endif

/// 聞き取った1音。時刻は秒。program 128 はドラム
struct Heard: Equatable, Codable { var program: Int; var pitch: Int; var start: Double; var end: Double }

/// 楽器の組。番号はモデルの学習時に決まっているので変えない
struct Voicing: Identifiable, Equatable {
    var id: Int; var name: String; var program: Int
    static let drums = Voicing(id: 36, name: "ドラム", program: 128)
    static let all: [Voicing] = [
        ("ピアノ", 0), ("エレピ", 2), ("鉄琴・木琴", 8), ("オルガン", 16), ("アコギ", 24), ("エレキ（クリーン）", 26), ("エレキ（歪み）", 29),
        ("ウッドベース", 32), ("ベース", 33), ("バイオリン", 40), ("ビオラ", 41), ("チェロ", 42), ("コントラバス", 43), ("ハープ", 46), ("ティンパニ", 47),
        ("ストリングス", 48), ("シンセストリングス", 50), ("歌", 52), ("オーケストラヒット", 55), ("トランペット", 56), ("トロンボーン", 57), ("チューバ", 58),
        ("ホルン", 60), ("ブラス", 61), ("ソプラノ・アルトサックス", 64), ("テナーサックス", 66), ("バリトンサックス", 67), ("オーボエ", 68),
        ("イングリッシュホルン", 69), ("ファゴット", 70), ("クラリネット", 71), ("フルート・笛", 72), ("シンセリード", 80), ("シンセパッド", 88),
    ].enumerated().map { Voicing(id: $0.offset, name: $0.element.0, program: $0.element.1) } + [drums]
    static func name(_ program: Int) -> String { all.first { $0.program == program }?.name ?? "楽器\(program)" }
}

/// モデルが出す記号の並び
enum Sign {
    static let end = 1, shift = 3, pitch = 1004, velocity = 1132, tie = 1134, program = 1135, drum = 1265, count = 1393

    /// 前の区間から鳴り続けている音を、次の区間の頭で伝える記号
    static func held(_ keys: [NoteKey]) -> [Int] {
        var out: [Int] = [], now: Int?
        for k in keys.sorted(by: { ($0.program, $0.pitch) < ($1.program, $1.pitch) }) {
            if k.program != now { out.append(program + k.program); now = k.program }
            out.append(pitch + k.pitch)
        }
        return out + [tie]
    }
    /// 選んだ楽器以外を出させない
    static func banned(_ groups: [Int]) -> [UInt8] {
        let ok = Set(Voicing.all.filter { groups.contains($0.id) && $0.id != 36 }.map(\.program)), drums = groups.contains(36)
        return (0..<count).map { t in
            if t >= drum { return drums ? 0 : 1 }
            if t >= program { return ok.contains(t - program) ? 0 : 1 }
            return 0
        }
    }
}
struct NoteKey: Hashable, Codable { var program: Int; var pitch: Int }

/// 記号を音符に直す。区間は5秒ごと
struct Decoder: Codable {
    private struct Open: Codable { var key: NoteKey; var at: Double }
    private(set) var notes: [Heard] = []
    private var open: [Open] = []
    private var from = 0.0, until: Double?, tick = 0, program: Int?, velocity: Int?
    private var head = true, skip = false, tied: Set<NoteKey> = [], started = false
    var held: [NoteKey] { open.map(\.key) }

    mutating func begin(_ t: Double, next: Double?) {
        if started, head { closeAll(from) }
        from = t; until = next; tick = Int((t * 100).rounded()); program = nil; velocity = nil
        head = true; skip = false; tied = []; started = true
    }
    mutating func feed(_ s: Int) {
        if head {
            switch s {
            case Sign.tie:
                head = false; velocity = nil
                for o in open where !tied.contains(o.key) { add(o, from) }
                open.removeAll { !tied.contains($0.key) }
            case Sign.shift..<Sign.pitch: head = false; skip = true; closeAll(from)     // 崩れた区間は使わない
            case Sign.program..<Sign.drum: program = s - Sign.program
            case Sign.pitch..<Sign.velocity: if let p = program { tied.insert(NoteKey(program: p, pitch: s - Sign.pitch)) }
            default: break
            }
            return
        }
        if skip { return }
        let t = Double(tick) / 100
        switch s {
        case Sign.shift..<Sign.pitch: if s > Sign.shift { tick = Int((from * 100).rounded()) + s - Sign.shift }
        case Sign.program..<Sign.drum: program = s - Sign.program
        case Sign.velocity..<Sign.tie: velocity = s - Sign.velocity
        case Sign.drum..<Sign.count: if t < until ?? .infinity { notes.append(Heard(program: 128, pitch: s - Sign.drum, start: t, end: t + 0.01)) }
        case Sign.pitch..<Sign.velocity:
            guard let p = program, let v = velocity, t < until ?? .infinity else { return }
            let key = NoteKey(program: p, pitch: s - Sign.pitch)
            if let i = open.firstIndex(where: { $0.key == key }) { add(open.remove(at: i), t) }
            if v > 0 { open.append(Open(key: key, at: t)) }
        default: break
        }
    }
    mutating func finish() -> [Heard] {
        if started, head { closeAll(from) } else { for o in open { add(o, o.at + 0.01) }; open = [] }
        return notes.sorted { ($0.start, $0.program, $0.pitch) < ($1.start, $1.program, $1.pitch) }
    }
    private mutating func closeAll(_ t: Double) { for o in open { add(o, t) }; open = [] }
    private mutating func add(_ o: Open, _ t: Double) {
        notes.append(Heard(program: o.key.program, pitch: o.key.pitch, start: o.at, end: max(t, o.at + 0.01)))
    }
}

/// 次の記号を当てるもの（テストでは偽物に差し替える）
protocol Listener: AnyObject {
    var opening: Int { get }
    func begin(_ pcm: [Float], groups: [Int])
    func next(_ signs: [Int]) -> Int       // 続けられないときは負の数
}

/// 途中までの耳コピ。next は次に聞く区間
struct EarPart: Codable { var next = 0; var state = Decoder() }

/// 16kHzの音を5秒ずつ聞き取る。step には、終わった割合とここまでの音数を渡す。区間が終わるたびに save に途中経過を渡す
func listen(_ pcm: [Float], _ net: Listener, groups: [Int] = [], from: EarPart? = nil, save: (EarPart) -> Void = { _ in }, step: (Double, Int) throws -> Void) throws -> [Heard] {
    let size = 80_000, count = (pcm.count + size - 1) / size
    var d = from?.state ?? Decoder()
    for c in min(count, from?.next ?? 0)..<count {
        if c > 0 { save(EarPart(next: c, state: d)) }
        try step(Double(c) / Double(count), d.notes.count)
        var part = Array(pcm[(c * size)..<min(pcm.count, (c + 1) * size)])
        part += [Float](repeating: 0, count: size - part.count)
        d.begin(Double(c) * 5, next: c + 1 < count ? Double(c + 1) * 5 : nil)
        let given = c == 0 ? [] : Sign.held(d.held)
        for s in given { d.feed(s) }
        net.begin(part, groups: groups)
        var input = [net.opening] + given
        for i in given.count..<2000 {
            // 音の多い区間でも、進み具合が止まって見えないようにする
            if i % 8 == 7 { try step((Double(c) + 0.98 * (1 - exp(-Double(i) / 300))) / Double(count), d.notes.count) }
            let s = net.next(input)
            if s < 0 || s == Sign.end { break }
            d.feed(s); input = [s]
        }
    }
    return d.finish()
}

/// 耳コピのモデル
final class EarNet: Listener {
    private let model: OpaquePointer
    private var ban: [UInt8]?
    let layers: Int
    let opening: Int
    init(_ url: URL) throws {
        var err = [CChar](repeating: 0, count: 300)
        guard let m = kn_open(url.path, &err, 300) else { throw EarError(message: String(cString: err)) }
        var d: Int32 = 0, l: Int32 = 0, c: Int32 = 0
        kn_info(m, &d, &l, &c); model = m; layers = Int(l); opening = Int(c)
    }
    deinit { kn_close(model) }
    static func importFile(_ from: URL, _ to: URL) throws {
        var err = [CChar](repeating: 0, count: 300)
        if kn_import(from.path, to.path, &err, 300) != 0 { throw EarError(message: String(cString: err)) }
    }
    func begin(_ pcm: [Float], groups: [Int]) {
        ban = groups.isEmpty ? nil : Sign.banned(groups)
        kn_begin(model, pcm, groups.map(Int32.init), Int32(groups.count))
    }
    func next(_ signs: [Int]) -> Int {
        let t = signs.map(Int32.init)
        if let ban { return Int(kn_step(model, t, Int32(t.count), ban)) }
        return Int(kn_step(model, t, Int32(t.count), nil))
    }
    var scores: [Float] { Array(UnsafeBufferPointer(start: kn_logits(model), count: opening)) }
}
struct EarError: LocalizedError { var message: String; var errorDescription: String? { message } }

/// 22050Hzの音から、1秒50コマの拍・小節頭の手がかりを出す。progress が false を返したら中止
func beatClues(_ pcm: [Float], model: URL, progress: @escaping (Double) -> Bool) throws -> (beat: [Float], down: [Float]) {
    guard let m = kb_open(model.path) else { throw EarError(message: "拍を調べる部品を読めません") }
    defer { kb_close(m) }
    let n = Int(kb_frames(Int32(pcm.count)))
    var a = [Float](repeating: -1000, count: n), b = a
    final class Box { let f: (Double) -> Bool; init(_ f: @escaping (Double) -> Bool) { self.f = f } }
    let box = Box(progress)
    let r = withExtendedLifetime(box) {
        kb_run(m, pcm, Int32(pcm.count), &a, &b, { u, v in
            guard let u else { return 1 }
            return Unmanaged<Box>.fromOpaque(u).takeUnretainedValue().f(Double(v)) ? 1 : 0
        }, Unmanaged.passUnretained(box).toOpaque())
    }
    if r != 0 { throw CancellationError() }
    return (a, b)
}
