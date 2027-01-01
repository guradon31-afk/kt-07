import Foundation
#if canImport(Net)
import Net
#endif

/// 重ねがけする映像の効果1つ。長さの値は、高さ1080の画面での画素数で持つ
struct Filter: Codable, Equatable, Identifiable {
    struct Control { var name: String, low: Double, high: Double, start: Double, digits = 0 }
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case glow, shine, flash, diffuse, light, gradient, mono, split, invert, luma
        case blur, edge, lens, radial, along, sharp
        case rim, shadow, bevel, outline, slant, mask, wipe
        case raster, ripple, polar, mirror, tile, spread, mosaic, noise
        var id: String { rawValue }
        static let groups: [(String, [Kind])] = [
            ("光・色", [.glow, .shine, .flash, .diffuse, .light, .gradient, .mono, .split, .invert, .luma]),
            ("ぼかし", [.blur, .edge, .lens, .radial, .along, .sharp]),
            ("縁・切り抜き", [.rim, .shadow, .bevel, .outline, .slant, .mask, .wipe]),
            ("変形・模様", [.raster, .ripple, .polar, .mirror, .tile, .spread, .mosaic, .noise]),
        ]
        var label: String {
            switch self {
            case .glow: return "グロー"; case .shine: return "発光"; case .flash: return "閃光"; case .diffuse: return "拡散光"; case .light: return "ライト"
            case .gradient: return "グラデーション"; case .mono: return "単色化"; case .split: return "色ずれ"; case .invert: return "反転"; case .luma: return "ルミナンスキー"
            case .blur: return "ぼかし"; case .edge: return "境界ぼかし"; case .lens: return "レンズブラー"; case .radial: return "放射ブラー"; case .along: return "方向ブラー"; case .sharp: return "シャープ"
            case .rim: return "縁取り"; case .shadow: return "シャドー"; case .bevel: return "凸エッジ"; case .outline: return "エッジ抽出"; case .slant: return "斜めクリッピング"; case .mask: return "マスク"; case .wipe: return "ワイプ"
            case .raster: return "ラスター"; case .ripple: return "波紋"; case .polar: return "極座標変換"; case .mirror: return "ミラー"; case .tile: return "画像ループ"; case .spread: return "タイル表示"; case .mosaic: return "モザイク"; case .noise: return "ノイズ"
            }
        }
        var note: String {
            switch self {
            case .glow: return "明るい所が強く光ります。形を変えると光の筋が伸びます"
            case .shine: return "明るい所のまわりが、遠くまでやわらかく光ります"
            case .flash: return "中心から光が吹き出します"
            case .diffuse: return "全体に霧がかかったように、光がにじみます"
            case .luma: return "明るさで透明にします。基準は0が黒、4096が白です"
            case .edge: return "絵の端だけを内側へぼかして消します"
            case .lens: return "ピントが外れたときの丸いぼけです。光の強さで、明るい点が丸く残ります"
            case .raster: return "1列ごとに波打たせます"
            case .polar: return "絵を丸く巻きます。上が中心になります"
            case .wipe: return "出始めと消え際に、形に沿って現れたり消えたりします"
            case .spread: return "同じ絵を敷き詰めて、画面の外まで続いているように見せます。ずれを動かすと、途切れずに流れます（モーションタイル）"
            case .tile: return "並べた絵を流せます。速さは1秒あたりです"
            default: return ""
            }
        }
        var controls: [Control] {
            func c(_ n: String, _ a: Double, _ b: Double, _ s: Double, _ d: Int = 0) -> Control { Control(name: n, low: a, high: b, start: s, digits: d) }
            let x = c("中心の横", -2000, 2000, 0), y = c("中心の縦", -2000, 2000, 0)
            switch self {
            case .glow: return [c("強さ", 0, 200, 40), c("拡散", 1, 200, 30), c("しきい値", 0, 100, 40), c("ぼかし", 0, 50, 1)]
            case .shine: return [c("強さ", 0, 200, 20), c("拡散", 1, 500, 250), c("しきい値", 0, 100, 80)]
            case .flash: return [c("強さ", 0, 100, 100), x, y]
            case .diffuse: return [c("強さ", 0, 100, 50), c("拡散", 0, 200, 12)]
            case .light: return [c("強さ", 0, 200, 100), c("拡散", 0, 200, 25), c("絵に当てない割合", 0, 100, 0)]
            case .gradient: return [c("強さ", 0, 100, 100), x, y, c("角度", -360, 360, 0), c("幅", 1, 2000, 100)]
            case .mono: return [c("強さ", 0, 100, 100)]
            case .split: return [c("ずれ幅", 0, 300, 5), c("角度", -360, 360, 0), c("強さ", 0, 100, 100)]
            case .invert: return []
            case .luma: return [c("基準の明るさ", 0, 4096, 2048), c("ぼかし", 0, 4096, 512)]
            case .blur: return [c("範囲", 0, 300, 5), c("縦横比", -100, 100, 0), c("光の強さ", 0, 60, 0)]
            case .edge: return [c("範囲", 0, 300, 5), c("縦横比", -100, 100, 0)]
            case .lens: return [c("範囲", 0, 100, 5), c("光の強さ", 0, 60, 32)]
            case .radial: return [c("範囲", 0, 75, 20), x, y]
            case .along: return [c("範囲", 0, 400, 20), c("角度", -360, 360, 50)]
            case .sharp: return [c("強さ", 0, 300, 50), c("範囲", 1, 100, 5)]
            case .rim: return [c("太さ", 0, 60, 3), c("ぼかし", 0, 100, 10)]
            case .shadow: return [c("横", -300, 300, -40), c("縦", -300, 300, 24), c("濃さ", 0, 100, 40), c("拡散", 0, 100, 10)]
            case .bevel: return [c("幅", 1, 60, 4), c("高さ", 0, 10, 1, 2), c("角度", -360, 360, -45)]
            case .outline: return [c("強さ", 0, 1000, 100), c("しきい値", 0, 100, 0)]
            case .slant: return [x, y, c("角度", -360, 360, 0), c("ぼかし", 0, 500, 1), c("幅", -2000, 2000, 0)]
            case .mask: return [x, y, c("回転", -360, 360, 0), c("大きさ", 0, 3000, 300), c("縦横比", -100, 100, 0), c("ぼかし", 0, 500, 0)]
            case .wipe: return [c("イン（秒）", 0, 5, 0.5, 2), c("アウト（秒）", 0, 5, 0.5, 2), c("ぼかし", 0, 300, 2)]
            case .raster: return [c("横幅", 0, 500, 100), c("高さ", 2, 1000, 100), c("周期（毎秒）", -10, 10, 1, 2)]
            case .ripple: return [x, y, c("幅", 2, 500, 30), c("高さ", 0, 300, 15), c("速度", -2000, 2000, 150), c("波紋の数（0で無限）", 0, 30, 0)]
            case .polar: return [c("中心の幅", 0, 1000, 0), c("拡大率", 5, 400, 100), c("回転", -3600, 3600, 0), c("渦巻", -8, 8, 0, 2)]
            case .mirror: return [c("透明度", 0, 100, 0), c("減衰", 0, 100, 0), c("境目調整", -500, 500, 0)]
            case .tile: return [c("横の数", 1, 20, 2), c("縦の数", 1, 20, 2), c("横の速さ", -3000, 3000, 0), c("縦の速さ", -3000, 3000, 0)]
            case .spread: return [c("横のずれ", -6000, 6000, 0), c("縦のずれ", -6000, 6000, 0), c("タイルの幅（%）", 2, 300, 100), c("タイルの高さ（%）", 2, 300, 100), c("敷く幅（%）", 10, 5000, 1000), c("敷く高さ（%）", 10, 5000, 1000), c("段ごとのずれ（%）", -100, 100, 0), c("横に流す速さ（毎秒）", -6000, 6000, 0), c("縦に流す速さ（毎秒）", -6000, 6000, 0)]
            case .mosaic: return [c("大きさ", 1, 300, 12)]
            case .noise: return [c("強さ", 0, 100, 100), c("横の細かさ", 0.1, 100, 1, 1), c("縦の細かさ", 0.1, 100, 1, 1), c("しきい値", 0, 100, 0), c("変化の速さ", 0, 50, 0, 1), c("シード", 0, 100, 0)]
            }
        }
        /// 種類の選択肢
        var picks: [String] {
            switch self {
            case .glow: return ["通常", "十字（縦横）", "十字（斜め）", "8方向", "横一線"]
            case .flash: return ["手前に足す", "奥に置く", "光だけ"]
            case .gradient: return ["線", "円", "四角", "凸形"] + ["線（加算）", "円（加算）", "四角（加算）", "凸形（加算）", "線（乗算）", "円（乗算）", "四角（乗算）", "凸形（乗算）"]
            case .split: return ["赤緑A", "赤青A", "緑青A", "赤緑B", "赤青B", "緑青B"]
            case .luma: return ["暗い部分を消す", "明るい部分を消す", "両方を消す", "両方を消す（ぼかし無し）"]
            case .mask: return ["円", "四角", "三角", "五角", "六角"]
            case .wipe: return ["円", "ひし形", "時計", "横", "縦", "四角"]
            case .spread: return ["1段おきに横へずらす", "1列おきに縦へずらす"]
            case .mirror: return ["上", "下", "左", "右"]
            case .invert: return ["左右", "上下", "明るさ", "色相", "透明度"]
            default: return []
            }
        }
        /// 切り替えの名前
        var flag: String? {
            switch self {
            case .glow: return "光だけを出す"; case .blur, .lens, .radial, .along: return "大きさを広げない"; case .edge: return "透明な部分の境界もぼかす"; case .mosaic: return "タイル風"
            case .mono: return "明るさを保つ"; case .outline: return "透明な部分の輪郭を取る"; case .mask: return "マスクを反転"; case .wipe: return "向きを反転"; case .raster: return "縦にずらす"
            case .spread: return "隣り合う絵を鏡のように返す（継ぎ目が目立たない）"
            case .mirror: return "映した分も含めて中央に置く"; case .noise: return "絵に混ぜる（切ると透明になる）"
            default: return nil
            }
        }
        /// 0:色なし 1:元の色も選べる 2:1色 3:2色
        var colors: Int { switch self { case .glow, .shine, .flash, .outline: return 1; case .light, .mono, .rim, .shadow: return 2; case .gradient: return 3; default: return 0 } }
        /// 値を変えなくても、時間で絵が変わるか
        func moves(_ v: [Double]) -> Bool { switch self { case .raster, .ripple, .wipe: return true; case .tile: return v.count > 3 && (v[2] != 0 || v[3] != 0); case .spread: return v.count > 8 && (v[7] != 0 || v[8] != 0); case .noise: return v.count > 4 && v[4] != 0; default: return false } }
        var number: Int32 {
            switch self {
            case .glow: return Int32(KF_GLOW); case .shine: return Int32(KF_SHINE); case .flash: return Int32(KF_FLASH); case .diffuse: return Int32(KF_DIFFUSE); case .light: return Int32(KF_LIGHT); case .gradient: return Int32(KF_GRADIENT); case .mono: return Int32(KF_MONO); case .split: return Int32(KF_SPLIT); case .invert: return Int32(KF_INVERT); case .luma: return Int32(KF_LUMA)
            case .blur: return Int32(KF_BLUR); case .edge: return Int32(KF_EDGE); case .lens: return Int32(KF_LENS); case .radial: return Int32(KF_RADIAL); case .along: return Int32(KF_ALONG); case .sharp: return Int32(KF_SHARP)
            case .rim: return Int32(KF_RIM); case .shadow: return Int32(KF_SHADOW); case .bevel: return Int32(KF_BEVEL); case .outline: return Int32(KF_OUTLINE); case .slant: return Int32(KF_SLANT); case .mask: return Int32(KF_MASK); case .wipe: return Int32(KF_WIPE)
            case .raster: return Int32(KF_RASTER); case .ripple: return Int32(KF_RIPPLE); case .polar: return Int32(KF_POLAR); case .mirror: return Int32(KF_MIRROR); case .tile: return Int32(KF_TILE); case .spread: return Int32(KF_SPREAD); case .mosaic: return Int32(KF_MOSAIC); case .noise: return Int32(KF_NOISE)
            }
        }
    }
    var id = UUID()
    var kind: Kind
    var on = true
    var values: [Double]
    var ends: [Double]?             // 終わりの値。あれば、始まりから終わりまでかけて変わる
    var ease = Ease(kind: .linear)
    var pick = 0, flag = false
    var tint = Paint(), other = Paint(r: 0, g: 0, b: 0), tinted = false

    init(_ k: Kind) {
        kind = k; values = k.controls.map(\.start); flag = k == .mono || k == .mirror || k == .noise
        switch k { case .rim, .shadow: tint = Paint(r: 0, g: 0, b: 0); case .mirror: pick = 1; default: break }
    }
    /// 進み具合 u（0〜1）のときの値
    func at(_ u: Double) -> Filter {
        guard let e = ends else { return self }
        var n = self; let k = ease.at(u)
        for i in n.values.indices where i < e.count { n.values[i] += (e[i] - n.values[i]) * k }
        n.ends = nil; return n
    }
    /// 位相をそろえるなど、時刻ごとに計算し直しが要るか
    var moves: Bool { kind.moves(values) }
}

extension Still {
    /// 効果を順にかける。box は使う範囲、unit は「高さ1080の画面の1画素」が手元の何画素か。返すのは、できた絵と元の左上の角の位置
    func filtered(_ all: [Filter], box: [Double], unit: Double, limit: Int, age: Double, rest: Double, view: [Double]? = nil) -> (Still, Double, Double) {
        let k = kf_open(image, box, unit, Int32(limit))
        for f in all {
            var s = kf_step(); s.kind = f.kind.number
            withUnsafeMutableBytes(of: &s.v) { p in let v = p.bindMemory(to: Double.self); for (i, x) in f.values.prefix(10).enumerated() { v[i] = x } }
            s.pick = Int32(f.pick); s.flag = f.flag ? 1 : 0
            switch f.kind {
            case .mask: s.pick += 1
            case .gradient: s.pick = Int32(f.pick % 4 + f.pick / 4 * 10)
            case .invert: s.flag = [2, 1, 4, 8, 16][max(0, min(4, f.pick))]
            case .raster: s.pick = 0
            default: break
            }
            s.tint = (f.tint.r, f.tint.g, f.tint.b); s.other = (f.other.r, f.other.g, f.other.b); s.tinted = f.kind.colors > 1 || f.tinted ? 1 : 0
            s.t = age; s.left = rest
            if let v = view { s.seen = 1; s.view = (v[0], v[1], v[2], v[3]) }
            kf_run(k, &s)
        }
        var w: Int32 = 0, h: Int32 = 0, x = 0.0, y = 0.0
        kf_size(k, &w, &h, &x, &y)
        let o = Still(Int(w + 1), Int(h + 1), alpha: true); var d = o.image
        kf_close(k, &d)
        return (o, x, y)
    }
}
