import Foundation

extension Task where Success == Never, Failure == Never {
    /// 画面を止めずに計算し、呼び出し側の取り消しも伝える。
    /// work は必ず @Sendable で受け取る。そうしないと、画面側から渡した計算が画面のスレッドで動いてしまう
    static func detachedValue<T>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let t = Task<T, Error>.detached(priority: .userInitiated) { try await work() }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }
}
