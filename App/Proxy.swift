import AVFoundation

/// プレビュー専用の小さい動画。書き出しでは使わない
enum Proxy {
    static func url(_ id: UUID, _ dir: URL) -> URL { dir.appendingPathComponent("proxy-\(id.uuidString).mp4") }
    static func ready(_ id: UUID, _ dir: URL) -> Bool { FileManager.default.fileExists(atPath: url(id, dir).path) }
    /// 映像だけを取り出して縮める
    static func make(_ m: Media, _ dir: URL) async throws {
        let asset = AVURLAsset(url: dir.appendingPathComponent(m.file))
        guard let from = try await asset.loadTracks(withMediaType: .video).first else { return }
        let c = AVMutableComposition(), turn = try await from.load(.preferredTransform), length = try await asset.load(.duration)
        guard let to = c.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
        try to.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: from, at: .zero)
        to.preferredTransform = turn
        guard let s = AVAssetExportSession(asset: c, presetName: AVAssetExportPreset640x480) else { return }
        let part = dir.appendingPathComponent("proxy-part-\(m.id.uuidString).mp4")
        try? FileManager.default.removeItem(at: part)
        defer { try? FileManager.default.removeItem(at: part) }
        try await s.export(to: part, as: .mp4)
        try? FileManager.default.removeItem(at: url(m.id, dir))
        try FileManager.default.moveItem(at: part, to: url(m.id, dir))
    }
}

/// 音の作り直しが途中で止められても、できた分を残しておく置き場
final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var stems: [UUID: RenderCache.Entry] = [:]
    func put(_ id: UUID, _ e: RenderCache.Entry) { lock.withLock { stems[id] = e } }
    func take() -> [UUID: RenderCache.Entry] { lock.withLock { let s = stems; stems = [:]; return s } }
}
