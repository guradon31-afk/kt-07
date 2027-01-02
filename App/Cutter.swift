import AVFoundation

/// 範囲だけを新しいファイルに書き出す。音は劣化させず、映像があれば一緒に入れる
enum Cutter {
    /// 映像と音を交互に渡しながら、最後まで書く
    private static func pump(_ w: AVAssetWriter, _ feeds: [(input: AVAssetWriterInput, next: () throws -> Bool)], _ keep: () -> Bool) async throws {
        var open = Array(feeds.indices)
        while !open.isEmpty {
            if !keep() { throw CancellationError() }
            try Task.checkCancellation()
            if w.status == .failed { throw w.error ?? AppError("ファイルを書けません") }
            var moved = false
            for k in open where feeds[k].input.isReadyForMoreMediaData {
                moved = true
                if try !autoreleasepool(invoking: feeds[k].next) { feeds[k].input.markAsFinished(); open.removeAll { $0 == k } }
            }
            if !moved { try await Task.sleep(for: .milliseconds(2)) }
        }
    }
    private static let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
    private static func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 48_000) }

    /// 左右の音を、書き込める形にまとめる
    private static func packet(_ s: Stereo, _ at: Int, _ n: Int, _ kind: CMAudioFormatDescription) throws -> CMSampleBuffer {
        var x = [Float](repeating: 0, count: n * 2); let r = s.r ?? s.l
        for i in 0..<n { x[i * 2] = s.l[at + i]; x[i * 2 + 1] = r[at + i] }
        let bytes = n * 8; var block: CMBlockBuffer?, out: CMSampleBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr, let block,
              x.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) }) == noErr,
              CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: kind, sampleCount: n, presentationTimeStamp: CMTime(value: CMTimeValue(at), timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &out) == noErr, let out else { throw AppError("音をまとめられません") }
        return out
    }

    /// film の from〜to 秒の映像に、sound を付けて書く
    static func movie(_ film: URL, from: Double, to: Double, sound: Stereo, out url: URL, keep: () -> Bool = { true }) async throws {
        let asset = AVURLAsset(url: film)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw AppError("映像がありません") }
        let (size, turn, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        output.alwaysCopiesSampleData = false; reader.add(output)
        // 始まりの瞬間に映っているコマを拾えるように、少し前から読む
        reader.timeRange = CMTimeRange(start: time(max(0, from - 0.3)), end: time(to))
        guard reader.startReading() else { throw reader.error ?? AppError("動画を読めません") }
        defer { reader.cancelReading() }
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        let wide = max(2, Int(abs(size.width)) / 2 * 2), high = max(2, Int(abs(size.height)) / 2 * 2)
        let bits: Double = Double(wide * high) * Double(max(24, min(60, rate))) * 0.2
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: wide, AVVideoHeightKey: high, AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(bits), AVVideoMaxKeyFrameIntervalKey: 15]])
        v.transform = turn; v.expectsMediaDataInRealTime = false
        let put = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: nil)
        let a = AVAssetWriterInput(mediaType: .audio, outputSettings: pcm); a.expectsMediaDataInRealTime = false
        guard w.canAdd(v), w.canAdd(a) else { throw AppError("この動画は切り出せません") }
        w.add(v); w.add(a)
        guard w.startWriting() else { throw w.error ?? AppError("ファイルを書けません") }
        w.startSession(atSourceTime: .zero)
        var held: CVPixelBuffer?, waiting: (CVPixelBuffer, Double)?, last = -1.0
        func show(_ b: CVPixelBuffer, _ t: Double) throws { if t <= last { return }; last = t; if !put.append(b, withPresentationTime: time(t)) { throw w.error ?? AppError("映像を書けません") } }
        let nextFrame: () throws -> Bool = {
            if let (b, t) = waiting { waiting = nil; try show(b, t); return true }
            while let s = output.copyNextSampleBuffer() {
                guard let b = CMSampleBufferGetImageBuffer(s) else { continue }
                let t = CMSampleBufferGetPresentationTimeStamp(s).seconds - from
                if t <= 0 { held = b; continue }
                if t >= to - from { break }
                if last < 0 { if let h = held { waiting = (b, t); held = nil; try show(h, 0) } else { try show(b, 0) } } else { try show(b, t) }
                return true
            }
            if reader.status == .failed { throw reader.error ?? AppError("動画を読めません") }
            if last < 0 { guard let h = held else { throw AppError("映像がありません") }; try show(h, 0) }
            return false
        }
        var spec = AudioStreamBasicDescription(mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var kind: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &spec, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &kind) == noErr, let kind else { throw AppError("音をまとめられません") }
        var at = 0
        let nextSound: () throws -> Bool = {
            let n = min(4096, sound.l.count - at); if n <= 0 { return false }
            if !a.append(try packet(sound, at, n, kind)) { throw w.error ?? AppError("音を書けません") }
            at += n; return true
        }
        do {
            try await pump(w, [(v, nextFrame), (a, nextSound)], keep)
            w.endSession(atSourceTime: time(to - from)); await w.finishWriting()
            guard w.status == .completed else { throw w.error ?? AppError("ファイルを書けません") }
        } catch { if w.status == .writing { w.cancelWriting() }; try? FileManager.default.removeItem(at: url); throw error }
    }

    /// 映像はそのまま写し、音だけを wav に入れ替えた動画を作る
    static func redub(_ film: URL, sound: URL, seconds: Double, out url: URL, keep: () -> Bool) async throws {
        let asset = AVURLAsset(url: film), voice = AVURLAsset(url: sound)
        guard let track = try await asset.loadTracks(withMediaType: .video).first, let tone = try await voice.loadTracks(withMediaType: .audio).first else { throw AppError("映像がありません") }
        let (turn, kinds) = try await track.load(.preferredTransform, .formatDescriptions)
        let r1 = try AVAssetReader(asset: asset), r2 = try AVAssetReader(asset: voice)
        let o1 = AVAssetReaderTrackOutput(track: track, outputSettings: nil), o2 = AVAssetReaderTrackOutput(track: tone, outputSettings: pcm)
        o1.alwaysCopiesSampleData = false; o2.alwaysCopiesSampleData = false
        r1.add(o1); r2.add(o2)
        guard r1.startReading(), r2.startReading() else { throw r1.error ?? r2.error ?? AppError("動画を読めません") }
        defer { r1.cancelReading(); r2.cancelReading() }
        try? FileManager.default.removeItem(at: url)
        let w = try AVAssetWriter(outputURL: url, fileType: .mov)
        let v = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: kinds.first), a = AVAssetWriterInput(mediaType: .audio, outputSettings: pcm)
        v.transform = turn; v.expectsMediaDataInRealTime = false; a.expectsMediaDataInRealTime = false
        guard w.canAdd(v), w.canAdd(a) else { throw AppError("この動画の形式には入れられません") }
        w.add(v); w.add(a)
        guard w.startWriting() else { throw w.error ?? AppError("ファイルを書けません") }
        w.startSession(atSourceTime: .zero)
        func feed(_ o: AVAssetReaderTrackOutput, _ r: AVAssetReader, _ i: AVAssetWriterInput) -> () throws -> Bool {
            {
                guard let s = o.copyNextSampleBuffer() else { if r.status == .failed { throw r.error ?? AppError("動画を読めません") }; return false }
                if CMSampleBufferGetNumSamples(s) == 0 { return true }
                if !i.append(s) { throw w.error ?? AppError("動画を書けません") }
                return true
            }
        }
        do {
            try await pump(w, [(v, feed(o1, r1, v)), (a, feed(o2, r2, a))], keep)
            w.endSession(atSourceTime: time(seconds)); await w.finishWriting()
            guard w.status == .completed else { throw w.error ?? AppError("ファイルを書けません") }
        } catch { if w.status == .writing { w.cancelWriting() }; try? FileManager.default.removeItem(at: url); throw error }
    }
}

/// 素材作りの道具に渡すもの。元の動画・音声か、切り出した素材
struct Material: Identifiable {
    var media: Media
    var clip: Clip?
    var lines = false           // 五十音ではなく、セリフごとに分ける
    var id: UUID { clip?.id ?? media.id }
    var name: String { clip?.name ?? media.name }
}

extension Editor {
    /// 音の入ったファイルと、その映像があるファイル
    private func files(_ c: Clip) -> (sound: Media, film: Media?)? {
        guard let m = project.media.first(where: { $0.id == c.media }) ?? loose.first(where: { $0.id == c.media }) else { return nil }
        return (m, m.hasVideo ? m : project.media.first { $0.id == m.origin && $0.hasVideo })
    }
    /// 素材を、使う範囲だけの新しいファイルにする。元の動画や音声とのつながりは残さない。すでに独立しているものはそのまま返す
    func stand(_ list: [Clip], step: @escaping @Sendable (Double) -> Bool = { _ in true }) async throws -> (clips: [Clip], media: [Media]) {
        var out: [Clip] = [], new: [Media] = [], lost = false, done = 0; let home = dir
        do {
            for c in list {
                guard let f = files(c) else { throw AppError("元のファイルがありません") }
                done += 1
                if f.sound.made, !loose.contains(where: { $0.id == f.sound.id }), c.start < 0.0005, c.end > f.sound.duration - 0.0005 { out.append(c); continue }
                let a = c.start, b = c.end, from = home.appendingPathComponent(f.sound.file), film = f.film.map { home.appendingPathComponent($0.file) }, id = UUID().uuidString, now = Double(done - 1) / Double(list.count)
                let (file, ok) = try await Task.detachedValue { () async throws -> (String, Bool) in
                    if !step(now) { throw CancellationError() }
                    let s = try await MediaIO.decode(from, from: a, to: b)
                    if let film {
                        let name = "made-\(id).mov"
                        do { try await Cutter.movie(film, from: a, to: b, sound: s, out: home.appendingPathComponent(name)) { step(now) }; return (name, true) }
                        catch is CancellationError { throw CancellationError() } catch {}
                    }
                    let name = "made-\(id).wav"; _ = try saveSound(s, home.appendingPathComponent(name)); return (name, film == nil)
                }
                if !ok { lost = true }
                let m = Media(name: c.name, file: file, duration: b - a, hasVideo: file.hasSuffix(".mov"), made: true, clear: file.hasSuffix(".mov") ? f.film?.clear : nil)
                var n = c; n.media = m.id; n.vowel = max(0, c.vowel - a); n.start = 0; n.end = b - a; n.raw = nil
                if var e = c.edit?.fitted(start: a, end: b) { e.start = 0; e.end = b - a; n.edit = e }
                out.append(n); new.append(m)
            }
        } catch { for m in new { try? FileManager.default.removeItem(at: home.appendingPathComponent(m.file)) }; throw error }
        if lost { message = "映像を取り出せない所があったため、音だけの素材にしました" }
        return (out, new)
    }

    /// 声と伴奏に分けた2つのファイルを作る。動画は動画のまま、音だけを入れ替える
    private func parts(_ m: Media, _ film: Media?, name: String, made: Bool, keep: @escaping (Double) -> Bool) async throws -> [Media] {
        let u = dir.appendingPathComponent(m.file), d = dir, f = film.map { dir.appendingPathComponent($0.file) }, sec = m.duration
        let r = try await Task.detachedValue { () async throws -> [(String, Bool)] in
            let n = try await Extract.run(u, d, seconds: sec) { keep($0 * (f == nil ? 1 : 0.8)) }
            var out: [(String, Bool)] = []
            for (k, wav) in [n.voice, n.rest].enumerated() {
                let sound = d.appendingPathComponent(wav), base = (made ? "made-" : "") + UUID().uuidString
                if let f {
                    let to = base + ".mov", at = 0.8 + 0.1 * Double(k)
                    do {
                        try await Cutter.redub(f, sound: sound, seconds: sec, out: d.appendingPathComponent(to)) { keep(at) }
                        try? FileManager.default.removeItem(at: sound); out.append((to, true)); continue
                    } catch is CancellationError {
                        for x in [n.voice, n.rest] + out.map(\.0) { try? FileManager.default.removeItem(at: d.appendingPathComponent(x)) }
                        throw CancellationError()
                    } catch {}
                }
                let to = base + ".wav"; try FileManager.default.moveItem(at: sound, to: d.appendingPathComponent(to)); out.append((to, false))
            }
            return out
        }
        if film != nil, r.contains(where: { !$0.1 }) { message = "動画の形式の都合で、音だけのファイルとして保存しました。切り出すと、元の映像は付きます" }
        return zip(["vocal_", "inst_"], r).map { t, x in Media(name: t + name, file: x.0, duration: sec, hasVideo: x.1, made: made, clear: x.1 ? film?.clear : nil, origin: x.1 ? nil : film?.id) }
    }
    /// 元の動画・音声を声と伴奏に分け、一覧に加える
    func extract(_ m: Media, keep: @escaping (Double) -> Bool) async throws -> [Media] {
        let film = m.hasVideo ? m : project.media.first { $0.id == m.origin && $0.hasVideo }
        let list = try await parts(m, film, name: m.name, made: m.made, keep: keep)
        // 素材から作ったものは、使うまで一覧に入れない
        if m.made { loose += list } else { edit { $0.media += list } }
        return list
    }
    /// 切り出した素材を声と伴奏に分け、同じフォルダに新しい素材として加える
    func extract(clip c: Clip, keep: @escaping (Double) -> Bool) async throws -> [Clip] {
        let s = try await stand([c]); guard let base = s.clips.first, let m = s.media.first ?? project.media.first(where: { $0.id == base.media }) else { return [] }
        defer { for x in s.media { try? FileManager.default.removeItem(at: dir.appendingPathComponent(x.file)) } }
        let list = try await parts(m, m.hasVideo ? m : nil, name: c.name, made: true, keep: keep)
        let new = list.map { (x: Media) -> Clip in var n = base; n.id = UUID(); n.name = x.name; n.media = x.id; n.edit = nil; n.raw = nil; n.vocal = nil; return n }
        edit { p in p.media += list; let at = p.clips.firstIndex { $0.id == c.id }.map { $0 + 1 } ?? p.clips.count; p.clips.insert(contentsOf: new, at: at) }
        return new
    }
}
