import Foundation

struct MidiPart: Identifiable, Equatable {
    var id = UUID()
    var name: String
    var channel: Int
    var notes: [Note]
    var isDrum: Bool { channel == 9 }
}
struct MidiSong: Equatable {
    var parts: [MidiPart]
    var tempo: [TempoEvent]
    var meter: [MeterEvent]
}
enum MidiError: LocalizedError {
    case notMidi, smpte, broken
    var errorDescription: String? {
        switch self {
        case .notMidi: return "MIDIファイルではありません"
        case .smpte: return "SMPTE形式のMIDIには対応していません"
        case .broken: return "MIDIファイルが壊れています"
        }
    }
}

private struct Reader {
    let d: [UInt8]; var p: Int; let end: Int
    mutating func u8() throws -> Int {
        guard p < end else { throw MidiError.broken }
        p += 1; return Int(d[p - 1])
    }
    mutating func be(_ n: Int) throws -> Int { var v = 0; for _ in 0..<n { v = v << 8 | (try u8()) }; return v }
    mutating func varLen() throws -> Int {
        var v = 0
        for _ in 0..<4 { let b = try u8(); v = v << 7 | (b & 127); if b < 128 { return v } }
        throw MidiError.broken
    }
    mutating func bytes(_ n: Int) throws -> [UInt8] {
        guard n >= 0, p + n <= end else { throw MidiError.broken }
        p += n; return Array(d[(p - n)..<p])
    }
}

func parseMidi(_ data: Data) throws -> MidiSong {
    let d = [UInt8](data)
    var r = Reader(d: d, p: 0, end: d.count)
    guard d.count >= 14, try r.bytes(4) == Array("MThd".utf8) else { throw MidiError.notMidi }
    let hl = try r.be(4); let next = r.p + hl
    _ = try r.be(2); let count = try r.be(2); let div = try r.be(2)
    guard div & 0x8000 == 0 else { throw MidiError.smpte }
    guard div > 0, next >= r.p, next <= d.count else { throw MidiError.broken }
    r.p = next
    var parts: [MidiPart] = [], tempo: [TempoEvent] = [], meter: [MeterEvent] = []
    var seen = 0
    while seen < count, r.p + 8 <= d.count {
        let tag = try r.bytes(4); let len = try r.be(4)
        let stop = min(d.count, r.p + len)
        defer { r.p = stop }
        guard tag == Array("MTrk".utf8) else { continue }
        seen += 1
        var t = Reader(d: d, p: r.p, end: stop)
        var tick = 0, status = 0, name = ""
        var open: [Int: [(Int, Int)]] = [:]          // ch*128+pitch → (開始, 強さ)
        var notes: [Int: [Note]] = [:]
        func close(_ key: Int) {
            guard var q = open[key], !q.isEmpty else { return }
            let (s, v) = q.removeFirst(); open[key] = q
            guard tick > s else { return }
            notes[key / 128, default: []].append(Note(beat: Double(s) / Double(div),
                length: Double(tick - s) / Double(div), pitch: key % 128, velocity: Double(v) / 127))
        }
        do {
            while t.p < stop {
                tick += try t.varLen()
                var b = try t.u8()
                if b == 0xFF {
                    let type = try t.u8(); let body = try t.bytes(try t.varLen())
                    let beat = Double(tick) / Double(div)
                    if type == 0x2F { break }
                    if type == 0x03, name.isEmpty {
                        let dd = Data(body)
                        name = String(data: dd, encoding: .utf8) ?? String(data: dd, encoding: .shiftJIS) ?? ""
                    }
                    if type == 0x51, body.count == 3 {
                        let us = Int(body[0]) << 16 | Int(body[1]) << 8 | Int(body[2])
                        if us > 0 { tempo.append(TempoEvent(beat: beat, bpm: 60e6 / Double(us))) }
                    }
                    if type == 0x58, body.count >= 2, body[0] > 0, body[1] < 7 {
                        meter.append(MeterEvent(beat: beat, num: Int(body[0]), den: 1 << Int(body[1])))
                    }
                    continue
                }
                if b == 0xF0 || b == 0xF7 { _ = try t.bytes(try t.varLen()); continue }
                if b >= 0x80 { status = b; b = try t.u8() }
                guard status >= 0x80, status < 0xF0 else { throw MidiError.broken }
                let kind = status >> 4, ch = status & 15
                if kind == 0xC || kind == 0xD { continue }
                let v = try t.u8()
                let key = ch * 128 + (b & 127)
                if kind == 9, v > 0 { open[key, default: []].append((tick, v)) }
                else if kind == 8 || kind == 9 { close(key) }
            }
        } catch { if notes.isEmpty { throw error } }   // 末尾だけ壊れたファイルは読めた分を使う
        for k in Array(open.keys) { while !(open[k] ?? []).isEmpty { let n = open[k]!.count; close(k); if open[k]!.count == n { break } } }
        for ch in notes.keys.sorted() {
            let suffix = notes.count > 1 ? " ch\(ch + 1)" : ""
            let base = name.isEmpty ? "トラック\(seen)" : name
            parts.append(MidiPart(name: base + suffix, channel: ch, notes: notes[ch]!.sorted { ($0.beat, $0.pitch) < ($1.beat, $1.pitch) }))
        }
    }
    return MidiSong(parts: parts, tempo: tidy(tempo, TempoEvent(beat: 0, bpm: 120), \.beat),
                    meter: tidy(meter, MeterEvent(beat: 0, num: 4, den: 4), \.beat))
}

/// 時刻順に並べ、同じ位置は後のものを採用し、必ず0拍目から始める
private func tidy<T>(_ a: [T], _ first: T, _ k: KeyPath<T, Double>) -> [T] {
    var out: [T] = [first]
    for (_, e) in a.enumerated().sorted(by: { ($0.element[keyPath: k], $0.offset) < ($1.element[keyPath: k], $1.offset) }) {
        if out.last![keyPath: k] == e[keyPath: k] { out[out.count - 1] = e } else { out.append(e) }
    }
    return out
}
