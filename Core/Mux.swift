import Foundation

/// できた映像と音のデータを、MP4の入れ物に詰める
final class Mp4 {
    struct Sample { var size: Int; var pts: Int; var dts: Int; var key: Bool }
    private struct Piece { var at: Int; var count: Int }          // ファイル内で続けて置いたまとまり
    private let file: FileHandle
    private var at = 0, start = 0
    private var video: [Sample] = [], sound: [Int] = []
    private var vPieces: [Piece] = [], sPieces: [Piece] = []
    private var last = 0                                          // 直前に書いた種類（1:映像 2:音）
    private var buffer = Data()
    let w: Int, h: Int, fps: Int
    var sps = Data(), pps = Data()
    static let rate = 48_000, frame = 1024
    var bitrate = 0, priming = 2112

    init(_ url: URL, w: Int, h: Int, fps: Int) throws {
        self.w = w; self.h = h; self.fps = fps
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        file = try FileHandle(forWritingTo: url)
        put(Self.box("ftyp", Data("isom".utf8) + Self.u32(512) + Data("isomiso2avc1mp41".utf8)))
        start = at
        put(Self.u32(1) + Data("mdat".utf8) + Self.u64(0))        // 大きさは最後に書き直す
    }
    private func put(_ d: Data) { buffer.append(d); at += d.count }
    private func flush() throws { try file.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }

    /// 時刻は1コマを1とする。dtsの順に渡す
    func addVideo(_ d: UnsafeRawBufferPointer, pts: Int, dts: Int, key: Bool) throws {
        if last == 1 { vPieces[vPieces.count - 1].count += 1 } else { vPieces.append(Piece(at: at, count: 1)); last = 1 }
        video.append(Sample(size: d.count, pts: pts, dts: dts, key: key))
        buffer.append(contentsOf: d); at += d.count
        if buffer.count > 1 << 20 { try flush() }
    }
    func addSound(_ d: Data) throws {
        if last == 2 { sPieces[sPieces.count - 1].count += 1 } else { sPieces.append(Piece(at: at, count: 1)); last = 2 }
        sound.append(d.count); put(d)
        if buffer.count > 1 << 20 { try flush() }
    }

    /// samples: 音の本当の長さ（48kHzの数）
    func close(samples: Int) throws {
        try flush()
        let size = at - start
        put(Self.box("moov", moov(samples)))
        try flush()
        try file.seek(toOffset: UInt64(start + 8)); try file.write(contentsOf: Self.u64(size))
        try file.close()
    }

    // MARK: 目次

    private static func join(_ d: [Data]) -> Data { d.reduce(into: Data()) { $0.append($1) } }
    private static func u16(_ v: Int) -> Data { Data([UInt8(v >> 8 & 255), UInt8(v & 255)]) }
    private static func u32(_ v: Int) -> Data { u16(v >> 16 & 65535) + u16(v & 65535) }
    private static func u64(_ v: Int) -> Data { u32(v >> 32) + u32(v & 0xffff_ffff) }
    private static func box(_ n: String, _ d: Data) -> Data { u32(d.count + 8) + Data(n.utf8) + d }
    private static func full(_ n: String, _ v: Int = 0, _ f: Int = 0, _ d: Data) -> Data { box(n, u32(v << 24 | f) + d) }
    private static func table(_ n: String, _ rows: [[Int]], version: Int = 0) -> Data {
        var d = Data(capacity: rows.count * 8 + 4); d.append(u32(rows.count))
        for r in rows { for v in r { d.append(u32(v)) } }
        return full(n, version, 0, d)
    }
    private static func runs(_ x: [Int]) -> [[Int]] {
        var out: [[Int]] = []
        for v in x { if let l = out.last, l[1] == v { out[out.count - 1][0] += 1 } else { out.append([1, v]) } }
        return out
    }
    private static let matrix = [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x4000_0000].reduce(Data()) { $0 + u32($1) }

    private func moov(_ samples: Int) -> Data {
        let ms = 1000, sound = sound.isEmpty ? 0 : samples
        let vLen = video.count * ms / fps, sLen = sound * ms / Self.rate
        var d = Self.full("mvhd", 0, 0, Self.join([Self.u32(0), Self.u32(0), Self.u32(ms), Self.u32(max(vLen, sLen)), Self.u32(0x10000), Self.u16(0x100), Data(count: 10), Self.matrix, Data(count: 24), Self.u32(3)]))
        if !video.isEmpty { d += Self.box("trak", videoTrack(vLen)) }
        if sound > 0 { d += Self.box("trak", soundTrack(sLen, sound)) }
        return d
    }
    private func head(_ id: Int, _ len: Int, volume: Int, w: Int, h: Int) -> Data {
        Self.full("tkhd", 0, 3, Self.join([Self.u32(0), Self.u32(0), Self.u32(id), Self.u32(0), Self.u32(len), Data(count: 8), Self.u16(0), Self.u16(volume == 0 ? 0 : 1), Self.u16(volume), Self.u16(0), Self.matrix, Self.u32(w << 16), Self.u32(h << 16)]))
    }
    private func edit(_ len: Int, _ from: Int) -> Data { Self.box("edts", Self.full("elst", 0, 0, Self.join([Self.u32(1), Self.u32(len), Self.u32(from), Self.u32(0x10000)]))) }
    private func media(_ scale: Int, _ len: Int, _ kind: String, _ head: Data, _ desc: Data, _ tables: Data) -> Data {
        let dref = Self.box("dinf", Self.full("dref", 0, 0, Self.u32(1) + Self.full("url ", 0, 1, Data())))
        return Self.box("mdia", Self.full("mdhd", 0, 0, Self.join([Self.u32(0), Self.u32(0), Self.u32(scale), Self.u32(len), Self.u16(0x55c4), Self.u16(0)]))
            + Self.full("hdlr", 0, 0, Self.join([Self.u32(0), Data(kind.utf8), Data(count: 12), Data([0])]))
            + Self.box("minf", Self.join([head, dref, Self.box("stbl", Self.full("stsd", 0, 0, Self.u32(1) + desc) + tables)])))
    }
    private func places(_ p: [Piece]) -> Data {
        var rows: [[Int]] = []
        for (i, c) in p.enumerated() where rows.last?[1] != c.count { rows.append([i + 1, c.count, 1]) }
        var d = Data(capacity: p.count * 8 + 4); d.append(Self.u32(p.count))
        for c in p { d.append(Self.u64(c.at)) }
        return Self.table("stsc", rows) + Self.full("co64", 0, 0, d)
    }
    private func sizes(_ x: [Int]) -> Data { Self.full("stsz", 0, 0, Self.join([Self.u32(0), Self.u32(x.count), x.reduce(into: Data(capacity: x.count * 4)) { $0.append(Self.u32($1)) }])) }

    private func videoTrack(_ len: Int) -> Data {
        // 1コマを1000に刻み、並べ替えの分だけ全体を後ろにずらして、始まりを目次で合わせる
        let unit = 1000, base = video[0].dts, delay = video.map { $0.pts }.min()! - base
        let steps = zip(video.dropFirst(), video).map { ($0.dts - $1.dts) * unit } + [unit]
        let shifts = video.map { ($0.pts - $0.dts) * unit }
        var avcc = Self.join([Data([1, sps[sps.startIndex + 1], sps[sps.startIndex + 2], sps[sps.startIndex + 3], 0xff, 0xe1]), Self.u16(sps.count), sps, Data([1]), Self.u16(pps.count), pps])
        if sps[sps.startIndex + 1] >= 100 { avcc += Data([0xfd, 0xf8, 0xf8, 0]) }
        let colr = Self.box("colr", Self.join([Data("nclx".utf8), Self.u16(1), Self.u16(1), Self.u16(1), Data([0])]))
        let desc = Self.box("avc1", Self.join([Data(count: 6), Self.u16(1), Data(count: 16), Self.u16(w), Self.u16(h), Self.u32(0x480000), Self.u32(0x480000), Self.u32(0), Self.u16(1), Data(count: 32), Self.u16(24), Self.u16(0xffff), Self.box("avcC", avcc), colr]))
        var t = Self.table("stts", Self.runs(steps))
        if shifts.contains(where: { $0 != 0 }) { t += Self.table("ctts", Self.runs(shifts)) }
        t += Self.table("stss", video.enumerated().filter { $0.element.key }.map { [$0.offset + 1] }) + sizes(video.map(\.size)) + places(vPieces)
        return Self.join([head(1, len, volume: 0, w: w, h: h), edit(len, delay * unit), media(fps * unit, steps.reduce(0, +), "vide", Self.full("vmhd", 0, 1, Data(count: 8)), desc, t)])
    }
    private func soundTrack(_ len: Int, _ samples: Int) -> Data {
        // 48kHzステレオのAAC-LC
        let config = Data([0x11, 0x90]), rate = Self.u32(bitrate)
        func tag(_ n: Int, _ d: Data) -> Data { Data([UInt8(n), UInt8(d.count)]) + d }
        let es = tag(3, Self.join([Self.u16(2), Data([0]), tag(4, Self.join([Data([0x40, 0x15, 0, 0, 0]), rate, rate, tag(5, config)])), tag(6, Data([2]))]))
        let desc = Self.box("mp4a", Self.join([Data(count: 6), Self.u16(1), Data(count: 8), Self.u16(2), Self.u16(16), Self.u32(0), Self.u32(Self.rate << 16), Self.full("esds", 0, 0, es)]))
        let t = Self.table("stts", [[sound.count, Self.frame]]) + sizes(sound) + places(sPieces)
        return Self.join([head(2, len, volume: 0x100, w: 0, h: 0), edit(len, priming), media(Self.rate, sound.count * Self.frame, "soun", Self.full("smhd", 0, 0, Data(count: 4)), desc, t)])
    }
}
