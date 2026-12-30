import Foundation

/// 完成した1トラックの音。無音の区間は持たず、残りはストレージ上のファイルを直接読む。
/// ファイル上の音はOSがいつでもメモリから外せるので、トラックが増えても強制終了されにくい
final class Bank {
    static let block = 16_384                       // 約0.34秒
    let count: Int
    let channels: Int
    let stored: Int                                 // 実際に持っている区間の数
    private let blocks: Int
    private let index: UnsafeMutablePointer<Int32>  // 区間 → 保存位置。無音は-1
    private let base: UnsafeMutableRawPointer?
    private let bytes: Int
    let onDisk: Bool

    init(_ s: Stem, directory: URL = FileManager.default.temporaryDirectory) {
        let B = Bank.block, n = s.l.count, ch = s.r == nil ? 1 : 2
        count = n; channels = ch; blocks = (n + B - 1) / B
        index = .allocate(capacity: max(1, blocks))
        var used: [Int] = []
        for b in 0..<blocks {
            let r = (b * B)..<min(n, (b + 1) * B)
            var loud = false
            s.l.withUnsafeBufferPointer { p in for i in r where abs(p[i]) > 1e-6 { loud = true; break } }
            if !loud, let right = s.r { right.withUnsafeBufferPointer { p in for i in r where abs(p[i]) > 1e-6 { loud = true; break } } }
            index[b] = loud ? Int32(used.count) : -1
            if loud { used.append(b) }
        }
        stored = used.count
        let size = B * ch * 4
        bytes = used.count * size
        guard bytes > 0 else { base = nil; onDisk = false; return }

        func fill(_ to: UnsafeMutablePointer<Float>, _ b: Int) {
            for (c, x) in [s.l, s.r ?? []].prefix(ch).enumerated() {
                let m = min(B, n - b * B)
                x.withUnsafeBufferPointer { (to + c * B).update(from: $0.baseAddress! + b * B, count: m) }
                if m < B { (to + c * B + m).update(repeating: 0, count: B - m) }
            }
        }
        // 書いたファイルは開いたまま消す。読み終われば自動で空きに戻り、消し忘れも残らない
        let path = directory.appendingPathComponent(UUID().uuidString + ".bank").path
        let fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        var mapped: UnsafeMutableRawPointer?
        if fd >= 0 {
            unlink(path)
            let temp = UnsafeMutablePointer<Float>.allocate(capacity: B * ch)
            var ok = true
            for b in used where ok {
                fill(temp, b)
                var done = 0
                while done < size {
                    let w = write(fd, UnsafeRawPointer(temp) + done, size - done)
                    if w <= 0 { ok = false; break }
                    done += w
                }
            }
            temp.deallocate()
            if ok, let m = mmap(nil, bytes, PROT_READ, MAP_PRIVATE, fd, 0), m != MAP_FAILED { mapped = m }
            close(fd)
        }
        if let mapped { base = mapped; onDisk = true; return }
        // 空き容量がないときなどは、メモリに置いて続ける
        let heap = UnsafeMutablePointer<Float>.allocate(capacity: bytes / 4)
        for (k, b) in used.enumerated() { fill(heap + k * B * ch, b) }
        base = UnsafeMutableRawPointer(heap); onDisk = false
    }
    deinit {
        if let base { if onDisk { munmap(base, bytes) } else { base.deallocate() } }
        index.deallocate()
    }

    /// at番目からframes個を足し込み、最大の大きさを返す。音声スレッドから呼ぶので確保はしない
    func mix(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, at: Int, frames: Int, _ gl: Float, _ gr: Float) -> Float {
        guard let base, at >= 0 else { return 0 }
        let B = Bank.block, end = min(count, at + frames), p = base.assumingMemoryBound(to: Float.self)
        var i = at, peak: Float = 0
        while i < end {
            let b = i / B, stop = min(end, (b + 1) * B), k = Int(index[b])
            if k >= 0 {
                let a = p + k * B * channels, c = a + (channels - 1) * B, o = i - b * B
                for j in 0..<(stop - i) {
                    let x = a[o + j], y = c[o + j]
                    l[i - at + j] += x * gl; r[i - at + j] += y * gr
                    peak = max(peak, abs(x), abs(y))
                }
            }
            i = stop
        }
        return peak
    }

    /// これから鳴る所を先に読んでおく（音声スレッド以外から呼ぶ）
    func prefetch(_ at: Int, _ frames: Int) {
        guard onDisk, let base, at < count else { return }
        let B = Bank.block, size = B * channels * 4
        var sum: UInt8 = 0
        for b in max(0, at / B)...max(0, min(blocks - 1, (at + frames) / B)) where index[b] >= 0 {
            let p = base + Int(index[b]) * size
            for o in stride(from: 0, to: size, by: 4096) { sum &+= p.load(fromByteOffset: o, as: UInt8.self) }
        }
        Bank.touched = sum
    }
    nonisolated(unsafe) private static var touched: UInt8 = 0   // 読み込みが省略されないようにするためだけの値
}

/// 全トラックを混ぜ、少しずつsinkへ渡す
func mixdown(_ banks: [Bank], _ gains: [(Float, Float)], master: Float = 1, fx: MasterFX = MasterFX(), range: Range<Int>? = nil, _ sink: (UnsafePointer<Float>, UnsafePointer<Float>, Int) throws -> Void) rethrows {
    let on = zip(banks, gains).filter { $0.1.0 > 0 || $0.1.1 > 0 }
    let end = on.map { $0.0.count }.max() ?? 0, n = range?.upperBound ?? end, B = 8192
    guard n > 0 else { return }
    let l = UnsafeMutablePointer<Float>.allocate(capacity: B), r = UnsafeMutablePointer<Float>.allocate(capacity: B)
    defer { l.deallocate(); r.deallocate() }
    let lim = Limiter(), bus = MasterBus(fx)
    let late = Limiter.look + fx.latency
    // 途中から書くときは、少し手前から処理して、つぶれ方や響きをそろえる
    let from = range.map { max(0, $0.lowerBound - 2 * Int(sampleRate)) } ?? 0
    var at = from, skip = late + (range?.lowerBound ?? 0) - from        // リミッターの遅れの分は捨てる
    while at < n + late {
        let m = min(B, n + late - at)
        l.update(repeating: 0, count: m); r.update(repeating: 0, count: m)
        for (b, g) in on { _ = b.mix(l, r, at: at, frames: m, g.0, g.1) }
        bus.process(l, r, m)
        for i in 0..<m { l[i] *= master; r[i] *= master; lim.process(&l[i], &r[i]) }
        let s = min(skip, m)
        skip -= s
        if m > s { try sink(l + s, r + s, m - s) }
        at += m
    }
}

/// 24bitステレオのWAVを少しずつ書く
final class WavWriter {
    private let file: FileHandle
    private var body: [UInt8] = []
    init(_ url: URL, frames: Int) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        file = try FileHandle(forWritingTo: url)
        var d = Data()
        let bytes = frames * 6
        func put(_ v: Int, _ size: Int) { for k in 0..<size { d.append(UInt8(v >> (8 * k) & 255)) } }
        d.append(contentsOf: "RIFF".utf8); put(36 + bytes, 4); d.append(contentsOf: "WAVEfmt ".utf8)
        put(16, 4); put(1, 2); put(2, 2); put(Int(sampleRate), 4); put(Int(sampleRate) * 6, 4); put(6, 2); put(24, 2)
        d.append(contentsOf: "data".utf8); put(bytes, 4)
        try file.write(contentsOf: d)
    }
    func add(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ n: Int) throws {
        body.removeAll(keepingCapacity: true)
        for i in 0..<n {
            for v in [l[i], r[i]] {
                let s = Int((max(-1, min(1, v)) * 8_388_607).rounded())
                body.append(UInt8(s & 255)); body.append(UInt8(s >> 8 & 255)); body.append(UInt8(s >> 16 & 255))
            }
        }
        try file.write(contentsOf: Data(body))
    }
    func close() throws { try file.close() }
}
