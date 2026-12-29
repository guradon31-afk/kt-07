import XCTest
@testable import Core

@MainActor private final class Screen {
    var n = 0
    private func old<T>(_ work: @escaping () async throws -> T) async throws -> T { let t = Task<T, Error>.detached { try await work() }; return try await t.value }
    func go() async throws -> [Bool] {
        let report: @Sendable (Int) -> Void = { v in Task { @MainActor in self.n = v } }
        let before = try await old { () async throws -> Bool in try await other(); report(1); return Thread.isMainThread }
        print("AWAY 前の書き方では画面のスレッドで動く:", before)
        return [try await Task.detachedValue { Thread.isMainThread },
                try await Task.detachedValue { () async throws -> Bool in try await other(); report(2); return Thread.isMainThread }]
    }
}
private func other() async throws { try await Task.sleep(nanoseconds: 1_000_000) }

final class AwayTests: XCTestCase {
    /// 画面側から頼んだ計算が、画面のスレッドで動かない
    func testLeavesMain() async throws { let r = try await Screen().go(); XCTAssertEqual(r, [false, false]) }
}
