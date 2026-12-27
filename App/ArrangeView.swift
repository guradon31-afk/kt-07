import SwiftUI

struct ArrangeView: View {
    let editor: Editor
    private enum Tool: Hashable { case scroll, edit, select }
    private enum Grab { case none, scroll, seek, move, left, right, fadeIn, fadeOut, box }
    private struct Sheet: Identifiable { let id = UUID(); let ids: Set<UUID> }
    @State private var tool = Tool.scroll
    @State private var snap = 0.25
    @State private var left = 0.0
    @State private var top = 0.0             // 縦の位置（pt）
    @State private var beatW = 30.0
    @State private var grab = Grab.none
    @State private var active = false
    @State private var zooming = false
    @State private var origin = (left: 0.0, top: 0.0, beatW: 0.0)
    @State private var target: UUID?
    @State private var draft: [UUID: Item] = [:]
    @State private var rowShift = 0
    @State private var box: CGRect?
    @State private var sheet: Sheet?
    @State private var files = false
    @State private var height = 300.0
    private let head = 72.0, ruler = 26.0, rowH = 74.0

    private var tracks: [Track] { editor.project.tracks }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Menu("追加", systemImage: "plus") {
                    Section("切り出した素材") { ForEach(editor.project.clips) { c in Button(c.name) { editor.place(clip: c) } } }
                    Section("読み込み済みのファイル") { ForEach(editor.project.media) { m in Button(m.name) { editor.place(media: m) } } }
                    Button("新しいファイルを選ぶ") { files = true }
                }
                Spacer()
                Picker("吸着", selection: $snap) {
                    Text("1小節").tag(4.0); Text("1/4").tag(1.0); Text("1/8").tag(0.5); Text("1/16").tag(0.25); Text("1/32").tag(0.125)
                    Text("3連1/8").tag(1.0 / 3); Text("3連1/16").tag(1.0 / 6); Text("なし").tag(0.0)
                }
                Picker("操作", selection: $tool) {
                    Text("移動").tag(Tool.scroll); Text("編集").tag(Tool.edit); Text("範囲").tag(Tool.select)
                }.pickerStyle(.segmented).frame(width: 160)
            }.padding(.horizontal, 8)
            GeometryReader { g in
                ZStack {
                    Canvas { ctx, s in draw(ctx, s) }
                    TimelineView(.animation(paused: !editor.playing)) { tl in
                        let _ = (tl.date, editor.cursor)
                        Canvas { ctx, s in
                            let x = head + (editor.project.beat(editor.player.seconds) - left) * beatW
                            if x >= head { ctx.fill(Path(CGRect(x: x, y: 0, width: 1.5, height: Double(s.height))), with: .color(.red)) }
                        }
                    }.allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .gesture(drag)
                .simultaneousGesture(zoom)
                .onAppear { height = Double(g.size.height) }
                .onChange(of: g.size.height) { _, h in height = Double(h) }
            }
            .clipped()
            controls
        }
        .sheet(item: $sheet) { s in ItemSheet(editor: editor, ids: s.ids) }
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie, .audio]) { r in
            guard case .success(let u) = r else { return }
            Task { if let m = await editor.addMedia(u) { editor.place(media: m) } }
        }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            if editor.picked.isEmpty {
                Text(hint).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("分割", systemImage: "scissors") { editor.splitPicked() }
            } else {
                Text("\(editor.picked.count)個").font(.caption).monospacedDigit()
                Button("設定", systemImage: "slider.horizontal.3") { sheet = Sheet(ids: editor.picked) }.labelStyle(.titleAndIcon).buttonStyle(.borderedProminent)
                Spacer()
                Button("分割", systemImage: "scissors") { editor.splitPicked() }
                Button("複製", systemImage: "plus.square.on.square") { editor.duplicatePicked() }
                Button("削除", systemImage: "trash", role: .destructive) { editor.deletePicked() }
                Button("選択を外す", systemImage: "xmark") { editor.picked = [] }
            }
        }.labelStyle(.iconOnly).frame(height: 40).padding(.horizontal, 10)
    }
    private var hint: String {
        switch tool {
        case .scroll: return "ドラッグで移動、2本指で拡大、タップで選択"
        case .edit: return "ドラッグで移動、両端で長さ、上の角でフェード"
        case .select: return "囲んで選択、タップで追加・解除"
        }
    }

    // MARK: 座標

    private func x(_ beat: Double) -> Double { head + (beat - left) * beatW }
    private func y(_ row: Int) -> Double { ruler + Double(row) * rowH - top }
    private func rowAt(_ p: CGPoint) -> Int? {
        let r = Int(((Double(p.y) - ruler + top) / rowH).rounded(.down))
        return tracks.indices.contains(r) ? r : nil
    }
    private func rect(_ i: Item, _ row: Int) -> CGRect { CGRect(x: x(i.beat), y: y(row) + 2, width: max(3, i.length * beatW), height: rowH - 4) }
    private func hit(_ p: CGPoint) -> Item? {
        guard Double(p.x) > head, let r = rowAt(p) else { return nil }
        return tracks[r].items.sorted { $0.beat < $1.beat }.last { rect($0, r).insetBy(dx: -4, dy: 0).contains(p) }
    }
    private func snapped(_ b: Double) -> Double { snap > 0 ? (b / snap).rounded() * snap : b }

    // MARK: 操作

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0).onChanged { g in
            if zooming { return }
            if !active { active = true; origin = (left, top, beatW); begin(g.startLocation) }
            let dx = Double(g.translation.width), dy = Double(g.translation.height)
            if grab == .scroll {
                left = max(0, origin.left - dx / beatW)
                top = max(0, min(max(0, Double(tracks.count) * rowH + ruler - height + 40), origin.top - dy))
            } else if grab == .box {
                let a = g.startLocation, b = g.location
                box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            } else if hypot(dx, dy) > 4 { change(dx, dy) }
        }.onEnded { g in
            defer { active = false; grab = .none; draft = [:]; box = nil; rowShift = 0 }
            if zooming { return }
            if hypot(Double(g.translation.width), Double(g.translation.height)) < 6 { tap(g.location); return }
            if grab == .box, let b = box {
                for (r, t) in tracks.enumerated() { for i in t.items where rect(i, r).intersects(b) { editor.picked.insert(i.id) } }
            } else if !draft.isEmpty { commit() }
        }
    }
    private func tap(_ p: CGPoint) {
        if Double(p.y) < ruler {
            if Double(p.x) > head { editor.seek(editor.project.seconds(max(0, left + (Double(p.x) - head) / beatW))) }
            return
        }
        if let r = rowAt(p) { editor.selected = tracks[r].id }
        if let i = hit(p) {
            if tool == .select { if editor.picked.contains(i.id) { editor.picked.remove(i.id) } else { editor.picked.insert(i.id) } }
            else { editor.picked = [i.id] }
        } else if Double(p.x) <= head, let r = rowAt(p), tool == .select {
            editor.picked.formUnion(tracks[r].items.map(\.id))      // 見出しをタップでトラック全部
        } else if tool != .select { editor.picked = [] }
    }
    private func begin(_ p: CGPoint) {
        grab = .none; target = nil
        if Double(p.y) < ruler { return }
        if Double(p.x) <= head || tool == .scroll { grab = .scroll; return }
        if tool == .select { grab = .box; return }
        guard let i = hit(p), let row = rowAt(p) else { grab = .scroll; return }
        if !editor.picked.contains(i.id) { editor.picked = [i.id] }
        editor.selected = tracks[row].id
        if i.lock { return }
        target = i.id; grab = .move
        let r = rect(i, row), px = Double(p.x), l = Double(r.minX), w = Double(r.width)
        if w < 24 { return }
        if Double(p.y) < Double(r.minY) + 24 {
            // 上の角：今のフェードの端、または角の近く
            let sec = editor.project.seconds(i.beat + i.length) - editor.project.seconds(i.beat)
            let a = l + i.fadeIn.length / sec * w, b = l + w - i.fadeOut.length / sec * w
            let near = min(22, w * 0.3)
            if abs(px - a) < near || abs(px - b) < near { grab = abs(px - a) <= abs(px - b) ? .fadeIn : .fadeOut; return }
        }
        let edge = min(16, w * 0.25)
        if px < l + edge { grab = .left } else if px > l + w - edge { grab = .right }
    }
    private func change(_ dx: Double, _ dy: Double) {
        let p = editor.project, d = dx / beatW
        let all = editor.pickedItems.filter { !$0.lock }
        guard let main = all.first(where: { $0.id == target }) else { return }
        var out: [UUID: Item] = [:]
        switch grab {
        case .move:
            // スナップオフセットの位置をグリッドに合わせる
            let mark = p.beat(p.seconds(main.beat) + main.snapOffset) - main.beat
            var move = abs(dx) > 4 ? snapped(main.beat + mark + d) - main.beat - mark : 0
            move = max(move, -(all.map(\.beat).min() ?? 0))
            for var i in all { i.beat += move; out[i.id] = i }
            let want = Int((dy / rowH).rounded())
            let rows = tracks.indices.filter { r in tracks[r].items.contains { out[$0.id] != nil } }
            rowShift = rows.allSatisfy { tracks.indices.contains($0 + want) && tracks[$0 + want].mode == .items } ? want : 0
        case .left:
            let to = snapped(main.beat + d) - main.beat
            for i in all { out[i.id] = p.trimmedStart(i, to: i.beat + to) }
        case .right:
            let to = snapped(main.beat + main.length + d) - main.beat - main.length
            for var i in all { i.length = max(0.01, i.length + to); out[i.id] = i }
        case .fadeIn, .fadeOut:
            for var i in all {
                let len = p.seconds(i.beat + i.length) - p.seconds(i.beat)
                let s = p.seconds(main.beat + main.length) - p.seconds(main.beat)
                let sec = dx / max(1, main.length * beatW) * s
                if grab == .fadeIn { i.fadeIn.length = max(0, min(len, main.fadeIn.length + sec)) }
                else { i.fadeOut.length = max(0, min(len, main.fadeOut.length - sec)) }
                out[i.id] = i
            }
        default: break
        }
        draft = out
    }
    private func commit() {
        let d = draft, shift = rowShift
        editor.edit { p in
            var moved: [(Int, Item)] = []
            for t in p.tracks.indices {
                if shift != 0 {
                    for i in p.tracks[t].items { if let n = d[i.id] { moved.append((t + shift, n)) } }
                    p.tracks[t].items.removeAll { d[$0.id] != nil }
                } else {
                    for i in p.tracks[t].items.indices { if let n = d[p.tracks[t].items[i].id] { p.tracks[t].items[i] = n } }
                }
            }
            for (t, i) in moved where p.tracks.indices.contains(t) { p.tracks[t].items.append(i) }
        }
    }
    private var zoom: some Gesture {
        MagnifyGesture().onChanged { g in
            if tool != .scroll { return }
            if !zooming { zooming = true; origin = (left, top, beatW) }
            let px = max(0, Double(g.startLocation.x) - head), at = origin.left + px / origin.beatW
            beatW = max(2, min(1200, origin.beatW * Double(g.magnification)))
            left = max(0, at - px / beatW)
        }.onEnded { _ in zooming = false; active = false }
    }

    // MARK: 描画

    private func draw(_ ctx: GraphicsContext, _ s: CGSize) {
        let w = Double(s.width), h = Double(s.height), last = left + (w - head) / beatW
        var body = ctx
        body.clip(to: Path(CGRect(x: head, y: ruler, width: w - head, height: h - ruler)))
        for (r, t) in tracks.enumerated() where y(r) < h && y(r) + rowH > ruler {
            body.fill(Path(CGRect(x: head, y: y(r), width: w, height: rowH - 1)), with: .color(Color(white: t.id == editor.selected ? 0.2 : 0.14)))
        }
        let bars = editor.project.bars(until: last)
        if snap > 0, snap * beatW > 9 {
            var b = floor(left / snap) * snap
            while b < last { body.fill(Path(CGRect(x: x(b), y: ruler, width: 0.5, height: h)), with: .color(Color(white: 0.3))); b += snap }
        }
        for b in bars where b >= left && beatW > 6 { body.fill(Path(CGRect(x: x(b), y: ruler, width: 1, height: h)), with: .color(Color(white: 0.45))) }

        // ドラッグ中の内容を反映した形で描く
        var shown = editor.project
        if !draft.isEmpty {
            var moved: [(Int, Item)] = []
            for t in shown.tracks.indices {
                for i in shown.tracks[t].items { if let n = draft[i.id] { moved.append((t + rowShift, n)) } }
                shown.tracks[t].items.removeAll { draft[$0.id] != nil }
            }
            for (t, i) in moved where shown.tracks.indices.contains(t) { shown.tracks[t].items.append(i) }
        }
        for (r, t) in shown.tracks.enumerated() where y(r) < h && y(r) + rowH > ruler {
            if t.mode == .items {
                for p in shown.placed(t) where x(p.item.beat) < w && x(p.item.beat + p.item.length) > head { item(body, p, r, w) }
            } else {
                notes(body, t, r, w)
            }
        }
        if let box { body.stroke(Path(box), with: .color(.yellow), lineWidth: 1) }

        var side = ctx
        side.clip(to: Path(CGRect(x: 0, y: ruler, width: head, height: h - ruler)))
        for (r, t) in tracks.enumerated() where y(r) < h && y(r) + rowH > ruler {
            let on = t.id == editor.selected
            side.fill(Path(CGRect(x: 0, y: y(r), width: head - 1, height: rowH - 1)), with: .color(on ? Color.accentColor.opacity(0.6) : Color(white: 0.24)))
            side.draw(Text(t.name).font(.caption2), in: CGRect(x: 4, y: y(r) + 6, width: head - 8, height: rowH - 30))
            let tags = (t.mute ? "M " : "") + (t.solo ? "S " : "") + (t.fadeOn ? "F" : "")
            side.draw(Text(tags).font(.caption2.bold()).foregroundStyle(.yellow), at: CGPoint(x: 4, y: y(r) + rowH - 12), anchor: .leading)
        }
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: ruler)), with: .color(Color(white: 0.2)))
        var free = -100.0
        for (i, b) in bars.enumerated() where b >= left {
            if x(b) - free < 30 { continue }
            free = x(b)
            ctx.draw(Text("\(i + 1)").font(.caption2), at: CGPoint(x: x(b) + 3, y: ruler / 2), anchor: .leading)
        }
        if tracks.isEmpty { ctx.draw(Text("左上の「追加」から音声を置けます").foregroundStyle(.secondary), at: CGPoint(x: w / 2, y: h / 2)) }
    }

    private func notes(_ ctx: GraphicsContext, _ t: Track, _ row: Int, _ w: Double) {
        if t.mode == .song {
            ctx.draw(Text("曲をそのまま流すトラック").font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: head + 8, y: y(row) + rowH / 2), anchor: .leading)
            return
        }
        guard let lo = t.notes.map(\.pitch).min(), let hi = t.notes.map(\.pitch).max() else { return }
        let step = (rowH - 14) / Double(max(12, hi - lo + 1))
        for n in t.notes where x(n.beat) < w && x(n.beat + n.length) > head {
            let r = CGRect(x: x(n.beat), y: y(row) + 6 + Double(hi - n.pitch) * step, width: max(1, n.length * beatW - 1), height: max(1.5, step))
            ctx.fill(Path(r), with: .color(.cyan.opacity(0.7)))
        }
    }

    private func item(_ ctx: GraphicsContext, _ p: Placed, _ row: Int, _ w: Double) {
        let i = p.item, on = editor.picked.contains(i.id)
        guard p.length > 0 else { return }
        let end = editor.project.beat(p.start + p.length)
        let r = CGRect(x: x(i.beat), y: y(row) + 2, width: max(2, (end - i.beat) * beatW), height: rowH - 4)
        ctx.fill(Path(r), with: .color(i.mute ? Color(white: 0.3) : i.isEmpty ? Color(white: 0.38) : Color(red: 0.55, green: 0.62, blue: 0.6)))
        let pxs = Double(r.width) / p.length          // 1秒あたりの幅
        if !i.isEmpty { wave(ctx, p, r, pxs, w) }
        for (f, rising) in [(p.fadeIn, true), (p.fadeOut, false)] where f.length * pxs > 1.5 {
            let fw = f.length * pxs
            let q = CGRect(x: rising ? Double(r.minX) : Double(r.maxX) - fw, y: Double(r.minY), width: fw, height: Double(r.height))
            ctx.fill(fadePath(f, in: q, rising: rising, closed: true), with: .color(.black.opacity(0.3)))
            ctx.stroke(fadePath(f, in: q, rising: rising), with: .color(Color(red: 0.75, green: 0.05, blue: 0.15)), lineWidth: 1.5)
        }
        ctx.stroke(Path(r.insetBy(dx: 0.5, dy: 0.5)), with: .color(on ? .orange : .black), lineWidth: on ? 2 : 0.8)
        if r.width > 34 {
            var inner = ctx
            inner.clip(to: Path(r))
            let pitch = i.take.pitch == 0 ? "" : String(format: " %+g", i.take.pitch)
            let name = (i.lock ? "🔒" : "") + (i.isEmpty ? "空" : i.take.name) + pitch
            inner.draw(Text(name).font(.system(size: 10)).foregroundStyle(.white), at: CGPoint(x: max(Double(r.minX), head) + 4, y: Double(r.minY) + 8), anchor: .leading)
        }
    }

    private func wave(_ ctx: GraphicsContext, _ p: Placed, _ r: CGRect, _ pxs: Double, _ w: Double) {
        let t = p.item.take
        guard let g = editor.project.region(t), let peaks = editor.peaks[g.media] else { return }
        let gain = pow(10, (t.volume + p.item.volume) / 20), mid = Double(r.midY), half = Double(r.height) / 2 - 2
        let from = max(0, Int(head - Double(r.minX))), to = min(Int(r.width), Int(w - Double(r.minX)))
        guard from < to else { return }
        let per = t.speed / pxs                        // 1pt分のソース秒数
        let count = max(1, min(4000, Int(per * 1000)))
        var path = Path()
        for px in from..<to {
            var q = t.offset + Double(px) * per
            if p.item.loop { q = q.truncatingRemainder(dividingBy: g.length); if q < 0 { q += g.length } }
            if q < 0 || q >= g.length { continue }
            let at = Int((g.start + (t.reverse ? g.length - q - per : q)) * 1000)
            var v: Float = 0
            for k in stride(from: max(0, at), to: min(peaks.count, at + count), by: max(1, count / 24)) { v = max(v, peaks[k]) }
            let f = fadeGain(Double(px) / pxs, p.length, p.fadeIn, p.fadeOut)
            let a = max(0.5, min(1, Double(v) * gain * f) * half)
            path.addRect(CGRect(x: Double(r.minX) + Double(px), y: mid - a, width: 1, height: a * 2))
        }
        ctx.fill(path, with: .color(Color(white: 0.12)))
    }
}
