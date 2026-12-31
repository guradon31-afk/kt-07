import Foundation

/// 圧縮ファイル（zip）の中身の一覧。フォントはたいていこの形で配られている
struct ZipEntry: Equatable {
    var name: String
    var packed: Bool                // 圧縮されているか（そのまま入っていることもある）
    var body: Range<Int>            // 中身の場所
    var size: Int                   // 元の大きさ

    /// 読めない形・鍵つき・壊れた項目は飛ばす
    static func list(_ d: Data) -> [ZipEntry] {
        d.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> [ZipEntry] in
            let n = p.count
            func u16(_ i: Int) -> Int { i >= 0 && i + 2 <= n ? Int(p[i]) | Int(p[i + 1]) << 8 : 0 }
            func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
            // 一覧の場所は末尾に書いてある
            var end = n - 22
            let stop = Swift.max(0, n - 22 - 65_535)
            while end >= stop, end >= 0, u32(end) != 0x0605_4b50 { end -= 1 }
            guard end >= stop, end >= 0 else { return [] }
            var at = u32(end + 16), out: [ZipEntry] = []
            for _ in 0..<u16(end + 10) {
                guard at + 46 <= n, u32(at) == 0x0201_4b50 else { break }
                let flag = u16(at + 8), way = u16(at + 10), small = u32(at + 20), size = u32(at + 24)
                let len = u16(at + 28), head = u32(at + 42), from = at + 46
                guard from + len <= n else { break }
                let name = String(decoding: p[from..<(from + len)], as: UTF8.self)
                at = from + len + u16(at + 30) + u16(at + 32)
                guard flag & 1 == 0, way == 0 || way == 8, head + 30 <= n, u32(head) == 0x0403_4b50 else { continue }
                let body = head + 30 + u16(head + 26) + u16(head + 28)
                guard size > 0, body + small <= n, way == 8 || small == size else { continue }
                out.append(ZipEntry(name: name, packed: way == 8, body: body..<(body + small), size: size))
            }
            return out
        }
    }
}
