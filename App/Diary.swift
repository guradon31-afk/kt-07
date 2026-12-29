import SwiftUI
import MetricKit

/// 不具合を調べるための短い記録。端末の中にだけ残し、使う人が共有したときだけ外へ出る
final class Diary: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = Diary()
    private let queue = DispatchQueue(label: "diary")
    private let dir = URL.applicationSupportDirectory.appendingPathComponent("diary")
    private var file: URL { dir.appendingPathComponent("記録.txt") }
    private var mark: URL { dir.appendingPathComponent("work") }
    private var born = false
    /// 前回、作業の途中でアプリが終わっていたら、その作業の名前
    private(set) var broken: String?

    func begin() {
        guard !born else { return }
        born = true
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        broken = try? String(contentsOf: mark, encoding: .utf8); try? FileManager.default.removeItem(at: mark)
        if let old = try? String(contentsOf: file, encoding: .utf8), old.utf8.count > 60_000 { try? String(old.suffix(20_000)).write(to: file, atomically: true, encoding: .utf8) }
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "", b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        note("起動 \(v)(\(b)) iOS\(ProcessInfo.processInfo.operatingSystemVersionString)" + (broken.map { " 前回は「\($0)」の途中で終了" } ?? ""))
        MXMetricManager.shared.add(self)
    }
    func note(_ s: String) {
        let line = "\(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))) \(s) [使用\(MediaIO.usedMemory)MB 空き\(MediaIO.freeMemory)MB]\n"
        queue.async { [file] in
            if let h = try? FileHandle(forWritingTo: file) { defer { try? h.close() }; _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)) }
            else { try? Data(line.utf8).write(to: file) }
        }
    }
    /// 長い作業の始まりと終わり。終わりが残らなければ、途中で落ちたとわかる
    func working(_ name: String?) {
        queue.async { [mark] in if let name { try? Data(name.utf8).write(to: mark) } else { try? FileManager.default.removeItem(at: mark) } }
    }
    func didReceive(_ payloads: [MXMetricPayload]) { keep(payloads.map { ("終了の内訳", $0.jsonRepresentation()) }) }
    func didReceive(_ payloads: [MXDiagnosticPayload]) { keep(payloads.map { ("クラッシュ", $0.jsonRepresentation()) }) }
    private func keep(_ list: [(String, Data)]) {
        queue.async { [dir] in for (n, d) in list { try? d.write(to: dir.appendingPathComponent("\(n).json")) } }
        note("iOSから記録を\(list.count)件受け取り")
    }
    var files: [URL] { queue.sync { ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { ["txt", "json"].contains($0.pathExtension) } } }
}

struct DiaryLink: View {
    var body: some View { ShareLink(items: Diary.shared.files) { Label("不具合の記録を共有", systemImage: "ladybug") } }
}
