import Foundation
#if canImport(Net)
import Net
#endif

struct MeshError: LocalizedError { var errorDescription: String?; init(_ s: String) { errorDescription = s } }

/// 読み込んだ3Dモデル。点は右・上・手前を正とし、中心が原点、一番長い辺が1
struct MeshData {
    struct Skin: Codable, Equatable { var color: [Float] = [0.8, 0.8, 0.8, 1]; var image = -1, mode = 0 }
    var points: [Float] = [], normals: [Float] = [], uvs: [Float] = [], colors: [UInt8] = []
    var index: [UInt32] = [], skin: [Int32] = [], skins: [Skin] = []
    var images: [Data] = []                 // 絵のファイルの中身
    var missing: [String] = []              // 見つからなかったファイル
    var count: Int { points.count / 3 }
    var faces: Int { index.count / 3 }
    static let most = 2_000_000

    /// 大きさと中心をそろえ、向きのない面に向きを付ける
    mutating func tidy(zUp: Bool = false) throws {
        guard faces > 0, count > 0 else { throw MeshError("形が入っていません") }
        guard points.allSatisfy(\.isFinite) else { throw MeshError("ファイルが壊れています") }
        if zUp { for i in 0..<count { let y = points[i * 3 + 1]; points[i * 3 + 1] = points[i * 3 + 2]; points[i * 3 + 2] = -y; if !normals.isEmpty { let n = normals[i * 3 + 1]; normals[i * 3 + 1] = normals[i * 3 + 2]; normals[i * 3 + 2] = -n } } }
        var low = [Float](repeating: .infinity, count: 3), high = [Float](repeating: -.infinity, count: 3)
        for i in index { for k in 0..<3 { let v = points[Int(i) * 3 + k]; low[k] = min(low[k], v); high[k] = max(high[k], v) } }
        let size = max(high[0] - low[0], high[1] - low[1], high[2] - low[2]); guard size > 0, size.isFinite else { throw MeshError("大きさのないモデルです") }
        for i in 0..<count { for k in 0..<3 { points[i * 3 + k] = (points[i * 3 + k] - (low[k] + high[k]) / 2) / size } }
        if uvs.count != count * 2 { uvs = [Float](repeating: 0, count: count * 2) }
        if skins.isEmpty { skins = [Skin()] }
        for i in uvs.indices where !uvs[i].isFinite { uvs[i] = 0 }
        smooth()
    }
    /// 向きのない点に、つながった面の向きをならして付ける。角ばった所（60度より鋭い）は分ける
    private mutating func smooth() {
        if normals.count != points.count { normals = [Float](repeating: 0, count: points.count) }
        var need = [Bool](repeating: false, count: faces), any = false
        for f in 0..<faces { for k in 0..<3 { let i = Int(index[f * 3 + k]) * 3; if abs(normals[i]) + abs(normals[i + 1]) + abs(normals[i + 2]) < 1e-6 || !normals[i].isFinite { need[f] = true; any = true } } }
        if !any { return }
        struct Spot: Hashable { var x: Float, y: Float, z: Float }
        var face = [SIMD3<Float>](repeating: .zero, count: faces), near: [Spot: [Int32]] = [:]
        func at(_ i: UInt32) -> SIMD3<Float> { SIMD3(points[Int(i) * 3], points[Int(i) * 3 + 1], points[Int(i) * 3 + 2]) }
        func key(_ i: UInt32) -> Spot { let p = at(i); return Spot(x: p.x, y: p.y, z: p.z) }
        for f in 0..<faces where need[f] {
            let a = at(index[f * 3]), u = at(index[f * 3 + 1]) - a, v = at(index[f * 3 + 2]) - a
            face[f] = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
            for k in 0..<3 { near[key(index[f * 3 + k]), default: []].append(Int32(f)) }
        }
        func length(_ v: SIMD3<Float>) -> Float { let s = v * v; return (s.x + s.y + s.z).squareRoot() }
        struct Same: Hashable { var i: Int, n: SIMD3<Float> }
        var p: [Float] = [], n: [Float] = [], t: [Float] = [], c: [UInt8] = [], next = UInt32(count), made: [Same: UInt32] = [:]
        for f in 0..<faces where need[f] {
            let own = face[f], l = length(own)
            for k in 0..<3 {
                let i = Int(index[f * 3 + k]); var sum = SIMD3<Float>.zero
                for g in (near[key(index[f * 3 + k])] ?? []).prefix(64) { let o = face[Int(g)], m = o * own; if m.x + m.y + m.z > 0.5 * l * length(o) { sum += o } }
                let s = length(sum) > 0 ? sum / length(sum) : SIMD3(0, 0, 1)
                if let k0 = made[Same(i: i, n: s)] { index[f * 3 + k] = k0; continue }
                made[Same(i: i, n: s)] = next
                p += points[(i * 3)..<(i * 3 + 3)]; n += [s.x, s.y, s.z]; t += uvs[(i * 2)..<(i * 2 + 2)]; if !colors.isEmpty { c += colors[(i * 4)..<(i * 4 + 4)] }
                index[f * 3 + k] = next; next += 1
            }
        }
        points += p; normals += n; uvs += t; colors += c
        // 使わなくなった点を捨てる
        var to = [Int32](repeating: -1, count: count), q = MeshData()
        for i in index.indices {
            let o = Int(index[i])
            if to[o] < 0 { to[o] = Int32(q.points.count / 3); q.points += points[(o * 3)..<(o * 3 + 3)]; q.normals += normals[(o * 3)..<(o * 3 + 3)]; q.uvs += uvs[(o * 2)..<(o * 2 + 2)]; if !colors.isEmpty { q.colors += colors[(o * 4)..<(o * 4 + 4)] } }
            index[i] = UInt32(to[o])
        }
        points = q.points; normals = q.normals; uvs = q.uvs; colors = q.colors
    }

    // MARK: 保存

    private struct Head: Codable { var points: Int, faces: Int, tinted: Bool, skins: [Skin], images: [Int] }
    func pack() throws -> Data {
        let h = try JSONEncoder().encode(Head(points: count, faces: faces, tinted: !colors.isEmpty, skins: skins, images: images.map(\.count)))
        var d = Data("KMESH001".utf8); withUnsafeBytes(of: UInt32(h.count).littleEndian) { d.append(contentsOf: $0) }; d.append(h)
        func put<T>(_ a: [T]) { a.withUnsafeBytes { d.append(contentsOf: $0) } }
        put(points); put(normals); put(uvs); if !colors.isEmpty { put(colors) }; put(index); put(skin); for i in images { d.append(i) }
        return d
    }
    init() {}
    init(packed d: Data) throws {
        let d = Data(d), bad = MeshError("モデルのファイルが壊れています"); guard d.count > 12, d.prefix(8) == Data("KMESH001".utf8) else { throw bad }
        var at = 12; let n = d[8..<12].enumerated().reduce(0) { $0 + Int($1.element) << ($1.offset * 8) }
        guard n > 0, at + n <= d.count else { throw bad }
        let h = try JSONDecoder().decode(Head.self, from: d[at..<(at + n)]); at += n
        guard h.points > 0, h.faces > 0, h.points < 100_000_000, h.faces <= MeshData.most * 2 else { throw bad }
        func take<T>(_ n: Int, _ zero: T) throws -> [T] {
            let b = n * MemoryLayout<T>.stride; guard n >= 0, b <= d.count - at else { throw bad }
            var a = [T](repeating: zero, count: n); if b > 0 { a.withUnsafeMutableBytes { p in _ = d.copyBytes(to: p, from: at..<(at + b)) } }; at += b; return a
        }
        points = try take(h.points * 3, 0); normals = try take(h.points * 3, 0); uvs = try take(h.points * 2, 0); if h.tinted { colors = try take(h.points * 4, 0) }
        index = try take(h.faces * 3, 0); skin = try take(h.faces, 0); skins = h.skins
        for c in h.images { guard c >= 0, c <= d.count - at else { throw bad }; images.append(d[at..<(at + c)]); at += c }
    }
}

/// 描ける形にしたモデル
final class Mesh {
    let raw: UnsafeMutableRawPointer, faces: Int, size: Int
    /// decode は絵のファイルを、透明度を掛けないRGBAに開く
    init?(_ d: MeshData, decode: (Data) -> (px: [UInt8], w: Int, h: Int)?) {
        var skins = d.skins.map { s in km_paint(color: (s.color[0], s.color[1], s.color[2], s.color[3]), image: Int32(s.image), mode: Int32(s.mode)) }, hold: [UnsafeMutablePointer<UInt8>] = [], pics: [km_picture] = [], bytes = d.points.count * 8 + d.index.count * 4
        defer { hold.forEach { $0.deallocate() } }
        for i in d.images {
            let p = decode(i) ?? (px: [255, 255, 255, 255], w: 1, h: 1), b = UnsafeMutablePointer<UInt8>.allocate(capacity: p.px.count); b.update(from: p.px, count: p.px.count)
            hold.append(b); pics.append(km_picture(px: b, w: Int32(p.w), h: Int32(p.h))); bytes += p.px.count * 4 / 3
        }
        for i in skins.indices where Int(skins[i].image) >= pics.count { skins[i].image = -1 }
        let r = d.colors.isEmpty ? km_open(d.points, d.normals, d.uvs, nil, Int32(d.count), d.index, d.skin, Int32(d.faces), skins, Int32(skins.count), pics, Int32(pics.count)) : km_open(d.points, d.normals, d.uvs, d.colors, Int32(d.count), d.index, d.skin, Int32(d.faces), skins, Int32(skins.count), pics, Int32(pics.count))
        guard let r else { return nil }
        raw = r; faces = d.faces; size = bytes
    }
    deinit { km_close(raw) }
    func draw(_ s: Stand, _ w: Int, _ h: Int, threads: Int = 4) -> Still {
        let w = max(2, w) & ~1, h = max(2, h) & ~1, g = s.look, c = g.color; var v = km_view(), out = [UInt8](repeating: 0, count: w * h * 4)
        withUnsafeMutableBytes(of: &v.m) { p in s.m.withUnsafeBytes { p.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(p.count))) } }
        v.focal = s.focal; v.x = s.x; v.y = s.y; v.scale = Double(h) / s.tall; v.sun = (s.sun[0], s.sun[1], s.sun[2])
        v.shade = max(0, min(1, g.shade)); v.gloss = max(0, min(1, g.gloss)); v.tint = (Float(c.r), Float(c.g), Float(c.b), Float(g.tinted ? max(0, min(1, g.mix)) : 0))
        let plan = km_plan(raw, &v, Int32(w), Int32(h)), n = max(1, threads) * 3
        out.withUnsafeMutableBufferPointer { b in let p = b.baseAddress!; DispatchQueue.concurrentPerform(iterations: n) { km_band(plan, Int32($0), Int32(n), p, Int32(w * 4)) } }
        km_done(plan)
        return Still(rgba: out, stride: w * 4, w, h)
    }
}
/// 3Dモデルの見た目
struct Statue: Codable, Equatable {
    var shade = 0.6, lightX = -0.5, lightY = -0.8      // 光の当たり方による明るさの差と、光の来る向き
    var gloss = 0.15
    var tinted = false, color = Paint(r: 1, g: 1, b: 1), mix = 1.0      // 決めた色に近づける
    var zUp = false                 // 上下の軸がZのファイル
}
/// 描くときに使う、3Dモデルの置き方。長さは短い方を1080とした画素
struct Stand: Equatable {
    var m: [Double], focal: Double, x: Double, y: Double, tall: Double, sun: [Double], look: Statue
}

// MARK: 読み込み

extension MeshData {
    static let kinds = ["obj", "glb", "gltf", "stl"]
    /// name の拡張子で読み分ける。side は一緒に選ばれたファイル（小文字の名前→中身）
    static func read(_ name: String, _ d: Data, side: [String: Data]) throws -> MeshData {
        var m: MeshData
        switch (name as NSString).pathExtension.lowercased() {
        case "obj": m = try obj(d, side)
        case "stl": m = try stl(d)
        case "glb", "gltf": var g = try Gltf(d, side); m = try g.mesh()
        default: throw MeshError("読めるのは obj・glb・gltf・stl です")
        }
        guard m.faces <= most else { throw MeshError("面が多すぎます（\(m.faces)面）。200万面までにしてください") }
        try m.tidy(zUp: (name as NSString).pathExtension.lowercased() == "stl")
        return m
    }
    private static func base(_ p: String) -> String { (p.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent.lowercased() }

    private struct Corner: Hashable { var p: Int32, t: Int32, n: Int32 }
    private static func obj(_ d: Data, _ side: [String: Data]) throws -> MeshData {
        var m = MeshData(), p: [Float] = [], tints: [Float] = [], t: [Float] = [], n: [Float] = [], libs: [String] = [], names: [String: Int32] = [:], now: Int32 = -1, seen: [Corner: UInt32] = [:], ring: [UInt32] = []
        func skin(_ s: String) -> Int32 { if let i = names[s] { return i }; let i = Int32(m.skins.count); names[s] = i; m.skins.append(Skin()); return i }
        try d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let b = raw.bindMemory(to: UInt8.self), e = b.count; var i = 0
            func gap() { while i < e, b[i] == 32 || b[i] == 9 || (b[i] == 92 && i + 1 < e && (b[i + 1] == 10 || b[i + 1] == 13)) { if b[i] == 92 { i += 1; while i < e, b[i] == 10 || b[i] == 13 { i += 1 } } else { i += 1 } } }
            func ended() -> Bool { gap(); return i >= e || b[i] == 10 || b[i] == 13 || b[i] == 35 }
            func whole() -> Int? {
                var s = 1, v = 0, any = false; if i < e, b[i] == 45 { s = -1; i += 1 } else if i < e, b[i] == 43 { i += 1 }
                while i < e, b[i] >= 48, b[i] <= 57 { if v < 1 << 40 { v = v * 10 + Int(b[i] - 48) }; any = true; i += 1 }
                return any ? v * s : nil
            }
            func number() -> Float? {
                if ended() { return nil }
                var s = 1.0, v = 0.0, x = 0, any = false; if b[i] == 45 { s = -1; i += 1 } else if b[i] == 43 { i += 1 }
                while i < e, b[i] >= 48, b[i] <= 57 { v = v * 10 + Double(b[i] - 48); any = true; i += 1 }
                if i < e, b[i] == 46 { i += 1; while i < e, b[i] >= 48, b[i] <= 57 { v = v * 10 + Double(b[i] - 48); x -= 1; any = true; i += 1 } }
                if any, i < e, b[i] == 101 || b[i] == 69 { i += 1; x += max(-400, min(400, whole() ?? 0)) }
                if !any { while i < e, b[i] > 32 { i += 1 }; return 0 }
                return Float(s * v * pow(10, Double(x)))
            }
            func rest() -> String { gap(); let a = i; while i < e, b[i] != 10, b[i] != 13 { i += 1 }; return String(decoding: b[a..<i], as: UTF8.self).trimmingCharacters(in: .whitespaces) }
            func pick(_ v: Int?, _ n: Int) -> Int32 { guard let v, v != 0 else { return -1 }; let k = v > 0 ? v - 1 : n + v; return k >= 0 && k < n ? Int32(k) : -1 }
            while i < e {
                gap(); let a = i; while i < e, b[i] > 32 { i += 1 }; let len = i - a
                if len == 1, b[a] == 118 {
                    var v: [Float] = []; while v.count < 7, let x = number() { v.append(x) }; while v.count < 3 { v.append(0) }
                    p += v[0..<3]; if v.count >= 6 { while tints.count < p.count - 3 { tints.append(1) }; tints += v[3..<6] } else if !tints.isEmpty { tints += [1, 1, 1] }
                } else if len == 2, b[a] == 118, b[a + 1] == 116 { let u = number() ?? 0, v = number() ?? 0; t += [u, 1 - v] }
                else if len == 2, b[a] == 118, b[a + 1] == 110 { let x = number() ?? 0, y = number() ?? 0, z = number() ?? 0; n += [x, y, z] }
                else if len == 1, b[a] == 102 {
                    ring.removeAll(keepingCapacity: true)
                    while !ended() {
                        let before = i, v = whole(); var x: Int?, y: Int?
                        if i < e, b[i] == 47 { i += 1; x = whole(); if i < e, b[i] == 47 { i += 1; y = whole() } }
                        if i == before { i += 1; continue }
                        let c = Corner(p: pick(v, p.count / 3), t: pick(x, t.count / 2), n: pick(y, n.count / 3)); guard c.p >= 0 else { continue }
                        if let k = seen[c] { ring.append(k); continue }
                        let k = UInt32(m.points.count / 3), q = Int(c.p) * 3; seen[c] = k; ring.append(k); m.points += p[q..<(q + 3)]
                        if c.t >= 0 { m.uvs += t[(Int(c.t) * 2)..<(Int(c.t) * 2 + 2)] } else { m.uvs += [0, 0] }
                        if c.n >= 0 { m.normals += n[(Int(c.n) * 3)..<(Int(c.n) * 3 + 3)] } else { m.normals += [0, 0, 0] }
                        if q + 3 <= tints.count { m.colors += tints[q..<(q + 3)].map { UInt8(max(0, min(1, $0)) * 255) } + [255] } else if !tints.isEmpty { m.colors += [255, 255, 255, 255] }
                    }
                    if ring.count >= 3 { if now < 0 { now = skin("") }; for k in 1..<(ring.count - 1) { m.index += [ring[0], ring[k], ring[k + 1]]; m.skin.append(now) } }
                    if m.skin.count > most { throw MeshError("面が多すぎます。200万面までにしてください") }
                } else if len == 6, String(decoding: b[a..<i], as: UTF8.self) == "usemtl" { now = skin(rest()) }
                else if len == 6, String(decoding: b[a..<i], as: UTF8.self) == "mtllib" { libs.append(rest()) }
                while i < e, b[i] != 10 { i += 1 }; i += 1
            }
        }
        if m.colors.count != m.points.count / 3 * 4 { m.colors = [] }
        // 塗りの設定。名前が違っても、一緒に選ばれた mtl が1つならそれを使う
        let mine = side.keys.filter { $0.hasSuffix(".mtl") }; var texts: [Data] = []
        for l in libs { if let x = side[base(l)] { texts.append(x) } else if mine.count == 1 { texts.append(side[mine[0]]!) } else { m.missing.append((l.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent) } }
        if libs.isEmpty, mine.count == 1 { texts.append(side[mine[0]]!) }
        var pics: [String: Int] = [:]
        for x in texts {
            var at: Int32?
            for line in String(decoding: x, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let w = line.split(whereSeparator: { $0 == " " || $0 == "\t" }); guard let k = w.first else { continue }
                if k == "newmtl" { at = names[line.trimmingCharacters(in: .whitespaces).dropFirst(6).trimmingCharacters(in: .whitespaces)]; continue }
                guard let a = at.map(Int.init) else { continue }
                switch k.lowercased() {
                case "kd": let c = w.dropFirst().prefix(3).compactMap { Float($0) }; if c.count == 3 { for i in 0..<3 { m.skins[a].color[i] = max(0, min(1, c[i])) } }
                case "d": if let v = w.last.flatMap({ Float($0) }) { m.skins[a].color[3] = max(0, min(1, v)) }
                case "tr": if let v = w.last.flatMap({ Float($0) }) { m.skins[a].color[3] = max(0, min(1, 1 - v)) }
                case "map_kd":
                    // 前に付く指定（-s 1 1 1 など）を除いた残りが名前。空白入りの名前もある
                    let all = w.dropFirst().map(String.init); guard !all.isEmpty else { break }
                    let found = all.indices.lazy.map { base(all[$0...].joined(separator: " ")) }.first { side[$0] != nil }
                    guard let f = found else { m.missing.append((all.last!.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent); break }
                    if pics[f] == nil { pics[f] = m.images.count; m.images.append(side[f]!) }
                    m.skins[a].image = pics[f]!; if m.skins[a].color[0..<3].allSatisfy({ $0 == 0 }) { m.skins[a].color[0] = 1; m.skins[a].color[1] = 1; m.skins[a].color[2] = 1 }
                default: break
                }
            }
        }
        for i in m.skins.indices { if m.skins[i].color[3] < 0.999 { m.skins[i].mode = 2 } else if m.skins[i].image >= 0 { m.skins[i].mode = 1 } }
        if !m.colors.isEmpty, texts.isEmpty { for i in m.skins.indices { m.skins[i].color = [1, 1, 1, 1] } }
        return m
    }

    private static func stl(_ d: Data) throws -> MeshData {
        let d = Data(d); var m = MeshData(); m.skins = [Skin()]
        func u32(_ i: Int) -> UInt32 { UInt32(d[i]) | UInt32(d[i + 1]) << 8 | UInt32(d[i + 2]) << 16 | UInt32(d[i + 3]) << 24 }
        if d.count >= 84, case let n = Int(u32(80)), n > 0, 84 + n * 50 <= d.count, !(d.prefix(5) == Data("solid".utf8) && 84 + n * 50 != d.count) {
            guard n <= most else { throw MeshError("面が多すぎます（\(n)面）。200万面までにしてください") }
            m.points.reserveCapacity(n * 9)
            for f in 0..<n { for k in 0..<9 { m.points.append(Float(bitPattern: u32(84 + f * 50 + 12 + k * 4))) } }
        } else {
            let w = String(decoding: d, as: UTF8.self).split(whereSeparator: \.isWhitespace); var i = 0
            while i + 3 < w.count { if w[i].lowercased() == "vertex" { for k in 1...3 { m.points.append(Float(w[i + k]) ?? 0) }; i += 4 } else { i += 1 } }
            m.points.removeLast(m.points.count % 9)
        }
        m.index = (0..<UInt32(m.points.count / 3)).map { $0 }; m.skin = [Int32](repeating: 0, count: m.points.count / 9); return m
    }
}

/// glTF / GLB。最初の場面を、止まった姿で読む
private struct Gltf {
    let j: [String: Any]; var bin: Data?; let side: [String: Data]; var out = MeshData()
    private func list(_ k: String) -> [[String: Any]] { j[k] as? [[String: Any]] ?? [] }
    init(_ d: Data, _ side: [String: Data]) throws {
        let d = Data(d); self.side = side; var json = d
        if d.prefix(4) == Data("glTF".utf8) {
            var at = 12, got: Data?
            while at + 8 <= d.count {
                let n = (0..<4).reduce(0) { $0 + Int(d[at + $1]) << ($1 * 8) }, t = d[(at + 4)..<(at + 8)]; guard n >= 0, at + 8 + n <= d.count else { break }
                let c = d[(at + 8)..<(at + 8 + n)]; if t == Data("JSON".utf8) { got = Data(c) } else if t == Data([0x42, 0x49, 0x4e, 0]) { bin = Data(c) }
                at += 8 + n
            }
            guard let got else { throw MeshError("glbの中身を読めません") }; json = got
        }
        guard let o = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw MeshError("gltfの中身を読めません") }
        j = o
        let need = j["extensionsRequired"] as? [String] ?? []
        if need.contains(where: { $0.contains("draco") || $0.contains("meshopt") }) { throw MeshError("圧縮されたglb（Draco・meshopt）は読めません。圧縮なしで書き出したものを使ってください") }
    }
    private func file(_ uri: String) -> Data? {
        if uri.hasPrefix("data:"), let c = uri.firstIndex(of: ",") { return Data(base64Encoded: String(uri[uri.index(after: c)...]), options: .ignoreUnknownCharacters) }
        let u = uri.removingPercentEncoding ?? uri; return side[(u.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent.lowercased()]
    }
    private mutating func buffers() throws -> [Data] {
        try list("buffers").enumerated().map { i, b in
            guard let u = b["uri"] as? String else { guard i == 0, let bin else { throw MeshError("形のデータがありません") }; return bin }
            guard let d = file(u) else { throw MeshError("「\((u as NSString).lastPathComponent)」も一緒に選んでください") }; return Data(d)
        }
    }
    private func number(_ a: Any?) -> Int? { (a as? NSNumber)?.intValue }
    private func view(_ i: Int?, _ bufs: [Data]) -> (d: Data, at: Int, n: Int, stride: Int)? {
        let v = list("bufferViews"); guard let i, v.indices.contains(i), let b = number(v[i]["buffer"]), bufs.indices.contains(b), let n = number(v[i]["byteLength"]) else { return nil }
        let at = number(v[i]["byteOffset"]) ?? 0; guard at >= 0, n >= 0, at <= bufs[b].count, n <= bufs[b].count - at else { return nil }
        return (bufs[b], at, n, number(v[i]["byteStride"]) ?? 0)
    }
    /// 数の並びを読む。整数は whole なら値のまま、そうでなければ0〜1に直す
    private func read(_ i: Int?, _ bufs: [Data], whole: Bool = false) -> (v: [Float], wide: Int)? {
        let a = list("accessors"); guard let i, a.indices.contains(i), let n = number(a[i]["count"]), n > 0, n < 50_000_000, let t = number(a[i]["componentType"]) else { return nil }
        let wide = ["SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16][a[i]["type"] as? String ?? ""] ?? 0, size = [5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4][t] ?? 0
        guard wide > 0, size > 0, let v = view(number(a[i]["bufferView"]), bufs) else { return nil }
        let off = number(a[i]["byteOffset"]) ?? 0, step = v.stride > 0 ? v.stride : wide * size; guard off >= 0, step > 0, off + step * (n - 1) + wide * size <= v.n else { return nil }
        var o = [Float](repeating: 0, count: n * wide)
        v.d.withUnsafeBytes { p in
            for k in 0..<n { for c in 0..<wide {
                let q = v.at + off + k * step + c * size; let x: Float
                switch t {
                case 5120: let r = Float(p.loadUnaligned(fromByteOffset: q, as: Int8.self)); x = whole ? r : max(-1, r / 127)
                case 5121: let r = Float(p[q]); x = whole ? r : r / 255
                case 5122: let r = Float(Int16(littleEndian: p.loadUnaligned(fromByteOffset: q, as: Int16.self))); x = whole ? r : max(-1, r / 32767)
                case 5123: let r = Float(UInt16(littleEndian: p.loadUnaligned(fromByteOffset: q, as: UInt16.self))); x = whole ? r : r / 65535
                case 5125: x = Float(UInt32(littleEndian: p.loadUnaligned(fromByteOffset: q, as: UInt32.self)))
                default: x = Float(bitPattern: UInt32(littleEndian: p.loadUnaligned(fromByteOffset: q, as: UInt32.self)))
                }
                o[k * wide + c] = x
            } }
        }
        return (o, wide)
    }
    /// 番号の並び。大きい番号はFloatで丸まるので別に読む
    private func order(_ i: Int?, _ bufs: [Data]) -> [UInt32]? {
        let a = list("accessors"); guard let i, a.indices.contains(i) else { return nil }
        guard number(a[i]["componentType"]) == 5125 else { return read(i, bufs, whole: true)?.v.map { UInt32($0) } }
        guard let n = number(a[i]["count"]), n > 0, let v = view(number(a[i]["bufferView"]), bufs) else { return nil }; let off = number(a[i]["byteOffset"]) ?? 0; guard off >= 0, n <= v.n / 4, off + n * 4 <= v.n else { return nil }
        return v.d.withUnsafeBytes { p in (0..<n).map { UInt32(littleEndian: p.loadUnaligned(fromByteOffset: v.at + off + $0 * 4, as: UInt32.self)) } }
    }
    private typealias M4 = [Double]         // 列の順に16個
    private static func times(_ a: M4, _ b: M4) -> M4 { var o = M4(repeating: 0, count: 16); for c in 0..<4 { for r in 0..<4 { var s = 0.0; for k in 0..<4 { s += a[k * 4 + r] * b[c * 4 + k] }; o[c * 4 + r] = s } }; return o }
    private static let same: M4 = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    private func local(_ n: [String: Any]) -> M4 {
        func v(_ k: String, _ d: [Double]) -> [Double] { let a = (n[k] as? [NSNumber])?.map(\.doubleValue) ?? d; return a.count == d.count ? a : d }
        if n["matrix"] != nil { return v("matrix", Gltf.same) }
        let t = v("translation", [0, 0, 0]), q = v("rotation", [0, 0, 0, 1]), s = v("scale", [1, 1, 1]), (x, y, z, w) = (q[0], q[1], q[2], q[3])
        let a: [Double] = [(1 - 2 * (y * y + z * z)) * s[0], 2 * (x * y + z * w) * s[0], 2 * (x * z - y * w) * s[0], 0]
        let b: [Double] = [2 * (x * y - z * w) * s[1], (1 - 2 * (x * x + z * z)) * s[1], 2 * (y * z + x * w) * s[1], 0]
        let c: [Double] = [2 * (x * z + y * w) * s[2], 2 * (y * z - x * w) * s[2], (1 - 2 * (x * x + y * y)) * s[2], 0]
        return a + b + c + [t[0], t[1], t[2], 1]
    }
    mutating func mesh() throws -> MeshData {
        let bufs = try buffers(), nodes = list("nodes"), meshes = list("meshes")
        // 塗りと絵
        var pics: [Int: Int] = [:]; let textures = list("textures"), images = list("images")
        for s in list("materials") {
            var k = MeshData.Skin(color: [1, 1, 1, 1]); let p = s["pbrMetallicRoughness"] as? [String: Any] ?? [:]
            // 色は光の強さで書かれているので、画面の明るさに直す
            if let c = (p["baseColorFactor"] as? [NSNumber])?.map(\.floatValue), c.count == 4 { k.color = c.prefix(3).map { let v = max(0, min(1, $0)); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 } + [max(0, min(1, c[3]))] }
            if let t = number((p["baseColorTexture"] as? [String: Any])?["index"]), textures.indices.contains(t), let i = number(textures[t]["source"]) ?? number(((textures[t]["extensions"] as? [String: Any])?["EXT_texture_webp"] as? [String: Any])?["source"]), images.indices.contains(i) {
                if pics[i] == nil {
                    var d: Data?; if let u = images[i]["uri"] as? String { d = file(u); if d == nil { out.missing.append((u as NSString).lastPathComponent) } } else if let v = view(number(images[i]["bufferView"]), bufs) { d = v.d.subdata(in: v.at..<(v.at + v.n)) }
                    if let d { pics[i] = out.images.count; out.images.append(d) }
                }
                k.image = pics[i] ?? -1
            }
            switch s["alphaMode"] as? String { case "MASK": k.mode = 1; case "BLEND": k.mode = 2; default: k.mode = 0; k.color[3] = 1 }
            out.skins.append(k)
        }
        let plain = Int32(out.skins.count); out.skins.append(MeshData.Skin(color: [0.8, 0.8, 0.8, 1]))
        // 部品の置き方
        var world = [M4?](repeating: nil, count: nodes.count), todo: [(Int, M4)] = []; let scenes = list("scenes"), pick = number(j["scene"]) ?? 0
        let kids = Set(nodes.flatMap { ($0["children"] as? [NSNumber])?.map(\.intValue) ?? [] }), roots = scenes.indices.contains(pick) ? (scenes[pick]["nodes"] as? [NSNumber])?.map(\.intValue) ?? [] : nodes.indices.filter { !kids.contains($0) }
        todo = roots.map { ($0, Gltf.same) }
        while let (i, up) = todo.popLast() { guard nodes.indices.contains(i), world[i] == nil else { continue }; let m = Gltf.times(up, local(nodes[i])); world[i] = m; for c in (nodes[i]["children"] as? [NSNumber])?.map(\.intValue) ?? [] { todo.append((c, m)) } }
        let bones = list("skins")
        for (i, n) in nodes.enumerated() {
            guard let w = world[i], let k = number(n["mesh"]), meshes.indices.contains(k) else { continue }
            var joints: [M4]?
            if let s = number(n["skin"]), bones.indices.contains(s), let js = (bones[s]["joints"] as? [NSNumber])?.map(\.intValue) {
                let inv = read(number(bones[s]["inverseBindMatrices"]), bufs)?.v
                joints = js.enumerated().map { a, b in let m = nodes.indices.contains(b) ? world[b] ?? Gltf.same : Gltf.same; guard let inv, inv.count >= a * 16 + 16 else { return m }; return Gltf.times(m, inv[(a * 16)..<(a * 16 + 16)].map(Double.init)) }
            }
            for p in meshes[k]["primitives"] as? [[String: Any]] ?? [] { add(p, w, joints, plain, bufs) }
            if out.faces > MeshData.most { throw MeshError("面が多すぎます。200万面までにしてください") }
        }
        if !out.colors.isEmpty, out.colors.count < out.points.count / 3 * 4 { out.colors += [UInt8](repeating: 255, count: out.points.count / 3 * 4 - out.colors.count) }
        return out
    }
    private mutating func add(_ p: [String: Any], _ world: M4, _ joints: [M4]?, _ plain: Int32, _ bufs: [Data]) {
        let at = p["attributes"] as? [String: Any] ?? [:], mode = number(p["mode"]) ?? 4
        guard mode >= 4, mode <= 6, let q = read(number(at["POSITION"]), bufs), q.wide == 3 else { return }
        let n = q.v.count / 3, base = UInt32(out.points.count / 3); var nr = read(number(at["NORMAL"]), bufs)?.v; if nr?.count != n * 3 { nr = nil }
        var uv = read(number(at["TEXCOORD_0"]), bufs)?.v; if uv?.count != n * 2 { uv = nil }
        let js = joints == nil ? nil : read(number(at["JOINTS_0"]), bufs, whole: true)?.v, ws = joints == nil ? nil : read(number(at["WEIGHTS_0"]), bufs)?.v
        for i in 0..<n {
            var m = world
            if let joints, let js, let ws, js.count == n * 4, ws.count == n * 4 {
                var s = M4(repeating: 0, count: 16), sum = 0.0
                for k in 0..<4 { let w = Double(ws[i * 4 + k]), b = Int(js[i * 4 + k]); if w > 0, joints.indices.contains(b) { sum += w; for e in 0..<16 { s[e] += joints[b][e] * w } } }
                if sum > 0 { m = s.map { $0 / sum } }
            }
            let x = Double(q.v[i * 3]), y = Double(q.v[i * 3 + 1]), z = Double(q.v[i * 3 + 2])
            for r in 0..<3 { let v: Double = m[r] * x + m[4 + r] * y + m[8 + r] * z + m[12 + r]; out.points.append(Float(v)) }
            if let nr { let a = Double(nr[i * 3]), b = Double(nr[i * 3 + 1]), c = Double(nr[i * 3 + 2]); for r in 0..<3 { let v: Double = m[r] * a + m[4 + r] * b + m[8 + r] * c; out.normals.append(Float(v)) } } else { out.normals += [0, 0, 0] }
        }
        out.uvs += uv ?? [Float](repeating: 0, count: n * 2)
        if let c = read(number(at["COLOR_0"]), bufs), c.v.count == n * c.wide, c.wide >= 3 {
            if out.colors.count < Int(base) * 4 { out.colors += [UInt8](repeating: 255, count: Int(base) * 4 - out.colors.count) }
            for i in 0..<n { for k in 0..<4 { out.colors.append(UInt8(max(0, min(1, k < c.wide ? c.v[i * c.wide + k] : 1)) * 255)) } }
        } else if !out.colors.isEmpty { out.colors += [UInt8](repeating: 255, count: n * 4) }
        let ix = order(number(p["indices"]), bufs) ?? (0..<UInt32(n)).map { $0 }, s = number(p["material"]).flatMap { $0 >= 0 && $0 < Int(plain) ? Int32($0) : nil } ?? plain
        func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32) { if a < UInt32(n), b < UInt32(n), c < UInt32(n), a != b, b != c, a != c { out.index += [base + a, base + b, base + c]; out.skin.append(s) } }
        if ix.count < 3 { return }
        switch mode {
        case 4: for k in stride(from: 0, to: ix.count - 2, by: 3) { tri(ix[k], ix[k + 1], ix[k + 2]) }
        case 5: for k in 0..<(ix.count - 2) { if k % 2 == 0 { tri(ix[k], ix[k + 1], ix[k + 2]) } else { tri(ix[k + 1], ix[k], ix[k + 2]) } }
        default: for k in 1..<(ix.count - 1) { tri(ix[0], ix[k], ix[k + 1]) }
        }
    }
}
