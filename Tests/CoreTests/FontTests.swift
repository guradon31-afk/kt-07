import XCTest
@testable import Core

final class FontTests: XCTestCase {
    func testZip() {
        let d = Data(base64Encoded: "UEsDBBQAAAAAAEZen12GphA2BQAAAAUAAAAHAAAAYS94LnR0ZmhlbGxvUEsDBBQAAAAIAEZen119utdHBgAAADIAAAAFAAAAYi5vdGZLTCQVAABQSwMEFAAAAAAARl6fXQAAAAAAAAAAAAAAAAIAAABkL1BLAQIUAxQAAAAAAEZen12GphA2BQAAAAUAAAAHAAAAAAAAAAAAAACAAQAAAABhL3gudHRmUEsBAhQDFAAAAAgARl6fXX2610cGAAAAMgAAAAUAAAAAAAAAAAAAAIABKgAAAGIub3RmUEsBAhQDFAAAAAAARl6fXQAAAAAAAAAAAAAAAAIAAAAAAAAAAAAQAP1BUwAAAGQvUEsFBgAAAAADAAMAmAAAAHMAAAAEAG1lbW8=")!, e = ZipEntry.list(d)
        XCTAssertEqual(e.map(\.name), ["a/x.ttf", "b.otf"]); XCTAssertEqual(e.map(\.packed), [false, true]); XCTAssertEqual(e.map(\.size), [5, 50])
        XCTAssertEqual(d[e[0].body], Data("hello".utf8))
        XCTAssertEqual(ZipEntry.list(Data()), []); XCTAssertEqual(ZipEntry.list(Data("hello".utf8)), [])
        // 途中で切れたり化けたりしていても落ちない
        for n in 0..<d.count { _ = ZipEntry.list(d.prefix(n)); _ = ZipEntry.list(d.suffix(n)); var x = d; x[n] = 255; for y in ZipEntry.list(x) { XCTAssertLessThanOrEqual(y.body.upperBound, d.count) } }
    }
    func testOldCaption() throws {
        var p = Project(name: "a"); p.objects = [VisualObject(name: "t", kind: .text)]
        p.objects[0].caption.font = "X"; p.objects[0].caption.lineup = .left; p.objects[0].caption.leading = 0.5
        XCTAssertEqual(try decodeProject(JSONEncoder().encode(p)), p)
        var j = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any], os = j["objects"] as! [[String: Any]], c = os[0]["caption"] as! [String: Any]
        c["font"] = nil; c["lineup"] = nil; c["leading"] = nil; os[0]["caption"] = c; j["objects"] = os
        XCTAssertEqual(try decodeProject(JSONSerialization.data(withJSONObject: j)).objects[0].caption, Caption())
    }
}
