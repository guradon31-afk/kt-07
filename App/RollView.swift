import SwiftUI

struct RollView: View {
    let editor: Editor
    private enum Grab { case none, scroll, move, resize, add, seek, box, span, all }
    private enum Tool { case look, edit, choose }
    @State private var tool = Tool.look
    private var editingMode: Bool { tool == .edit }
    @State private var chosen: Set<UUID> = []           // 選んだ音符
    @State private var box: CGRect?
    @State private var push = (beat: 0.0, pitch: 0)      // 選んだ音符をまとめて動かしている量
    @State private var writing = false
    @State private var snap = 0.25
    @State private var left = 0.0            // 拍
    @State private var top = 84.0            // 一番上の音程
    @State private var beatW = 40.0
    @State private var rowH = 18.0
    @State private var picked: UUID?
    @State private var draft: Note?
    @State private var grab = Grab.none
    @State private var active = false
    @State private var zooming = false
    @State private var origin = (left: 0.0, top: 0.0, beatW: 0.0, rowH: 0.0)
    private let keyW = 38.0, ruler = 26.0

    private var track: Track? { editor.track(editor.selected) }
    private var note: Note? { track?.notes.first { $0.id == picked } }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Picker("トラック", selection: Binding(get: { editor.selected }, set: { editor.selected = $0; picked = nil; chosen = []; focus() })) {
                    Text("選択").tag(UUID?.none)
                    ForEach(editor.project.tracks.filter { $0.mode != .song && $0.mode != .items }) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                Spacer()
                Picker("吸着", selection: $snap) {
                    Text("1/4").tag(1.0); Text("1/8").tag(0.5); Text("1/16").tag(0.25); Text("1/32").tag(0.125)
                    Text("3連1/8").tag(1.0 / 3); Text("3連1/16").tag(1.0 / 6); Text("なし").tag(0.0)
                }
                Picker("操作", selection: $tool) { Text("移動").tag(Tool.look); Text("編集").tag(Tool.edit); Text("選択").tag(Tool.choose) }
                    .pickerStyle(.segmented).frame(width: 156)
            }.padding(.horizontal, 8)
            GeometryReader { g in
                ZStack {
                    Canvas { ctx, s in draw(ctx, s) }
                    TimelineView(.animation(paused: !editor.playing)) { tl in
                        let _ = (tl.date, editor.cursor)
                        Canvas { ctx, s in
                            let x = keyW + (editor.project.beat(editor.player.seconds) - left) * beatW
                            if x >= keyW { ctx.fill(Path(CGRect(x: x, y: 0, width: 1.5, height: s.height)), with: .color(.red)) }
                        }
                    }.allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(drag)
                .simultaneousGesture(zoom(g.size))
            }
            .clipped()
            if chosen.isEmpty { controls } else { many }
        }
        .onAppear { focus() }
        .onChange(of: editor.selected) { _, _ in chosen = []; picked = nil }
        .sheet(isPresented: $writing) { if let id = editor.selected { RangeLyricSheet(editor: editor, id: id, notes: chosen).presentationDetents([.medium, .large]) } }
    }

    /// 選んだ音符への操作
    private var many: some View {
        HStack(spacing: 14) {
            Text("\(chosen.count)音").font(.callout.bold()).monospacedDigit()
            Button { writing = true } label: { Label("歌詞を入れる", systemImage: "text.cursor").labelStyle(.titleAndIcon).font(.callout) }.buttonStyle(.borderedProminent).controlSize(.small)
            Spacer(minLength: 0)
            Menu("音程", systemImage: "arrow.up.arrow.down") {
                Button("1オクターブ上げる") { shift(12) }; Button("半音上げる") { shift(1) }; Button("半音下げる") { shift(-1) }; Button("1オクターブ下げる") { shift(-12) }
            }
            Button("削除", systemImage: "trash", role: .destructive) { if let id = editor.selected { let c = chosen; editor.editTrack(id) { $0.notes.removeAll { c.contains($0.id) } } }; chosen = [] }
            Button("選択を解除", systemImage: "xmark.circle.fill") { chosen = [] }
        }.labelStyle(.iconOnly).frame(height: 36).padding(.horizontal, 10)
    }
    private func shift(_ d: Int, _ beat: Double = 0) {
        guard let id = editor.selected else { return }
        let c = chosen, n = (track?.notes ?? []).filter { c.contains($0.id) }
        // 端にぶつかるときは、互いの間隔を保ったまま止める
        let up = 127 - (n.map(\.pitch).max() ?? 0), down = -(n.map(\.pitch).min() ?? 0), e = max(down, min(up, d)), b = max(-(n.map(\.beat).min() ?? 0), beat)
        editor.editTrack(id) { t in for i in t.notes.indices where c.contains(t.notes[i].id) { t.notes[i].pitch += e; t.notes[i].beat += b } }
    }
    private var controls: some View {
        HStack {
            if let n = note, let id = editor.selected {
                Text(noteName(n.pitch)).monospacedDigit()
                Slider(value: Binding(get: { n.velocity }, set: { v in change(id, n.id) { $0.velocity = v } }), in: 0.05...1)
                Text("強さ").font(.caption)
                LyricCell(value: n.lyric ?? "") { v in change(id, n.id) { $0.lyric = v } }.id(n.id).frame(width: 52).textFieldStyle(.roundedBorder).accessibilityLabel("歌詞")
                Button("削除", systemImage: "trash", role: .destructive) {
                    editor.editTrack(id) { $0.notes.removeAll { $0.id == n.id } }; picked = nil
                }.labelStyle(.iconOnly)
            } else {
                Text(tool == .choose ? "囲むか、上の目盛りを横になぞると選べます。続けて囲むと追加" : editingMode ? "空いた所をタップで追加、音符をドラッグで移動、右端で長さ" : "ドラッグで移動、2本指で拡大、目盛りをタップで再生位置")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.frame(height: 36).padding(.horizontal, 10)
    }

    /// 音符が見える位置へ動かす
    private func focus() {
        guard let n = track?.notes, !n.isEmpty else { return }
        top = Double(n.map(\.pitch).max()! + 3)
        left = max(0, floor(n.map(\.beat).min()! / 4) * 4)
    }
    private func change(_ t: UUID, _ n: UUID, _ f: (inout Note) -> Void) {
        editor.editTrack(t) { tr in if let i = tr.notes.firstIndex(where: { $0.id == n }) { f(&tr.notes[i]) } }
    }
    private func rect(_ n: Note) -> CGRect {
        CGRect(x: keyW + (n.beat - left) * beatW, y: ruler + (top - Double(n.pitch)) * rowH, width: max(3, n.length * beatW), height: rowH)
    }
    private func snapped(_ b: Double) -> Double { snap > 0 ? (b / snap).rounded() * snap : b }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0).onChanged { g in
            if zooming { return }
            if !active { active = true; origin = (left, top, beatW, rowH); begin(g.startLocation) }
            let dx = Double(g.translation.width), dy = Double(g.translation.height)
            switch grab {
            case .scroll:
                left = max(0, origin.left - dx / beatW)
                top = min(127, max(12, origin.top + dy / rowH))
            case .move:
                if let n = note, hypot(dx, dy) > 4 {
                    var d = n
                    d.beat = max(0, n.beat + (abs(dx) > 4 ? snapped(n.beat + dx / beatW) - n.beat : 0))
                    d.pitch = max(0, min(127, n.pitch - Int((dy / rowH).rounded())))
                    draft = d
                }
            case .resize:
                if let n = note, abs(dx) > 2 {
                    var d = n
                    d.length = max(snap > 0 ? snap : 0.02, snapped(n.beat + n.length + dx / beatW) - n.beat)
                    draft = d
                }
            case .box, .span:
                if hypot(dx, dy) > 6 {
                    let a = g.startLocation, b = g.location, whole = grab == .span
                    let y0 = whole ? CGFloat(ruler) : min(a.y, b.y), y1 = whole ? CGFloat(4000) : max(a.y, b.y)
                    box = CGRect(x: min(a.x, b.x), y: y0, width: abs(b.x - a.x), height: y1 - y0)
                }
            case .all: if hypot(dx, dy) > 4 { push = (snapped(dx / beatW), -Int((dy / rowH).rounded())) }
            case .none, .add, .seek: break
            }
        }.onEnded { g in
            defer { active = false; grab = .none; draft = nil; box = nil; push = (0, 0) }
            if zooming { return }
            let tap = hypot(g.translation.width, g.translation.height) < 8
            let beat = left + (Double(g.location.x) - keyW) / beatW
            let row = top - (Double(g.location.y) - ruler) / rowH
            switch grab {
            case .box, .span, .all:
                if tap {
                    if grab == .span { editor.seek(editor.project.seconds(max(0, beat))) }
                    else if let n = hit(g.location) { if chosen.remove(n.id) == nil { chosen.insert(n.id) } }
                    else { chosen = [] }
                } else if grab == .all { shift(push.pitch, push.beat) }
                else if let q = box {
                    // 時間でなぞったときは、画面の上下に隠れた音符も入れる
                    let a = left + (Double(q.minX) - keyW) / beatW, b = left + (Double(q.maxX) - keyW) / beatW
                    for n in track?.notes ?? [] where grab == .span ? (n.beat >= a - 1e-6 && n.beat < b) : rect(n).intersects(q) { chosen.insert(n.id) }
                }
            case .seek: editor.seek(editor.project.seconds(max(0, beat)))
            case .add where tap:
                guard let id = editor.selected else { return }
                let len = snap > 0 ? snap : 0.25
                let b = snap > 0 ? floor(beat / snap) * snap : beat
                let n = Note(beat: max(0, b), length: len, pitch: max(0, min(127, Int(row.rounded(.up)))))
                editor.editTrack(id) { $0.notes.append(n) }; picked = n.id; editor.play(n.pitch, in: id)
            case .scroll where tap:
                if Double(g.location.x) < keyW { if let id = editor.selected { editor.play(max(0, min(127, Int(row.rounded(.up)))), in: id) } }
                else { picked = hit(g.location)?.id; if let n = note, let id = editor.selected { editor.play(n.pitch, in: id) } }
            case .move, .resize:
                if let id = editor.selected {
                    if let d = draft { if d.pitch != note?.pitch { editor.play(d.pitch, in: id) }; change(id, d.id) { $0 = d } } else if tap, let n = note { editor.play(n.pitch, in: id) }
                }
            default: break
            }
        }
    }
    private func hit(_ p: CGPoint) -> Note? {
        track?.notes.last { rect($0).insetBy(dx: -6, dy: -2).contains(p) }
    }
    private func begin(_ p: CGPoint) {
        if tool == .choose, p.x > keyW {
            grab = p.y < ruler ? .span : hit(p).map { chosen.contains($0.id) } == true ? .all : .box
            return
        }
        if p.y < ruler { grab = .seek; return }
        guard editingMode, p.x > keyW else { grab = .scroll; return }
        if let n = hit(p) {
            picked = n.id
            let r = rect(n)
            grab = p.x > r.maxX - min(14, r.width * 0.35) ? .resize : .move
        } else { grab = .add }
    }
    private func zoom(_ size: CGSize) -> some Gesture {
        MagnifyGesture().onChanged { g in
            if editingMode { return }
            if !zooming { zooming = true; box = nil; origin = (left, top, beatW, rowH) }
            let px = max(0, Double(g.startLocation.x) - keyW)
            let at = origin.left + px / origin.beatW
            beatW = max(4, min(400, origin.beatW * Double(g.magnification)))
            left = max(0, at - px / beatW)
        }.onEnded { _ in zooming = false; active = false }
    }

    private func draw(_ ctx: GraphicsContext, _ s: CGSize) {
        let w = Double(s.width), h = Double(s.height)
        let rows = Int(h / rowH) + 2, last = left + (w - keyW) / beatW
        var grid = ctx
        grid.clip(to: Path(CGRect(x: keyW, y: ruler, width: w - keyW, height: h - ruler)))
        let first = Int(top.rounded(.up))
        for k in 0..<rows {
            let p = first - k
            if p < 0 || p > 127 { continue }
            let y = ruler + (top - Double(p)) * rowH
            let black = [1, 3, 6, 8, 10].contains(p % 12)
            grid.fill(Path(CGRect(x: keyW, y: y, width: w, height: rowH - 0.5)), with: .color(Color(white: black ? 0.09 : 0.15)))
        }
        if snap > 0, snap * beatW > 7 {
            var b = floor(left / snap) * snap
            while b < last { line(grid, b, s, 0.24); b += snap }
        }
        for b in editor.project.bars(until: last) where b >= left - 1 { line(grid, b, s, 0.55) }
        for n in track?.notes ?? [] {
            var v = draft?.id == n.id ? draft! : n
            let on = chosen.contains(n.id)
            if on { v.beat += push.beat; v.pitch += push.pitch }
            let r = rect(v)
            if r.maxX < keyW || r.minX > s.width { continue }
            let path = Path(roundedRect: r.insetBy(dx: 0.5, dy: 1), cornerRadius: 3)
            grid.fill(path, with: .color(on ? .yellow : n.id == picked && chosen.isEmpty ? .orange : .cyan.opacity(0.35 + 0.65 * v.velocity)))
            if let l = v.lyric, r.width > 9, rowH > 8 { grid.draw(Text(l).font(.system(size: min(13, rowH * 0.85), weight: .bold)).foregroundStyle(.black), at: CGPoint(x: r.minX + 3, y: r.midY), anchor: .leading) }
        }
        if let q = box { grid.fill(Path(q), with: .color(.yellow.opacity(0.15))); grid.stroke(Path(q), with: .color(.yellow), lineWidth: 1) }
        // 鍵盤
        var keys = ctx
        keys.clip(to: Path(CGRect(x: 0, y: ruler, width: keyW, height: h - ruler)))
        for k in 0..<rows {
            let p = first - k
            if p < 0 || p > 127 { continue }
            let y = ruler + (top - Double(p)) * rowH
            let black = [1, 3, 6, 8, 10].contains(p % 12)
            keys.fill(Path(CGRect(x: 0, y: y, width: keyW - 1, height: rowH - 0.5)), with: .color(black ? .black : Color(white: 0.85)))
            if p % 12 == 0 { keys.draw(Text(noteName(p)).font(.caption2).foregroundStyle(.black), at: CGPoint(x: keyW / 2, y: y + rowH / 2)) }
        }
        // 目盛り
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: ruler)), with: .color(Color(white: 0.2)))
        var free = -100.0
        for (i, b) in editor.project.bars(until: last).enumerated() where b >= left {
            let x = keyW + (b - left) * beatW
            if x - free < 30 { continue }
            free = x
            ctx.draw(Text("\(i + 1)").font(.caption2), at: CGPoint(x: x + 3, y: ruler / 2), anchor: .leading)
        }
    }
    private func line(_ ctx: GraphicsContext, _ b: Double, _ s: CGSize, _ w: Double) {
        ctx.fill(Path(CGRect(x: keyW + (b - left) * beatW, y: ruler, width: 1, height: Double(s.height))), with: .color(Color(white: w)))
    }
}
