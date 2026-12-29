import XCTest
@testable import Core

final class KanaTests: XCTestCase {
    func testMora() {
        XCTAssertEqual(Mora.split("きょうはがっこう").map(\.kana), ["きょ", "う", "は", "が", "っ", "こ", "う"])
        XCTAssertEqual(Mora.split("ラーメン、ファン!").map(\.kana), ["ら", "あ", "め", "ん", "ふぁ", "ん"])
        XCTAssertEqual(Mora.split("ウィっしゃー").map(\.kana), ["うぃ", "っ", "しゃ", "あ"]); XCTAssertEqual(Mora.split("ぁ漢字").map(\.kana), ["あ"])
        XCTAssertLessThan(Mora.split("か")[0].rank, Mora.split("きゃ")[0].rank); XCTAssertLessThan(Mora.split("き")[0].rank, Mora.split("きゃ")[0].rank)
    }

    /// 声帯の音を口の形で色付けした、簡単な合成音声
    private func speak(_ words: [String], pitch: Double, gap: Double, seed: UInt32) -> (x: [Float], phrases: [Phrase], truth: [(Double, Double)]) {
        let sr = Voiceprint.rate; var x: [Float] = [], phrases: [Phrase] = [], truth: [(Double, Double)] = [], r = seed, phase = 0.0
        func rnd() -> Double { r = r &* 1664525 &+ 1013904223; return Double(r) / Double(UInt32.max) * 2 - 1 }
        let mouth: [String: [Double]] = ["a": [800, 1250, 2700], "i": [300, 2300, 3000], "u": [350, 1300, 2400], "e": [500, 1950, 2600], "o": [480, 850, 2600], "n": [260, 1100, 2300]]
        var z = [[Double]](repeating: [0, 0], count: 3)
        func tone(_ sec: Double, _ f: [Double], _ amp: Double, _ noise: Double) {
            for i in 0..<Int(sec * sr) {
                phase += pitch / sr; var s = noise * rnd(); if phase >= 1 { phase -= 1; s += 1 - noise }
                var y = 0.0
                for k in 0..<3 { let w = 2 * Double.pi * f[k] / sr, q = exp(-Double.pi * (70 + 40 * Double(k)) / sr); let v = s + 2 * q * cos(w) * z[k][0] - q * q * z[k][1]; z[k][1] = z[k][0]; z[k][0] = v; y += v * [1, 0.7, 0.4][k] }
                let e = min(1, Double(i) / 80, Double(Int(sec * sr) - i) / 80)
                x.append(Float(y * amp * 0.05 * e + rnd() * 0.0006))
            }
        }
        func hiss(_ sec: Double, _ amp: Double) { var l = 0.0; for _ in 0..<Int(sec * sr) { let n = rnd(); x.append(Float((n - l) * amp)); l = n } }
        func still(_ sec: Double) { for _ in 0..<Int(sec * sr) { x.append(Float(rnd() * 0.0006)) } }
        still(0.3)
        for w in words {
            let from = Double(x.count) / sr
            for m in Mora.split(w) {
                let s = Double(x.count) / sr, f = mouth[m.vowel] ?? [0, 0, 0], d = 0.09 + 0.05 * abs(rnd())
                switch m.head {
                case "k", "t", "p": still(0.045); hiss(0.015, 0.05)
                case "s", "sh": hiss(0.08, 0.05)
                case "ch", "ts": still(0.04); hiss(0.05, 0.05)
                case "h": hiss(0.05, 0.02)
                case "q": still(0.1)
                case "m", "n": tone(0.06, [250, 1000, 2200], 0.35, 0)
                case "": break
                default: tone(0.05, [300, 1500, 2500], 0.3, 0.05)
                }
                if !m.vowel.isEmpty { tone(d, f, m.vowel == "n" ? 0.4 : 1, 0.01) }
                truth.append((s, Double(x.count) / sr))
            }
            phrases.append(Phrase(start: from, end: Double(x.count) / sr, kana: w)); still(gap)
        }
        return (x, phrases, truth)
    }

    func testAlign() {
        let words = ["あさごはん", "きのう", "たべました", "すいか", "おとうさん", "がっこう", "しずかに", "はなして", "ともだち", "めがね", "うみへいこう", "さかなをたべる", "ねこがなく"]
        for (pitch, seed) in [(130.0, UInt32(1)), (230, 7), (180, 42)] {
            let s = speak(words, pitch: pitch, gap: 0.12, seed: seed)
            // 認識の時刻は数十ミリ秒ずれるので、わざとずらす
            let shaken = s.phrases.enumerated().map { (i, p) in Phrase(start: p.start + [0.03, -0.03, 0][i % 3], end: p.end + [-0.02, 0.03, 0.01][i % 3], kana: p.kana) }
            let t = Date(), out = align(s.x, shaken)
            XCTAssertEqual(out.count, s.truth.count)
            let miss = zip(out, s.truth).map { abs($0.start - $1.0) }, good = miss.filter { $0 <= 0.03 }.count
            print("五十音 高さ\(pitch): 30ms以内 \(good)/\(miss.count) 平均\(miss.reduce(0, +) / Double(miss.count) * 1000)ms 計算\(Date().timeIntervalSince(t))秒/\(Double(s.x.count) / 16000)秒")
            XCTAssertGreaterThan(Double(good) / Double(miss.count), 0.8)
            for p in out { XCTAssertLessThanOrEqual(p.start, p.vowel); XCTAssertLessThan(p.vowel, p.end) }
        }
        XCTAssertTrue(align([], [Phrase(start: 0, end: 1, kana: "あ")]).isEmpty); XCTAssertTrue(align([Float](repeating: 0, count: 16000), [Phrase(start: 0, end: 0.01, kana: "あいうえお")]).isEmpty)
    }
}
