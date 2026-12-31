import Foundation

enum EarJob: String { case notes, tempo }
struct EarAsk: Identifiable { var id = UUID(); var job: EarJob; var item: UUID? }

/// 耳コピやBPM測定に使う音。トラックに置いた音声を、聞こえるとおりの速さと音程で渡す
struct EarSource {
    var project: Project
    var item: Item
    var dir: URL
    var lead = 0.0              // もとのアイテムの先頭から、調べ始めるまでの秒数
    var seconds: Double { project.seconds(item.beat + item.length) - project.seconds(item.beat) }
    /// 元のファイルをそのまま読めばよい形か
    var plain: (url: URL, from: Double)? {
        let t = item.take
        guard t.rate == 1, t.pitch == 0, !item.loop, !t.reverse, !t.section, t.channels == .normal, t.formant == 0, !(t.flatten && t.method.solo), t.offset >= 0, let r = project.region(t), t.offset + seconds <= r.length + 0.05, let m = project.media.first(where: { $0.id == r.media }) else { return nil }
        return (dir.appendingPathComponent(m.file), r.start + t.offset)
    }
    /// 聞こえるとおりの音（音量・フェード・効果は除く）
    func wave() async throws -> Stem {
        var p = project, i = item, cache = ItemCache()
        let sec = seconds; p.tempo = [TempoEvent(beat: 0, bpm: 60)]
        i.beat = 0; i.length = sec; i.mute = false; i.volume = 0; i.take.volume = 0; i.take.pan = 0; i.take.invert = false; i.fx = nil; i.fadeIn = Fade(length: 0); i.fadeOut = Fade(length: 0)
        var t = Track(name: "", mode: .items); t.items = [i]
        return try await renderItems(t, p, &cache) { id, a, b in
            guard let m = p.media.first(where: { $0.id == id }) else { throw AppError("元のファイルがありません") }
            return try await MediaIO.decode(dir.appendingPathComponent(m.file), from: a, to: b)
        }
    }
    func mono(_ rate: Double) async throws -> [Float] {
        if let p = plain { return try await MediaIO.mono(p.url, rate: rate, from: p.from, seconds: seconds) }
        // 速さや音程を変えてあるものは、その音を作ってから読む
        let s = try await wave(), sec = seconds
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ear-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let w = try WavWriter(url, frames: s.l.count)
        try s.l.withUnsafeBufferPointer { l in try (s.r ?? s.l).withUnsafeBufferPointer { r in
            var k = 0; while k < l.count { let n = min(65_536, l.count - k); try w.add(l.baseAddress! + k, r.baseAddress! + k, n); k += n }
        } }
        try w.close()
        return try await MediaIO.mono(url, rate: rate, seconds: sec)
    }
    /// 音の中身と長さが同じか（置いた場所や音量は問わない）
    func matches(_ i: Item?, _ sec: Double) -> Bool { i.map { $0.take.soundOnly == item.take.soundOnly && $0.loop == item.loop } == true && abs(sec - seconds) < 0.02 }
}
