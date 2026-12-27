import AVFoundation
import UIKit

struct AppError: LocalizedError { var errorDescription: String?; init(_ s: String) { errorDescription = s } }

enum MediaIO {
    /// 指定範囲だけを48kHzで読む。大きな動画でもメモリを使いすぎない
    static func read(_ url: URL, from start: Double, to end: Double?, chunk: (UnsafeBufferPointer<Float>, Int) -> Void) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw AppError("音声が入っていません") }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2,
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
                chunk(UnsafeBufferPointer(rebasing: p[0..<n]), Int((at * sampleRate).rounded()))
            }
        }
        if reader.status == .failed { throw reader.error ?? AppError("音声を読めません") }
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
        let file = UUID().uuidString + "." + ext, dest = dir.appendingPathComponent(file)
        try FileManager.default.copyItem(at: url, to: dest)
        do {
            let asset = AVURLAsset(url: dest)
            guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw AppError("音声が入っていません") }
            let video = try await !asset.loadTracks(withMediaType: .video).isEmpty
            let sec = try await asset.load(.duration).seconds
            return Media(name: url.deletingPathExtension().lastPathComponent, file: file, duration: sec, hasVideo: video)
        } catch { try? FileManager.default.removeItem(at: dest); throw error }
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
