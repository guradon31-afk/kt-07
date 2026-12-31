import SwiftUI

/// 素材の声を、時間・音程・音量・声質の線で加工する画面
struct VoiceEditor: View {
    let editor: Editor
    let url: URL
    @Binding var clip: Clip
    let guides: [Guide]
    @State private var guide: UUID?
    @State private var octave = 0
    @Environment(\.dismiss) private var dismiss

    private enum Page: Int { case time, pitch, gain, formant }
    private enum Tool: Hashable { case line, pen, erase, move, pick }
    /// 音程の作り方が同じなら、声の解析を使い回す
    private struct Heard: Hashable { var fill: Bool; var force: [Int8]?; init(_ e: VoiceEdit) { fill = e.fill; force = e.force } }
    @State private var page = Page.time
    @State private var tool = Tool.line
    @State private var snap = true
    @State private var edit: VoiceEdit
    @State private var past: [VoiceEdit] = []
    @State private var future: [VoiceEdit] = []
    @State private var source: Stereo?
    @State private var track = PitchTrack(f0: [])        // 検出した元の音程
    @State private var voices: [Heard: Voice] = [:]      // 音程のある所の決め方で別
    @State private var range: ClosedRange<Int>?          // 音程画面で選んだ範囲（元の音の5msごと）
    @State private var output: Stereo?
    @State private var shape: [Float] = []               // 加工後の波形（1msごと）
    @State private var left = 0.0
    @State private var span = 1.0
    @State private var low = 48.0                        // 音程画面の下端と幅
    @State private var tall = 24.0
    @State private var cursor = 0.0
    @State private var playedAt: Date?
    @State private var began: CGPoint?
    @State private var dead: CGPoint?
    @State private var zooming = false
    @State private var origin = (left: 0.0, span: 0.0, low: 0.0, tall: 0.0)
    @State private var before: VoiceEdit?
    @State private var grabbed: Int?
    @State private var picked: Int?
    @State private var lastAt: (Int, Float)?
    @State private var seconds = 3.0
    @State private var asking = false
    @State private var tidy: Tidy?                       // 音程をまとめて整えている途中
    @State private var tidyFrom: VoiceEdit?
    @State private var power = 5.0
    @State private var tonic = 0
    @State private var mode = 0
    @State private var seed: UInt64 = 1
    @State private var error: String?

    init(editor: Editor, url: URL, clip: Binding<Clip>, guides: [Guide] = []) {
        self.editor = editor; self.url = url; _clip = clip; self.guides = guides
        _guide = State(initialValue: guides.first?.id); _page = State(initialValue: guides.isEmpty ? .time : .pitch)
        let c = clip.wrappedValue
        _edit = State(initialValue: c.edit?.fitted(start: c.start, end: c.end) ?? VoiceEdit(start: c.start, end: c.end))
    }

    /// お手本のMIDI（オクターブの調整を入れたもの）
    private var model: [SentNote] { (guides.first { $0.id == guide }?.notes ?? []).map { SentNote(start: $0.start, end: $0.end, pitch: $0.pitch + Double(octave * 12)) } }
    private var f0: [Double] { edit.heard(track).f0 }

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                Picker("画面", selection: $page) {
                    Text("時間").tag(Page.time); Text("音程").tag(Page.pitch); Text("音量").tag(Page.gain); Text("声質").tag(Page.formant)
                }.pickerStyle(.segmented).disabled(tidy != nil)
                    .onChange(of: page) { _, p in if p != .pitch, tool == .pick { tool = .line } }
                if page != .time {
                    HStack {
                        Picker("道具", selection: $tool) {
                            Text("直線").tag(Tool.line); Text("ペン").tag(Tool.pen); Text("戻す").tag(Tool.erase); Text("移動").tag(Tool.move)
                            if page == .pitch { Text("範囲").tag(Tool.pick) }
                        }.pickerStyle(.segmented)
                        if page == .pitch { Toggle("半音", isOn: $snap).toggleStyle(.button) }
                    }
                }
                GeometryReader { g in
                    ZStack {
                        Canvas { ctx, s in draw(ctx, s) }
                        TimelineView(.animation(paused: playedAt == nil)) { tl in
                            Canvas { ctx, s in
                                let _ = tl.date, t = playedAt == nil ? cursor : cursor + (editor.player.previewed ?? 0)
                                ctx.fill(Path(CGRect(x: x(min(t, edit.outLength), s), y: 0, width: 1.5, height: Double(s.height))), with: .color(.green))
                            }
                        }.allowsHitTesting(false)
                        if source == nil { ProgressView() }
                    }
                    .background(Color(white: 0.08)).contentShape(Rectangle())
                    .gesture(drag(g.size), including: tidy == nil ? .all : .none).simultaneousGesture(zoom(g.size), including: tidy == nil ? .all : .none)
                }
                Text(hint).font(.caption2).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
                if tidy != nil { tidyPanel } else { actions }
                HStack(spacing: 24) {
                    Button("先頭へ", systemImage: "backward.end.fill") { stop(); cursor = 0 }
                    Button("再生", systemImage: playedAt == nil ? "play.fill" : "stop.fill") { playedAt == nil ? play() : stop() }.font(.title2)
                    Button("元の音") { playOriginal() }.labelStyle(.titleOnly).font(.callout)
                    Spacer()
                    Button("取り消す", systemImage: "arrow.uturn.backward") { undo() }.disabled(past.isEmpty || tidy != nil)
                    Button("やり直す", systemImage: "arrow.uturn.forward") { redo() }.disabled(future.isEmpty || tidy != nil)
                }.labelStyle(.iconOnly).padding(.horizontal, 6)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
            .padding(10)
            .navigationTitle("声の加工").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { stop(); dismiss() } }
                ToolbarItem(placement: .principal) { Text(String(format: "%.2f秒 → %.2f秒", edit.length, edit.outLength)).font(.caption).monospacedDigit() }
                ToolbarItem(placement: .confirmationAction) { Button("完了") { endTidy(keep: true); stop(); clip.edit = edit.isPlain ? nil : edit; dismiss() } }
            }
            .task { await load() }
            .task(id: edit) { await rebuild() }
            .task(id: playedAt) {
                guard playedAt != nil else { return }
                try? await Task.sleep(for: .seconds(max(0.05, edit.outLength - cursor) + editor.player.delay))
                if !Task.isCancelled { playedAt = nil }
            }
            .alert("シンセ化", isPresented: $asking) {
                TextField("秒数", value: $seconds, format: .number).keyboardType(.decimalPad)
                Button("実行") { synth() }
                Button("キャンセル", role: .cancel) {}
            } message: { Text("音程を平らに、音量を一定にして、「伸ばし始め」から後ろをこの長さまで伸ばします") }
        }
    }

    private var hint: String {
        switch page {
        case .time: return "右端をドラッグで伸縮。タップで緑の線を置き「点を追加」。ピンクの点を動かすと、その両側だけが伸び縮みします"
        case .pitch where tidy != nil: return tidy?.note ?? ""
        case .pitch where tool == .pick || range != nil: return range == nil ? "横になぞって範囲を選びます。線の切れた所も選べます" : "下のボタンは、選んだ範囲だけに効きます。「音程ありにする」で切れた線がつながり、編集できるようになります"
        case .pitch: return "オレンジ＝元の音程、黄色＝変えた音程" + (model.isEmpty ? "" : "、水色＝お手本のMIDI") + "。直線で横になぞると平らになります。2本指で拡大"
        case .gain: return "なぞった高さが音量の増減（dB）になります"
        case .formant: return "上げると幼い声、下げると太い声になります"
        }
    }

    @ViewBuilder private var actions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                Button("シンセ化", systemImage: "wand.and.stars") { asking = true }.buttonStyle(.borderedProminent)
                switch page {
                case .time:
                    Button("点を追加") { change { e in picked = e.addPoint(out: cursor) } }
                    Button("点を削除") { if let i = picked { change { e in if i < e.warp.count - 1 { e.warp.remove(at: i) } }; picked = nil } }
                        .disabled(picked == nil || picked == edit.warp.count - 1)
                    Button("2倍") { change { $0.setLength($0.outLength * 2) } }
                    Button("時間を元に戻す") { change { $0.warp = [WarpPoint(src: $0.length, out: $0.length)] }; picked = nil }
                case .pitch:
                    if let q = range {
                        Button("音程ありにする", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { mark(1, q) }.tint(.yellow)
                        Button("音程なしにする", systemImage: "nosign") { mark(-1, q) }
                        Button("検出どおりに戻す") { mark(0, q) }
                        Button("選択をやめる", systemImage: "xmark") { range = nil }
                    } else {
                        Button("全体を選ぶ") { tool = .pick; range = 0...max(0, edit.pitch.count - 1) }
                    }
                    if !guides.isEmpty {
                        Button("MIDIに合わせる", systemImage: "pianokeys") { let m = model; change { $0.follow(m) }; aim() }.disabled(model.isEmpty)
                        Menu("お手本") {
                            Picker("お手本のMIDI", selection: $guide) { Text("なし").tag(UUID?.none); ForEach(guides) { g in Text(g.name).tag(UUID?.some(g.id)) } }
                            Button("お手本を1オクターブ上げる") { octave += 1; aim() }
                            Button("お手本を1オクターブ下げる") { octave -= 1; aim() }
                        }
                    }
                    Menu("音程を整える", systemImage: "wand.and.rays") {
                        ForEach(Tidy.allCases) { t in Button(t.label) { begin(t) } }
                    }.disabled(track.f0.isEmpty)
                    Button("平らにする") { flatten() }
                    Button("揺れを半分") { change { $0.reduceWobble(f0, keep: 0.5) } }
                    Menu("ハモリ") {
                        ForEach(HarmonyPlan.Part.allCases) { p in Button(p.label) { harmonize(p.rawValue) } }
                    }
                    Button("半音上") { nudge(1) }
                    Button("半音下") { nudge(-1) }
                    Toggle("途切れを埋める", isOn: Binding(get: { edit.fill }, set: { v in change { $0.fill = v } })).toggleStyle(.button)
                    Button("音程を元に戻す") { change { $0.clear(\.pitch, 0, $0.pitch.count); if range == nil { $0.fill = false; $0.force = nil } } }
                case .gain:
                    Button("音量をそろえる") { if let s = source { change { $0.evenOut(s.mono) } } }
                    Button("音量を元に戻す") { change { $0.clear(\.gain, 0, $0.gain.count) } }
                case .formant:
                    Button("声質を元に戻す") { change { $0.clear(\.formant, 0, $0.formant.count) } }
                }
            }.buttonStyle(.bordered).controlSize(.small)
        }
    }

    /// 強さや音階を動かすと、その場で線と音が変わる
    private var tidyPanel: some View {
        VStack(spacing: 6) {
            HStack {
                Text(tidy?.label ?? "").font(.callout.bold())
                Spacer()
                if tidy == .croak, power > 1.5 { Button("揺り戻しを変える", systemImage: "dice") { seed &+= 1; applyTidy() }.labelStyle(.iconOnly) }
                Button("やめる") { endTidy(keep: false) }
                Button("決定") { endTidy(keep: true) }.buttonStyle(.borderedProminent)
            }.buttonStyle(.bordered).controlSize(.small)
            if let t = tidy, t.top > 0 {
                HStack {
                    Text("強さ \(Int(power))").font(.caption).monospacedDigit().frame(width: 56, alignment: .leading)
                    Slider(value: $power, in: 1...Double(t.top), step: 1).onChange(of: power) { _, _ in applyTidy() }
                }
            }
            if tidy?.scaled == true {
                HStack {
                    Picker("主音", selection: $tonic) { ForEach(0..<12, id: \.self) { Text(String(noteName($0 + 60).filter { !$0.isNumber && $0 != "-" })).tag($0) } }.disabled(mode == 0)
                    Picker("音階", selection: $mode) { ForEach(Kero.shapes.indices, id: \.self) { Text(Kero.shapes[$0].0).tag($0) } }
                    Spacer()
                }.pickerStyle(.menu).controlSize(.small)
                    .onChange(of: tonic) { _, _ in applyTidy() }.onChange(of: mode) { _, _ in applyTidy() }
            }
        }
    }

    // MARK: 編集

    private func begin(_ t: Tidy) { tidyFrom = edit; power = Double(t.usual); tidy = t; applyTidy() }
    private func applyTidy() {
        guard let t = tidy, let from = tidyFrom else { return }
        let shape = Kero.shapes[mode].1, scale = (0..<12).map { (i: Int) -> Bool in shape.contains((i - tonic + 12) % 12) }
        var e = from
        e.tidy(t, from.heard(track).f0, strength: Int(power), scale: scale, seed: seed, in: range)
        edit = e
    }
    private func endTidy(keep: Bool) {
        if let from = tidyFrom { if !keep { edit = from } else if edit != from { remember(from) } }
        tidy = nil; tidyFrom = nil
    }
    private func change(_ f: (inout VoiceEdit) -> Void) {
        var e = edit; f(&e)
        // 範囲を選んでいるときは、その外の音程を変えない
        if page == .pitch, let q = range, e.pitch.count == edit.pitch.count { for k in e.pitch.indices where !q.contains(k) { e.pitch[k] = edit.pitch[k] } }
        guard e != edit else { return }
        remember(edit); edit = e
    }
    private func remember(_ e: VoiceEdit) { past.append(e); if past.count > 60 { past.removeFirst() }; future = [] }
    private func undo() { guard let e = past.popLast() else { return }; future.append(edit); edit = e; picked = nil }
    private func redo() { guard let e = future.popLast() else { return }; past.append(edit); edit = e; picked = nil }
    /// 選んだ範囲を、編集できる（音程あり）・できない（音程なし）に変える
    private func mark(_ v: Int8, _ q: ClosedRange<Int>) {
        change { $0.mark(v, q.lowerBound, q.upperBound); if v < 0 { $0.clear(\.pitch, q.lowerBound, q.upperBound) } }
        if v > 0 { aim() }
    }
    private func flatten() {
        let v = edit.current(f0).enumerated().filter { $0.element > 0 && range?.contains($0.offset) != false }.map(\.element).sorted()
        guard !v.isEmpty else { error = "音程が見つかりません"; return }
        let m = v[v.count / 2]
        change { $0.flatten(to: snap ? m.rounded() : m) }
    }
    private func nudge(_ d: Double) {
        let now = edit.current(f0)
        change { e in for k in e.pitch.indices {
            if e.pitch[k] > 0 { e.pitch[k] += Float(d) } else if k < now.count, now[k] > 0 { e.pitch[k] = Float(now[k] + d) }
        } }
    }
    private func harmonize(_ steps: Int) {
        guard let k = editor.project.guessKey() ?? sung() else { error = "調を推定できません。先にMIDIを読み込んでください"; return }
        change { $0.harmonize(f0, key: k, steps: steps) }
        error = "\(k.label)として合わせました"
        let v = edit.current(f0).filter { $0 > 0 }
        if let lo = v.min(), let hi = v.max() { low = (lo + hi) / 2 - max(8, (hi - lo) / 2 + 3); tall = max(16, hi - lo + 6) }
    }
    /// MIDIがないときは、歌っている音程から調を推定する
    private func sung() -> MusicKey? { MusicKey.detect(edit.current(f0).filter { $0 > 0 }.map { (pitch: Int($0.rounded()), weight: 1) }) }
    private func synth() {
        guard let s = source else { return }
        let v = max(0, clip.vowel - clip.start), n = max(0.1, min(30, seconds))
        change { $0.synthesize(s.mono, track.f0, vowel: v, seconds: n) }
        picked = nil; left = 0; span = edit.outLength * 1.08; page = .time
    }

    // MARK: 音

    private func load() async {
        let u = url, a = clip.start, b = clip.end
        do {
            let (s, t) = try await Task.detachedValue { () async throws -> (Stereo, PitchTrack) in
                let s = try await MediaIO.decode(u, from: a, to: b); return (s, detectPitch(s.mono))
            }
            source = s; track = t
            span = edit.outLength * 1.08
            aim()
            await rebuild()
        } catch { self.error = error.localizedDescription }
    }
    /// 声とお手本の両方が見える高さにする
    private func aim() {
        let v = edit.current(track.f0).filter { $0 > 0 }.sorted(); var all = v.isEmpty ? [] : [v[v.count / 20], v[v.count - 1 - v.count / 20]]
        all += model.filter { $0.start < edit.outLength }.map(\.pitch)
        guard let lo = all.min(), let hi = all.max() else { return }
        tall = min(72, max(16, hi - lo + 6)); low = max(0, min(120 - tall, (lo + hi) / 2 - tall / 2))
    }
    private func rebuild() async {
        guard let s = source else { return }
        try? await Task.sleep(for: .milliseconds(200))
        if Task.isCancelled { return }
        let e = edit, t = track, how = Heard(e), old = voices[how], r = clip.root
        guard let (v, y, p) = try? await Task.detachedValue({ () async throws -> (Voice, Stereo, [Float]) in
            let v = old ?? Voice(s.mono, vowelSeconds: 0, root: r, pitch: e.heard(t))
            let y = render(e, s, v)
            var p = [Float](repeating: 0, count: y.l.count / 48 + 1)
            for i in y.l.indices { p[i / 48] = max(p[i / 48], abs(y.l[i])) }
            return (v, y, p)
        }), !Task.isCancelled else { return }
        if voices.count > 6 { voices = [:] }; voices[how] = v; output = y; shape = p
    }
    private func play() {
        guard let y = output else { return }
        if cursor >= edit.outLength - 0.02 { cursor = 0 }
        start(Array(y.mono.dropFirst(Int(cursor * sampleRate))))
        playedAt = Date()
    }
    private func playOriginal() { if let s = source { stop(); start(s.mono) } }
    private func start(_ x: [Float]) { do { try editor.player.preview(x) } catch { self.error = error.localizedDescription } }
    private func stop() { playedAt = nil; editor.player.stopPreview() }

    // MARK: 操作

    private func x(_ t: Double, _ s: CGSize) -> Double { (t - left) / span * Double(s.width) }
    private func time(_ p: CGPoint, _ s: CGSize) -> Double { left + Double(p.x) / Double(s.width) * span }
    private var bounds: (Double, Double) {
        switch page { case .gain: return (-24, 18); case .formant: return (-12, 12); default: return (low, low + tall) }
    }
    private func value(_ p: CGPoint, _ s: CGSize) -> Float {
        let (a, b) = bounds, v = b - Double(p.y) / Double(s.height) * (b - a)
        return Float(page == .pitch ? (snap ? v.rounded() : v) : max(a, min(b, abs(v) < 0.4 ? 0 : v)))
    }
    private func frame(_ p: CGPoint, _ s: CGSize) -> Int { Int(edit.toSource(max(0, min(edit.outLength, time(p, s)))) / VoiceEdit.step) }
    private var key: WritableKeyPath<VoiceEdit, [Float]> { page == .gain ? \.gain : page == .formant ? \.formant : \.pitch }

    private func drag(_ s: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { g in
            if zooming { dead = g.startLocation }
            if dead == g.startLocation { return }
            if began != g.startLocation {
                began = g.startLocation; origin = (left, span, low, tall); before = edit; lastAt = nil; grabbed = nil
                if page == .time {
                    let px = Double(g.startLocation.x)
                    let gaps: [Double] = edit.warp.map { (p: WarpPoint) -> Double in abs(x(p.out, s) - px) }
                    if let d = gaps.min(), d < 24, let k = gaps.firstIndex(of: d) { grabbed = k; picked = k }
                }
            }
            if hypot(Double(g.translation.width), Double(g.translation.height)) < 5 { return }
            let dt = Double(g.translation.width) / Double(s.width) * span
            if page == .time {
                if let k = grabbed, let b = before { var e = b; e.movePoint(k, to: b.warp[k].out + dt); edit = e } else { left = max(0, origin.left - dt) }
                return
            }
            switch tool {
            case .move:
                left = max(0, origin.left - dt)
                if page == .pitch { low = max(0, min(120 - tall, origin.low + Double(g.translation.height) / Double(s.height) * tall)) }
            case .line:
                guard let b = before else { return }
                var e = b
                e.line(key, (frame(g.startLocation, s), value(g.startLocation, s)), (frame(g.location, s), value(g.location, s)))
                edit = e
            case .pen:
                let now = (frame(g.location, s), value(g.location, s))
                edit.line(key, lastAt ?? (frame(g.startLocation, s), value(g.startLocation, s)), now)
                lastAt = now
            case .pick:
                let last = max(0, edit.pitch.count - 1), a = min(last, max(0, frame(g.startLocation, s))), b = min(last, max(0, frame(g.location, s)))
                range = min(a, b)...max(a, b)
            case .erase:
                let now = frame(g.location, s)
                edit.clear(key, lastAt?.0 ?? frame(g.startLocation, s), now)
                lastAt = (now, 0)
            }
        }.onEnded { g in
            defer { began = nil; dead = nil; before = nil; grabbed = nil; lastAt = nil }
            if zooming || dead == g.startLocation { return }
            if hypot(Double(g.translation.width), Double(g.translation.height)) < 5 {
                stop(); cursor = max(0, min(edit.outLength, time(g.location, s)))
                if page == .time, grabbed == nil { picked = nil }
                if page == .pitch, tool == .pick { range = nil }
                return
            }
            if let b = before, b != edit { remember(b) }
        }
    }
    private func zoom(_ s: CGSize) -> some Gesture {
        MagnifyGesture().onChanged { g in
            if !zooming {
                zooming = true; dead = began
                if let b = before { edit = b }          // 1本目の指で描いた分は取り消す
                before = nil; origin = (left, span, low, tall)
            }
            let ax = Double(g.startAnchor.x), mid = origin.left + origin.span * ax
            span = max(0.05, min(max(1, edit.outLength * 2), origin.span / Double(g.magnification)))
            left = max(0, mid - span * ax)
            if page == .pitch, tool == .move {
                let c = origin.low + origin.tall / 2
                tall = max(5, min(72, origin.tall / Double(g.magnification))); low = max(0, min(120 - tall, c - tall / 2))
            }
        }.onEnded { _ in zooming = false }
    }

    // MARK: 描画

    private func draw(_ ctx: GraphicsContext, _ s: CGSize) {
        let w = Double(s.width), h = Double(s.height)
        // 加工後の波形
        var wave = Path()
        if !shape.isEmpty {
            for px in 0..<Int(w) {
                let a = Int((left + Double(px) / w * span) * 1000), b = max(a + 1, Int((left + Double(px + 1) / w * span) * 1000))
                guard a >= 0, a < shape.count else { continue }
                var v: Float = 0
                for k in stride(from: a, to: min(b, shape.count), by: max(1, (b - a) / 32)) { v = max(v, shape[k]) }
                let y = max(1, Double(min(1, v)) * h * (page == .time ? 0.9 : 0.6))
                wave.addRect(CGRect(x: Double(px), y: (h - y) / 2, width: 1, height: y))
            }
        }
        ctx.fill(wave, with: .color(.white.opacity(page == .time ? 0.75 : 0.14)))
        ctx.fill(Path(CGRect(x: x(edit.outLength, s), y: 0, width: max(0, w - x(edit.outLength, s)), height: h)), with: .color(.black.opacity(0.5)))
        if page == .time {
            let v = edit.toOutput(max(0, clip.vowel - clip.start))
            ctx.fill(Path(CGRect(x: x(v, s), y: 0, width: 1, height: h)), with: .color(.yellow.opacity(0.7)))
            for (k, p) in edit.warp.enumerated() {
                let px = x(p.out, s), on = picked == k
                ctx.fill(Path(CGRect(x: px - (on ? 1.5 : 1), y: 0, width: on ? 3 : 2, height: h)), with: .color(.pink))
                ctx.fill(Path(ellipseIn: CGRect(x: px - 8, y: h / 2 - 8, width: 16, height: 16)), with: .color(on ? .white : .pink))
            }
            // 区間ごとの伸縮率
            var from = WarpPoint(src: 0, out: 0)
            for p in edit.warp {
                let r = (p.out - from.out) / max(0.001, p.src - from.src), a = x(from.out, s), b = x(p.out, s)
                if b - a > 40 { ctx.draw(Text(String(format: "%.2f倍", r)).font(.caption2).foregroundStyle(.pink), at: CGPoint(x: (max(a, 0) + min(b, w)) / 2, y: 12)) }
                from = p
            }
            return
        }
        let (lo, hi) = bounds
        func y(_ v: Double) -> Double { (hi - v) / (hi - lo) * h }
        if page == .pitch {
            for p in Int(lo.rounded(.up))...Int(hi) {
                let c = p % 12 == 0
                ctx.fill(Path(CGRect(x: 0, y: y(Double(p)), width: w, height: c ? 1 : 0.5)), with: .color(.white.opacity(c ? 0.45 : 0.16)))
                if c || h / (hi - lo) > 14 { ctx.draw(Text(noteName(p)).font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: 3, y: y(Double(p)) - 6), anchor: .leading) }
            }
        } else {
            for v in stride(from: lo, through: hi, by: page == .gain ? 6 : 3) {
                ctx.fill(Path(CGRect(x: 0, y: y(v), width: w, height: v == 0 ? 1.5 : 0.5)), with: .color(.white.opacity(v == 0 ? 0.6 : 0.2)))
                ctx.draw(Text(String(format: "%+.0f", v)).font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: 3, y: y(v) - 6), anchor: .leading)
            }
        }
        if page == .pitch, let q = range {
            let a = x(edit.toOutput(Double(q.lowerBound) * VoiceEdit.step), s), b = x(edit.toOutput(Double(q.upperBound + 1) * VoiceEdit.step), s)
            ctx.fill(Path(CGRect(x: a, y: 0, width: max(1, b - a), height: h)), with: .color(.blue.opacity(0.22)))
        }
        func curve(_ n: Int, _ at: (Int) -> Double?) -> Path {
            var path = Path(), open = false
            for k in 0..<n {
                let px = x(edit.toOutput(Double(k) * VoiceEdit.step), s)
                guard px > -20, px < w + 20, let v = at(k) else { open = false; continue }
                if open { path.addLine(to: CGPoint(x: px, y: y(v))) } else { path.move(to: CGPoint(x: px, y: y(v))); open = true }
            }
            return path
        }
        if page == .pitch {
            for n in model where n.start < edit.outLength {
                let a = x(n.start, s), r = CGRect(x: a, y: y(n.pitch + 0.5), width: max(1, x(min(n.end, edit.outLength), s) - a), height: max(3, y(n.pitch - 0.5) - y(n.pitch + 0.5)))
                ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(.cyan.opacity(0.3))); ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(.cyan.opacity(0.7)), lineWidth: 1)
            }
            let f = f0
            ctx.stroke(curve(f.count) { f[$0] > 0 ? midi(f[$0]) : nil }, with: .color(.orange), lineWidth: 1.5)
            // 音程のない所に引いた線は、効かないことが分かるよう薄く描く
            ctx.stroke(curve(edit.pitch.count) { edit.pitch[$0] > 0 ? Double(edit.pitch[$0]) : nil }, with: .color(.yellow.opacity(0.35)), lineWidth: 2.5)
            ctx.stroke(curve(min(f.count, edit.pitch.count)) { edit.pitch[$0] > 0 && f[$0] > 0 ? Double(edit.pitch[$0]) : nil }, with: .color(.yellow), lineWidth: 2.5)
        } else {
            let c = edit[keyPath: key]
            ctx.stroke(curve(c.count) { Double(c[$0]) }, with: .color(.yellow), lineWidth: 2.5)
        }
    }
}
