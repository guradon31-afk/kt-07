import AVFoundation
import UIKit

/// 音声スレッドと画面側で共有する値。確保は最初の1回だけ
private final class Shared {
    static let maxTracks = 64
    let gains = UnsafeMutablePointer<Float>.allocate(capacity: maxTracks * 2)
    let meters = UnsafeMutablePointer<Float>.allocate(capacity: maxTracks + 1)
    let position = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let loop = UnsafeMutablePointer<Int>.allocate(capacity: 2)     // 始まりと終わり。終わりが0なら繰り返さない
    /// 最後に作った音が、いつ、どこから鳴るか（0:時刻 1:その音の位置）。時刻が0ならまだ作っていない
    let stamp = UnsafeMutablePointer<Double>.allocate(capacity: 2)
    let laps = UnsafeMutablePointer<Int>.allocate(capacity: 1)      // 鳴らし始めてから折り返した回数
    let limiter = Limiter()
    let bus = MasterBus()
    static let kept = 16_384
    let tail = UnsafeMutablePointer<Float>.allocate(capacity: kept)      // 最後に鳴らした音（成分の表示用）
    let spot = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let master = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    var stems: [Bank] = []                 // エンジン停止中だけ差し替える
    init() {
        gains.initialize(repeating: 0, count: Self.maxTracks * 2)
        meters.initialize(repeating: 0, count: Self.maxTracks + 1)
        position.initialize(to: 0); stamp.initialize(repeating: 0, count: 2); laps.initialize(to: 0)
        master.initialize(to: 1)
        tail.initialize(repeating: 0, count: Self.kept); spot.initialize(to: 0)
        loop.initialize(repeating: 0, count: 2)
    }
    deinit { gains.deallocate(); meters.deallocate(); position.deallocate(); stamp.deallocate(); laps.deallocate(); loop.deallocate(); master.deallocate(); tail.deallocate(); spot.deallocate() }

    func render(_ frames: Int, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>) {
        var done = 0
        while done < frames {
            var n = frames - done
            let from = loop[0], to = loop[1], at = position.pointee
            let looping = to - from >= 480 && at < to
            if looping { n = min(n, to - at) }
            part(n, l + done, r + done)
            done += n
            if looping, position.pointee >= to { position.pointee = from; laps.pointee += 1 }
        }
    }

    private func part(_ frames: Int, _ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>) {
        for i in 0..<frames { l[i] = 0; r[i] = 0 }
        let at = position.pointee
        for t in 0..<min(stems.count, Self.maxTracks) {
            let gl = gains[t * 2], gr = gains[t * 2 + 1]
            let peak = gl > 0 || gr > 0 ? stems[t].mix(l, r, at: at, frames: frames, gl, gr) : 0
            meters[t] = max(peak * max(gl, gr), meters[t] * 0.85)
        }
        var top: Float = 0
        let m = master.pointee
        bus.process(l, r, frames)
        for i in 0..<frames { l[i] *= m; r[i] *= m; limiter.process(&l[i], &r[i]); top = max(top, abs(l[i]), abs(r[i])) }
        meters[Self.maxTracks] = max(top, meters[Self.maxTracks] * 0.85)
        let w = spot.pointee
        for i in 0..<frames { tail[(w + i) % Self.kept] = (l[i] + r[i]) * 0.5 }
        spot.pointee = (w + frames) % Self.kept
        position.pointee = at + frames
    }
}

final class Player {
    private let engine = AVAudioEngine()
    private let shared = Shared()
    private let audition = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
    private var source: AVAudioSourceNode!
    private let gate = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    private let reader = DispatchQueue(label: "reader", qos: .userInitiated)
    private(set) var playing = false
    private var away: NSObjectProtocol?
    deinit { if let away { NotificationCenter.default.removeObserver(away) } }

    init() {
        gate.initialize(to: false)
        let shared = shared, gate = gate
        source = AVAudioSourceNode(format: format) { silence, when, frames, list in
            let b = UnsafeMutableAudioBufferListPointer(list)
            guard b.count >= 2, let l = b[0].mData?.assumingMemoryBound(to: Float.self),
                  let r = b[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            if gate.pointee {
                let t = when.pointee
                shared.stamp[1] = Double(shared.position.pointee)
                shared.stamp[0] = AVAudioTime.seconds(forHostTime: t.mFlags.contains(.hostTimeValid) && t.mHostTime > 0 ? t.mHostTime : mach_absolute_time())
                shared.render(Int(frames), l, r)
            }
            else {
                for i in 0..<Int(frames) { l[i] = 0; r[i] = 0 }
                silence.pointee = true
            }
            return noErr
        }
        // 鳴らしていないのに裏で動き続けないように、裏へ回ったら止める。次に鳴らすときに動き出す
        away = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.playing else { return }
            self.audition.stop(); self.engine.stop()
        }
        engine.attach(source); engine.attach(audition)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.connect(audition, to: engine.mainMixerNode, format: format)
    }

    private func start() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playback)
        try s.setActive(true)
        if !engine.isRunning { try engine.start() }
    }
    private var began = 0.0          // 鳴らし始めた位置（秒）
    private var late = Double(Limiter.look) / sampleRate   // 仕上げの効果で遅れる分
    private var route = (at: Date.distantPast, sec: 0.0)
    /// 作った音が、実際に耳に届くまでの遅れ。Bluetoothのイヤホンでは0.2秒前後になる
    var delay: Double {
        if Date().timeIntervalSince(route.at) > 1 { route = (Date(), min(1, max(0, AVAudioSession.sharedInstance().outputLatency))) }
        return route.sec
    }
    /// 今、耳に聞こえている位置
    var seconds: Double {
        get {
            let made = Double(shared.position.pointee) / sampleRate
            guard playing else { return made }
            guard shared.stamp[0] > 0 else { return began }
            var t = shared.stamp[1] / sampleRate + AVAudioTime.seconds(forHostTime: mach_absolute_time()) - shared.stamp[0] - delay - late
            let a = Double(shared.loop[0]) / sampleRate, b = Double(shared.loop[1]) / sampleRate
            if b - a >= 0.01, shared.laps.pointee > 0 {
                // 折り返した直後は、まだ終わりの部分が聞こえている
                if t < a { t = max(a, t + (b - a)) } else if t > b { t = a + (t - a).truncatingRemainder(dividingBy: b - a) }
                return t
            }
            return max(shared.laps.pointee > 0 ? 0 : began, min(made, t))
        }
        set {
            let t = max(0, newValue)
            shared.stamp[0] = 0; shared.laps.pointee = 0; began = t
            shared.position.pointee = Int(t * sampleRate)
        }
    }
    func setLoop(_ r: ClosedRange<Double>?) {
        shared.loop[1] = 0
        guard let r else { return }
        shared.loop[0] = max(0, Int(r.lowerBound * sampleRate)); shared.loop[1] = Int(r.upperBound * sampleRate)
    }
    var running: Bool { engine.isRunning }
    func meter(_ i: Int) -> Float { i < Shared.maxTracks ? shared.meters[i] : 0 }
    var masterMeter: Float { shared.meters[Shared.maxTracks] }

    func play() throws { began = Double(shared.position.pointee) / sampleRate; shared.stamp[0] = 0; shared.laps.pointee = 0; shared.limiter.reset(); shared.bus.reset(); gate.pointee = true; playing = true
        do { try start() } catch { stop(); throw error } }
    func stop() {
        // 聞こえていた所で止める。作りかけの先の位置へ飛ばない
        let here = seconds
        gate.pointee = false; if playing { playing = false; seconds = here }
        for i in 0...Shared.maxTracks { shared.meters[i] = 0 }
    }
    func load(_ stems: [Bank]) {
        let resume = playing, here = seconds
        engine.stop()                       // 止めてから差し替える
        shared.stems = stems
        if resume { seconds = here; try? play() }
    }
    /// 2秒先までを裏で読み込んでおき、再生中の読み込み待ちを防ぐ
    func prefetch() {
        let banks = shared.stems, at = shared.position.pointee, from = shared.loop[0], loops = shared.loop[1] > 0
        reader.async {
            for b in banks {
                b.prefetch(at, Int(sampleRate * 2))
                if loops { b.prefetch(from, Int(sampleRate)) }
            }
        }
    }
    /// マスターから出た最後のn個
    func heard(_ n: Int) -> [Float] { let w = shared.spot.pointee, K = Shared.kept; return (0..<n).map { (i: Int) -> Float in shared.tail[(w + K * 2 - n + i) % K] } }
    /// 指で動かしている間の値を、保存を待たずに鳴らす
    func setEQ(_ e: EQ) { shared.bus.eq.set(e) }
    func setGains(_ g: [(Float, Float)], master: Float, fx: MasterFX) {
        shared.master.pointee = master; shared.bus.set(fx)
        late = Double(Limiter.look + fx.latency) / sampleRate
        for (i, v) in g.prefix(Shared.maxTracks).enumerated() { shared.gains[i * 2] = v.0; shared.gains[i * 2 + 1] = v.1 }
    }
    func stopPreview() { audition.stop() }
    /// 試し聞きを始めてからの秒数。鳴っていなければ nil
    var previewed: Double? {
        guard audition.isPlaying, let n = audition.lastRenderTime, let t = audition.playerTime(forNodeTime: n) else { return nil }
        let gone = n.isHostTimeValid ? AVAudioTime.seconds(forHostTime: mach_absolute_time()) - AVAudioTime.seconds(forHostTime: n.hostTime) : 0
        return max(0, Double(t.sampleTime) / t.sampleRate + max(-0.2, min(0.2, gone)) - delay)
    }
    func preview(_ x: [Float], loop: Bool = false) throws {
        guard !x.isEmpty, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(x.count)) else { return }
        b.frameLength = b.frameCapacity
        for c in 0..<2 { for i in x.indices { b.floatChannelData![c][i] = max(-1, min(1, x[i])) } }
        try start()
        audition.stop()
        audition.scheduleBuffer(b, at: nil, options: loop ? .loops : [])
        audition.play()
    }
}
