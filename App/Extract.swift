import SwiftUI
import AVFoundation
import AudioToolbox

/// iPhoneに入っている音声分離を使って、声と伴奏に分ける
enum Extract {
    static let part = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    static var available: Bool { var d = part; return AudioComponentFindNext(nil, &d) != nil }

    /// 声と伴奏のWAVを dir に作り、ファイル名を返す
    static func run(_ url: URL, _ dir: URL, seconds: Double, keep: @escaping (Double) -> Bool) async throws -> (voice: String, rest: String) {
        guard available else { throw AppError("このiPhoneでは音声分離を使えません") }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("extract-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: source) }
        // 動画からでも読めるように、いったん音だけのファイルにする
        let frames = max(1, Int(seconds * sampleRate)), w = try WavWriter(source, frames: frames)
        var written = 0, failed: Error?
        func quiet(_ n: Int) throws { let z = [Float](repeating: 0, count: 4096); var k = n; while k > 0 { let c = min(k, 4096); try z.withUnsafeBufferPointer { try w.add($0.baseAddress!, $0.baseAddress!, c) }; k -= c }; written += max(0, n) }
        try await MediaIO.read(url, from: 0, to: seconds) { p, at in
            if failed != nil { return }
            do {
                if at > written { try quiet(min(at, frames) - written) }
                let skip = max(0, written - at), n = min(p.count / 2 - skip, frames - written)
                guard n > 0 else { return }
                var l = [Float](repeating: 0, count: n), r = l
                for i in 0..<n { l[i] = p[(skip + i) * 2]; r[i] = p[(skip + i) * 2 + 1] }
                try w.add(l, r, n); written += n
            } catch { failed = error }
        }
        if let failed { throw failed }
        if written < frames { try quiet(frames - written) }
        try w.close()

        let file = try AVAudioFile(forReading: source), total = Int(file.length), format = file.processingFormat
        let engine = AVAudioEngine(), player = AVAudioPlayerNode(), effect = AVAudioUnitEffect(audioComponentDescription: part)
        engine.attach(player); engine.attach(effect)
        engine.connect(player, to: effect, format: format); engine.connect(effect, to: engine.mainMixerNode, format: format)
        AudioUnitSetParameter(effect.audioUnit, kAUSoundIsolationParam_WetDryMixPercent, kAudioUnitScope_Global, 0, 100, 0)
        // 高音質の種類があれば使い、なければ標準にする
        if AudioUnitSetParameter(effect.audioUnit, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, AudioUnitParameterValue(kAUSoundIsolationSoundType_HighQualityVoice), 0) != noErr {
            AudioUnitSetParameter(effect.audioUnit, kAUSoundIsolationParam_SoundToIsolate, kAudioUnitScope_Global, 0, AudioUnitParameterValue(kAUSoundIsolationSoundType_Voice), 0)
        }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        try engine.start(); await player.scheduleFileNow(file); player.play()
        defer { player.stop(); engine.stop() }
        guard let buf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else { throw AppError("メモリが足りません") }
        let late = max(0, Int((effect.auAudioUnit.latency * sampleRate).rounded())), extra = 9600
        let raw = FileManager.default.temporaryDirectory.appendingPathComponent("raw-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: raw) }
        let out = try WavWriter(raw, frames: total + late + extra)
        var done = 0, stuck = 0
        while done < total + late + extra {
            if !keep(Double(done) / Double(total + late) * 0.9) { throw CancellationError() }
            let st = try engine.renderOffline(AVAudioFrameCount(min(4096, total + late + extra - done)), to: buf)
            guard st == .success, buf.frameLength > 0, let c = buf.floatChannelData else {
                if st == .error { throw AppError("音声分離に失敗しました") }
                stuck += 1; if stuck > 200 { throw AppError("音声分離が進まなくなりました") }
                continue
            }
            try out.add(c[0], c[min(1, Int(buf.format.channelCount) - 1)], Int(buf.frameLength)); done += Int(buf.frameLength); stuck = 0
        }
        try out.close()

        // 遅れを実際の波形から測り、元の音にぴったり重ねる
        let a = try AVAudioFile(forReading: source), b = try AVAudioFile(forReading: raw)
        let shift = try lag(a, b, guess: late)
        let id = UUID().uuidString, names = ("voice-\(id).wav", "rest-\(id).wav")
        let v = try WavWriter(dir.appendingPathComponent(names.0), frames: total), r = try WavWriter(dir.appendingPathComponent(names.1), frames: total)
        guard let x = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: 8192), let y = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: 8192) else { throw AppError("メモリが足りません") }
        a.framePosition = 0; b.framePosition = AVAudioFramePosition(shift)
        var at = 0
        while at < total {
            if !keep(0.9 + 0.1 * Double(at) / Double(total)) { throw CancellationError() }
            let n = min(8192, total - at)
            try a.read(into: x, frameCount: AVAudioFrameCount(n)); try b.read(into: y, frameCount: AVAudioFrameCount(n))
            let m = min(Int(x.frameLength), Int(y.frameLength))
            guard m > 0, let p = x.floatChannelData, let q = y.floatChannelData else { break }
            for c in 0..<2 { for i in 0..<m { p[c][i] -= q[c][i] } }
            try v.add(q[0], q[1], m); try r.add(p[0], p[1], m); at += m
        }
        try v.close(); try r.close()
        return names
    }
    /// 元の音と比べて、何サンプル遅れて出てくるか
    private static func lag(_ a: AVAudioFile, _ b: AVAudioFile, guess: Int) throws -> Int {
        let n = 24_000, reach = 4800, total = Int(a.length)
        guard total > n * 2, let x = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: AVAudioFrameCount(n)), let y = AVAudioPCMBuffer(pcmFormat: b.processingFormat, frameCapacity: AVAudioFrameCount(n + reach)) else { return guess }
        // 声が一番大きい所で比べる
        var at = 0, top: Float = 0
        for k in 0..<12 {
            let s = (total - n) * k / 12; b.framePosition = AVAudioFramePosition(s); try b.read(into: y, frameCount: AVAudioFrameCount(n))
            guard let q = y.floatChannelData else { continue }
            var e: Float = 0; for i in 0..<Int(y.frameLength) { e += q[0][i] * q[0][i] }
            if e > top { top = e; at = s }
        }
        guard top > 0.5 else { return guess }
        a.framePosition = AVAudioFramePosition(at); b.framePosition = AVAudioFramePosition(at)
        try a.read(into: x, frameCount: AVAudioFrameCount(n)); try b.read(into: y, frameCount: AVAudioFrameCount(n + reach))
        guard let p = x.floatChannelData?[0], let q = y.floatChannelData?[0], Int(y.frameLength) == n + reach, Int(x.frameLength) == n else { return guess }
        var best = guess, high: Float = 0, sum: Float = 0
        for d in 0...reach { var s: Float = 0; kv_dot(p, q + d, Int32(n), &s); sum += abs(s); if s > high { high = s; best = d } }
        return high > sum / Float(reach) * 3 ? best : guess
    }
}
private extension AVAudioPlayerNode {
    /// 再生が終わるのを待たずに予約だけする
    func scheduleFileNow(_ f: AVAudioFile) async { scheduleFile(f, at: nil, completionHandler: nil) }
}

struct ExtractSheet: View {
    let editor: Editor
    let from: Material
    @Environment(\.dismiss) private var dismiss
    @State private var done = 0.0
    @State private var working = false
    @State private var made: [Media] = []
    @State private var clips: [Clip] = []
    @State private var error: String?
    @State private var gate = Scribe.Gate()
    @AppStorage("extract.library") private var share = false
    var body: some View {
        NavigationStack {
            Form {
                Section(from.name) {
                    if working { ProgressView(value: done); Button("中止", role: .destructive) { gate.stop() } }
                    else if made.isEmpty && clips.isEmpty {
                        if from.clip != nil { Toggle("できた素材をライブラリにも保存", isOn: $share) }
                        Button("ボーカルと伴奏に分ける", systemImage: "waveform.path.ecg") { run() }.disabled(!Extract.available)
                    } else {
                        ForEach(made) { m in HStack { Label(m.name, systemImage: m.hasVideo ? "film" : "music.note"); Spacer(); HearButton(editor: editor, key: m.id) { editor.hear(m) } } }
                        ForEach(clips) { c in HStack { Label(c.name, systemImage: "checkmark.circle.fill"); Spacer(); HearButton(editor: editor, key: c.id) { editor.hear(c, toggle: true) } } }
                        Text(clips.isEmpty ? "「元の動画・音声」に追加しました。切り出しにも、配置にも使えます" : "「切り出した素材」に追加しました").font(.caption).foregroundStyle(.secondary)
                        if !made.isEmpty { Button("2つとも配置画面に並べる") {
                            let at = editor.project.beat(0)
                            editor.edit { p in for m in made {
                                var k = Take(name: m.name, media: m.id); k.method = .music
                                var t = Track(name: m.name, mode: .items); t.items = [Item(beat: at, length: p.beat(p.seconds(at) + m.duration) - at, takes: [k])]; p.tracks.append(t)
                            } }
                            dismiss()
                        } }
                    }
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                }
                Section { Text("できたものの名前は「vocal_」と「inst_」で始まります。動画は、映像の付いた動画のまま音だけが入れ替わります（その分、容量を使います）。曲によっては、伴奏に声が残ったり、コーラスや楽器の音が声に混ざったりします").font(.caption).foregroundStyle(.secondary) }
            }
            .navigationTitle("ボーカル除去・抽出").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("閉じる") { gate.stop(); editor.hush(); dismiss() } }
        }.interactiveDismissDisabled(working)
    }
    private func run() {
        let g = Scribe.Gate(); gate = g; working = true; error = nil; done = 0
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            defer { working = false; UIApplication.shared.isIdleTimerDisabled = false }
            let keep: (Double) -> Bool = { v in Task { @MainActor in done = v }; return g.pass() }
            do {
                if let c = from.clip {
                    clips = try await editor.extract(clip: c, keep: keep)
                    if share { _ = try Shelf.shared.save(Set(clips.map(\.id)), from: editor) }
                } else { made = try await editor.extract(from.media, keep: keep) }
            } catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}
