import Foundation

struct Biquad {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    enum Kind { case highPass, lowPass, bandPass, notch, lowShelf, peak, highShelf }
    init(_ kind: Kind, _ f: Double, db: Double = 0, q: Double = 0.707) {
        let A = pow(10, db / 40), w = 2 * Double.pi * f / sampleRate
        let c = cos(w), al = sin(w) / (2 * q), s = 2 * sqrt(A) * al
        var a0 = 1.0
        switch kind {
        case .highPass:
            b0 = (1 + c) / 2; b1 = -(1 + c); b2 = b0; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al
        case .lowPass:
            b0 = (1 - c) / 2; b1 = 1 - c; b2 = b0; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al
        case .bandPass:
            b0 = al; b1 = 0; b2 = -al; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al
        case .notch:
            b0 = 1; b1 = -2 * c; b2 = 1; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al
        case .peak:
            b0 = 1 + al * A; b1 = -2 * c; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * c; a2 = 1 - al / A
        case .lowShelf:
            b0 = A * ((A + 1) - (A - 1) * c + s); b1 = 2 * A * ((A - 1) - (A + 1) * c); b2 = A * ((A + 1) - (A - 1) * c - s)
            a0 = (A + 1) + (A - 1) * c + s; a1 = -2 * ((A - 1) + (A + 1) * c); a2 = (A + 1) + (A - 1) * c - s
        case .highShelf:
            b0 = A * ((A + 1) + (A - 1) * c + s); b1 = -2 * A * ((A - 1) + (A + 1) * c); b2 = A * ((A + 1) + (A - 1) * c - s)
            a0 = (A + 1) - (A - 1) * c + s; a1 = 2 * ((A - 1) - (A + 1) * c); a2 = (A + 1) - (A - 1) * c - s
        }
        b0 /= a0; b1 /= a0; b2 /= a0; a1 /= a0; a2 /= a0
    }
    func run(_ x: inout [Float]) {
        var z1 = 0.0, z2 = 0.0
        x.withUnsafeMutableBufferPointer { p in
            for i in p.indices {
                let v = Double(p[i]), y = b0 * v + z1
                z1 = b1 * v - a1 * y + z2; z2 = b2 * v - a2 * y
                p[i] = Float(y)
            }
        }
    }
}

extension Effects {
    private func applyShock(_ l: inout [Float], _ r: inout [Float]?) {
        guard !shock.isOff, !l.isEmpty else { return }
        let c = ShockChain(shock), n = l.count
        if r != nil { l.withUnsafeMutableBufferPointer { a in r!.withUnsafeMutableBufferPointer { b in c.process(a.baseAddress!, b.baseAddress!, min(n, b.count)) } } }
        else { var copy = l; l.withUnsafeMutableBufferPointer { a in copy.withUnsafeMutableBufferPointer { b in c.process(a.baseAddress!, b.baseAddress!, n) } } }
    }

    /// 出だしを見つけた瞬間に、決まった形の山をかける。最大で約5.9倍になり、50msで元に戻る。
    /// 本物のAttack Knobに測定用の音を通し、出てきた音に合わせて決めた値
    private func knock(_ l: inout [Float], _ r: inout [Float]?) {
        func k(_ ms: Double) -> Double { exp(-1 / (ms / 1000 * sampleRate)) }
        let fa = k(0.014), fr = k(6.255), rate = sampleRate / 48000, cut = Biquad(.highPass, 247.16, q: 0.70711)
        let wait = Int(288 * rate), early = Int(88 * rate), again = Int(200 * rate), rest = Int(1920 * rate), block = Int(480 * rate), long = 2400 * rate, much = 4.907 * attack / 100
        // 左右それぞれの、低い音を除くための記憶
        var a1 = 0.0, a2 = 0.0, b1 = 0.0, b2 = 0.0
        // 直前13msの平均と比べて、急に大きくなった所を出だしとみなす
        var past = [Double](repeating: 0, count: Swift.max(1, Int(0.012995 * sampleRate))), sum = 0.0, fast = 0.0, last = -1_000_000, second = -1, seen = -1_000_000, chain = 0, old = 0.0, before = 0.0, now = 0.0, lift = 0.0
        for i in l.indices {
            let a = Double(l[i]), b = r.map { Double($0[i]) } ?? a
            let u = cut.b0 * a + a1, v = cut.b0 * b + b1
            a1 = cut.b1 * a - cut.a1 * u + a2; a2 = cut.b2 * a - cut.a2 * u
            b1 = cut.b1 * b - cut.a1 * v + b2; b2 = cut.b2 * b - cut.a2 * v
            let x = Swift.max(abs(u), abs(v)) + 1e-15
            // 無音から急に始まる音は、少し手前から持ち上がり始め、約4ms後にもう一度持ち上がる
            if fast < 1e-9, x > 1e-3 { last = i - early; seen = i; chain = 1; second = i + again }
            fast = x + (fast - x) * (x > fast ? fa : fr)
            let slot = i % past.count; sum += fast - past[slot]; past[slot] = fast
            let slow = Swift.max(0, sum) / Double(past.count) + 1e-15
            if i - last >= wait || i == second, i == second || fast > slow * 2.748 {
                // 低い持続音は、1周期ごとの山が出だしに見える。同じくらいの山が続くときは反応しない
                if i - seen > rest { chain = 0 }
                seen = i
                if chain < 8 || fast > old * 1.4 { last = i; chain = fast > old * 1.4 ? 1 : chain + 1 }
            }
            // 10ms以上前の山の高さ
            now = Swift.max(now, fast)
            if i % block == 0 { old = Swift.max(old * 0.9, before); before = now; now = 0 }
            let t = Double(i - last) / long, want = t < 1 ? much * pow(1 - t, 6) : 0
            lift = want > lift ? want + (lift - want) * 0.45 : want
            let m = Float(1 + lift)
            l[i] *= m; if r != nil { r![i] *= m }
        }
    }

    /// 出だしと余韻だけの音量を変える。音の大小ではなく立ち上がりの速さに反応する
    private func shapeTransients(_ l: inout [Float], _ r: inout [Float]?) {
        // 余韻は元の音の大きさを見て決めるので、出だしの強調は最後にかける
        defer { if attack > 0 { knock(&l, &r) } }
        guard attack < 0 || sustain != 0 else { return }
        let soft = min(0, attack)
        func k(_ ms: Double) -> Double { exp(-1 / (ms / 1000 * sampleRate)) }
        let up = k(0.3), drop = k(35), slowUp = k(28), tail = k(450), glide = k(0.4)
        let holdFor = Int(0.025 * sampleRate), floor = 1e-3
        var fast = 0.0, slow = 0.0, long = 0.0, held = 0, gain = 0.0
        for i in l.indices {
            let x = Double(Swift.max(abs(l[i]), r.map { abs($0[i]) } ?? 0))
            // しばらく値を保つので、低い持続音の揺れを出だしと間違えない
            if x > fast { fast = x + (fast - x) * up }
            // 前の山とほぼ同じ高さなら、音が続いているとみなす
            if x > fast * 0.8 { held = holdFor } else if held > 0 { held -= 1 } else { fast = Swift.max(x, fast * drop) }
            slow = fast > slow ? fast + (slow - fast) * slowUp : fast
            long = Swift.max(fast, long * tail)
            let f = 20 * log10(fast + floor)
            let rise = min(18, f - 20 * log10(slow + floor)), fall = min(15, 20 * log10(long + floor) - f)
            let want = rise * soft / 100 + fall * sustain / 100
            gain = want + (gain - want) * glide
            let g = Float(pow(10, gain / 20))
            l[i] *= g
            if r != nil { r![i] *= g }
        }
    }

    func isOn(_ x: FX) -> Bool {
        switch x {
        case .kero: return kero.on
        case .eq: return eq.works
        case .attack: return attack != 0 || sustain != 0
        case .comp: return comp
        case .ott: return ott.on
        case .chorus: return chorus.on
        case .reverb: return reverb.on
        case .shock: return !shock.isOff
        case .peak: return peak.on
        case .max: return max.on
        }
    }
    var active: Bool { FX.allCases.contains(where: isOn) }

    func apply(_ l: inout [Float], _ r: inout [Float]?, _ notes: [SentNote] = []) {
        for x in FX.tidy(order, FX.standard) where isOn(x) {
            switch x {
            case .kero: kero.apply(&l, &r, notes)
            case .eq: eq.apply(&l, &r)
            case .attack: shapeTransients(&l, &r)
            case .comp: compress(&l, &r)
            case .ott: ott.apply(&l, &r)
            case .chorus: chorus.apply(&l, &r)
            case .reverb: reverb.apply(&l, &r)
            case .shock: applyShock(&l, &r)
            case .peak: peak.apply(&l, &r)
            case .max: max.apply(&l, &r)
            }
        }
    }
    private func compress(_ l: inout [Float], _ r: inout [Float]?) {
        let att = exp(-1 / (0.005 * sampleRate)), rel = exp(-1 / (0.1 * sampleRate))
        var env = 0.0
        for i in l.indices {
            let peak = Double(Swift.max(abs(l[i]), r.map { abs($0[i]) } ?? 0))
            env = peak + (env - peak) * (peak > env ? att : rel)
            let over = 20 * log10(Swift.max(env, 1e-6)) - threshold
            let g = Float(pow(10, ((over > 0 ? over * (1 / ratio - 1) : 0) + makeup) / 20))
            l[i] *= g; if r != nil { r![i] *= g }
        }
    }
}

/// 先読み式リミッター。再生と書き出しで共用し、処理中にメモリを確保しない
final class Limiter {
    static let look = 240
    private let n = Limiter.look, ceiling: Float = 0.966     // -0.3dB
    private let dl, dr, g, q: UnsafeMutablePointer<Float>
    private let qi: UnsafeMutablePointer<Int>
    private var i = 0, head = 0, tail = 0
    private var sum: Double = 0
    init() {
        func make() -> UnsafeMutablePointer<Float> {
            let p = UnsafeMutablePointer<Float>.allocate(capacity: Limiter.look + 1); p.initialize(repeating: 0, count: Limiter.look + 1); return p
        }
        dl = make(); dr = make(); g = make(); q = make()
        qi = .allocate(capacity: n + 1); qi.initialize(repeating: 0, count: n + 1)
        reset()
    }
    deinit { dl.deallocate(); dr.deallocate(); g.deallocate(); q.deallocate(); qi.deallocate() }
    func reset() {
        for k in 0...n { dl[k] = 0; dr[k] = 0; g[k] = 1 }
        i = 0; head = 0; tail = 0; sum = Double(n)
    }
    /// 出力はlook個ぶん遅れる
    func process(_ l: inout Float, _ r: inout Float) {
        let peak = max(abs(l), abs(r))
        let want: Float = peak > ceiling ? ceiling / peak : 1
        let cap = n + 1
        while tail > head, q[(tail - 1) % cap] >= want { tail -= 1 }
        q[tail % cap] = want; qi[tail % cap] = i; tail += 1
        while qi[head % cap] < i - n { head += 1 }
        let low = q[head % cap]
        let k = i % n
        sum += Double(low) - Double(g[k]); g[k] = low
        let gain = Float(sum / Double(n))
        let ol = dl[k], or = dr[k]
        dl[k] = l; dr[k] = r
        l = max(-ceiling, min(ceiling, ol * gain)); r = max(-ceiling, min(ceiling, or * gain))
        i += 1
    }
}
