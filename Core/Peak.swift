import Foundation
#if canImport(Stretch)
import Stretch
#endif

/// しきい値を下げるだけで音圧が上がるリミッター（W1 Limiterの公開ソースを使用）
struct Peak: Codable, Equatable {
    var on = false
    var threshold = -6.0, ceiling = -0.1    // dB
    var release = 200.0                     // ミリ秒
}

final class PeakUnit {
    static let latency = 64
    private let unit = ks_limiter_new()
    private let active = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    init(_ p: Peak = Peak()) { active.initialize(to: false); set(p) }
    deinit { ks_limiter_free(unit); active.deallocate() }
    func set(_ p: Peak) {
        ks_limiter_set(unit, pow(10, min(0, p.threshold) / 20), pow(10, min(0, p.ceiling) / 20), max(0.1, p.release) / 1000, sampleRate)
        active.pointee = p.on
    }
    func reset() { ks_limiter_reset(unit) }
    func process(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, _ n: Int) {
        if active.pointee { ks_limiter_run(unit, l, r, Int32(n)) }
    }
}

extension Peak {
    func apply(_ l: inout [Float], _ r: inout [Float]?) {
        guard on, !l.isEmpty else { return }
        let u = PeakUnit(self), n = l.count, d = PeakUnit.latency
        var a = l + [Float](repeating: 0, count: d), b = (r ?? l) + [Float](repeating: 0, count: d)
        u.process(&a, &b, n + d)
        l = Array(a[d...]); if r != nil { r = Array(b[d...]) }
    }
}
