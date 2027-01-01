import XCTest
@testable import Core

final class RackTests: XCTestCase {
    func testOnlyAddedSoundEffectsAreListed() {
        var e = Effects()
        XCTAssertEqual(e.rack(), []); XCTAssertFalse(e.active)
        e.add(.reverb); e.add(.eq); e.add(.attack)
        XCTAssertEqual(e.rack(), [.reverb, .eq, .attack]); XCTAssertEqual(e.order.count, FX.standard.count)
        XCTAssertTrue(e.isOn(.reverb)); XCTAssertTrue(e.lit(.eq)); XCTAssertEqual(e.attack, 30)
        e.set(.attack, false); XCTAssertFalse(e.isOn(.attack)); XCTAssertEqual(e.attack, 30); XCTAssertEqual(e.rack().count, 3)
        e.set(.reverb, false); XCTAssertTrue(e.has(.reverb)); XCTAssertFalse(e.active)
        e.move([2], 0); XCTAssertEqual(e.rack(), [.attack, .reverb, .eq])
        e.move([0], 3); XCTAssertEqual(e.rack(), [.reverb, .eq, .attack])
        for x in e.rack() { e.remove(x) }
        XCTAssertEqual(e.rack(), []); var d = e; d.order = FX.standard; XCTAssertEqual(d, Effects())
    }
    func testOldSettingsAppearInList() {
        var e = Effects(); e.shock.amount = 40; e.ott.on = true
        XCTAssertEqual(e.rack(), [.ott, .shock])
        e.set(.ott, false); XCTAssertEqual(e.rack(), [.ott, .shock])
    }
    func testPasteSound() {
        var a = Effects(), b = Effects()
        a.add(.comp); a.ratio = 8; a.add(.shock); a.set(.shock, false)
        b.add(.eq); b.add(.comp); b.add(.reverb)
        var c = b; c.paste(a, replace: false)
        XCTAssertEqual(c.rack(), [.eq, .reverb, .comp, .shock]); XCTAssertEqual(c.ratio, 8); XCTAssertFalse(c.isOn(.shock))
        b.paste(a, replace: true); XCTAssertEqual(b.rack(), [.comp, .shock]); XCTAssertFalse(b.reverb.on)
    }
    func testMasterRack() {
        var p = Project(name: ""); p.masterRack.add(.max); p.masterRack.add(.shock)
        XCTAssertEqual(p.masterRack.rack(FX.master), [.max, .shock]); XCTAssertTrue(p.max.on); XCTAssertFalse(p.masterFX.shock.isOff)
        XCTAssertEqual(Array(p.masterFX.order.prefix(2)), [.max, .shock]); XCTAssertEqual(p.masterOrder.count, FX.master.count)
        p.masterRack.set(.shock, false); XCTAssertTrue(p.masterFX.shock.isOff); XCTAssertEqual(p.shock.amount, 25)
        var t = Effects(); t.add(.reverb); t.add(.ott)
        p.masterRack.paste(t, replace: false, FX.master); XCTAssertEqual(p.masterRack.rack(FX.master), [.max, .shock, .ott])
    }
    func testVideoEffects() {
        var d = VisualObject().dress
        XCTAssertTrue(d.isEmpty); XCTAssertEqual(d.basics, [])
        d.add(.tune); d.look.bright = 0.5; d.add(.enter); d.add(.smear); d.look.filters = [Filter(.glow)]
        XCTAssertEqual(d.basics, [.enter, .smear, .tune]); XCTAssertEqual(d.count, 4); XCTAssertTrue(d.motion.on)
        d.set(.tune, false); XCTAssertEqual(d.look.live.bright, 0); XCTAssertEqual(d.look.bright, 0.5); XCTAssertTrue(d.has(.tune)); XCTAssertFalse(d.lit(.tune))
        d.set(.tune, true); XCTAssertEqual(d.look.live.bright, 0.5)
        for b in d.basics { d.remove(b) }; d.look.filters = nil
        XCTAssertEqual(d, VisualObject().dress)
    }
    func testPasteVideo() {
        var a = VisualObject().dress; a.add(.leave); a.leave!.seconds = 1.5; a.add(.crop); a.look.left = 0.2; a.set(.crop, false); a.look.filters = [Filter(.ripple)]; a.look.blend = .add
        var o = VisualObject(); o.dress.look.filters = [Filter(.glow)]; o.dress.add(.shake)
        var m = o; m.dress.paste(a, replace: false)
        XCTAssertEqual(m.video.look.chain.map(\.kind), [.glow, .ripple]); XCTAssertEqual(m.dress.basics, [.leave, .shake, .crop]); XCTAssertEqual(m.leave.seconds, 1.5); XCTAssertEqual(m.video.look.live.left, 0); XCTAssertEqual(m.video.look.blend, .add)
        XCTAssertNotEqual(m.video.look.filters![1].id, a.look.filters![0].id)
        o.dress.paste(a, replace: true); XCTAssertEqual(o.dress.basics, [.leave, .crop]); XCTAssertEqual(o.video.look.chain.map(\.kind), [.ripple])
        let g = a.fit(.group); XCTAssertEqual(g.basics, [.leave]); XCTAssertEqual(g.look.blend, .normal); XCTAssertEqual(g.look.chain.count, 1); XCTAssertEqual(a.fit(.text), a)
        // 音に合わせて映るトラックには、消えるときの動きは付かない
        var t = TrackVideo(); t.dress.paste(a, replace: true); XCTAssertEqual(t.dress.basics, [.crop]); XCTAssertEqual(t.look.chain.count, 1)
        // トラックからの追加では、今ある「消えるときの動き」を残す
        m.dress.paste(t.dress, replace: false); XCTAssertTrue(m.leave.on)
    }
    func testOffEffectsAreNotDrawn() {
        var p = Project(name: ""), o = VisualObject(name: "", kind: .shape); o.dress.add(.shake); o.video.look.shakeX = 0.3; o.dress.set(.shake, false); p.objects = [o]
        XCTAssertEqual(Stage(p).layers(0.1)[0].dx, 0)
    }
    func testOldFilesStillOpen() throws {
        let d = try JSONEncoder().encode(Effects()); XCTAssertFalse(String(decoding: d, as: UTF8.self).contains("added")); XCTAssertEqual(try JSONDecoder().decode(Effects.self, from: d), Effects())
        var e = Effects(); e.add(.ott); XCTAssertEqual(try JSONDecoder().decode(Effects.self, from: JSONEncoder().encode(e)), e)
    }
}
