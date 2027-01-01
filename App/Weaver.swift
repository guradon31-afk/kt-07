import AVFoundation
import UIKit
import UniformTypeIdentifiers
import VideoToolbox

/// 透明度つきの動画（MOV）を作る
final class Weaver {
    private let writer: AVAssetWriter, video: AVAssetWriterInput, plug: AVAssetWriterInputPixelBufferAdaptor
    private var audio: AVAssetWriterInput?, reader: AVAssetReader?, source: AVAssetReaderTrackOutput?, spare: CMSampleBuffer?
    private let w: Int, h: Int
    private final class Box: @unchecked Sendable { var track: AVAssetTrack? }

    /// wav は先に書き終えた音。色は透明度を掛けた形で受け取る
    init(_ url: URL, w: Int, h: Int, prores: Bool, rate: Int, wav: URL? = nil, kbps: Int = 192) throws {
        self.w = w; self.h = h
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let size: [String: Any] = [AVVideoWidthKey: w, AVVideoHeightKey: h]
        let color: [String: Any] = [AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        let fine: [String: Any] = [AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.9, kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.95] as [String: Any]]
        let thin = size.merging([AVVideoCodecKey: AVVideoCodecType.hevcWithAlpha]) { $1 }, thick = size.merging([AVVideoCodecKey: AVVideoCodecType.proRes4444]) { $1 }
        let tries: [[String: Any]] = prores ? [thick.merging(color) { $1 }, thick] : [thin.merging(color) { $1 }.merging(fine) { $1 }, thin.merging(fine) { $1 }, thin, thick]
        let out = writer
        guard let set = tries.first(where: { out.canApply(outputSettings: $0, forMediaType: .video) }) else { throw AppError("このiPhoneでは、透明度つきの動画を作れません") }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: set)
        video.expectsMediaDataInRealTime = false; video.mediaTimeScale = CMTimeScale(max(600, rate * 100))
        plug = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
        guard writer.canAdd(video) else { throw AppError("動画を書けません") }
        writer.add(video)
        if let wav { try open(wav, prores: prores, kbps: kbps) }
        guard writer.startWriting() else { throw writer.error ?? AppError("ファイルを書けません") }
        writer.startSession(atSourceTime: .zero)
    }
    private func open(_ url: URL, prores: Bool, kbps: Int) throws {
        // WAVは読み込みがすぐ終わるので、ここでは待って読む
        let a = AVURLAsset(url: url), gate = DispatchSemaphore(value: 0), box = Box()
        a.loadTracks(withMediaType: .audio) { t, _ in box.track = t?.first; gate.signal() }
        gate.wait()
        guard let track = box.track else { return }
        let r = try AVAssetReader(asset: a), pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: pcm); r.add(o)
        let rate: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2]
        let to = prores ? pcm.merging(rate) { $1 } : rate.merging([AVFormatIDKey: kAudioFormatMPEG4AAC, AVEncoderBitRateKey: kbps * 1000]) { $1 }
        guard writer.canApply(outputSettings: to, forMediaType: .audio) else { throw AppError("音声を入れられません") }
        let i = AVAssetWriterInput(mediaType: .audio, outputSettings: to); i.expectsMediaDataInRealTime = false
        guard writer.canAdd(i), r.startReading() else { throw r.error ?? AppError("音声を入れられません") }
        writer.add(i); audio = i; reader = r; source = o
    }
    /// その時刻までの音を、受け取れるだけ渡す
    private func feed(_ to: Double) throws {
        guard let audio, let source else { return }
        while audio.isReadyForMoreMediaData {
            guard let b = spare ?? source.copyNextSampleBuffer() else {
                if reader?.status == .failed { throw reader?.error ?? AppError("音声を読めません") }
                audio.markAsFinished(); self.source = nil; return
            }
            if CMSampleBufferGetPresentationTimeStamp(b).seconds > to { spare = b; return }
            spare = nil
            if !audio.append(b) { throw trouble }
        }
    }
    private var trouble: Error {
        let e = writer.error as NSError?
        return e?.code == AVError.Code.operationInterrupted.rawValue || e == nil ? AppError("途中で止められました。アプリを開いたまま、もう一度試してください") : e!
    }
    func add(_ rgba: [UInt8], at t: CMTime) throws {
        try feed(t.seconds + 1); var turns = 0
        while !video.isReadyForMoreMediaData {
            if writer.status != .writing { throw trouble }
            Thread.sleep(forTimeInterval: 0.002); turns += 1; try feed(t.seconds + 1 + Double(turns) / 100)
        }
        guard let pool = plug.pixelBufferPool else { throw trouble }
        var made: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let b = made else { throw AppError("メモリが足りません") }
        CVPixelBufferLockBaseAddress(b, [])
        if let p = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) {
            let line = CVPixelBufferGetBytesPerRow(b)
            rgba.withUnsafeBufferPointer { s in
                for y in 0..<h { var i = y * w * 4, o = y * line; for _ in 0..<w { p[o] = s[i + 2]; p[o + 1] = s[i + 1]; p[o + 2] = s[i]; p[o + 3] = s[i + 3]; i += 4; o += 4 } }
            }
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        CVBufferSetAttachment(b, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate)
        if !plug.append(b, withPresentationTime: t) { throw trouble }
    }
    func close(_ end: CMTime) async throws {
        video.markAsFinished()
        while source != nil { if writer.status != .writing { throw trouble }; try feed(.infinity); if source != nil { try await Task.sleep(for: .milliseconds(2)) } }
        writer.endSession(atSourceTime: end); await writer.finishWriting()
        if writer.status != .completed { throw trouble }
    }
    func stop() { if writer.status == .writing { writer.cancelWriting() } }
}

/// 動くGIFやPNGを、透明度つきの動画に直して取り込む
enum Flipbook {
    static func add(_ url: URL, to dir: URL) async throws -> Media? {
        guard let t = UTType(filenameExtension: url.pathExtension), t.conforms(to: .image), let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let n = CGImageSourceGetCount(s); guard n > 1, t.conforms(to: .gif) || t.conforms(to: .png) || t.conforms(to: .webP), let one = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
        // 小さすぎる絵は圧縮できないので、くっきり拡大しておく
        let small = min(one.width, one.height), k = small >= 128 ? 1 : (127 + small) / max(1, small), shrink = min(1, 2048 / Double(max(one.width, one.height)))
        let w = max(2, Int(Double(one.width * k) * shrink)) & ~1, h = max(2, Int(Double(one.height * k) * shrink)) & ~1, file = UUID().uuidString + ".mov", to = dir.appendingPathComponent(file)
        guard w <= 4096, h <= 4096 else { throw AppError("絵が細長すぎて読み込めません") }
        let tape = try Weaver(to, w: w, h: h, prores: false, rate: 100); var at = 0.0
        do {
            for i in 0..<n {
                try autoreleasepool {
                    guard let image = CGImageSourceCreateImageAtIndex(s, i, nil) else { return }
                    var b = [UInt8](repeating: 0, count: w * h * 4)
                    b.withUnsafeMutableBytes { p in
                        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
                        c.interpolationQuality = k > 1 ? .none : .high; c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                    }
                    // 長く止まるコマは、同じ絵をくり返して置く。途中から読んでも見つかるようにする
                    let long = wait(s, i); var t = 0.0
                    while t < long - 0.001 { try tape.add(b, at: CMTime(seconds: at + t, preferredTimescale: 6000)); t += 0.25 }
                    at += long
                }
            }
            try await tape.close(CMTime(seconds: at, preferredTimescale: 6000))
        } catch { tape.stop(); try? FileManager.default.removeItem(at: to); throw error }
        return Media(name: url.deletingPathExtension().lastPathComponent, file: file, duration: at, hasVideo: true, silent: true, clear: true)
    }
    /// そのコマを見せる長さ。短すぎる指定は、ブラウザと同じく0.1秒とみなす
    private static func wait(_ s: CGImageSource, _ i: Int) -> Double {
        let d = CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [CFString: Any]
        for (k, a, b) in [(kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime), (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime), (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime)] {
            if let e = d?[k] as? [CFString: Any] { let v = e[a] as? Double ?? e[b] as? Double ?? 0.1; return v < 0.015 ? 0.1 : v }
        }
        return 0.1
    }
}
