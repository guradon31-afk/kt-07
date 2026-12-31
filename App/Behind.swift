import SwiftUI
import AVFoundation
import BackgroundTasks
import UserNotifications

/// 裏でのCPUの使い方を測り、使いすぎないように休ませる。iOSは、裏で使い続けるアプリを止める
final class Pace: @unchecked Sendable {
    static let shared = Pace()
    private let lock = NSLock(), share = 0.7                 // CPU1つ分に対する割合
    private var wall = 0.0, cpu = 0.0, since = 0.0, first = 0.0

    private static func used() -> Double {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
    /// 裏へ回った
    func left() { let t = ProcessInfo.processInfo.systemUptime, c = Self.used(); lock.withLock { wall = t; cpu = c; since = t; first = c } }
    /// 計算の区切りごとに呼ぶ。使った分に見合うだけ休む
    func rest() {
        guard !Front.active else { return }
        let t = ProcessInfo.processInfo.systemUptime, c = Self.used()
        let nap: Double = lock.withLock {
            let owed = (c - cpu) / share - (t - wall)
            // 休んだ分をため込んで、あとで一気に使わないようにする
            if owed <= 0 || t - wall > 20 { wall = t; cpu = c }
            return owed
        }
        if nap > 0.002 { Thread.sleep(forTimeInterval: min(3, nap)) }
    }
    /// 裏で動いていた秒数と、CPUの平均
    var record: (seconds: Double, load: Double) {
        let t = ProcessInfo.processInfo.systemUptime, c = Self.used()
        return lock.withLock { (t - since, since > 0 && t > since ? (c - first) / (t - since) : 0) }
    }
}

/// 音の出ない再生を続けて、アプリを裏でも動かしておく。使うかどうかは設定で選ぶ
@MainActor
final class Quiet {
    static let shared = Quiet()
    static var wanted: Bool { UserDefaults.standard.bool(forKey: "behind.quiet") }
    private let engine = AVAudioEngine()
    private var users = 0, ready = false

    func start() {
        users += 1; run()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { @Sendable _, _ in }
    }
    func stop() { users = max(0, users - 1); if users == 0 { engine.stop() } }
    /// 電話などで止められたあと、もう一度動かす
    func run() {
        guard users > 0 else { return }
        if !ready {
            ready = true
            let f = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
            let s = AVAudioSourceNode(format: f) { @Sendable silence, _, _, list in
                for b in UnsafeMutableAudioBufferListPointer(list) { if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) } }
                silence.pointee = false
                return noErr
            }
            engine.attach(s); engine.connect(s, to: engine.mainMixerNode, format: f)
            for n in [AVAudioSession.interruptionNotification, AVAudioSession.mediaServicesWereResetNotification, .AVAudioEngineConfigurationChange] {
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { @Sendable _ in
                    Task { @MainActor in try? await Task.sleep(for: .milliseconds(300)); Quiet.shared.run() }
                }
            }
        }
        if engine.isRunning { return }
        let s = AVAudioSession.sharedInstance()
        // ほかのアプリの音楽は止めない
        if s.category != .playback { try? s.setCategory(.playback, options: .mixWithOthers) }
        try? s.setActive(true); try? engine.start()
    }
    static func tell(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent(); c.title = title; c.body = body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

struct QuietToggle: View {
    @AppStorage("behind.quiet") private var quiet = false
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("裏で止まりにくくする", isOn: $quiet)
            Text(quiet ? "作業の間だけ、音の出ない再生を続けます。電池を多めに使います。終わったら通知します" : "オフのときは、iOSの判断で途中で止められることがあります").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// アプリを離れても計算を続けるための届け出。進み具合はロック画面などに表示される（iOS 26以降）
@MainActor
final class Behind {
    static var available: Bool { if #available(iOS 26, *) { return true } else { return Quiet.wanted } }
    private var task: BGTask?
    private var ended: Bool?
    private var share = 0.0, line = "準備しています", units: Int64 = 1
    private let title: String, quiet = Quiet.wanted
    private var beat: Timer?
    private let over = Over()
    /// 止められたことを、どのスレッドからでもすぐ伝える印。止められた後のタスクには触らない
    private final class Over: @unchecked Sendable { private let lock = NSLock(); private var on = false; func set() { lock.withLock { on = true } }; var isSet: Bool { lock.withLock { on } } }
    /// 使用者か端末の都合で、裏での続行が止められたとき
    private let halted: () -> Void

    init(_ title: String, halted: @escaping () -> Void) {
        self.title = title; self.halted = halted
        Diary.shared.working(title); Diary.shared.note("\(title)を開始" + (quiet ? "（無音再生あり）" : ""))
        if quiet { Quiet.shared.start(); return }
        guard #available(iOS 26, *), let base = Bundle.main.bundleIdentifier else { return }
        let id = "\(base).work.\(UUID().uuidString)"
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.ended == nil else { t.setTaskCompleted(success: self?.ended ?? true); return }
                self.task = t
                let over = self.over
                t.expirationHandler = { @Sendable [weak self] in over.set(); Task { @MainActor in self?.expire() } }
                (t as? BGContinuedProcessingTask)?.progress.totalUnitCount = 1_000_000
                self.show()
                // 曲の読み込みなど、割合が進まない作業の間も、動いていることを伝え続ける。30秒ほど知らせがないと止められる
                self.beat = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.show() } }
            }
        }
        // 届け出が通らなくても、アプリを開いている間の計算はそのまま進む
        if ok { try? BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: line)) }
    }
    /// 止められた原因を調べるための記録
    static func report(_ done: Double) -> String {
        let heat = ["通常", "少し熱い", "熱い", "とても熱い"][min(3, ProcessInfo.processInfo.thermalState.rawValue)], r = Pace.shared.record
        let how = Front.active ? "" : "裏で\(Int(r.seconds))秒動作・CPU平均\(Int(r.load * 100))%・"
        return "裏での処理をiOSに止められました（進み\(Int(done * 100))%・\(how)温度:\(heat)・空きメモリ\(MediaIO.freeMemory)MB\(ProcessInfo.processInfo.isLowPowerModeEnabled ? "・低電力モード" : "")）"
    }
    func update(_ v: Double, _ s: String) { share = max(share, min(1, v)); line = s; show() }
    func finish(_ ok: Bool, _ s: String) {
        guard ended == nil else { Diary.shared.working(nil); return }
        ended = ok; line = s
        Diary.shared.working(nil); Diary.shared.note("\(title)が終了: \(s)")
        if quiet { Quiet.shared.stop(); if !Front.active { Quiet.tell(title, s) }; return }
        beat?.invalidate(); beat = nil
        if ok { units = 1_000_000 }
        show(); task?.setTaskCompleted(success: ok); task = nil
    }
    private func show() {
        guard #available(iOS 26, *), !over.isSet, let t = task as? BGContinuedProcessingTask else { return }
        // 同じ値を伝えても「進んでいない」と見なされるので、必ず少しは増やす
        if units < 1_000_000 { units = min(999_999, max(units + 1, Int64(share * 990_000))) }
        t.progress.completedUnitCount = units
        if t.subtitle != line { t.updateTitle(title, subtitle: line) }
    }
    private func expire() {
        guard ended == nil else { return }
        ended = false; beat?.invalidate(); beat = nil
        Diary.shared.note(Behind.report(share))
        halted(); task?.setTaskCompleted(success: false); task = nil
    }
}
