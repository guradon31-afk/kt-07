import AVFoundation
import UIKit

/// アプリが前に出ているか。動画の読み込みは、裏に回ると止められることがある
enum Front {
    private static let lock = NSLock()
    private static var on = true
    static var active: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
}

/// 元の動画から必要なコマを取り出し、使う大きさに縮めて覚えておく
final class Reel: @unchecked Sendable {
    private static let span = 0.5               // まとめて読む長さ（秒）
    private struct Key: Hashable { var media: UUID; var level: Int; var part: Int }
    private struct Part { var frames: [(at: Double, picture: Still)]; var bytes: Int; var used: Int }

    /// 動画1本の読み取り役。続きを読むときは開き直さない
    private final class Tape {
        let asset: AVURLAsset, track: AVAssetTrack, w: Int, h: Int, turn: Int
        var clear = false           // 透明な所がある
        let gate = NSLock()
        var light = false
        var reader: AVAssetReader?, output: AVAssetReaderTrackOutput?, spare: CMSampleBuffer?, next = -1, used = 0
        init(_ a: AVURLAsset, _ t: AVAssetTrack, _ size: CGSize, _ m: CGAffineTransform) {
            asset = a; track = t; w = Int(size.width); h = Int(size.height)
            turn = (Int((atan2(m.b, m.a) * 2 / .pi).rounded()) + 4) % 4
        }
        func close() { reader?.cancelReading(); reader = nil; output = nil; spare = nil; next = -1 }
    }

    private let lock = NSLock()
    private var parts: [Key: Part] = [:]
    private var loading: Set<Key> = []
    private var tapes: [UUID: Tape] = [:]
    private var clock = 0, total = 0
    private var trouble: Error?
    private var stills: [Drawing.Key: (still: Still, used: Int)] = [:]
    private var files: [UUID: URL] = [:]
    private var meshes: [UUID: (mesh: Mesh?, used: Int)] = [:]
    private var poses: [UUID: (stand: Stand, still: Still)] = [:]      // 置いたものごとの、最後に描いた絵
    private let limit: Int, fps: Double
    private let loader = DispatchQueue(label: "reel", qos: .userInitiated, attributes: .concurrent)
    /// falseになったら待つのをやめる
    var alive: () -> Bool = { true }

    init(limitMB: Int, fps: Int) { limit = limitMB * 1_048_576; self.fps = Double(fps) }

    /// proxy: 軽い映像があればそれを使う。あとからできたときは差し替える
    func open(_ media: [Media], in dir: URL, proxy: Bool = false) async {
        lock.withLock { for m in media where m.still { files[m.id] = dir.appendingPathComponent(m.file) } }
        for m in media where m.hasVideo {
            let light = proxy && Proxy.ready(m.id, dir)
            if lock.withLock({ tapes[m.id].map { $0.light || !light } ?? false }) { continue }
            let a = AVURLAsset(url: light ? Proxy.url(m.id, dir) : dir.appendingPathComponent(m.file))
            guard let t = try? await a.loadTracks(withMediaType: .video).first, let (size, turn) = try? await t.load(.naturalSize, .preferredTransform) else { continue }
            let tape = Tape(a, t, size, turn); tape.light = light; tape.clear = m.clear == true && !light
            lock.withLock {
                tapes[m.id] = tape
                for (k, v) in parts where k.media == m.id { total -= v.bytes; parts[k] = nil }
            }
        }
    }
    var error: Error? { lock.withLock { trouble } }
    func purge() { lock.withLock { parts = [:]; stills = [:]; meshes = [:]; poses = [:]; total = 0 } }

    /// 回転を直した後の元の大きさ
    func size(_ id: UUID) -> (Double, Double)? {
        guard let t = lock.withLock({ tapes[id] }) else { return nil }
        return t.turn % 2 == 0 ? (Double(t.w), Double(t.h)) : (Double(t.h), Double(t.w))
    }
    private func key(_ l: Layer, _ cw: Double, _ ch: Double) -> Key? {
        guard let (w, h) = size(l.media) else { return nil }
        var level = 0
        while level < 4, l.zoomFactor(w, h, cw, ch) * Double(2 << level) <= 1.01 { level += 1 }
        return Key(media: l.media, level: level, part: max(0, Int(l.time / Self.span)))
    }

    /// wait がfalseなら、まだ読めていないときはnilを返して裏で読み始める
    func frame(_ l: Layer, _ cw: Double, _ ch: Double, wait: Bool) -> (Still, Double, Double)? {
        if let s = l.stand { return model(l, s, cw, ch) }
        if let o = l.object, let t = l.clock { return wave(o, l, t, cw, ch) }
        if let o = l.object { return drawing(o, l, cw, ch) }
        guard var k = key(l, cw, ch), let (w, h) = size(l.media) else { return nil }
        for _ in 0..<4 {
            if !has(k) { if wait { load(k) } else { request(k); return nil } }
            let p: Still? = lock.withLock {
                guard var q = parts[k] else { return nil }
                clock += 1; q.used = clock; parts[k] = q
                return (q.frames.last { $0.at <= l.time + 0.002 } ?? q.frames.first)?.picture
            }
            if let p { return (p, w, h) }
            if k.part == 0 { return nil }
            k.part -= 1                      // 動画の終わりを過ぎたら、最後のコマまで戻る
        }
        return nil
    }
    /// 波形のもとになる音
    private var room: Hall?
    var hall: Hall? { get { lock.withLock { room } } set { lock.withLock { room = newValue } } }
    /// 音に合わせて動く波形。コマごとに描く
    private func wave(_ o: VisualObject, _ l: Layer, _ t: Double, _ cw: Double, _ ch: Double) -> (Still, Double, Double)? {
        guard let hall, l.opacity > 0.001, o.video.w > 0, o.video.h > 0 else { return nil }
        let s = o.scope ?? Scope(), u = 1080 / Swift.max(1, Swift.min(cw, ch)), big = Swift.max(1, l.scale * Swift.max(1, l.wide) * Swift.max(1, l.gain)), k = Swift.min(2, pow(2, (log2(big) - 0.07).rounded(.up)))
        let w = Swift.min(4096, Int((o.video.w * cw * Swift.max(1, k)).rounded(.up))), h = Swift.min(4096, Int((o.video.h * ch * Swift.max(1, k)).rounded(.up)))
        let p = s.paint(w, h, wide: o.video.w * cw * u, tall: o.video.h * ch * u, color: o.color) { off, long in hall.hear(s, l.media, clock: t, age: l.lived, off, long) }
        return (p, Double(p.w), Double(p.h))
    }
    /// 3Dモデル。画面と同じ大きさの、透明な所のある絵にする
    private func model(_ l: Layer, _ s: Stand, _ cw: Double, _ ch: Double) -> (Still, Double, Double)? {
        guard l.opacity > 0.001 else { return nil }
        let w = Swift.max(2, Int(cw)) & ~1, h = Swift.max(2, Int(ch)) & ~1
        if let p = lock.withLock({ poses[l.track] }), p.stand == s, p.still.w == w, p.still.h == h { return (p.still, Double(w), Double(h)) }
        var mesh: Mesh?
        if let m = lock.withLock({ () -> (mesh: Mesh?, used: Int)? in clock += 1; meshes[l.media]?.used = clock; return meshes[l.media] }) { mesh = m.mesh } else {
            guard let u = lock.withLock({ files[l.media] }) else { return nil }
            mesh = Sculpt.open(u)
            lock.withLock {
                clock += 1; meshes[l.media] = (mesh, clock)
                while meshes.count > 1, meshes.values.reduce(0, { $0 + ($1.mesh?.size ?? 0) }) > limit, let old = meshes.filter({ $0.key != l.media }).min(by: { $0.value.used < $1.value.used }) { meshes[old.key] = nil }
            }
        }
        guard let still = mesh?.draw(s, w, h) else { return nil }
        lock.withLock { if poses.count > 6 { poses = [:] }; poses[l.track] = (s, still) }
        return (still, Double(w), Double(h))
    }
    /// 画像・文字・図形。一度作ったものは使い回す
    private func drawing(_ o: VisualObject, _ l: Layer, _ cw: Double, _ ch: Double) -> (Still, Double, Double)? {
        let k = Drawing.Key(o, l, cw, ch)
        if let s: Still = lock.withLock({ clock += 1; stills[k]?.used = clock; return stills[k]?.still }) { return (s, Double(s.w), Double(s.h)) }
        guard let s = Drawing.make(k, file: lock.withLock { files[l.media] }) else { return nil }
        lock.withLock {
            clock += 1; stills[k] = (s, clock)
            while stills.count > 1, stills.values.reduce(0, { $0 + $1.still.size }) > limit / 3, let old = stills.filter({ $0.key != k }).min(by: { $0.value.used < $1.value.used }) { stills[old.key] = nil }
        }
        return (s, Double(s.w), Double(s.h))
    }
    func prepare(_ l: Layer, _ cw: Double, _ ch: Double) { if l.object != nil { return }; if let k = key(l, cw, ch), !has(k) { request(k) } }
    private func has(_ k: Key) -> Bool { lock.withLock { parts[k] != nil } }
    private func request(_ k: Key) {
        guard lock.withLock({ loading.count < 3 && loading.insert(k).inserted }) else { return }
        loader.async { [weak self] in guard let self else { return }; self.load(k); _ = self.lock.withLock { self.loading.remove(k) } }
    }

    private func load(_ k: Key) {
        guard let t = lock.withLock({ tapes[k.media] }) else { return }
        t.gate.lock(); defer { t.gate.unlock() }
        if has(k) { return }
        var frames: [(at: Double, picture: Still)] = []
        while alive() {
            do { frames = try read(t, k); break }
            catch {
                t.close()
                let e = error as NSError
                // 裏に回って止められたときは、前に戻るまで待ってやり直す
                if e.code == AVError.Code.operationInterrupted.rawValue || !Front.active {
                    repeat { Thread.sleep(forTimeInterval: 0.3) } while !Front.active && alive()
                    continue
                }
                lock.withLock { trouble = error }
                break
            }
        }
        let bytes = frames.reduce(0) { $0 + $1.picture.size }
        lock.withLock {
            guard tapes[k.media] === t else { return }
            clock += 1; parts[k] = Part(frames: frames, bytes: bytes, used: clock); total += bytes
            while total > limit, parts.count > 1, let old = parts.filter({ $0.key != k }).min(by: { $0.value.used < $1.value.used }) { total -= old.value.bytes; parts[old.key] = nil }
        }
    }

    private func read(_ t: Tape, _ k: Key) throws -> [(at: Double, picture: Still)] {
        let from = Double(k.part) * Self.span, to = from + Self.span
        if t.next != k.part || t.reader == nil {
            t.close(); trim(except: t)
            let r = try AVAssetReader(asset: t.asset)
            let o = AVAssetReaderTrackOutput(track: t.track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: t.clear ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            o.alwaysCopiesSampleData = false
            r.add(o); r.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 60_000), duration: .positiveInfinity)
            guard r.startReading() else { throw r.error ?? AppError("動画を読めません") }
            t.reader = r; t.output = o
        }
        lock.withLock { clock += 1; t.used = clock }
        var out: [(at: Double, picture: Still)] = []
        while true {
            let done: Bool = try autoreleasepool {
                let b: CMSampleBuffer
                if let s = t.spare { b = s; t.spare = nil }
                else if let s = t.output?.copyNextSampleBuffer() { b = s }
                else {
                    if t.reader?.status == .failed { throw t.reader?.error ?? AppError("動画を読めません") }
                    return true
                }
                let at = CMSampleBufferGetPresentationTimeStamp(b).seconds
                if at >= to - 1e-6 { t.spare = b; return true }
                // 書き出しより細かいコマは間引く
                if let l = out.last, at - l.at < 0.7 / fps { return false }
                guard let img = CMSampleBufferGetImageBuffer(b) else { return false }
                CVPixelBufferLockBaseAddress(img, .readOnly); defer { CVPixelBufferUnlockBaseAddress(img, .readOnly) }
                if t.clear {
                    guard let b = CVPixelBufferGetBaseAddress(img)?.assumingMemoryBound(to: UInt8.self) else { return false }
                    let w = Int32(CVPixelBufferGetWidth(img)), h = Int32(CVPixelBufferGetHeight(img)); var a: Int32 = 0, c: Int32 = 0
                    kp_size(w, h, Int32(k.level), Int32(t.turn), &a, &c)
                    let p = Still(Int(a), Int(c), alpha: true), mode = CVBufferCopyAttachment(img, kCVImageBufferAlphaChannelModeKey, nil) as? String
                    kp_import4(b, Int32(CVPixelBufferGetBytesPerRow(img)), w, h, Int32(k.level), Int32(t.turn), mode == (kCVImageBufferAlphaChannelMode_StraightAlpha as String) ? 1 : 0, p.image)
                    out.append((at, p)); return false
                }
                guard let y = CVPixelBufferGetBaseAddressOfPlane(img, 0)?.assumingMemoryBound(to: UInt8.self), let uv = CVPixelBufferGetBaseAddressOfPlane(img, 1)?.assumingMemoryBound(to: UInt8.self) else { return false }
                let w = Int32(CVPixelBufferGetWidth(img)), h = Int32(CVPixelBufferGetHeight(img)); var a: Int32 = 0, c: Int32 = 0
                kp_size(w, h, Int32(k.level), Int32(t.turn), &a, &c)
                let p = Still(Int(a), Int(c))
                kp_import(y, Int32(CVPixelBufferGetBytesPerRowOfPlane(img, 0)), uv, Int32(CVPixelBufferGetBytesPerRowOfPlane(img, 1)), w, h, Int32(k.level), Int32(t.turn), p.image)
                out.append((at, p))
                return false
            }
            if done { break }
        }
        t.next = k.part + 1
        if t.spare == nil { t.close() }
        return out
    }
    /// 同時に開いておく動画の数を抑える
    private func trim(except t: Tape) {
        let open = lock.withLock { tapes.values.filter { $0 !== t && $0.reader != nil }.sorted { $0.used < $1.used } }
        for o in open.dropLast(3) where o.gate.try() { o.close(); o.gate.unlock() }
    }
}
