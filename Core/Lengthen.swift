import Foundation
#if canImport(Stretch)
import Stretch
#endif

private func library(_ l: [Float], _ r: [Float], _ n: Int, block: Double = 0) -> ([Float], [Float]) {
    var a = [Float](repeating: 0, count: n), b = a
    if n > 0, !l.isEmpty { ks_stretch(l, r, Int32(l.count), &a, &b, Int32(n), Float(sampleRate), 1, 1, 0, Float(block)) }
    return (a, b)
}

/// 音程を変えずに、rate倍の速さでn個ぶんの長さにする
func lengthen(_ inL: [Float], _ inR: [Float], _ t: Take, rate: Double, _ n: Int) -> ([Float], [Float]) {
    let used = min(inL.count, max(1, Int((Double(n) * rate).rounded())))
    let l = Array(inL[0..<used]), r = Array(inR[0..<used])
    switch t.stretch {
    case .auto: return library(l, r, n)
    case .smooth: return library(l, r, n, block: 0.24)
    case .attack: return keepAttacks(l, r, n) ?? library(l, r, n)
    case .loop: return repeatMiddle(l, r, n) ?? library(l, r, n)
    case .grain:
        let w = Int(t.window / 1000 * sampleRate), f = Int(t.windowFade / 1000 * sampleRate)
        return (chop(l, speed: rate, window: w, fade: f, n), chop(r, speed: rate, window: w, fade: f, n))
    case .smear:
        var a = [Float](repeating: 0, count: n), b = a
        ks_smear(l, r, Int32(used), &a, &b, Int32(n))
        return (a, b)
    }
}

/// 音の出だしの位置。高い音ほど重く見て、急に大きくなった所を拾う
func attacks(_ x: [Float]) -> [Int] {
    let hop = 128, count = x.count / hop
    guard count > 4 else { return [] }
    var e = [Double](repeating: 0, count: count)
    for k in 0..<count {
        var s = 0.0
        for i in max(1, k * hop)..<((k + 1) * hop) { let d = Double(x[i] - x[i - 1]); s += d * d }
        e[k] = (s / Double(hop)).squareRoot()
    }
    let top = e.max() ?? 0
    guard top > 1e-5 else { return [] }
    var out: [Int] = []
    for k in 0..<count {
        let past = e[max(0, k - 8)..<k].max() ?? 0
        guard e[k] > past * 2.2 + top * 0.04 else { continue }
        // 区間の中で、実際に立ち上がる点まで寄せる
        let lo = k * hop, hi = min(x.count, lo + hop), peak = x[lo..<hi].map { abs($0) }.max() ?? 0
        let at = (lo..<hi).first { abs(x[$0]) > peak * 0.3 } ?? lo
        if let last = out.last, at - last < 2400 { continue }      // 50ms以内は同じ音とみなす
        out.append(at)
    }
    return out
}

/// 出だしを元の速さのまま置き、その間だけを伸縮する
private func keepAttacks(_ l: [Float], _ r: [Float], _ n: Int) -> ([Float], [Float])? {
    let N = l.count, hits = attacks(zip(l, r).map { ($0 + $1) / 2 })
    guard !hits.isEmpty else { return nil }
    let lead = 96, fade = 480
    var keep = 1920                                                // 40ms
    // 縮めるときは、守る長さが入りきるまで減らす
    while keep > 480, Double(hits.count * (keep + lead)) > Double(min(n, N)) * 0.6 { keep /= 2 }
    var spans: [(Int, Int)] = []                                   // 守る範囲（入力側）
    for (i, h) in hits.enumerated() {
        let a = max(spans.last?.1 ?? 0, h - lead), next = i + 1 < hits.count ? hits[i + 1] - lead : N
        let b = min(next, h + keep)
        if b > a { spans.append((a, b)) }
    }
    let kept = spans.reduce(0) { $0 + $1.1 - $1.0 }, free = N - kept, room = n - kept
    guard free > 0, room > 0, Double(room) / Double(free) > 0.1 else { return nil }
    let k = Double(room) / Double(free)
    var ol = [Float](repeating: 0, count: n), or = ol
    func add(_ a: [Float], _ b: [Float], at: Int, _ gain: (Int) -> Float) {
        for i in a.indices where at + i >= 0 && at + i < n { let g = gain(i); ol[at + i] += a[i] * g; or[at + i] += b[i] * g }
    }
    var from = 0, pos = 0.0
    for (i, s) in (spans + [(N, N)]).enumerated() {
        let start = Int(pos.rounded()), len = Int((pos + Double(s.0 - from) * k).rounded()) - start
        if s.0 > from, len > 0 {
            // 次の出だしを含めずに伸ばすので、手前に音がにじまない
            let (a, b) = library(Array(l[from..<s.0]), Array(r[from..<s.0]), len)
            let into = i > 0 ? min(fade, len / 2) : 0, tail = s.0 < N ? min(48, len / 4) : 0
            add(a, b, at: start) { j in
                min(into > 0 ? min(1, Float(j) / Float(into)) : 1, tail > 0 ? min(1, Float(len - j) / Float(tail)) : 1)
            }
        }
        pos += Double(s.0 - from) * k
        guard s.1 > s.0 else { break }
        let at = Int(pos.rounded()), body = s.1 - s.0
        // 守った部分の終わりは、続きの元の音を少し重ねて消していく
        let next = i + 1 < spans.count ? spans[i + 1].0 : N
        let out = min(fade, max(0, Int(Double(next - s.1) * k) / 2), N - s.1)
        add(Array(l[s.0..<(s.1 + out)]), Array(r[s.0..<(s.1 + out)]), at: at) { j in
            let up = s.0 > 0 ? min(1, Float(j + 1) / 48) : 1
            return min(up, j < body ? 1 : 1 - Float(j - body) / Float(max(1, out)))
        }
        pos += Double(body); from = s.1
    }
    return (ol, or)
}

/// 真ん中の安定した部分を繰り返して長くする。前後は元の音のまま
private func repeatMiddle(_ l: [Float], _ r: [Float], _ n: Int) -> ([Float], [Float])? {
    let N = l.count, extra = n - N
    guard extra > 0, N >= 3840 else { return nil }
    let x = zip(l, r).map { $0 + $1 }, fade = min(960, N / 8), probe = fade
    // つなぎ目が最も似る「始まり」と「長さ」を探す。長さの整数倍がちょうど足りない分になる
    let small = max(fade + 240, N / 8), large = N / 2
    guard large > small else { return nil }
    var best = -Double.infinity, at = 0, len = 0
    x.withUnsafeBufferPointer { p in
        func score(_ a: Int, _ L: Int, _ skip: Int) -> Double {
            var d = 0.0, e = 1e-9, f = 1e-9, j = 0
            while j < probe { let u = Double(p[a + j]), v = Double(p[a + L + j]); d += u * v; e += u * u; f += v * v; j += skip }
            // 似ているほど、また音量が保たれているほどよい
            return d / (e * f).squareRoot() - 0.2 * abs(log(e / f))
        }
        let ks = max(1, extra / large)...max(1, max(extra / large, extra / small) + 1)
        for k in ks {
            let L = extra / k
            guard L >= small || k == 1, L >= 480, L <= large else { continue }
            var a = N / 5
            while a + L + probe < N * 9 / 10 {
                let s = score(a, L, 8)
                if s > best { best = s; at = a; len = L }
                a += 24
            }
        }
    }
    guard len > 0 else { return nil }
    let laps = extra / len
    var ol: [Float] = [], or: [Float] = []
    ol.reserveCapacity(n); or.reserveCapacity(n)
    ol += l[0..<(at + len)]; or += r[0..<(at + len)]
    for _ in 0..<laps {
        // [at+len..] の続きと [at..] を重ねながら先頭へ戻る
        for j in 0..<len {
            if j < fade, at + len + j < N {
                let g = Float(j) / Float(fade)
                ol.append(l[at + len + j] * (1 - g) + l[at + j] * g); or.append(r[at + len + j] * (1 - g) + r[at + j] * g)
            } else { ol.append(l[at + j]); or.append(r[at + j]) }
        }
    }
    // 整数倍にならなかった端数（多くても繰り返し回数ぶんのサンプル）は、終わりの部分をごくわずかに延ばして合わせる
    let rest = N - at - len, need = n - ol.count, step = Double(rest - 1) / Double(max(1, need - 1))
    ol += resample(Array(l[(at + len)...]), step, need); or += resample(Array(r[(at + len)...]), step, need)
    return (Array(ol.prefix(n)), Array(or.prefix(n)))
}
