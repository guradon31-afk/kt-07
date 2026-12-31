import XCTest
@testable import Core

/// 倍音を含む声に近い音。f0は時間の関数
func tone(_ sec: Double, _ f: (Double) -> Double) -> [Float] {
    var ph = 0.0
    return (0..<Int(sec * sampleRate)).map { i in
        ph += f(Double(i) / sampleRate) / sampleRate
        var s = 0.0
        for h in 1...8 { s += sin(2 * .pi * ph * Double(h)) / Double(h) }
        return Float(s * 0.3)
    }
}
func cents(_ x: [Float], _ target: Double) -> [Double] {
    let f = detectPitch(x).f0
    return f[10..<(f.count - 10)].map { $0 > 0 ? 1200 * log2($0 / hz(target)) : 9999 }
}

func mixed(_ s: [Stem], _ g: [(Float, Float)]) -> (l: [Float], r: [Float]) {
    var l: [Float] = [], r: [Float] = []
    mixdown(s.map { Bank($0) }, g) { a, b, n in l += UnsafeBufferPointer(start: a, count: n); r += UnsafeBufferPointer(start: b, count: n) }
    return (l, r)
}

final class ShockTests: XCTestCase {
    func run(_ x: [Float], _ s: Shock, block: Int = 512) -> [Float] {
        var l = x, r = x; let c = ShockChain(s); var i = 0
        l.withUnsafeMutableBufferPointer { a in r.withUnsafeMutableBufferPointer { b in
            while i < x.count { let n = min(block, x.count - i); c.process(a.baseAddress! + i, b.baseAddress! + i, n); i += n }
        } }
        XCTAssertEqual(l, r); return l
    }
    func db(_ x: ArraySlice<Float>) -> Double { 10 * log10(x.reduce(0) { $0 + Double($1 * $1) } / Double(x.count) + 1e-15) }
    func sine(_ f: Double, _ g: Double, _ n: Int = 48000) -> [Float] { (0..<n).map { Float(sin(2 * .pi * f * Double($0) / sampleRate) * g) } }
    func gain(_ f: Double, _ s: Shock, _ g: Double = 0.05) -> Double { let x = sine(f, g); return db(run(x, s)[24000...]) - db(x[24000...]) }

    func testShock() {
        let song = zip(zip(sine(80, 0.15), sine(700, 0.1)), sine(6000, 0.03)).enumerated().map { i, v in (v.0.0 + v.0.1 + v.1) * (i % 12000 < 5000 ? 1 : 0.3) }
        XCTAssertEqual(run(song, Shock()), song)                         // 0%なら何もしない
        for k in Shock.Kind.allCases {
            let one = run(song, Shock(kind: k, amount: 100)), two = run(song, Shock(kind: k, amount: 100, stack: 2)), half = run(song, Shock(kind: k, amount: 50))
            let up = [half, one, two].map { db($0[...]) - db(song[...]) }
            print("SHOCK", k, "50%", up[0], "100%", up[1], "x2", up[2])
            XCTAssertGreaterThan(up[1], 5); XCTAssertGreaterThan(up[1], up[0]); XCTAssertGreaterThan(up[0], 2); XCTAssertGreaterThan(up[2], up[1])
            for y in [one, two] { XCTAssertLessThanOrEqual(y.map { abs($0) }.max()!, 0.99) }
            XCTAssertEqual(run(song, Shock(kind: k, amount: 100), block: 77), one)    // 区切り方で音が変わらない
            XCTAssertEqual(run([Float](repeating: 0, count: 5000), Shock(kind: k, amount: 100)).map { abs($0) }.max()!, 0)
        }
    }
    func testCharacter() {
        let a = Shock(kind: .a, amount: 100), b = Shock(kind: .b, amount: 100), c = Shock(kind: .c, amount: 100)
        XCTAssertGreaterThan(gain(70, a), gain(800, a) + 3); XCTAssertGreaterThan(gain(9000, a), gain(800, a) + 3)     // Aはドンシャリ
        XCTAssertGreaterThan(gain(800, b), gain(70, b) + 2); XCTAssertGreaterThan(gain(800, c), gain(70, c) + 1.5)       // B・Cは真ん中
        // 本物の出力との差（45・470・8000Hz、-60dBと-12dB）
        for (k, f, soft, loud) in [(Shock.Kind.a, 45.0, 15.5, 11.9), (.a, 470, 6.1, 6.0), (.a, 8000, 16.3, 10.5), (.b, 45, 4.9, 4.3), (.b, 470, 7.5, 7.4), (.b, 8000, 7.7, 7.5), (.c, 45, 8.7, 7.6), (.c, 470, 10.7, 9.9), (.c, 8000, 10.3, 9.1), (.d, 470, 10.7, 10.7)] {
            XCTAssertEqual(gain(f, Shock(kind: k, amount: 100), 0.001), soft, accuracy: 0.6, "\(k) \(f)"); XCTAssertEqual(gain(f, Shock(kind: k, amount: 100), 0.2512), loud, accuracy: 0.9, "\(k) \(f)")
        }
        // 混ぜたとき、帯域の境目で音が打ち消されない
        for f in [120.0, 190, 300, 2000, 3200, 5000] {
            let x = sine(f, 0.0005), y = run(x, Shock(kind: .d, amount: 1))
            XCTAssertEqual(db(y[24000...]), db(x[24000...]), accuracy: 1.5, "\(f)")
        }
    }
    func testMasterChain() {
        let x = sine(440, 0.3), b = Bank(Stem(l: x))
        func mix(_ m: Float, _ s: Shock) -> [Float] { var o: [Float] = []; mixdown([b], [(1, 1)], master: m, fx: MasterFX(shock: s)) { a, _, n in o += UnsafeBufferPointer(start: a, count: n) }; return o }
        let loud = mix(1, Shock(kind: .a, amount: 100)), low = mix(0.5, Shock(kind: .a, amount: 100))
        XCTAssertEqual(loud.count, 48000)
        for i in stride(from: 20000, to: 40000, by: 77) { XCTAssertEqual(low[i], loud[i] * 0.5, accuracy: 0.02) }     // 音量は音圧アップの後
        let t = Date(); _ = run([Float](repeating: 0.1, count: 480_000), Shock(kind: .a, amount: 100, stack: 3)); print("PERF shock x3, 10s in", Date().timeIntervalSince(t))
    }
}

final class CoreTests: XCTestCase {
    func testDetect() {
        for m in [40.0, 52, 57.3, 69, 81] {
            let a = analyze(tone(0.4) { _ in hz(m) })
            XCTAssertEqual(a.root ?? 0, m, accuracy: 0.05)
        }
        XCTAssertNil(analyze((0..<20000).map { _ in Float.random(in: -0.5...0.5) }).root)
        // 雑音に埋もれた声でも見つける
        for m in [48.0, 57, 67] {
            var x = [Float]()
            for i in 0..<48000 { let t = Double(i) / 48000; var v = 0.0; for h in 1...6 { v += sin(2 * .pi * hz(m) * Double(h) * t) / Double(h) }; x.append(Float(v * 0.2) + Float.random(in: -0.2...0.2)) }
            XCTAssertEqual(analyze(x).root ?? 0, m, accuracy: 0.3)
        }
    }
    func testVowel() {
        let noise = (0..<4800).map { _ in Float.random(in: -0.2...0.2) }
        XCTAssertEqual(analyze(noise + tone(0.4) { _ in 220 }).vowel, 0.1, accuracy: 0.02)
    }
    func testTune() {
        // 揺れる声を平らにして、上下に動かす
        let x = tone(0.5) { 200 + 20 * sin($0 * 20) }
        let v = Voice(x, vowelSeconds: 0.05, root: analyze(x).root!)
        for t in [48.0, 55, 60, 67] {
            for len in [12000, 24000, 60000] {
                let y = v.tuned(pitch: t, length: len, flatten: true, stretch: true, formant: 0)
                XCTAssertEqual(y.count, len)
                let c = cents(y, t)
                let bad = c.filter { abs($0) > 15 }.count
                XCTAssertLessThan(Double(bad) / Double(c.count), 0.03, "pitch \(t) len \(len) \(c.sorted()[c.count/2])")
                XCTAssertLessThan(y.map { abs($0) }.max()!, 1.5)
            }
        }
        // 平らにしないとき、揺れは残り中心だけ動く
        let y = v.tuned(pitch: 60, length: 24000, flatten: false, stretch: false, formant: 0)
        let c = cents(y, 60).filter { $0 < 9000 }.sorted()
        XCTAssertEqual(c[c.count / 2], 0, accuracy: 30)
        XCTAssertGreaterThan(c.last! - c.first!, 100)
    }
    func testFormantAndSpeed() {
        let x = tone(0.5) { _ in 220 }
        let v = Voice(x, vowelSeconds: 0, root: 57)
        XCTAssertEqual(cents(v.tuned(pitch: 57, length: 24000, flatten: true, stretch: true, formant: 4), 57).sorted()[40], 0, accuracy: 10)
        let s = v.sped(pitch: 69, length: 99999)
        XCTAssertEqual(s.count, 12000); XCTAssertEqual(cents(s, 69)[10], 0, accuracy: 10)
    }
    func midiFile() -> Data {
        var d = Array("MThd".utf8) + [0,0,0,6, 0,1, 0,2, 0x01,0xE0]
        let t1: [UInt8] = [0,0xFF,0x51,3,0x07,0xA1,0x20, 0,0xFF,0x58,4,3,2,24,8, 0x87,0x40,0xFF,0x51,3,0x03,0xD0,0x90, 0,0xFF,0x2F,0]
        // ランニングステータス、強さ0のノートオフ、日本語の名前
        let t2: [UInt8] = [0,0xFF,3,3,0xE5,0xA3,0xB0, 0,0x90,60,100, 0x83,0x60,60,0, 0,64,127, 0x83,0x60,64,0, 0,0x99,36,90, 0x60,0x89,36,0, 0,0xFF,0x2F,0]
        for t in [t1, t2] { d += Array("MTrk".utf8) + [0,0,0,UInt8(t.count)] + t }
        return Data(d)
    }
    func testMidi() throws {
        let s = try parseMidi(midiFile())
        XCTAssertEqual(s.parts.map(\.name), ["声 ch1", "声 ch10"])
        XCTAssertEqual(s.parts[0].notes.map(\.pitch), [60, 64])
        XCTAssertEqual(s.parts[0].notes[1].beat, 1); XCTAssertEqual(s.parts[0].notes[1].length, 1)
        XCTAssertTrue(s.parts[1].isDrum)
        XCTAssertEqual(s.tempo, [TempoEvent(beat: 0, bpm: 120), TempoEvent(beat: 2, bpm: 240)])
        XCTAssertEqual(s.meter[0].num, 3)
        XCTAssertThrowsError(try parseMidi(Data([1,2,3])))
        let f = midiFile()
        for n in 0..<f.count { _ = try? parseMidi(f.prefix(n)) }          // 途中で切れても落ちない
        for i in f.indices { for b in [UInt8(0), 0x7F, 0xFF] { var g = f; g[i] = b; _ = try? parseMidi(g) } }
    }
    func testTime() {
        var p = Project(name: ""); p.tempo = [.init(beat: 0, bpm: 120), .init(beat: 4, bpm: 60)]
        XCTAssertEqual(p.seconds(6), 4); XCTAssertEqual(p.beat(4), 6, accuracy: 1e-9)
        XCTAssertEqual(p.beat(p.seconds(3.3)), 3.3, accuracy: 1e-9)
        p.meter = [.init(beat: 0, num: 3, den: 4), .init(beat: 6, num: 4, den: 4)]
        XCTAssertEqual(p.bars(until: 14), [0, 3, 6, 10])
    }
    func testRender() throws {
        var p = Project(name: ""); p.tempo[0].bpm = 120
        var t = Track(name: "a"); t.notes = [Note(beat: 1, length: 1, pitch: 60), Note(beat: 2, length: 2, pitch: 67)]
        t.fx.comp = true; t.fx.eq.bands[4].gain = 3
        let x = tone(0.3) { _ in 200 }
        let s = renderTrack(t, p, voice: Voice(x, vowelSeconds: 0, root: midi(200)), song: nil)
        XCTAssertEqual(s.l.count, 96960, accuracy: 2)
        XCTAssertEqual(s.l[0..<23990].map { abs($0) }.max(), 0)
        XCTAssertEqual(cents(Array(s.l[26000..<46000]), 60).sorted()[25], 0, accuracy: 10)
        XCTAssertEqual(cents(Array(s.l[52000..<90000]), 67).sorted()[40], 0, accuracy: 10)
        t.volume = 24; t.pan = 1; p.tracks = [t]
        let m = mixed([s], p.gains())
        XCTAssertEqual(m.l.map { abs($0) }.max(), 0)
        XCTAssertLessThanOrEqual(m.r.map { abs($0) }.max()!, 0.9661)
        XCTAssertEqual(m.r.count, s.l.count)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let w = try WavWriter(url, frames: m.l.count); try w.add(m.l, m.r, m.l.count); try w.close()
        let d = [UInt8](try Data(contentsOf: url)); try FileManager.default.removeItem(at: url)
        XCTAssertEqual(d.count, 44 + m.l.count * 6); XCTAssertEqual(Array(d[0..<4]), Array("RIFF".utf8))
        let k = 60000, v = Int32(bitPattern: UInt32(d[44 + k * 6 + 3]) << 8 | UInt32(d[44 + k * 6 + 4]) << 16 | UInt32(d[44 + k * 6 + 5]) << 24) >> 8
        XCTAssertEqual(Float(v) / 8_388_607, m.r[k], accuracy: 1e-6)
        var q = t; q.volume = 0; q.mute = true; XCTAssertTrue(t.sameSound(q)); q.transpose = 1; XCTAssertFalse(t.sameSound(q))
        t.mode = .oneShot; t.choke = true
        XCTAssertGreaterThan(renderTrack(t, p, voice: Voice(x, vowelSeconds: 0, root: 60), song: nil).l.count, 48000)
    }
    func testLimiterQuiet() {   // 小さい音は変えない
        let x = tone(0.1) { _ in 300 }.map { $0 * 0.5 }
        let m = mixed([Stem(l: x)], [(1, 1)])
        for i in x.indices { XCTAssertEqual(m.l[i], x[i], accuracy: 1e-5) }
    }
    func testSpeed() {
        let x = tone(1) { _ in 200 }; let t0 = Date()
        let v = Voice(x, vowelSeconds: 0, root: 55); let t1 = Date()
        for k in 0..<100 { _ = v.tuned(pitch: Double(50 + k % 20), length: 24000, flatten: true, stretch: true, formant: 0) }
        print("PERF analyze1s", t1.timeIntervalSince(t0), "100notes", Date().timeIntervalSince(t1))
    }
}
