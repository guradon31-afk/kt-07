import XCTest
@testable import Core

final class EarTests: XCTestCase {
    private var here: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent() }

    /// 元の実装の結果と、崩れた並びも含めて同じになる
    func testDecoderMatchesReference() throws {
        struct Case: Decodable { var chunks: [[Int]]; var notes: [[Int]]; var held: [Int] }
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: here.appendingPathComponent("signs.json")))
        for c in cases {
            var d = Decoder()
            for (i, s) in c.chunks.enumerated() { d.begin(Double(i) * 5, next: i + 1 < c.chunks.count ? Double(i + 1) * 5 : nil); for x in s { d.feed(x) } }
            XCTAssertEqual(Sign.held(d.held), c.held)
            var n: [[Int]] = []
            for h in d.finish() { let a = Int((h.start * 100).rounded()), b = Int((h.end * 100).rounded()); n.append([a, h.program, h.pitch, b]) }
            n = n.sorted { $0.lexicographicallyPrecedes($1) }.map { [$0[1], $0[2], $0[0], $0[3]] }
            XCTAssertEqual(n, c.notes)
        }
        let b = Sign.banned([17, 36])
        XCTAssertEqual(b.count, 1393); XCTAssertEqual(b.enumerated().filter { $0.element == 1 }.map(\.offset).reduce(0, +), 154748)
        XCTAssertEqual(Voicing.all.count, 35); XCTAssertEqual(Voicing.all[33].program, 88)
    }

    /// 前の区間の鳴りっぱなしの音が、次の区間に引き継がれる
    func testListenCarriesNotes() throws {
        final class Fake: Listener {
            let opening = 1393; var turn = -1, at = 0, first: [[Int]] = []
            let script = [[1134, 3 + 100, 1135 + 33, 1133, 1004 + 40, 1], [3 + 200, 1132, 1004 + 40, 1], [1]]
            func begin(_ pcm: [Float], groups: [Int]) { XCTAssertEqual(pcm.count, 80_000); turn += 1; at = 0 }
            func next(_ s: [Int]) -> Int { if at == 0 { first.append(s) }; at += 1; return script[turn][at - 1] }
        }
        let f = Fake(); var steps = 0
        let n = try listen([Float](repeating: 0, count: 170_000), f) { _, _ in steps += 1 }
        XCTAssertEqual(f.first, [[1393], [1393, 1135 + 33, 1004 + 40, 1134], [1393, 1134]])
        XCTAssertEqual(n, [Heard(program: 33, pitch: 40, start: 1, end: 7)]); XCTAssertEqual(steps, 3)
        // 途中で止めても、保存した所から同じ結果になる
        var part: EarPart?; let g = Fake(); struct Stop: Error {}
        XCTAssertThrowsError(try listen([Float](repeating: 0, count: 170_000), g, save: { part = $0 }) { v, _ in if v > 0.5 { throw Stop() } })
        let back = try JSONDecoder().decode(EarPart.self, from: JSONEncoder().encode(part!)); XCTAssertEqual(back.next, 2)
        let h = Fake(); h.turn = 1; XCTAssertEqual(try listen([Float](repeating: 0, count: 170_000), h, from: back) { _, _ in }, n); XCTAssertEqual(h.first, [[1393, 1134]])
        XCTAssertThrowsError(try listen([0], Fake()) { _, _ in throw CancellationError() })
    }

    private func clues(_ beats: [Double], bar: Int, first: Int, seconds: Double) -> ([Float], [Float]) {
        var a = [Float](repeating: -5, count: Int(seconds * 50) + 1), b = a
        for (i, t) in beats.enumerated() { let k = Int((t * 50).rounded()); if k < a.count { a[k] = 5; if i % bar == first { b[k] = 5 } } }
        return (a, b)
    }

    func testSteadyGrid() throws {
        let step = 60 / 174.0; var beats: [Double] = []
        for i in 0..<500 where i != 50 && i != 51 { beats.append(0.31 + Double(i) * step) }
        var (a, b) = clues(beats, bar: 1000, first: 1, seconds: 175)
        for i in stride(from: 2, to: 500, by: 4) { b[Int(((0.31 + Double(i) * step) * 50).rounded())] = 5 }
        b[Int((0.31 * 50).rounded())] = 5                                     // 出だしの間違った小節頭
        a[Int((0.31 + step * 1.5) * 50)] = 1
        var g = try XCTUnwrap(BeatGrid(beat: a, down: b, seconds: 175))
        XCTAssertTrue(g.steady); XCTAssertEqual(g.bpm, 174, accuracy: 1e-9); XCTAssertEqual(g.perBar, 4)
        let p = g.position(0.31 + step * 2)
        XCTAssertEqual(p / 4, (p / 4).rounded(), accuracy: 0.01); XCTAssertGreaterThanOrEqual(g.position(0), 0); XCTAssertLessThan(g.position(0), 4)
        // 12ms遅れた16分の音から、遅れを測って取り除く
        let zero: Double = 0.31 + step * 2 + 0.012, six: Double = step / 4; var notes: [Heard] = []
        for i in 0..<400 { let t = zero + Double(i * 3) * six; notes.append(Heard(program: 33, pitch: 40, start: t, end: t + 2 * six)) }
        g.measure(notes)
        XCTAssertEqual(g.delay, 0.012, accuracy: 0.006); XCTAssertEqual(g.division, 4)
        let s = score(notes, g, snap: 4, splitDrums: true)
        XCTAssertEqual(s.parts.count, 1); XCTAssertEqual(s.parts[0].name, "ベース"); XCTAssertEqual(s.parts[0].notes.count, 400)
        for (i, n) in s.parts[0].notes.enumerated() { XCTAssertEqual(n.beat, s.parts[0].notes[0].beat + Double(i) * 0.75, accuracy: 1e-9); XCTAssertEqual(n.length, 0.5, accuracy: 1e-9) }
        XCTAssertEqual(s.parts[0].notes[0].beat.truncatingRemainder(dividingBy: 4), 0, accuracy: 1e-9)
        var h = g; h.double(); XCTAssertEqual(h.bpm, 348); h.halve(); XCTAssertEqual(h.bpm, 174, accuracy: 1e-9)
        XCTAssertEqual(h.position(20) - h.position(10), 10 / step, accuracy: 1e-6)
        h.halve(); XCTAssertEqual(h.bpm, 87, accuracy: 1e-9); h.nudge(-1); XCTAssertTrue((0..<4).contains(h.phase))
    }

    /// テンポが揺れる曲は、テンポの変化として書き、秒の位置を保つ
    func testWanderingGrid() throws {
        var t = 1.0, beats: [Double] = []
        for i in 0..<200 { beats.append(t); t += 0.5 + 0.08 * sin(Double(i) / 12) }
        let g = try XCTUnwrap(BeatGrid(beats: beats, downs: stride(from: 1, to: 200, by: 3).map { beats[$0] }, seconds: t))
        XCTAssertFalse(g.steady); XCTAssertEqual(g.perBar, 3); XCTAssertGreaterThan(g.tempo.count, 20)
        var p = Project(name: ""); p.tempo = g.tempo
        let zero = p.seconds(g.position(0))
        for s in stride(from: 0.0, to: t, by: 1.7) { XCTAssertEqual(p.seconds(g.position(s)) - zero, s, accuracy: 1e-6) }
        XCTAssertNil(BeatGrid(beats: [1, 2, 3], downs: [], seconds: 5))
    }

    func testScoreMerges() {
        let g = BeatGrid(bpm: 120, first: 0, perBar: 4, seconds: 10)
        let s = score([Heard(program: 128, pitch: 36, start: 0, end: 0.01), Heard(program: 128, pitch: 38, start: 0.5, end: 0.51),
                       Heard(program: 0, pitch: 60, start: 0, end: 0.7), Heard(program: 0, pitch: 60, start: 0.02, end: 0.3), Heard(program: 0, pitch: 60, start: 0.51, end: 0.52)], g, snap: 4, splitDrums: true)
        XCTAssertEqual(s.parts.map(\.name), ["ピアノ", "キック", "スネア"]); XCTAssertEqual(s.parts[0].notes.map(\.beat), [0, 1]); XCTAssertEqual(s.parts[0].notes.map(\.length), [1, 0.25])
        XCTAssertTrue(s.parts[1].isDrum); XCTAssertEqual(s.tempo, [TempoEvent(beat: 0, bpm: 120)])
        XCTAssertEqual(score([Heard(program: 128, pitch: 36, start: 0, end: 0.01)], g, snap: 0, splitDrums: false).parts[0].name, "ドラム")
    }

    /// 実際の拍検出モデルを通して、合成したドラムと和音のテンポを当てる
    func testBeatModel() throws {
        let sr = 22050.0, bpm = 137.0, step = 60 / bpm; var x = [Float](repeating: 0, count: Int(sr * 24)), seed: UInt32 = 1
        func noise() -> Double { seed = seed &* 1664525 &+ 1013904223; return Double(seed) / Double(UInt32.max) * 2 - 1 }
        func add(_ t: Double, _ len: Double, _ f: (Double) -> Double) { let a = Int(t * sr); for i in 0..<Int(len * sr) where a + i < x.count { x[a + i] += Float(f(Double(i) / sr)) } }
        for k in 0..<52 {
            let t = 0.61 + Double(k) * step
            if k % 2 == 0 { add(t, 0.2) { u in let turn: Double = 50 * u + 10 * (1 - exp(-u * 30)); return 0.5 * sin(2 * Double.pi * turn) * exp(-u * 18) } } else { add(t, 0.2) { 0.25 * noise() * exp(-$0 * 25) } }
            for o in [0, step / 2] { add(t + o, 0.05) { 0.1 * noise() * exp(-$0 * 90) } }
            if k % 4 == 0 { for p in [[48, 55, 64], [45, 52, 60], [41, 57, 60], [43, 55, 59]][k / 4 % 4] { let f = hz(Double(p)); add(t, step * 4) { u in let w: Double = sin(2 * Double.pi * f * u) > 0 ? 0.06 : -0.06; return w * exp(-u) } } }
        }
        let url = here.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App/Data/beat.bin")
        let start = Date(), c = try beatClues(x, model: url) { _ in true }
        print("拍の計算: \(Date().timeIntervalSince(start))秒 / 24秒の曲")
        let g = try XCTUnwrap(BeatGrid(beat: c.beat, down: c.down, seconds: 24))
        XCTAssertEqual(g.bpm, bpm, accuracy: 0.15); XCTAssertTrue(g.steady); XCTAssertEqual(g.perBar, 4)
        let d = g.position(0.61).truncatingRemainder(dividingBy: 4)
        XCTAssertLessThan(min(d, 4 - d), 0.08)
        XCTAssertThrowsError(try beatClues(x, model: url) { _ in false })
    }

    /// 小さな作り物のモデルで計算が変わっていないことを確かめる（正解は公式の実装と照合済みの値）
    func testNetNumbers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("a"), dst = dir.appendingPathComponent("b")
        try tinyModel(half: false).write(to: src); try EarNet.importFile(src, dst)
        let net = try EarNet(dst); XCTAssertEqual(net.layers, 2); XCTAssertEqual(net.opening, 1393)
        var pcm: [Float] = []
        for i in 0..<80_000 { let a = sin(Double(i) * 0.17), b = sin(Double(i * i % 9973)); pcm.append(Float(0.3 * a + 0.1 * b)) }
        func run(_ n: EarNet) -> [Float] {
            n.begin(pcm, groups: [17]); _ = n.next([1393, 1134]); var out = Array(n.scores[0..<4]); _ = n.next([50]); out += n.scores[100..<104]; return out
        }
        let a = run(net); print("検査値", a)
        for (x, y) in zip(a, Self.expected) { XCTAssertEqual(x, y, accuracy: 2e-4) }
        // 1つずつ入れても、まとめて入れても同じ
        net.begin(pcm, groups: [17]); _ = net.next([1393, 1134, 50])
        for (x, y) in zip(a[4...], net.scores[100..<104]) { XCTAssertEqual(x, y, accuracy: 2e-4) }
        // 半精度の配布ファイルも読める
        try tinyModel(half: true).write(to: src); try EarNet.importFile(src, dst)
        for (x, y) in zip(a, run(try EarNet(dst))) { XCTAssertEqual(x, y, accuracy: 2e-2) }
        // 違うファイルや途中で切れたものは断る
        XCTAssertThrowsError(try EarNet.importFile(URL(fileURLWithPath: #filePath), dst)); let d = try Data(contentsOf: src)
        try d.prefix(d.count - 9).write(to: src); XCTAssertThrowsError(try EarNet.importFile(src, dst))
        XCTAssertThrowsError(try EarNet(dir.appendingPathComponent("none")))
    }
    static let expected: [Float] = [-0.005778469, -1.4548472, -1.1211101, 0.58646303, 0.36027288, -1.4437498, -1.4785656, 0.29848945]

    private func tinyModel(half: Bool) -> Data {
        let d = 64, m = 16; var list: [(String, [Int])] = [("emb.weight", [1394, d]), ("out_norm.weight", [d]), ("out_norm.bias", [d]), ("linear.weight", [1393, d])]
        let w = "condition_provider.conditioners."
        list += [(w + "self_wav.output_proj.weight", [d, m]), (w + "self_wav.output_proj.bias", [d]), (w + "self_wav.mel_spec_transform.spectrogram.window", [2048]),
                 (w + "self_wav.mel_spec_transform.mel_scale.fb", [1025, m]), (w + "instrument_group.embed.weight", [40, d]), (w + "dataset_name.embed.weight", [5, d])]
        for i in 0..<2 { let s = "transformer.layers.\(i)."
            list += [(s + "norm1.weight", [d]), (s + "norm1.bias", [d]), (s + "norm2.weight", [d]), (s + "norm2.bias", [d]), (s + "self_attn.in_proj_weight", [3 * d, d]),
                     (s + "self_attn.out_proj.weight", [d, d]), (s + "linear1.weight", [4 * d, d]), (s + "linear2.weight", [d, 4 * d])] }
        var head: [String: Any] = ["__metadata__": ["format": "pt"]], body = Data()
        for (k, (name, shape)) in list.enumerated() {
            let n = shape.reduce(1, *), from = body.count
            var v: [Float] = []
            for i in 0..<n { let a = Double(i % 7919) * 1.37, b = Double(i % 613) * 0.71; v.append(Float(0.25 * sin(a + b + Double(k)))) }
            if name.hasSuffix("window") { v = (0..<n).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / 2048)) } }
            if name.hasSuffix("fb") { v = v.map { abs($0) * 0.01 } }
            if name.contains("norm"), name.hasSuffix("weight") { v = v.map { 1 + $0 } }
            if half { v.map(EarTests.half).withUnsafeBytes { body.append(contentsOf: $0) } } else { v.withUnsafeBytes { body.append(contentsOf: $0) } }
            head[name] = ["dtype": half ? "F16" : "F32", "shape": shape, "data_offsets": [from, body.count]] as [String: Any]
        }
        let h = try! JSONSerialization.data(withJSONObject: head); var n = UInt64(h.count), out = Data(); withUnsafeBytes(of: &n) { out.append(contentsOf: $0) }
        return out + h + body
    }
    private static func half(_ f: Float) -> UInt16 {
        let b = f.bitPattern, s = UInt16(b >> 16 & 0x8000), a = abs(f)
        if a < 6.1e-5 { return s | UInt16((a / 5.9604645e-8).rounded()) }
        let r = a.bitPattern + 0x1000; let e: UInt32 = ((r >> 23) - 112) << 10, m: UInt32 = (r >> 13) & 1023; return s | UInt16(truncatingIfNeeded: e | m)
    }
}
