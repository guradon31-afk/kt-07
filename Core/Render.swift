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
func renderTrack(_ t: Track, _ p: Project, voice: Voice?, song: Stereo?, feed: Feed = Feed()) -> Stem {
    finish(dry(t, p, voice: voice, song: song), t, feed)
}
private func dry(_ t: Track, _ p: Project, voice: Voice?, song: Stereo?) -> Stem {
    var stem = Stem()
    if t.mode == .items { return stem }
    if t.mode == .synth { return synthesize(t, p) }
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
        var kept = 0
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
                kept += wave.count
                if kept > 10_000_000 { cache = [:]; kept = wave.count }    // 約40MBまで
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
    return stem
}
