import Foundation

/// 置いた音声の声を加工した控え。加工前の音と線を残し、いつでも直したり戻したりできる
struct VoiceKeep: Codable, Hashable {
    var made: UUID              // 加工して作った音
    var raw: RawClip            // 加工前の音
    var edit: VoiceEdit
    var before: Take            // 加工前のテイク
    var loop: Bool
    var seconds: Double         // 加工前の長さ
}
extension Item {
    /// 加工した音を今も使っているか
    var keep: VoiceKeep? { voice.flatMap { $0.made == take.media && take.clip == nil ? $0 : nil } }
    /// 加工のあとで、速さや位置などを変えていないか
    var voiceIntact: Bool {
        let t = take
        return keep != nil && t.rate == 1 && t.pitch == 0 && t.offset == 0 && t.formant == 0 && !t.flatten && !t.reverse && !t.section && !loop && t.channels == .normal
    }
}
extension Project {
    /// 使っているファイルの番号（加工前の音も含む）
    var usedMedia: Set<UUID> {
        var u = Set(clips.map(\.media)).union(clips.compactMap { $0.raw?.media })
        for i in tracks.flatMap(\.items) { u.formUnion(i.takes.compactMap(\.media)); if let v = i.voice { u.insert(v.raw.media); if let m = v.before.media { u.insert(m) } } }
        u.formUnion(objects.compactMap(\.media))
        return u
    }
    /// 映すときに開くファイル。切り出した素材のファイルは、置いてあるものだけにする（何百個もあると開くだけで遅くなるため）
    var shownMedia: [Media] {
        let takes = tracks.flatMap(\.items).flatMap { $0.takes + ($0.voice.map { [$0.before] } ?? []) }, used = Set(takes.compactMap(\.clip) + tracks.compactMap(\.clip))
        let near = Set(takes.compactMap(\.media) + clips.filter { used.contains($0.id) }.flatMap { [$0.media] + ($0.raw.map { [$0.media] } ?? []) })
        return media.filter { !$0.made || near.contains($0.id) }
    }
    /// 使っていない、切り出しや加工で作ったファイルを一覧から外す
    mutating func dropUnused() { let used = usedMedia; media.removeAll { $0.made && !used.contains($0.id) } }
    /// 加工した音に差し替えたアイテム。last は、これまで鳴っていた音の長さ
    func voiced(_ i: Item, made: UUID, raw: RawClip, edit e: VoiceEdit, last: Double) -> Item {
        var n = i, t = i.take
        let old = i.keep, zero = seconds(i.beat)
        t.clip = nil; t.media = made; t.offset = 0; t.rate = 1; t.pitch = 0; t.formant = 0; t.flatten = false; t.reverse = false; t.section = false; t.channels = .normal; t.method = .voice; t.stretch = .auto
        n.voice = VoiceKeep(made: made, raw: raw, edit: e, before: i.voiceIntact ? old!.before : i.take, loop: i.voiceIntact ? old!.loop : i.loop, seconds: i.voiceIntact ? old!.seconds : seconds(i.beat + i.length) - zero)
        n.take = t; n.loop = false
        if abs(e.outLength - last) > 0.001 { n.length = Swift.max(0.001, beat(zero + e.outLength) - i.beat) }
        if i.snapOffset > 0 { let from = i.voiceIntact ? old!.edit.toSource(i.snapOffset) : i.snapOffset; n.snapOffset = e.toOutput(from) }
        n.sung?.hand = true
        return n
    }
    /// 加工をやめて元の声に戻す
    func unvoiced(_ i: Item) -> Item {
        guard let v = i.keep else { return i }
        var n = i, t = v.before; t.volume = i.take.volume; t.pan = i.take.pan
        if i.take.offset > 0 { t.offset += v.edit.toSource(i.take.offset) * t.speed }          // 加工のあとで分けた後ろ側
        n.take = t; n.loop = v.loop; n.voice = nil
        if i.snapOffset > 0 { n.snapOffset = v.edit.toSource(i.snapOffset) }
        if v.edit.warped {
            let now = seconds(i.beat + i.length) - seconds(i.beat), out = v.edit.outLength
            let sec = abs(now - out) < 0.002 ? v.seconds : now * v.seconds / Swift.max(0.001, out)
            n.length = beat(seconds(i.beat) + sec) - i.beat
        }
        return n
    }
}
extension VoiceEdit {
    /// 音符のある所を、その高さにそろえる。音符は加工後の秒で渡す
    mutating func follow(_ notes: [SentNote]) {
        let list = notes.sorted { $0.start < $1.start }
        for k in pitch.indices { let t = toOutput(Double(k) * Self.step); if let n = list.last(where: { $0.start <= t && t < $0.end }) { pitch[k] = Float(n.pitch) } }
    }
}
