import Foundation

// 効果の一覧。追加したものだけを並べ、付け外し・入り切り・並べ替え・コピーができるようにする

extension FX {
    var note: String {
        switch self {
        case .kero: return "音程をそろえる。ケロケロ声にも"
        case .eq: return "高さごとに音量を変える"
        case .attack: return "音の出だしや余韻を強くする"
        case .comp: return "大きい音を抑えて音量をそろえる"
        case .ott: return "3つの帯域をつぶして派手にする"
        case .chorus: return "声を重ねて厚みと広がりを出す"
        case .reverb: return "部屋やホールの響きを足す"
        case .shock: return "1つのつまみで音圧を上げる"
        case .peak: return "天井を超えないように抑える"
        case .max: return "最後にかけて全体の音圧を上げる"
        }
    }
    static let groups: [(String, [FX])] = [("音程・音色", [.kero, .eq, .attack]), ("音量・音圧", [.comp, .ott, .shock, .peak, .max]), ("響き・広がり", [.chorus, .reverb])]
}

extension Effects {
    /// 一覧に並んでいるか。切ってあるものも含む
    func has(_ x: FX) -> Bool { added?.contains(x) == true || raw(x) }
    /// 並んでいるものを、かかる順に
    func rack(_ all: [FX] = FX.standard) -> [FX] { FX.tidy(order, all).filter(has) }

    mutating func add(_ x: FX) {
        guard !has(x) else { set(x, true); return }
        let list = rack(FX.allCases)
        added = (added ?? []) + [x]; set(x, true)
        if x == .attack { attack = 30 }
        if x == .shock { shock.amount = 25 }
        arrange(list + [x])
    }
    mutating func remove(_ x: FX) { take(x, Effects()); added?.removeAll { $0 == x }; resting?.removeAll { $0 == x }; tidy() }
    mutating func set(_ x: FX, _ on: Bool) {
        if !on, !has(x) { return }
        if added?.contains(x) != true { added = (added ?? []) + [x] }
        switch x {
        case .kero: kero.on = on; case .eq: eq.on = on; case .comp: comp = on; case .ott: ott.on = on; case .chorus: chorus.on = on
        case .reverb: reverb.on = on; case .peak: peak.on = on; case .max: max.on = on
        case .attack, .shock: resting?.removeAll { $0 == x }; if !on { resting = (resting ?? []) + [x] }; tidy()
        }
    }
    /// 入っているか。イコライザーが平らなど、まだ何も変えていないものも入っていると数える
    func lit(_ x: FX) -> Bool {
        switch x { case .eq: return has(x) && eq.on; case .attack, .shock: return has(x) && resting?.contains(x) != true; default: return isOn(x) }
    }
    /// 一覧の並びを、かける順番にする。並んでいないものは後ろへ
    mutating func arrange(_ list: [FX]) { order = list + FX.tidy(order, FX.standard).filter { !list.contains($0) } }
    mutating func move(_ from: IndexSet, _ to: Int, _ all: [FX] = FX.standard) {
        let list = rack(all); let moved = from.map { list[$0] }
        var out = list; for i in from.sorted(by: >) { out.remove(at: i) }
        out.insert(contentsOf: moved, at: Swift.max(0, Swift.min(out.count, to - from.filter { $0 < to }.count)))
        arrange(out)
    }
    /// 効果1つ分の設定を写す
    mutating func take(_ x: FX, _ o: Effects) {
        switch x {
        case .kero: kero = o.kero; case .eq: eq = o.eq; case .attack: attack = o.attack; sustain = o.sustain
        case .comp: comp = o.comp; threshold = o.threshold; ratio = o.ratio; makeup = o.makeup
        case .ott: ott = o.ott; case .chorus: chorus = o.chorus; case .reverb: reverb = o.reverb; case .shock: shock = o.shock; case .peak: peak = o.peak; case .max: max = o.max
        }
    }
    /// 構成を貼り付ける。replace なら今のものを消してから、そうでなければ後ろに足す（同じ種類は新しい設定になる）
    mutating func paste(_ o: Effects, replace: Bool, _ all: [FX] = FX.standard) {
        if replace { for x in rack(all) { remove(x) } }
        let new = o.rack(all), old = rack(all).filter { !new.contains($0) }
        for x in new {
            take(x, o); if added?.contains(x) != true { added = (added ?? []) + [x] }
            resting?.removeAll { $0 == x }; if o.resting?.contains(x) == true { resting = (resting ?? []) + [x] }
        }
        arrange(old + new); tidy()
    }
    private mutating func tidy() { if added?.isEmpty == true { added = nil }; if resting?.isEmpty == true { resting = nil } }
}
extension Project {
    /// マスターの効果を、トラックと同じ形で扱う
    var masterRack: Effects {
        get { var e = Effects(); e.eq = eq; e.ott = ott; e.shock = shock; e.peak = peak; e.max = max; e.order = masterOrder; e.added = masterAdded; e.resting = masterResting; return e }
        set { eq = newValue.eq; ott = newValue.ott; shock = newValue.shock; peak = newValue.peak; max = newValue.max; masterOrder = FX.tidy(newValue.order, FX.master); masterAdded = newValue.added; masterResting = newValue.resting }
    }
}

// MARK: 映像

/// 種類ごとに1つだけ付けられる効果。重ねがけするものより先にかかる
enum Basic: String, Codable, CaseIterable, Identifiable {
    case enter, leave, smear, shake, tune, crop, key, solid
    case blur, shadow, tile         // 前の版のもの。使っているときだけ並ぶ
    var id: String { rawValue }
    static let offered: [Basic] = [.enter, .leave, .smear, .shake, .tune, .crop, .key, .solid]
    var label: String {
        switch self {
        case .enter: return "出だしの動き"; case .leave: return "消えるときの動き"; case .smear: return "モーションブラー"; case .shake: return "振動"; case .solid: return "立体化"
        case .tune: return "色調補正"; case .crop: return "クリッピング"; case .key: return "クロマキー"
        case .blur: return "ぼかし・モザイク（前の版）"; case .shadow: return "影（前の版）"; case .tile: return "並べる（前の版）"
        }
    }
    var note: String {
        switch self {
        case .enter: return "現れた瞬間の拡大や跳ね返り"; case .leave: return "終わりぎわの動きと消え方"; case .smear: return "動きに尾を付ける"; case .shake: return "細かく揺らす"; case .solid: return "文字や図形に厚みを付けて3Dにする"
        case .tune: return "明るさ・コントラスト・彩度・色相"; case .crop: return "上下左右の端を切り落とす"; case .key: return "決めた色を透明にする"
        default: return ""
        }
    }
}
extension Look {
    /// 切ってある効果を外した、実際に描く設定
    var live: Look { var n = self; for b in resting ?? [] { n.reset(b) }; n.added = nil; n.resting = nil; return n }
    func uses(_ b: Basic) -> Bool {
        switch b {
        case .tune: return bright != 0 || contrast != 1 || saturation != 1 || hue != 0 || mono
        case .blur: return blur > 0 || mosaic > 0
        case .crop: return left != 0 || top != 0 || right != 0 || bottom != 0
        case .key: return key; case .shadow: return shadow; case .shake: return shakeX != 0 || shakeY != 0; case .tile: return across > 1 || down > 1; case .smear: return smear?.on == true; case .solid: return solid?.on == true
        case .enter, .leave: return false
        }
    }
    mutating func take(_ b: Basic, _ o: Look) {
        switch b {
        case .tune: bright = o.bright; contrast = o.contrast; saturation = o.saturation; hue = o.hue; mono = o.mono; tone = o.tone
        case .blur: blur = o.blur; mosaic = o.mosaic
        case .crop: left = o.left; top = o.top; right = o.right; bottom = o.bottom
        case .key: key = o.key; keyColor = o.keyColor; keyRange = o.keyRange; keySoft = o.keySoft
        case .shadow: shadow = o.shadow; shadowX = o.shadowX; shadowY = o.shadowY; shadowAlpha = o.shadowAlpha
        case .shake: shakeX = o.shakeX; shakeY = o.shakeY; shakeRate = o.shakeRate
        case .tile: across = o.across; down = o.down
        case .smear: smear = o.smear
        case .solid: solid = o.solid
        case .enter, .leave: break
        }
    }
    mutating func reset(_ b: Basic) { take(b, Look()) }
}
/// 1つのものに付いている映像の効果のまとまり
struct Dress: Equatable {
    var look = Look(), motion = Motion()
    var leave: Motion?              // 音に合わせて映るトラックにはない
    static let plainLeave = VisualObject().leave

    private var extra: [Basic] { look.added ?? [] }
    func has(_ b: Basic) -> Bool { b == .leave && leave == nil ? false : extra.contains(b) || uses(b) }
    private func uses(_ b: Basic) -> Bool { switch b { case .enter: return motion.on; case .leave: return leave?.on == true; default: return look.uses(b) } }
    var basics: [Basic] { Basic.allCases.filter(has) }
    var offered: [Basic] { Basic.offered.filter { $0 != .leave || leave != nil } }
    var isEmpty: Bool { basics.isEmpty && (look.filters ?? []).isEmpty && look.blend == .normal }
    var count: Int { basics.count + (look.filters ?? []).count }

    func lit(_ b: Basic) -> Bool {
        switch b { case .enter: return motion.on; case .leave: return leave?.on == true; case .key: return look.key; case .shadow: return look.shadow; case .smear: return look.smear?.on == true; case .solid: return look.solid?.on == true; default: return look.resting?.contains(b) != true }
    }
    mutating func set(_ b: Basic, _ on: Bool) {
        note(b)
        switch b {
        case .enter: motion.on = on; case .leave: leave?.on = on; case .key: look.key = on; case .shadow: look.shadow = on
        case .smear: var s = look.smear ?? Smear(); s.on = on; look.smear = s
        case .solid: var s = look.solid ?? Solid(); s.on = on; look.solid = s
        default: look.resting?.removeAll { $0 == b }; if !on { look.resting = (look.resting ?? []) + [b] }; tidy()
        }
    }
    mutating func add(_ b: Basic) {
        let new = !has(b); set(b, true)
        if new, b == .shake { look.shakeX = 0.01; look.shakeY = 0.01 }
    }
    mutating func remove(_ b: Basic) {
        switch b { case .enter: motion = Motion(); case .leave: if leave != nil { leave = Dress.plainLeave }; default: look.reset(b) }
        look.added?.removeAll { $0 == b }; look.resting?.removeAll { $0 == b }; tidy()
    }
    /// その種類に付けられるものだけにする。グループには、中身の色などを変える効果は付かない
    func fit(_ k: ObjectKind) -> Dress {
        if k == .camera { return Dress(leave: leave) }
        if k == .model { var d = self; for b in [Basic.solid, .smear, .tile] { d.remove(b) }; return d }
        guard k == .group else { return self }
        var d = self; for b in d.basics where ![.enter, .leave, .smear].contains(b) { d.remove(b) }
        d.look.blend = .normal; return d
    }
    mutating func clear() { look = Look(); motion = Motion(); if leave != nil { leave = Dress.plainLeave } }
    /// 構成を貼り付ける。replace でなければ、重ねがけする効果は後ろに足し、1つだけの効果は新しい設定にする
    mutating func paste(_ o: Dress, replace: Bool) {
        if replace { clear() }
        for b in o.basics where b != .leave || leave != nil {
            switch b { case .enter: motion = o.motion; case .leave: if let l = o.leave { leave = l }; default: look.take(b, o.look) }
            note(b); look.resting?.removeAll { $0 == b }; if o.look.resting?.contains(b) == true { look.resting = (look.resting ?? []) + [b] }
        }
        if replace || o.look.blend != .normal { look.blend = o.look.blend }
        let new = (o.look.filters ?? []).map { f -> Filter in var n = f; n.id = UUID(); return n }
        if !new.isEmpty { look.filters = (look.filters ?? []) + new }
        tidy()
    }
    private mutating func note(_ b: Basic) { if look.added?.contains(b) != true { look.added = (look.added ?? []) + [b] } }
    private mutating func tidy() { if look.added?.isEmpty == true { look.added = nil }; if look.resting?.isEmpty == true { look.resting = nil } }
}
extension TrackVideo {
    var dress: Dress { get { Dress(look: look, motion: motion) } set { look = newValue.look; motion = newValue.motion } }
}
extension VisualObject {
    var dress: Dress { get { Dress(look: video.look, motion: video.motion, leave: leave) } set { video.look = newValue.look; video.motion = newValue.motion; leave = newValue.leave ?? leave } }
}
