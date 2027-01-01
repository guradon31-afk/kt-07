import AVFoundation
import UIKit
import ImageIO
import UniformTypeIdentifiers
import os

struct AppError: LocalizedError { var errorDescription: String?; init(_ s: String) { errorDescription = s } }

enum MediaIO {
    /// あと何MB使えるか
    static var freeMemory: Int { Int(os_proc_available_memory()) / 1_048_576 }
    /// 今何MB使っているか（iOSが強制終了の判断に使う値）
    static var usedMemory: Int {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : 0
    }

    /// MP3などを途中から読んでも、位置がずれないようにする
    private static let exact: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
    /// 指定範囲だけを48kHzで読む。大きな動画でもメモリを使いすぎない
    static func read(_ url: URL, from start: Double, to end: Double?, rate: Double = sampleRate, chunk: (UnsafeBufferPointer<Float>, Int) -> Void) async throws {
        let asset = AVURLAsset(url: url, options: exact)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AppError("音声が入っていません") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        let from = CMTime(seconds: max(0, start), preferredTimescale: 48_000)
        let to = end.map { CMTime(seconds: $0, preferredTimescale: 48_000) } ?? .positiveInfinity
        reader.timeRange = CMTimeRange(start: from, end: to)
        guard reader.startReading() else { throw reader.error ?? AppError("音声を読めません") }
        var scratch: [Float] = []
        while let buf = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buf) else { continue }
            let bytes = CMBlockBufferGetDataLength(block), n = bytes / 4
            if scratch.count < n { scratch = [Float](repeating: 0, count: n) }
            scratch.withUnsafeMutableBytes { p in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: p.baseAddress!)
            }
            let at = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buf)) - max(0, start)
            scratch.withUnsafeBufferPointer { p in
                chunk(UnsafeBufferPointer(rebasing: p[0..<n]), Int((at * rate).rounded()))
            }
        }
        if reader.status == .failed { throw reader.error ?? AppError("音声を読めません") }
    }

    /// 先頭から指定秒数までを、指定した細かさのモノラルで読む
    static func mono(_ url: URL, rate: Double, from: Double = 0, seconds: Double) async throws -> [Float] {
        let n = max(0, Int(seconds * rate))
        var x = [Float](repeating: 0, count: n)
        try await read(url, from: from, to: from + seconds, rate: rate) { p, at in
            for i in 0..<(p.count / 2) where at + i >= 0 && at + i < n { x[at + i] = (p[i * 2] + p[i * 2 + 1]) / 2 }
        }
        return x
    }

    static func decode(_ url: URL, from start: Double, to end: Double) async throws -> Stereo {
        let n = max(0, Int((end - start) * sampleRate))
        var l = [Float](repeating: 0, count: n), r = l
        try await read(url, from: start, to: end) { p, at in
            for i in 0..<(p.count / 2) where at + i >= 0 && at + i < n { l[at + i] = p[i * 2]; r[at + i] = p[i * 2 + 1] }
        }
        return Stereo(l: l, r: r)
    }

    /// 波形表示用。1msごとの最大値
    static func peaks(_ url: URL, duration: Double) async throws -> [Float] {
        var out = [Float](repeating: 0, count: max(1, Int(duration * 1000) + 1))
        try await read(url, from: 0, to: nil) { p, at in
            for i in 0..<(p.count / 2) {
                let k = (at + i) / 48
                if k >= 0, k < out.count { out[k] = max(out[k], abs(p[i * 2]), abs(p[i * 2 + 1])) }
            }
        }
        return out
    }

    static func add(_ url: URL, to dir: URL) async throws -> Media {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        if let m = try await Flipbook.add(url, to: dir) { return m }
        let file = UUID().uuidString + "." + ext, dest = dir.appendingPathComponent(file)
        try FileManager.default.copyItem(at: url, to: dest)
        do {
            let name = url.deletingPathExtension().lastPathComponent
            if UTType(filenameExtension: ext)?.conforms(to: .image) == true {
                guard await size(dest, still: true) != nil else { throw AppError("画像を読めません") }
                return Media(name: name, file: file, duration: 0, hasVideo: false, still: true)
            }
            let asset = AVURLAsset(url: dest, options: exact)
            let sound = try await !asset.loadTracks(withMediaType: .audio).isEmpty
            let video = try await !asset.loadTracks(withMediaType: .video).isEmpty
            guard video || sound else { throw AppError("映像も音声も入っていません") }
            let sec = try await asset.load(.duration).seconds, clear = try await !asset.loadTracks(withMediaCharacteristic: .containsAlphaChannel).isEmpty
            return Media(name: url.deletingPathExtension().lastPathComponent, file: file, duration: sec, hasVideo: video, silent: !sound, clear: clear ? true : nil)
        } catch { try? FileManager.default.removeItem(at: dest); throw error }
    }

    /// 回転を直した後の大きさ
    static func size(_ url: URL, still: Bool) async -> CGSize? {
        if still {
            guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let d = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
                  let w = d[kCGImagePropertyPixelWidth] as? Double, let h = d[kCGImagePropertyPixelHeight] as? Double else { return nil }
            return (d[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        }
        guard let t = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first, let (z, m) = try? await t.load(.naturalSize, .preferredTransform) else { return nil }
        let r = CGRect(origin: .zero, size: z).applying(m)
        return CGSize(width: abs(r.width), height: abs(r.height))
    }

    static func frame(_ url: URL, at t: Double) async -> UIImage? {
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        g.appliesPreferredTrackTransform = true
        g.maximumSize = CGSize(width: 640, height: 640)
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        guard let r = try? await g.image(at: CMTime(seconds: t, preferredTimescale: 600)) else { return nil }
        return UIImage(cgImage: r.image)
    }
}
