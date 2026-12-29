import SwiftUI
import BackgroundTasks

/// アプリを離れても計算を続けるための届け出。進み具合はロック画面などに表示される（iOS 26以降）
@MainActor
final class Behind {
    static var available: Bool { if #available(iOS 26, *) { return true } else { return false } }
    private var task: BGTask?
    private var ended: Bool?
    private var share = 0.0, line = ""
    private let title: String
    /// 使用者か端末の都合で、裏での続行が止められたとき
    private let halted: () -> Void

    init(_ title: String, halted: @escaping () -> Void) {
        self.title = title; self.halted = halted
        guard #available(iOS 26, *), let base = Bundle.main.bundleIdentifier else { return }
        let id = "\(base).work.\(UUID().uuidString)"
        let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.ended == nil else { t.setTaskCompleted(success: self?.ended ?? true); return }
                self.task = t
                t.expirationHandler = { [weak self] in Task { @MainActor in self?.expire() } }
                (t as? BGContinuedProcessingTask)?.progress.totalUnitCount = 1_000_000
                self.show()
            }
        }
        // 届け出が通らなくても、アプリを開いている間の計算はそのまま進む
        if ok { try? BGTaskScheduler.shared.submit(BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "準備しています")) }
    }
    /// 止められた原因を調べるための記録
    static func report(_ done: Double) -> String {
        let heat = ["通常", "少し熱い", "熱い", "とても熱い"][min(3, ProcessInfo.processInfo.thermalState.rawValue)]
        return "裏での処理をiOSに止められました（進み\(Int(done * 100))%・温度:\(heat)・空きメモリ\(MediaIO.freeMemory)MB\(ProcessInfo.processInfo.isLowPowerModeEnabled ? "・低電力モード" : "")）"
    }
    func update(_ v: Double, _ s: String) { share = max(share, min(1, v)); line = s; show() }
    func finish(_ ok: Bool, _ s: String) {
        guard ended == nil else { return }
        ended = ok; line = s; if ok { share = 1 }
        show(); task?.setTaskCompleted(success: ok); task = nil
    }
    private func show() {
        guard #available(iOS 26, *), let t = task as? BGContinuedProcessingTask else { return }
        t.progress.completedUnitCount = Int64(share * 1_000_000)
        if t.subtitle != line { t.updateTitle(title, subtitle: line) }
    }
    private func expire() {
        guard ended == nil else { return }
        ended = false; halted(); task?.setTaskCompleted(success: false); task = nil
    }
}
