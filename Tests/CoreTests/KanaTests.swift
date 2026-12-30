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
        let sr = Sayer.rate; var x: [Float] = [], phrases: [Phrase] = [], truth: [(Double, Double)] = [], r = seed, phase = 0.0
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

    private var sayer: Sayer { get throws { try Sayer(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App/Data/kana.bin")) } }

    func testPhones() {
        XCTAssertEqual(Sayer.change.max(), 556); XCTAssertEqual(Sayer.change.filter { $0 >= 0 }.count, 557)
        XCTAssertEqual(Mora.split("きょうじゃっふんでゅティヴ").map { $0.phones.joined(separator: " ") }, ["ky o", "u", "j a", "cl", "f u", "N", "dy u", "t i", "v u"])
        XCTAssertEqual(Mora.spelled["o"], "お"); XCTAssertEqual(Mora.spelled["z u"], "ず"); XCTAssertEqual(Mora.spelled["ry o"], "りょ"); XCTAssertEqual(Mora.spelled["j i"], "じ"); XCTAssertEqual(Mora.spelled["N"], "ん")
        for m in Mora.split("あいうえおかきくけこしゃちゅつふぁヴァうぉ") { for p in m.phones { XCTAssertNotNil(Sayer.number[p], p) } }
    }
    func testAlign() throws {
        let words = ["あさごはん", "きのう", "たべました", "おとうさん", "はなして", "ともだち", "めがね", "ねこがなく"], s = speak(words, pitch: 130, gap: 0.3, seed: 1), by = try sayer
        let out = try align(s.x, s.phrases, by: by); XCTAssertEqual(out.count, s.truth.count)
        let miss = zip(out, s.truth).map { abs($0.start - $1.0) }; print("五十音 50ms以内 \(miss.filter { $0 <= 0.05 }.count)/\(miss.count)")
        for p in out { XCTAssertLessThanOrEqual(p.start, p.vowel); XCTAssertLessThan(p.vowel, p.end) }
        XCTAssertTrue(try align([], [Phrase(start: 0, end: 1, kana: "あ")], by: by).isEmpty); XCTAssertTrue(try align([Float](repeating: 0, count: 16000), [Phrase(start: 0, end: 0.01, kana: "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほ")], by: by).isEmpty)
        XCTAssertThrowsError(try align(s.x, s.phrases, by: by) { _ in false }); XCTAssertTrue(try sounds([], by: by).isEmpty)
    }
}
