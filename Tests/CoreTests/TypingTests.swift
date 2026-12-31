import XCTest
@testable import Core

final class TypingTests: XCTestCase {
    func testReveal() {
        var c = Caption(); c.text = "あ い\nう👨‍👩‍👧"; XCTAssertEqual(c.letters.count, 4)
        XCTAssertNil(c.typing.reveal(0, 4)); c.typing.on = true; c.typing.each = 0.1
        XCTAssertEqual([0, 0.05, 0.1, 0.25].map { c.typing.reveal($0, 4) }, [0, 0, 1, 2]); XCTAssertNil(c.typing.reveal(0.3, 4)); XCTAssertNil(c.typing.reveal(0, 0)); XCTAssertNil(c.typing.reveal(0, 1))
        XCTAssertEqual((0..<4).map { c.typing.pose($0, 1) != nil }, [true, true, false, false])
        for s in Typing.Style.allCases where s != .cut {
            c.typing.style = s; XCTAssertNil(c.typing.reveal(0.5, 4)); XCTAssertNotNil(c.typing.reveal(0.45, 4)); XCTAssertNil(c.typing.pose(0, 0)); XCTAssertEqual(c.typing.pose(0, 0.2), Typing.Pose())
            let a = c.typing.pose(0, 0.02)!, b = c.typing.pose(0, 0.195)!
            XCTAssertLessThan(a.opacity, 0.3); XCTAssertEqual(b.scale, 1, accuracy: 0.05); XCTAssertEqual(b.y, 0, accuracy: 0.01); XCTAssertLessThanOrEqual(abs(a.y), c.typing.room.1 + 1e-9)
            for i in 0...40 { if let p = c.typing.pose(0, Double(i) / 200) { XCTAssertLessThanOrEqual((p.scale - 1) / 2, c.typing.room.1 + 0.031, s.rawValue) } }
        }
        c.typing.each = 0; c.typing.style = .cut; XCTAssertNil(c.typing.reveal(0, 4))
    }
    func testStage() throws {
        var p = Project(name: "a"); p.tempo = [TempoEvent(beat: 0, bpm: 60)]
        var o = VisualObject(name: "t", kind: .text); o.length = 4; o.caption.text = "あいうえお"; o.caption.typing = Typing(on: true, each: 0.5); p.objects = [o]
        XCTAssertEqual([0, 0.6, 1.9].map { Stage(p).layers($0)[0].reveal }, [0, 1, 3]); XCTAssertNil(Stage(p).layers(2.5)[0].reveal)
        // 分けた後ろ側は、続きから出る
        let (l, r) = p.split(o, at: 1)!; p.objects = [l, r]; XCTAssertEqual([0.6, 1.1, 1.6].map { Stage(p).layers($0)[0].reveal }, [1, 2, 3])
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any], os = j["objects"] as! [[String: Any]], c = os[0]["caption"] as! [String: Any]
        for k in ["tall", "rim", "shade", "typing"] { c[k] = nil }; os[0]["caption"] = c; j["objects"] = [os[0]]
        XCTAssertEqual(try decodeProject(JSONSerialization.data(withJSONObject: j)).objects[0].caption.typing, Typing())
    }
}
