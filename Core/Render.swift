import Foundation

struct Stereo { var l: [Float]; var r: [Float]?
    var mono: [Float] {
        guard let r else { return l }
        return zip(l, r).map { ($0 + $1) * 0.5 }
    }
}
struct Stem { var l: [Float] = []; var r: [Float]? = nil }

func cut(_ x: [Float], _ start: Double, _ end: Double) -> [Float] {
    let a = max(0, min(x.count, Int(start * sampleRate))), b = max(a, min(x.count, Int(end * sampleRate)))
    return Array(x[a..<b])
}

/// 1トラック分の音を作る（音量・パンはまだ掛けない）
func renderTrack(_ t: Track, _ p: Project, voice: Voice?, song: Stereo?) -> Stem {
    var stem = Stem()
    if t.mode == .items { return stem }
    if t.mode == .song {
        guard let song else { return stem }
        let shift = Int(t.offset * sampleRate)
        func place(_ x: [Float]) -> [Float] {
            shift >= 0 ? [Float](repeating: 0, count: shift) + x : Array(x.dropFirst(-shift))
        }
        stem.l = place(song.l); stem.r = song.r.map(place)
    } else {
        guard let voice, !t.notes.isEmpty else { return stem }
        let notes = t.notes.sorted { $0.beat < $1.beat }
        struct Key: Hashable { var pitch: Int; var length: Int }
        var cache: [Key: [Float]] = [:]
        let rel = max(1, Int(t.release * sampleRate)), att = max(1, Int(t.attack * sampleRate))
        for (i, note) in notes.enumerated() {
            let at = Int(p.seconds(note.beat) * sampleRate)
            var len = Int(p.seconds(note.beat + note.length) * sampleRate) - at
            var hard = t.mode != .oneShot
            if t.choke, let next = notes[(i + 1)...].first(where: { $0.beat > note.beat + 1e-6 }) {
                let gap = Int(p.seconds(next.beat) * sampleRate) - at
                if !hard || gap < len { len = gap; hard = true }
            }
            guard at >= 0, len > 0 else { continue }
            let want = hard ? (t.fadeOn ? len : len + rel) : voice.x.count
            let pitch = note.pitch + t.transpose
            let key = Key(pitch: t.mode == .oneShot ? 0 : pitch, length: want)
            let wave: [Float]
            if let c = cache[key] { wave = c } else {
                switch t.mode {
                case .tune: wave = voice.tuned(pitch: Double(pitch), length: want, flatten: t.flatten, stretch: t.stretch, formant: t.formant)
                case .speed: wave = voice.sped(pitch: Double(pitch), length: want)
                default: wave = Array(voice.x.prefix(want))
                }
                cache[key] = wave
            }
            let n = wave.count
            if stem.l.count < at + n { stem.l.append(contentsOf: [Float](repeating: 0, count: at + n - stem.l.count)) }
            let g = Float(note.velocity)
            let (fi, fo) = fitted(t.fadeIn, t.fadeOut, Double(n) / sampleRate)
            stem.l.withUnsafeMutableBufferPointer { o in
                for k in 0..<n {
                    let e = t.fadeOn ? Float(fadeGain(Double(k) / sampleRate, Double(n) / sampleRate, fi, fo))
                                     : min(1, Float(k + 1) / Float(att), Float(n - k) / Float(rel))
                    o[at + k] += wave[k] * g * e
                }
            }
        }
    }
    t.fx.apply(&stem.l, &stem.r)
    return stem
}

/// 全トラックを混ぜてステレオにする
func mixdown(_ stems: [Stem], _ gains: [(Float, Float)]) -> (l: [Float], r: [Float]) {
    let n = zip(stems, gains).filter { $0.1.0 > 0 || $0.1.1 > 0 }.map { $0.0.l.count }.max() ?? 0
    var l = [Float](repeating: 0, count: n + Limiter.look), r = l
    for (s, g) in zip(stems, gains) where g.0 > 0 || g.1 > 0 {
        for i in s.l.indices { l[i] += s.l[i] * g.0; r[i] += (s.r?[i] ?? s.l[i]) * g.1 }
    }
    let lim = Limiter()
    for i in l.indices { lim.process(&l[i], &r[i]) }
    return (Array(l.dropFirst(Limiter.look)), Array(r.dropFirst(Limiter.look)))
}

func wavData(_ l: [Float], _ r: [Float]) -> Data {
    let n = min(l.count, r.count), bytes = n * 6
    var d = Data(capacity: 44 + bytes)
    func put(_ v: Int, _ size: Int) { for k in 0..<size { d.append(UInt8(v >> (8 * k) & 255)) } }
    d.append(contentsOf: "RIFF".utf8); put(36 + bytes, 4); d.append(contentsOf: "WAVEfmt ".utf8)
    put(16, 4); put(1, 2); put(2, 2); put(Int(sampleRate), 4); put(Int(sampleRate) * 6, 4); put(6, 2); put(24, 2)
    d.append(contentsOf: "data".utf8); put(bytes, 4)
    var body = [UInt8](); body.reserveCapacity(bytes)
    for i in 0..<n {
        for v in [l[i], r[i]] {
            let s = Int((max(-1, min(1, v)) * 8_388_607).rounded())
            body.append(UInt8(s & 255)); body.append(UInt8(s >> 8 & 255)); body.append(UInt8(s >> 16 & 255))
        }
    }
    d.append(contentsOf: body)
    return d
}
