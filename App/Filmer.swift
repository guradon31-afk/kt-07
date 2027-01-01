import SwiftUI
import AVFoundation
import VideoToolbox

/// 映像を1コマずつ圧縮するもの
private protocol Squeezer {
    var sets: (Data, Data)? { get }
    func add(_ p: Still, _ i: Int, _ out: (UnsafeRawBufferPointer, Int, Int, Bool) throws -> Void) throws
    func finish(_ out: (UnsafeRawBufferPointer, Int, Int, Bool) throws -> Void) throws
}

private final class X264: Squeezer {
    private let e: OpaquePointer
    init(_ s: VideoSettings, frames: Int, pass: Int, stats: String) throws {
        let c = s.encoding; var err = [CChar](repeating: 0, count: 400), held: [UnsafeMutablePointer<CChar>] = []
        defer { held.forEach { free($0) } }
        func text(_ v: String) -> UnsafePointer<CChar>? { guard let p = strdup(v) else { return nil }; held.append(p); return UnsafePointer(p) }
        var o = kx_options()
        o.w = Int32(s.width); o.h = Int32(s.height); o.fps = Int32(s.fps); o.frames = Int32(frames)
        o.preset = text(c.preset); o.tune = Encoding.tunes.dropFirst().contains(c.tune) ? text(c.tune) : nil; o.profile = text(c.profile)
        o.crf = c.crf; o.bitrate = c.mode == .quality ? 0 : Int32(c.bitrate); o.pass = Int32(pass); o.stats = text(stats)
        o.keyint = Int32(c.keyint); o.bframes = c.profile == "baseline" ? 0 : Int32(c.bframes); o.ref = Int32(c.ref); o.extra = text(c.extra)
        guard let e = kx_open(&o, &err, 400) else { throw AppError(String(cString: err)) }
        self.e = e
    }
    deinit { kx_close(e) }
    var sets: (Data, Data)? {
        var s: UnsafePointer<UInt8>?, p: UnsafePointer<UInt8>?, sn: Int32 = 0, pn: Int32 = 0
        kx_sets(e, &s, &sn, &p, &pn)
        guard let s, let p else { return nil }
        return (Data(bytes: s, count: Int(sn)), Data(bytes: p, count: Int(pn)))
    }
    private func give(_ r: Int32, _ k: kx_packet, _ out: (UnsafeRawBufferPointer, Int, Int, Bool) throws -> Void) throws {
        if r < 0 { throw AppError("x264の圧縮に失敗しました") }
        if r > 0 { try out(UnsafeRawBufferPointer(start: k.data, count: Int(k.size)), Int(k.pts), Int(k.dts), k.key != 0) }
    }
    func add(_ p: Still, _ i: Int, _ out: (UnsafeRawBufferPointer, Int, Int, Bool) throws -> Void) throws {
        let m = p.image; var k = kx_packet()
        try give(kx_encode(e, m.y, m.u, m.v, Int64(i), &k), k, out)
    }
    func finish(_ out: (UnsafeRawBufferPointer, Int, Int, Bool) throws -> Void) throws {
        while kx_waiting(e) > 0 { var k = kx_packet(); try give(kx_encode(e, nil, nil, nil, 0, &k), k, out) }
    }
}

/// iPhoneの圧縮回路を使う標準方式
private final class Quick: Squeezer {
    private var session: VTCompressionSession?
    private let lock = NSLock()
    private var ready: [(CMSampleBuffer, Int)] = []
    private var bad: OSStatus = noErr
    private(set) var sets: (Data, Data)?
    private let s: VideoSettings
    init(_ s: VideoSettings) throws {
        self.s = s
        let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        let r = VTCompressionSessionCreate(allocator: nil, width: Int32(s.width), height: Int32(s.height), codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: attrs, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard r == noErr, let session else { throw AppError("標準方式の圧縮を始められません（\(r)）") }
        let c = s.encoding, auto = Double(s.width * s.height * s.fps) * 0.12 * pow(2, (20 - c.crf) / 6)
        let rate = c.mode == .quality ? Int(auto) : c.bitrate * 1000
        let set: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel), (kVTCompressionPropertyKey_AverageBitRate, rate as CFNumber),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, c.keyint as CFNumber), (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_RealTime, kCFBooleanFalse), (kVTCompressionPropertyKey_ExpectedFrameRate, s.fps as CFNumber),
            (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2), (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2), (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ]
        for (k, v) in set { VTSessionSetProperty(session, key: k, value: v) }
    }
    deinit { if let session { VTCompressionSessionInvalidate(session) } }
    func add(_ p: Still, _ i: Int, _ out: (UnsafeRawBufferPointer, Int, Int, Bool) throws -> Void) throws {
        guard let session, let pool = VTCompressionSessionGetPixelBufferPool(session) else { throw AppError("圧縮が中断されました。アプリを開いたままもう一度試してください") }
        var b: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
        guard let b else { throw AppError("メモリが足りません") }
        CVPixelBufferLockBaseAddress(b, [])
        if let y = CVPixelBufferGetBaseAddressOfPlane(b, 0), let uv = CVPixelBufferGetBaseAddressOfPlane(b, 1) {
            kp_nv12(p.image, y.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(b, 0)), uv.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(b, 1)))
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        let r = VTCompressionSessionEncodeFrame(session, imageBuffer: b, presentationTimeStamp: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(s.fps)), duration: CMTime(value: 1, timescale: CMTimeScale(s.fps)), frameProperties: nil, infoFlagsOut: nil) { [weak self] st, _, sample in
            guard let self else { return }
            self.lock.withLock { if st != noErr { self.bad = st } else if let sample { self.ready.append((sample, i)) } }
        }
        if r != noErr { throw AppError("標準方式の圧縮に失敗しました（\(r)）") }
        try drain(out)
    }
    func finish(_ out: (UnsafeRawBufferPointer, Int, Int, Bool) throws -> Void) throws {
        if let session { VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) }
        try drain(out)
    }
    private func drain(_ out: (UnsafeRawBufferPointer, Int, Int, Bool) throws -> Void) throws {
        let (list, st) = lock.withLock { () -> ([(CMSampleBuffer, Int)], OSStatus) in let l = ready; ready = []; return (l, bad) }
        if st != noErr { throw AppError("標準方式の圧縮に失敗しました（\(st)）") }
        for (b, i) in list {
            if sets == nil, let f = CMSampleBufferGetFormatDescription(b) {
                func part(_ n: Int) -> Data {
                    var p: UnsafePointer<UInt8>?, size = 0
                    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, parameterSetIndex: n, parameterSetPointerOut: &p, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                    return p.map { Data(bytes: $0, count: size) } ?? Data()
                }
                sets = (part(0), part(1))
            }
            guard let block = CMSampleBufferGetDataBuffer(b) else { continue }
            var d = Data(count: CMBlockBufferGetDataLength(block)); let n = d.count
            d.withUnsafeMutableBytes { p in if let a = p.baseAddress { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: n, destination: a) } }
            let info = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[CFString: Any]])?.first
            let key = !(info?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
            try d.withUnsafeBytes { try out($0, i, i, key) }
        }
    }
}

/// WAVをAACに直す
private func aac(_ url: URL, kbps: Int) throws -> (packets: [Data], samples: Int, priming: Int) {
    let file = try AVAudioFile(forReading: url)
    guard let to = AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2]),
          let c = AVAudioConverter(from: file.processingFormat, to: to) else { throw AppError("音声をAACにできません") }
    let want = kbps * 1000
    c.bitRate = c.applicableEncodeBitRates?.map(\.intValue).min { abs($0 - want) < abs($1 - want) } ?? want
    var packets: [Data] = [], failed: Error?
    while true {
        let out = AVAudioCompressedBuffer(format: to, packetCapacity: 64, maximumPacketSize: max(1, c.maximumOutputPacketSize))
        var err: NSError?
        let r = c.convert(to: out, error: &err) { n, state in
            guard file.framePosition < file.length, let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: n) else { state.pointee = .endOfStream; return nil }
            do { try file.read(into: b, frameCount: n) } catch { failed = error; state.pointee = .endOfStream; return nil }
            state.pointee = .haveData
            return b
        }
        if let e = failed ?? err { throw e }
        if let d = out.packetDescriptions { for i in 0..<Int(out.packetCount) { packets.append(Data(bytes: out.data + Int(d[i].mStartOffset), count: Int(d[i].mDataByteSize))) } }
        if r == .endOfStream || r == .error || (r == .inputRanDry && file.framePosition >= file.length) { break }
    }
    return (packets, Int(file.length), Int(c.primeInfo.leadingFrames))
}

/// 動画の書き出し。画面を閉じても続ける
@MainActor @Observable
final class Filmer {
    static let shared = Filmer()
    private(set) var running = false
    private(set) var paused = false
    private(set) var stage = ""
    private(set) var stopped: String?
    @ObservationIgnored private var lost = false
    private(set) var done = 0.0
    private(set) var speed = 0.0            // 1秒あたりのコマ数
    private(set) var result: URL?
    private(set) var project: UUID?
    var error: String?
    @ObservationIgnored private var gate = Scribe.Gate()
    @ObservationIgnored private var behind: Behind?

    nonisolated static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("exports") }

    func start(_ editor: Editor, range: ClosedRange<Double>? = nil) {
        guard !running else { return }
        if Scribe.shared.running { error = "耳コピが終わってから書き出してください"; return }
        let p = editor.project, dir = editor.dir, s = p.video, gate = Scribe.Gate(), own = range == nil
        // 範囲がなければ、決めた最終フレームまで
        let range = range ?? s.last.map { 0...max(1e-6, p.beat(Double($0) / Double(max(1, s.fps)))) }, part = range.map { p.seconds($0.lowerBound)...p.seconds($0.upperBound) }
        self.gate = gate; running = true; paused = false; error = nil; result = nil; stopped = nil; lost = false; done = 0; speed = 0; project = p.id
        if editor.playing { editor.toggle() }
        if !Behind.available { UIApplication.shared.isIdleTimerDisabled = true }
        hand(); stage = "音を作っています"
        Task {
            var note = "中止しました", ok = false
            do {
                let wav = p.tracks.isEmpty || s.format == .gif ? nil : await editor.export(range: range)
                if wav == nil, let m = editor.message { editor.message = nil; if m != "鳴っているトラックがありません" { throw AppError(m) } }
                stage = "映像を作っています"
                let report: @Sendable (Double, Double) -> Void = { v, f in Task { @MainActor in self.move(gate, v, f) } }
                let old = editor.stems
                let url = try await Task.detachedValue { try await film(p, dir, s, old, part: part, named: !own, wav: wav, gate: gate, report: report) }
                result = url; ok = true; note = "書き出しが終わりました"
            } catch is CancellationError {} catch { self.error = error.localizedDescription; note = "失敗しました" }
            running = false; paused = false; UIApplication.shared.isIdleTimerDisabled = false
            behind?.finish(ok, note); behind = nil
        }
    }
    func cancel() { gate.stop() }
    private func hand() { behind = Behind("動画の書き出し") { [weak self] in
        guard let self, self.running else { return }
        self.stopped = Behind.report(self.done)
        if Front.active { self.lost = true } else { self.paused = true; self.gate.hold(true) }
    } }
    func returned() { if paused { resume() } else if running, lost { hand() }; lost = false }
    func resume() { guard paused else { return }; paused = false; hand(); gate.hold(false) }
    private func move(_ g: Scribe.Gate, _ v: Double, _ f: Double) {
        guard running, g === gate else { return }
        done = v; speed = f; behind?.update(v, "\(Int(v * 100))%")
    }
}

private func film(_ p: Project, _ dir: URL, _ s: VideoSettings, _ old: RenderCache, part span: ClosedRange<Double>?, named: Bool, wav: URL?, gate: Scribe.Gate, report: @escaping @Sendable (Double, Double) -> Void) async throws -> URL {
    let scene = Stage(p), c = s.encoding, kind = s.format, shape = kind == .gif ? s.small : s
    let sound = try wav.flatMap { u in kind == .mp4 ? try aac(u, kbps: c.audio) : nil }
    let heard = try sound?.samples ?? wav.map { Int(try AVAudioFile(forReading: $0).length) } ?? 0
    let length = span.map { $0.upperBound - $0.lowerBound } ?? max(scene.length, Double(heard) / sampleRate), first = span?.lowerBound ?? 0
    guard !scene.rows.isEmpty else { throw AppError("映すものがありません") }
    guard length > 0, length < 3600 else { throw AppError("長さが0か、1時間を超えています") }
    let frames = VideoSettings.frames(length, shape.fps)
    let reel = Reel(limitMB: max(200, min(800, MediaIO.freeMemory / 3)), fps: shape.fps)
    reel.alive = { gate.pass() }
    await reel.open(p.shownMedia, in: dir)
    if p.objects.contains(where: { $0.kind == .wave && !$0.hidden }) {
        // 音の波形を出すときは、仕上がりと同じ音を用意する
        let c = try await renderAll(p, old); reel.hall = Hall(p, c.stems.mapValues(\.stem), files: await Hall.open(p, dir), stamp: 0)
    }
    try FileManager.default.createDirectory(at: Filmer.folder, withIntermediateDirectories: true)
    let safe = p.name.replacingOccurrences(of: "/", with: "-") + ((named ? span : nil).map { String(format: "_%.1f-%.1f秒", $0.lowerBound, $0.upperBound) } ?? "")
    let part = Filmer.folder.appendingPathComponent("書き出し中." + kind.file), to = Filmer.folder.appendingPathComponent((safe.isEmpty ? "video" : safe) + "." + kind.file)
    let stats = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString)")
    defer {
        try? FileManager.default.removeItem(at: part)
        for e in ["", ".mbtree", ".temp", ".mbtree.temp"] { try? FileManager.default.removeItem(atPath: stats.path + e) }
    }
    if kind != .mp4 {
        try await ribbon(s, shape, kind, scene, reel, first: first, frames: frames, length: length, wav: wav, part: part, gate: gate, report: report)
        try? FileManager.default.removeItem(at: to); try FileManager.default.moveItem(at: part, to: to)
        return to
    }
    let passes = c.x264 && c.mode == .twoPass ? [1, 2] : [0]
    let canvas = Still(s.width, s.height), cw = Double(s.width), ch = Double(s.height), began = Date()
    var made = 0
    for pass in passes {
        let press: Squeezer = c.x264 ? try X264(s, frames: frames, pass: pass, stats: stats.path) : try Quick(s)
        let mp4 = pass == 1 ? nil : try Mp4(part, w: s.width, h: s.height, fps: s.fps)
        var heard = 0
        func take(_ d: UnsafeRawBufferPointer, _ pts: Int, _ dts: Int, _ key: Bool) throws {
            guard let mp4 else { return }
            while let sound, heard < sound.packets.count, heard * Mp4.frame * s.fps < pts * Mp4.rate { try mp4.addSound(sound.packets[heard]); heard += 1 }
            try mp4.addVideo(d, pts: pts, dts: dts, key: key)
        }
        for f in 0..<frames {
            if !gate.pass() { throw CancellationError() }
            try autoreleasepool {
                let layers = scene.layers(first + (Double(f) + 0.5) / Double(s.fps))
                canvas.fill(s)
                canvas.draw(layers) { reel.frame($0, cw, ch, wait: true) }
                if let e = reel.error { throw e }
                try press.add(canvas, f, take)
            }
            made += 1
            if made % 2 == 0 { report(Double(made) / Double(frames * passes.count), Double(made) / max(0.1, Date().timeIntervalSince(began))) }
        }
        try press.finish(take)
        if !gate.pass() { throw CancellationError() }
        if let mp4 {
            guard let (a, b) = press.sets, a.count > 4 else { throw AppError("映像の情報を取り出せませんでした") }
            mp4.sps = a; mp4.pps = b
            if let sound { while heard < sound.packets.count { try mp4.addSound(sound.packets[heard]); heard += 1 }; mp4.priming = sound.priming; mp4.bitrate = c.audio * 1000 }
            try mp4.close(samples: sound?.samples ?? 0)
        }
    }
    try? FileManager.default.removeItem(at: to)
    try FileManager.default.moveItem(at: part, to: to)
    return to
}

/// MP4以外（透過できる動画とGIF）の書き出し
private func ribbon(_ s: VideoSettings, _ shape: VideoSettings, _ kind: Output, _ scene: Stage, _ reel: Reel, first: Double, frames: Int, length: Double, wav: URL?, part: URL, gate: Scribe.Gate, report: @escaping @Sendable (Double, Double) -> Void) async throws {
    let w = shape.width, h = shape.height, clear = s.clear == true, cw = Double(w), ch = Double(h), began = Date()
    let one = Still(w, h), two = clear ? Still(w, h) : one
    // GIFは長さをコマ数で割り切り、最後から最初へ等間隔でつながるようにする
    let gap = kind == .gif ? length / Double(frames) : 1 / Double(shape.fps)
    func frame(_ f: Int, mult: Bool) throws -> [UInt8] {
        let list = scene.layers(first + (Double(f) + 0.5) * gap), out: [UInt8]
        let paint: (Still) -> Void = { d in d.draw(list) { reel.frame($0, cw, ch, wait: true) } }
        if clear { out = Still.matte(mult: mult, (one, two), draw: paint) }
        else { one.fill(s); paint(one); var b = [UInt8](repeating: 0, count: w * h * 4); kp_rgba(one.image, &b, Int32(w * 4)); out = b }
        if let e = reel.error { throw e }
        return out
    }
    func step(_ f: Int) { if f % 2 == 1 || f == frames - 1 { report(Double(f + 1) / Double(frames), Double(f + 1) / max(0.1, Date().timeIntervalSince(began))) } }
    try? FileManager.default.removeItem(at: part)
    if kind == .gif {
        let g = s.gif ?? GifShape()
        guard let pen = kg_open(part.path, Int32(w), Int32(h), g.loop ? 1 : 0) else { throw AppError("ファイルを書けません") }
        var open = true; defer { if open { _ = kg_close(pen) } }
        for f in 0..<frames {
            if !gate.pass() { throw CancellationError() }
            try autoreleasepool {
                let p = try frame(f, mult: false)
                if kg_add(pen, p, Int32(w * 4), GifShape.delay(f, step: gap), clear ? 1 : 0, g.dither ? 1 : 0) == 0 { throw AppError("GIFを書けません。空き容量を確かめてください") }
            }
            step(f)
        }
        open = false
        if kg_close(pen) == 0 { throw AppError("GIFを書けません。空き容量を確かめてください") }
        return
    }
    let tape = try Weaver(part, w: w, h: h, prores: kind == .prores, rate: shape.fps, wav: wav, kbps: s.encoding.audio)
    do {
        for f in 0..<frames {
            if !gate.pass() { throw CancellationError() }
            try autoreleasepool { try tape.add(try frame(f, mult: true), at: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(shape.fps))) }
            step(f)
        }
        try await tape.close(CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(shape.fps)))
    } catch { tape.stop(); throw error }
}
