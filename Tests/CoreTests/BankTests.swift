import XCTest
@testable import Core

final class BankTests: XCTestCase {
    func read(_ b: Bank, _ at: Int, _ n: Int, _ gl: Float = 1, _ gr: Float = 1) -> ([Float], [Float], Float) {
        var l = [Float](repeating: 0, count: n), r = l
        let p = b.mix(&l, &r, at: at, frames: n, gl, gr)
        return (l, r, p)
    }
    func testSameAsMemory() {
        var x = [Float](repeating: 0, count: 200_003)
        for i in 20_000..<50_000 { x[i] = Float.random(in: -1...1) }
        for i in 199_000..<200_003 { x[i] = 0.25 }
        let y = x.map { $0 * -0.5 }
        for s in [Stem(l: x), Stem(l: x, r: y)] {
            let b = Bank(s)
            XCTAssertTrue(b.onDisk); XCTAssertEqual(b.count, x.count); XCTAssertLessThan(b.stored, 6)     // 13区間のうち音のある所だけ
            for (at, n) in [(0, 512), (16_000, 1000), (19_999, 40_000), (199_500, 4096), (300_000, 64), (0, 200_003)] {
                let (l, r, p) = read(b, at, n, 0.5, 2); var top: Float = 0
                for i in 0..<n {
                    let a = at + i < x.count ? x[at + i] : 0, c = s.r == nil ? a : at + i < x.count ? y[at + i] : 0
                    if l[i] != a * 0.5 || r[i] != c * 2 { XCTFail("\(at) \(i)"); return }
                    top = max(top, abs(a), abs(c))
                }
                XCTAssertEqual(p, top)
            }
            b.prefetch(0, 999_999); b.prefetch(999_999, 10)
        }
        XCTAssertEqual(read(Bank(Stem()), 0, 10).2, 0); Bank(Stem()).prefetch(0, 10)
    }
    func testNoRoom() {      // ストレージに書けなくても鳴る
        let b = Bank(Stem(l: [Float](repeating: 0.5, count: 40_000)), directory: URL(fileURLWithPath: "/nowhere"))
        XCTAssertFalse(b.onDisk); XCTAssertEqual(read(b, 39_990, 20).0[9], 0.5); XCTAssertEqual(read(b, 39_990, 20).0[10], 0)
    }
    func testMemory() throws {      // 3分・40トラックでも、メモリにはほとんど残らない
        #if os(Linux)
        func used() throws -> Int {
            let t = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
            return Int(t.split(separator: "\n").first { $0.hasPrefix("RssAnon") }!.split(whereSeparator: { !$0.isNumber })[0])! / 1024
        }
        let before = try used()
        var all: [Bank] = []
        for k in 0..<40 {
            var x = [Float](repeating: 0, count: 8_640_000)
            for i in 0..<x.count where (i / 48_000 + k) % 2 == 0 { x[i] = 0.1 }
            all.append(Bank(Stem(l: x, r: x)))
        }
        let after = try used()
        print("MEMORY 40 tracks", after - before, "MB  before this change", 40 * 8_640_000 * 8 / 1_048_576, "MB")
        XCTAssertLessThan(after - before, 150); XCTAssertTrue(all.allSatisfy(\.onDisk))
        let t = Date(); var l = [Float](repeating: 0, count: 512), r = l
        for i in 0..<1000 { for b in all { _ = b.mix(&l, &r, at: i * 512, frames: 512, 0.1, 0.1) } }
        print("PERF 40 tracks, 10.7s of playback in", Date().timeIntervalSince(t))
        #endif
    }
}
