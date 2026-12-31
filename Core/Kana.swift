import Foundation

/// 1拍分の音（「きょ」「っ」「ん」など）
struct Mora: Equatable {
    var kana: String
    var head: String            // 子音の種類。母音だけなら空
    var vowel: String           // a i u e o、「ん」は n、「っ」は空

    static let order = Array("あいうえおかきくけこがぎぐげごさしすせそざじずぜぞたちつてとだぢづでどなにぬねのはひふへほばびぶべぼぱぴぷぺぽまみむめもやゆよらりるれろわゐゑをんゔ").map(String.init)
    private static let rows: [(String, String)] = [("", "あいうえお"), ("k", "かきくけこ"), ("g", "がぎぐげご"), ("s", "さしすせそ"), ("z", "ざじずぜぞ"), ("t", "たちつてと"), ("d", "だぢづでど"), ("n", "なにぬねの"),
        ("h", "はひふへほ"), ("b", "ばびぶべぼ"), ("p", "ぱぴぷぺぽ"), ("m", "まみむめも"), ("r", "らりるれろ")]
    private static let table: [Character: (String, String)] = {
        var t: [Character: (String, String)] = [:]
        for (h, r) in rows { for (c, v) in zip(r, "aiueo") { t[c] = (h, String(v)) } }
        t["や"] = ("y", "a"); t["ゆ"] = ("y", "u"); t["よ"] = ("y", "o"); t["わ"] = ("w", "a"); t["ゐ"] = ("", "i"); t["ゑ"] = ("", "e"); t["を"] = ("", "o"); t["ん"] = ("", "n"); t["っ"] = ("q", ""); t["ゔ"] = ("b", "u")
        t["し"] = ("sh", "i"); t["ち"] = ("ch", "i"); t["つ"] = ("ts", "u"); t["ふ"] = ("h", "u"); t["ぢ"] = ("z", "i"); t["づ"] = ("z", "u")
        return t
    }()
    private static let small: [Character: String] = ["ゃ": "a", "ゅ": "u", "ょ": "o", "ぁ": "a", "ぃ": "i", "ぅ": "u", "ぇ": "e", "ぉ": "o", "ゎ": "a"]

    /// ひらがな・カタカナの文を1拍ずつに分ける。読めない文字は飛ばす
    static func split(_ text: String) -> [Mora] {
        var out: [Mora] = []
        for u in text.unicodeScalars {
            // カタカナをひらがなに直す
            let c = Character((0x30A1...0x30F4).contains(u.value) ? Unicode.Scalar(u.value - 0x60)! : u)
            if c == "ー" || c == "〜" { if let l = out.last, !l.vowel.isEmpty { out.append(Mora(kana: vowels[l.vowel] ?? "ん", head: "", vowel: l.vowel)) } }
            else if let v = small[c] {
                if let l = out.last, !l.head.isEmpty || l.vowel == "u", l.head != "q", l.kana.count == 1 { out[out.count - 1].kana += String(c); out[out.count - 1].vowel = v; if l.head.isEmpty { out[out.count - 1].head = "w" } }
                else { out.append(Mora(kana: vowels[v]!, head: "", vowel: v)) }
            } else if let (h, v) = table[c] { out.append(Mora(kana: String(c), head: h, vowel: v)) }
        }
        return out
    }
    static let vowels = ["a": "あ", "i": "い", "u": "う", "e": "え", "o": "お", "n": "ん"]
    /// 一覧に並べる順番
    var rank: Int { (Self.order.firstIndex(of: String(kana.prefix(1))) ?? 99) * 2 + (kana.count > 1 ? 1 : 0) }

    private static let turned = ["k": "ky", "g": "gy", "n": "ny", "h": "hy", "b": "by", "p": "py", "m": "my", "r": "ry", "d": "dy", "t": "ch"]
    /// 音素の並び（「きょ」は ky と o）
    var phones: [String] {
        if head == "q" { return ["cl"] }
        if vowel == "n" { return ["N"] }
        var c = head; let f = kana.first
        if f == "じ" || f == "ぢ" { c = "j" } else if f == "ふ" { c = "f" } else if f == "ゔ" { c = "v" }
        if let l = kana.last, kana.count > 1, "ゃゅょ".contains(l) { c = Self.turned[c] ?? c }
        return c.isEmpty ? [vowel] : [c, vowel]
    }
    /// 音素の並びから仮名へ
    static let spelled: [String: String] = {
        var d: [String: String] = ["h u": "ふ"]
        func add(_ k: String) { let m = split(k); if m.count == 1, m[0].kana == k { let p = m[0].phones.joined(separator: " "); if d[p] == nil { d[p] = k } } }
        let plain = order.filter { $0 != "っ" }; plain.forEach(add)
        // 「きゃ」「でゅ」はイ段とテ・デから、「ふぁ」「てぃ」はそれ以外から作る
        for k in plain { let i = split(k)[0].vowel == "i"; for s in i || k == "で" ? ["ゃ", "ゅ", "ょ", "ぇ"] : ["ぁ", "ぃ", "ぅ", "ぇ", "ぉ"] { add(k + s) } }
        for s in ["ぁ", "ぃ", "ぅ", "ぇ", "ぉ"] { add("で" + s) }
        return d
    }()
}

struct KanaPiece: Equatable { var mora: Mora; var start: Double; var vowel: Double; var end: Double; var score = 0.0 }
/// 認識した言葉ひとまとまり。時刻は秒
struct Phrase: Equatable, Identifiable { var id = UUID(); var start: Double; var end: Double; var kana: String }
