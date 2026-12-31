import Foundation

/// 音程の線をまとめて整える方法。式と定数は、実際の動きを測って求めた
enum Tidy: String, CaseIterable, Identifiable {
    case follow, steady, tune, croak
    var id: String { rawValue }
    var label: String {
        switch self {
        case .follow: return "なめらか（遅れて追う）"; case .steady: return "なめらか（ぶれ補正）"
        case .tune: return "自動補正"; case .croak: return "ケロケロ"
        }
    }
    var note: String {
        switch self {
        case .follow: return "前の音程から少しずつ近づきます。音の変わり目が、しゃくり上げるように遅れます"
        case .steady: return "前後の音程でならします。変わり目の時刻はずれません"
        case .tune: return "ビブラートなどの細かい揺れは残して、中心の音程だけを音階に合わせます"
        case .croak: return "音程を音階の階段にします。強くするほど、変わり目で半音の揺り戻しが入ります"
        }
    }
    /// 強さの上限と初期値。0なら強さはない
    var top: Int { switch self { case .follow, .steady: return 20; case .tune: return 0; case .croak: return 10 } }
    var usual: Int { self == .steady ? 5 : self == .follow ? 10 : 5 }
    var scaled: Bool { self == .tune || self == .croak }
}

extension VoiceEdit {
    /// 前後n-1コマの、三角形の重みの平均。端では重みを割り直す
    static func blur(_ x: [Double], _ n: Int) -> [Double] {
        guard n > 1 else { return x }
        return x.indices.map { i in
            var s = 0.0, w = 0.0
            for j in max(0, i - n + 1)...min(x.count - 1, i + n - 1) { let g = Double(n - abs(i - j)); s += x[j] * g; w += g }
            return s / w
        }
    }
    /// 音階の中で一番近い音
    static func nearest(_ p: Double, _ scale: [Bool]) -> Double {
        guard scale.count == 12, scale.contains(true) else { return p.rounded() }
        let c = Int(p.rounded())
        var best = c, gap = Double.infinity
        for q in (c - 12)...(c + 12) where scale[((q % 12) + 12) % 12] {
            let d = abs(Double(q) - p)
            if d < gap { gap = d; best = q }
        }
        return Double(best)
    }
    private static func next(_ p: Double, _ up: Bool, _ scale: [Bool]) -> Double {
        let all = !scale.contains(true) || scale.count != 12
        var q = Int(p)
        repeat { q += up ? 1 : -1 } while !all && !scale[((q % 12) + 12) % 12]
        return Double(q)
    }

    /// 選んだ範囲の音程を整える。strengthは1から始まる強さ、seedを変えるとケロケロの揺り戻しが変わる
    mutating func tidy(_ how: Tidy, _ f0: [Double], strength: Int, scale: [Bool] = [], seed: UInt64 = 1, in range: ClosedRange<Int>? = nil) {
        let now = current(f0), n = min(now.count, pitch.count)
        guard n > 0 else { return }
        let a = max(0, range?.lowerBound ?? 0), b = min(n - 1, range?.upperBound ?? n - 1)
        guard a <= b else { return }
        let power = max(1, min(max(1, how.top), strength))
        if how == .croak { croak(now, a, b, power, scale, seed); return }
        var k = a
        while k <= b {
            guard now[k] > 0 else { k += 1; continue }
            var e = k
            while e < b, now[e + 1] > 0 { e += 1 }
            let x = Array(now[k...e]); var y = x
            switch how {
            case .follow:
                let near = 0.697 * pow(0.8075, Double(power))
                for i in 1..<max(1, x.count) { y[i] = y[i - 1] + (x[i] - y[i - 1]) * near }
            case .steady: y = Self.blur(x, power * 2)
            default:
                let middle = Self.blur(x, 30), shift = Self.blur(middle.map { Self.nearest($0, scale) - $0 }, 20)
                y = zip(x, shift).map { $0 + $1 }
            }
            for i in y.indices { pitch[k + i] = Float(y[i]) }
            k = e + 1
        }
    }

    private mutating func croak(_ now: [Double], _ a: Int, _ b: Int, _ power: Int, _ scale: [Bool], _ seed: UInt64) {
        let at = (a...b).filter { now[$0] > 0 }
        guard let first = at.first else { return }
        // 1コマに差の8%ずつ追いかけ、いちばん近い音に乗せる。大きく離れた所へはすぐに移る
        var s = now[first], out = at.map { k -> Double in
            s = abs(now[k] - s) > 6 ? now[k] : s + (now[k] - s) * 0.0823
            return Self.nearest(s, scale)
        }
        let plain = out
        var dice = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func roll() -> Double { dice ^= dice << 13; dice ^= dice >> 7; dice ^= dice << 17; return Double(dice >> 11) / Double(1 << 53) }
        for i in 1..<max(1, plain.count) where plain[i] != plain[i - 1] {
            // しばらく続く音へ移るときだけ、約78msずつ2回ぶんを上下にずらす
            var e = i
            while e + 1 < plain.count, plain[e + 1] == plain[i], e - i < 31 { e += 1 }
            guard e - i >= 31, roll() * 9 < Double(power - 1) else { continue }
            let up = Self.next(plain[i], true, scale), down = Self.next(plain[i], false, scale), kind = Int(roll() * 3)
            for j in 0..<31 {
                switch (kind, j < 16) {
                case (0, true): out[i + j] = up
                case (1, false), (2, _): out[i + j] = down
                default: break
                }
            }
        }
        for (i, k) in at.enumerated() { pitch[k] = Float(out[i]) }
    }
}
