import SwiftUI

/// 加工を始める前の、1つの音声の用意
struct VoiceDraft: Identifiable {
    var id: UUID                // アイテム
    var clip: Clip              // 加工前の音の範囲と、続きから直すときの線
    var url: URL
    var fresh: Media?           // 新しく作った加工前の音（まだプロジェクトに入れていない）
    var last: Double            // これまで鳴っていた長さ
}
/// 音程の画面に薄く出すMIDI
struct Guide: Identifiable { var id: UUID; var name: String; var notes: [SentNote] }

/// 作った音をファイルにして、長さを返す
func saveSound(_ s: Stereo, _ to: URL) throws -> Double {
    let w = try WavWriter(to, frames: s.l.count)
    try s.l.withUnsafeBufferPointer { l in try (s.r ?? s.l).withUnsafeBufferPointer { r in if let a = l.baseAddress, let b = r.baseAddress { try w.add(a, b, l.count) } } }
    try w.close()
    return Double(s.l.count) / sampleRate
}

extension Editor {
    /// 選んだ音声の声を加工する用意をする
    func voiceDraft(_ id: UUID) async -> VoiceDraft? {
        guard var i = item(id), !i.isEmpty else { message = "声を加工したい音声を1つ選んでください"; return nil }
        if i.lock { message = "ロックされています"; return nil }
        if playing { toggle() }
        // 長い音声は、範囲を決めてあればそこだけを切り離して加工する
        if project.seconds(i.beat + i.length) - project.seconds(i.beat) > 30.05 {
            guard let r = range, let q = project.pieces(i, at: [r.lowerBound, r.upperBound]).first(where: { $0.beat >= r.lowerBound - 1e-6 && $0.beat + $0.length <= r.upperBound + 1e-6 }),
                  project.seconds(q.beat + q.length) - project.seconds(q.beat) <= 30.05 else { message = "声の加工は30秒までです。上の目盛りをなぞって、直したい所だけを範囲にしてください"; return nil }
            let all = project.pieces(i, at: [r.lowerBound, r.upperBound])
            edit { p in for t in p.tracks.indices { if let k = p.tracks[t].items.firstIndex(where: { $0.id == id }) { p.tracks[t].items.remove(at: k); p.tracks[t].items += all } } }
            i = q; picked = [q.id]
        }
        if i.voiceIntact, let v = i.keep, let m = project.media.first(where: { $0.id == v.raw.media }) {
            var c = Clip(name: i.take.name, media: v.raw.media, start: v.raw.start, vowel: v.raw.vowel, end: v.raw.end, root: v.raw.root); c.edit = v.edit
            return VoiceDraft(id: i.id, clip: c, url: dir.appendingPathComponent(m.file), last: v.edit.outLength)
        }
        let src = EarSource(project: project, item: i, dir: dir), sec = src.seconds, clip = project.clips.first { $0.id == i.take.clip }
        let own = clip.map { max(0, $0.vowel - $0.start - i.take.offset) } ?? 0, vowel = i.snapOffset > 0 ? i.snapOffset : own, root = (clip?.root ?? 60) + i.take.pitch
        if let p = src.plain, let r = project.region(i.take) {
            let c = Clip(name: i.take.name, media: r.media, start: p.from, vowel: min(p.from + vowel, p.from + sec - 0.01), end: p.from + sec, root: root)
            return VoiceDraft(id: i.id, clip: c, url: p.url, last: sec)
        }
        busy = true; defer { busy = false }
        let file = "made-\(UUID().uuidString).wav", to = dir.appendingPathComponent(file)
        do {
            let n = try await Task.detachedValue { () async throws -> Double in let s = try await src.wave(); return try saveSound(Stereo(l: s.l, r: s.r), to) }
            guard n > 0.02 else { message = "短すぎて加工できません"; return nil }
            let m = Media(name: i.take.name, file: file, duration: n, hasVideo: false, made: true)
            return VoiceDraft(id: i.id, clip: Clip(name: i.take.name, media: m.id, start: 0, vowel: min(vowel, n - 0.01), end: n, root: root), url: to, fresh: m, last: n)
        } catch { message = "声を読み込めませんでした: \(error.localizedDescription)"; return nil }
    }
    /// 直した線で音を作り、置いてある音声と差し替える
    func applyVoice(_ d: VoiceDraft, _ c: Clip) async {
        guard let i = item(d.id) else { return }
        guard let e = c.edit?.fitted(start: d.clip.start, end: d.clip.end), !e.isPlain else {
            if i.voiceIntact { edit { p in let n = p.unvoiced(i); for t in p.tracks.indices { if let k = p.tracks[t].items.firstIndex(where: { $0.id == i.id }) { p.tracks[t].items[k] = n } } } }
            return
        }
        busy = true; defer { busy = false }
        let from = d.url, a = d.clip.start, b = d.clip.end, base = d.clip.root, file = "made-\(UUID().uuidString).wav", to = dir.appendingPathComponent(file)
        do {
            let n = try await Task.detachedValue { () async throws -> Double in
                let s = try await MediaIO.decode(from, from: a, to: b), t = detectPitch(s.mono), f = e.fill ? t.filled() : t
                return try saveSound(render(e, s, Voice(s.mono, vowelSeconds: 0, root: base, pitch: f)), to)
            }
            let made = Media(name: c.name, file: file, duration: n, hasVideo: false, made: true), raw = RawClip(media: d.clip.media, start: a, vowel: d.clip.vowel, end: b, root: d.clip.root)
            var note: UUID?
            edit { p in
                if let m = d.fresh, !p.media.contains(where: { $0.id == m.id }) { p.media.append(m) }
                p.media.append(made)
                guard let t = p.tracks.firstIndex(where: { $0.items.contains { $0.id == i.id } }), let k = p.tracks[t].items.firstIndex(where: { $0.id == i.id }) else { return }
                var v = p.voiced(p.tracks[t].items[k], made: made.id, raw: raw, edit: e, last: d.last)
                if p.objects.contains(where: { $0.id == i.id }) {
                    // レイヤーの動画の音は、映像と切り離して別のトラックに置く
                    p.tracks[t].items.remove(at: k); v.id = UUID(); note = v.id
                    var n = Track(name: "\(p.tracks[t].name)（加工）", mode: .items); n.items = [v]; n.volume = p.tracks[t].volume; n.pan = p.tracks[t].pan; n.fx = p.tracks[t].fx; p.tracks.insert(n, at: t + 1)
                } else { p.tracks[t].items[k] = v }
            }
            if let note { picked = [note]; message = "動画の音は、映像と切り離して新しいトラックに置きました" }
        } catch { message = "加工した音を作れませんでした: \(error.localizedDescription)" }
    }
    /// 加工をやめて、元の声に戻す
    func unvoicePicked() { let p = project; editItems(picked) { if !$0.lock { $0 = p.unvoiced($0) } } }

    /// お手本にできるMIDI。歌詞のもとや、音符を送ってくるトラックを先にする
    func guides(_ id: UUID) -> [Guide] {
        guard let i = item(id), let t = project.tracks.first(where: { $0.items.contains { $0.id == id } }) else { return [] }
        let a = project.seconds(i.beat), b = project.seconds(i.beat + i.length) + 5
        func near(_ s: Track) -> Int { s.id == t.voiceOf ? 0 : s.sends.contains { $0.to == t.id && $0.midi } ? 1 : 2 }
        return project.tracks.filter { $0.melodic && !$0.notes.isEmpty }.map { s in
            (near(s), Guide(id: s.id, name: s.name, notes: s.notes.compactMap { n in
                let x = project.seconds(n.beat) - a, y = project.seconds(n.beat + n.length) - a
                return y > 0 && x < b - a ? SentNote(start: x, end: y, pitch: Double(n.pitch + s.transpose)) : nil
            }))
        }.filter { !$0.1.notes.isEmpty }.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

/// 置いてある音声を直接加工する画面
struct ItemVoiceEditor: View {
    let editor: Editor
    let draft: VoiceDraft
    @State private var clip: Clip
    init(editor: Editor, draft: VoiceDraft) { self.editor = editor; self.draft = draft; _clip = State(initialValue: draft.clip) }
    var body: some View {
        VoiceEditor(editor: editor, url: draft.url, clip: Binding(get: { clip }, set: { c in clip = c; Task { await editor.applyVoice(draft, c) } }), guides: editor.guides(draft.id))
    }
}
