import SwiftUI

/// 音の成分を見せるための、鳴っているトラック。nilならマスター
struct EQScope {
    let editor: Editor; let track: UUID?
    @MainActor func heard(_ n: Int) -> [Float] { track.map { editor.heard($0, n) } ?? editor.player.heard(n) }
}

/// エフェクト画面の中のイコライザー。動かしている間は手元で描き、指が止まったら音に反映する
struct EQSection: View {
    @Binding var eq: EQ
    var scope: EQScope?
    @State private var draft: EQ
    @State private var sent: EQ
    @State private var pick = 0
    @State private var wide = false
    init(eq: Binding<EQ>, scope: EQScope?) { _eq = eq; self.scope = scope; _draft = State(initialValue: eq.wrappedValue); _sent = State(initialValue: eq.wrappedValue) }
    var body: some View {
        Section {
            EQPanel(eq: $draft, pick: $pick, scope: scope, height: 230, wide: false) { wide = true }
                .listRowInsets(EdgeInsets(top: 10, leading: 8, bottom: 10, trailing: 8))
                .task(id: draft) {
                    if draft == sent { return }
                    try? await Task.sleep(for: .milliseconds(200))
                    if !Task.isCancelled { send() }
                }
                .onChange(of: draft) { _, d in if let s = scope, s.track == nil { s.editor.player.setEQ(d) } }
                .onDisappear { send() }
                .onChange(of: eq) { _, new in if new != sent { sent = new; draft = new; pick = min(pick, max(0, new.bands.count - 1)) } }
                .fullScreenCover(isPresented: $wide) {
                    NavigationStack {
                        ScrollView { EQPanel(eq: $draft, pick: $pick, scope: scope, height: 380, wide: true) { wide = false }.padding(10) }
                            .navigationTitle("イコライザー").navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { send(); wide = false } } }
                    }.preferredColorScheme(.dark)
                }
        } header: { Text("イコライザー") } footer: { Text("番号の点を動かして、高さと量を決めます。2本指で幅、空いた所を2回タップで点を追加、点を2回タップで0dBに戻します" + (scope.map { $0.track == nil } == true ? "。マスターは、動かしている間も音が変わります" : "")) }
    }
    private func send() { if draft != sent { sent = draft; eq = draft } }
}

private struct EQPanel: View {
    @Binding var eq: EQ
    @Binding var pick: Int
    let scope: EQScope?
    let height: Double
    let wide: Bool
    let resize: () -> Void
    @AppStorage("eq.span") private var span = 12.0
    var body: some View {
        VStack(spacing: 10) {
            top
            HStack(spacing: 6) {
                EQGraph(eq: $eq, pick: $pick, scope: scope, span: span, loose: wide).clipShape(.rect(cornerRadius: 6))
                EQGain(value: $eq.gain).frame(width: 38)
            }.frame(height: CGFloat(height)).opacity(eq.on ? 1 : 0.45)
            tabs
            if eq.bands.indices.contains(pick) { panel(pick) }
            HStack {
                Button("追加", systemImage: "plus") { add(Band()) }.disabled(eq.bands.count >= Band.most)
                Button("削除", systemImage: "minus") { let k = pick; pick = max(0, k - 1); eq.bands.remove(at: k) }.disabled(!eq.bands.indices.contains(pick))
                Spacer()
                Button("初期値に戻す") { eq = EQ(); pick = 0 }
            }.buttonStyle(.bordered).font(.callout)
        }
    }
    private func add(_ b: Band) { eq.bands.append(b); pick = eq.bands.count - 1 }

    private var top: some View {
        HStack(spacing: 12) {
            Toggle("使う", isOn: $eq.on).labelsHidden()
            Menu {
                Section("パート別") { ForEach(EQ.parts.indices, id: \.self) { i in Button(EQ.parts[i].name) { load(EQ.parts[i].bands) } } }
                Section("基本") {
                    Button("標準（5バンド）") { load(EQ.five) }
                    Button("11バンド") { load(EQ.eleven) }
                    Button("声の低音を切る") { load([Band(kind: .highPass, freq: 120, width: EQ.round), Band(freq: 300, gain: -2, width: 1.4), Band(freq: 3000, gain: 2, width: 1.4), Band(kind: .highShelf, freq: 9000, gain: 1.5, width: EQ.round)]) }
                    Button("電話の声") { load([Band(kind: .highPass, freq: 400, width: EQ.round), Band(kind: .highPass, freq: 400, width: EQ.round), Band(freq: 1500, gain: 6), Band(kind: .lowPass, freq: 3200, width: EQ.round), Band(kind: .lowPass, freq: 3200, width: EQ.round)]) }
                }
            } label: { Label("プリセット", systemImage: "list.bullet") }
            Spacer()
            if let e = scope?.editor { Button(e.playing ? "停止" : "再生", systemImage: e.playing ? "stop.fill" : "play.fill") { e.toggle() }.labelStyle(.iconOnly) }
            Button("±\(Int(span))dB") { span = span < 9 ? 12 : span < 18 ? 24 : 6 }.monospacedDigit()
            Button(wide ? "小さく" : "大きく", systemImage: wide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", action: resize).labelStyle(.iconOnly)
        }.buttonStyle(.borderless).font(.callout)
    }
    private func load(_ b: [Band]) { eq.bands = b; eq.on = true; pick = 0 }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(eq.bands.indices, id: \.self) { i in
                    Button { pick = i } label: {
                        Text("\(i + 1)").font(.callout.bold()).monospacedDigit().frame(width: 38, height: 32)
                            .background(i == pick ? Color.accentColor : Color(white: 0.24)).foregroundStyle(eq.bands[i].on ? Color.white : Color(white: 0.5))
                    }.buttonStyle(.plain).accessibilityLabel("バンド\(i + 1)")
                    Rectangle().fill(.black).frame(width: 1, height: 32)
                }
            }.clipShape(.rect(cornerRadius: 7))
        }
    }

    /// 選んだ点だけを直す。点の数が変わった直後の、古い番号への書き込みは捨てる
    private func bind<T>(_ i: Int, _ k: WritableKeyPath<Band, T>, _ none: T) -> Binding<T> {
        Binding(get: { eq.bands.indices.contains(i) ? eq.bands[i][keyPath: k] : none }, set: { v in if eq.bands.indices.contains(i) { eq.bands[i][keyPath: k] = v } })
    }
    private func panel(_ i: Int) -> some View {
        let b = eq.bands[i], freq = bind(i, \.freq, 1000), gain = bind(i, \.gain, 0), width = bind(i, \.width, 1)
        return VStack(spacing: 8) {
            HStack {
                Toggle("有効", isOn: bind(i, \.on, true)).fixedSize()
                Spacer()
                Menu {
                    Picker("種類", selection: Binding(get: { b.kind }, set: { k in shape(i, k) })) { ForEach(Band.Kind.allCases) { Text($0.label).tag($0) } }
                } label: { HStack(spacing: 4) { Text(b.kind.label); Image(systemName: "chevron.up.chevron.down").font(.caption) }.padding(.horizontal, 10).padding(.vertical, 6).background(Color(white: 0.28), in: .rect(cornerRadius: 7)) }
            }
            row("周波数", freq, Band.hertz, "%.1f", unit: noteName(Int((69 + 12 * log2(b.freq / 440)).rounded())), slide: scale(freq, Band.hertz))
            row("ゲイン", gain, Band.decibel, "%+.1f", unit: "dB", slide: Binding(get: { (gain.wrappedValue + 24) / 48 }, set: { gain.wrappedValue = (($0 * 48 - 24) * 10).rounded() / 10 })).disabled(!b.kind.gained).opacity(b.kind.gained ? 1 : 0.35)
            row("幅", width, Band.octave, "%.2f", unit: "oct", slide: scale(width, Band.octave))
        }
        .id(i)
        .font(.callout).padding(10).background(Color(white: 0.16), in: .rect(cornerRadius: 9))
    }
    /// 低い所も細かく動かせるように、目盛りを対数にする
    private func scale(_ v: Binding<Double>, _ r: ClosedRange<Double>) -> Binding<Double> {
        let a = log(r.lowerBound), d = log(r.upperBound) - a
        return Binding(get: { (log(max(r.lowerBound, v.wrappedValue)) - a) / d }, set: { v.wrappedValue = min(r.upperBound, exp(a + $0 * d)) })
    }
    private func shape(_ i: Int, _ k: Band.Kind) {
        guard eq.bands.indices.contains(i) else { return }
        let soft: (Band.Kind) -> Bool = { $0 == .lowShelf || $0 == .highShelf || $0 == .lowPass || $0 == .highPass }
        if soft(k) != soft(eq.bands[i].kind) { eq.bands[i].width = soft(k) ? EQ.round : 1 }
        eq.bands[i].kind = k
    }
    private func row(_ name: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ format: String, unit: String, slide: Binding<Double>) -> some View {
        HStack(spacing: 8) {
            Text(name).frame(width: 52, alignment: .leading)
            Slider(value: slide, in: 0...1).accessibilityLabel(name)
            NumberField(value: v, range: r, format: format).multilineTextAlignment(.center).frame(width: 72, height: 30).background(Color.black, in: .rect(cornerRadius: 5))
            Text(unit).font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 30, alignment: .leading)
        }
    }
}

/// 右端の、全体の音量
private struct EQGain: View {
    @Binding var value: Double
    @State private var from: Double?
    var body: some View {
        VStack(spacing: 4) {
            Text("Gain").font(.system(size: 10)).foregroundStyle(.secondary)
            GeometryReader { g in
                let h = max(1, Double(g.size.height) - 24)
                ZStack(alignment: .top) {
                    Capsule().fill(Color(white: 0.3)).frame(width: 4).frame(maxWidth: .infinity, maxHeight: .infinity)
                    Rectangle().fill(Color(white: 0.6)).frame(width: 22, height: 1).offset(y: CGFloat(h / 2 + 12))
                    RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.8)).frame(width: 30, height: 24).overlay(Rectangle().fill(.black).frame(height: 1.5)).offset(y: CGFloat((24 - value) / 48 * h))
                }
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 2).onChanged { d in
                    if from == nil { from = value }
                    value = max(-24, min(24, (((from ?? 0) - Double(d.translation.height) / h * 48) * 10).rounded() / 10))
                }.onEnded { _ in from = nil })
                .onTapGesture(count: 2) { value = 0 }
            }
            Text(String(format: "%+.1f", value)).font(.system(size: 10)).monospacedDigit()
        }
        .accessibilityElement().accessibilityLabel("全体の音量").accessibilityValue(String(format: "%.1fデシベル", value))
        .accessibilityAdjustableAction { value = max(-24, min(24, value + ($0 == .increment ? 1 : -1))) }
    }
}

/// 黒い画面に、音の成分（黄）と、かかり具合（水色）と、番号の点を描く
private struct EQGraph: View {
    @Binding var eq: EQ
    @Binding var pick: Int
    let scope: EQScope?
    let span: Double
    let loose: Bool                 // 点から離れた所をなぞっても、選んだ点を動かせる
    @State private var start: (band: Int, freq: Double, gain: Double)?
    @State private var idle = false
    @State private var breadth: Double?
    @State private var trace = Trace()

    private final class Trace {
        static let hz: [Double] = (0..<200).map { (i: Int) -> Double in 20 * pow(1000, Double(i) / 199) }
        private let tool = Spectrum()
        private var held = [Double](repeating: -160, count: 200), last = Date.distantPast
        /// 上がるときはすぐ、下がるときはゆっくり動かす
        func next(_ x: [Float], _ now: Date, moving: Bool) -> [Double] {
            let v = tool.decibels(x, at: Self.hz), fall = moving ? min(1, max(0, now.timeIntervalSince(last))) * 45 : 1000
            for i in held.indices { held[i] = max(v[i], held[i] - fall) }
            last = now; return held
        }
    }
    private static func place(_ hz: Double, _ w: Double) -> Double { log(hz / 20) / log(1000) * w }

    var body: some View {
        GeometryReader { g in
            let w = max(1, Double(g.size.width)), h = max(1, Double(g.size.height))
            ZStack {
                Color.black
                if let s = scope {
                    let _ = s.editor.cursor
                    TimelineView(.animation(minimumInterval: 0.05, paused: !s.editor.playing)) { t in
                        Canvas { ctx, _ in sound(ctx, s, t.date, w, h) }
                    }
                }
                Canvas { ctx, _ in draw(ctx, w, h) }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { p in
                if let i = near(p, w, h) { pick = i; eq.bands[i].gain = 0 }
                else if eq.bands.count < Band.most { eq.bands.append(Band(freq: hertz(Double(p.x), w), gain: level(Double(p.y), h))); pick = eq.bands.count - 1 }
            }
            .onTapGesture { p in if let i = near(p, w, h) { pick = i } }
            .highPriorityGesture(DragGesture(minimumDistance: 3).onChanged { d in
                if breadth != nil || idle { return }
                if start == nil {
                    guard let i = near(d.startLocation, w, h) ?? (loose && eq.bands.indices.contains(pick) ? pick : nil) else { idle = true; return }
                    pick = i; start = (i, eq.bands[i].freq, eq.bands[i].gain)
                }
                guard let s = start, eq.bands.indices.contains(s.band) else { return }
                let f: Double = s.freq * pow(1000, Double(d.translation.width) / w), k: Double = s.gain - Double(d.translation.height) / h * 2 * span
                eq.bands[s.band].freq = max(20, min(20_000, f))
                if eq.bands[s.band].kind.gained { eq.bands[s.band].gain = (max(-24, min(24, k)) * 10).rounded() / 10 }
            }.onEnded { _ in start = nil; idle = false })
            .simultaneousGesture(MagnifyGesture().onChanged { m in
                guard eq.bands.indices.contains(pick) else { return }
                if breadth == nil {
                    // 2本指を置くまでに動いた分は戻す
                    if let s = start, eq.bands.indices.contains(s.band) { eq.bands[s.band].freq = s.freq; eq.bands[s.band].gain = s.gain }
                    breadth = eq.bands[pick].width
                }
                eq.bands[pick].width = max(0.05, min(4, (breadth ?? 1) * Double(m.magnification)))
            }.onEnded { _ in breadth = nil; start = nil; idle = false })
        }
        .accessibilityElement().accessibilityLabel("イコライザーのグラフ")
    }

    private func hertz(_ x: Double, _ w: Double) -> Double { max(20, min(20_000, 20 * pow(1000, x / w))) }
    private func level(_ y: Double, _ h: Double) -> Double { ((0.5 - y / h) * 2 * span * 10).rounded() / 10 }
    private func height(_ db: Double, _ h: Double) -> Double { (0.5 - db / (2 * span)) * h }
    private func spot(_ b: Band, _ w: Double, _ h: Double) -> CGPoint {
        CGPoint(x: Self.place(b.freq, w), y: max(11, min(h - 11, height(b.kind.gained ? b.gain : 0, h))))
    }
    private func near(_ p: CGPoint, _ w: Double, _ h: Double) -> Int? {
        let all = eq.bands.indices.map { (i: Int) -> (Int, Double) in let s = spot(eq.bands[i], w, h); return (i, hypot(Double(s.x - p.x), Double(s.y - p.y)) - (i == pick ? 4 : 0)) }
        guard let m = all.min(by: { $0.1 < $1.1 }), m.1 < 30 else { return nil }
        return m.0
    }

    /// 上端が0dB、真ん中が-60dB
    private func sound(_ ctx: GraphicsContext, _ s: EQScope, _ now: Date, _ w: Double, _ h: Double) {
        let v = trace.next(s.heard(8192), now, moving: s.editor.playing); var p = Path()
        for (i, d) in v.enumerated() {
            let q = CGPoint(x: Self.place(Trace.hz[i], w), y: min(h + 2, -d / 120 * h))
            if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
        }
        ctx.stroke(p, with: .color(.yellow.opacity(0.85)), lineWidth: 1)
    }
    private func draw(_ ctx: GraphicsContext, _ w: Double, _ h: Double) {
        let grid = Color(white: 0.38), small = Font.system(size: 9)
        for k in [30.0, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10_000] {
            let x = Self.place(k, w); ctx.fill(Path(CGRect(x: x, y: 0, width: 0.7, height: h)), with: .color(k == 100 || k == 1000 || k == 10_000 ? grid : grid.opacity(0.5)))
        }
        for (k, t) in [(50.0, "50"), (100, "100"), (200, "200"), (500, "500"), (1000, "1k"), (2000, "2k"), (5000, "5k"), (10_000, "10k")] {
            ctx.draw(Text(t).font(small).foregroundStyle(Color(white: 0.6)), at: CGPoint(x: Self.place(k, w) - 2, y: h - 2), anchor: .bottomTrailing)
        }
        for k in [-0.5, 0, 0.5] {
            let y = height(k * span, h); ctx.fill(Path(CGRect(x: 0, y: y, width: w, height: 0.8)), with: .color(grid))
            ctx.draw(Text(String(format: "%+.0f", k * span)).font(small).foregroundStyle(Color(white: 0.6)), at: CGPoint(x: 3, y: y - 1), anchor: .bottomLeading)
            if scope != nil { ctx.draw(Text(String(format: "%.0f", k * 60 - 60)).font(small).foregroundStyle(Color.yellow.opacity(0.6)), at: CGPoint(x: w - 3, y: y - 1), anchor: .bottomTrailing) }
        }
        let n = max(2, Int(w / 2)), hz = (0...n).map { (i: Int) -> Double in 20 * pow(1000, Double(i) / Double(n)) }, c = eq.curve(hz), zero = height(0, h)
        var line = Path()
        for i in 0...n { let q = CGPoint(x: Double(i) / Double(n) * w, y: max(-3, min(h + 3, height(c[i], h)))); if i == 0 { line.move(to: q) } else { line.addLine(to: q) } }
        var area = line; area.addLine(to: CGPoint(x: w, y: zero)); area.addLine(to: CGPoint(x: 0, y: zero)); area.closeSubpath()
        ctx.fill(area, with: .color(Color(red: 0, green: 0.62, blue: 0.62).opacity(0.55)))
        ctx.stroke(line, with: .color(.cyan), lineWidth: 1.6)
        // 選んだ点を一番上に描く
        for i in eq.bands.indices.sorted(by: { ($0 == pick ? 1 : 0, $0) < ($1 == pick ? 1 : 0, $1) }) {
            let b = eq.bands[i], s = spot(b, w, h), r = i == pick ? 11.0 : 9.0, on = i == pick
            let color: Color = on ? Color.red : Color.white
            ctx.fill(Path(ellipseIn: CGRect(x: Double(s.x) - r, y: Double(s.y) - r, width: r * 2, height: r * 2)), with: .color(color.opacity(b.on ? 1 : 0.4)))
            ctx.draw(Text("\(i + 1)").font(.system(size: on ? 12 : 10, weight: .bold)).foregroundStyle(on ? Color.white : Color.black), at: s)
        }
        if let s = start, eq.bands.indices.contains(s.band) {
            let b = eq.bands[s.band], p = spot(b, w, h), t = (b.freq < 1000 ? String(format: "%.0f Hz", b.freq) : String(format: "%.2f kHz", b.freq / 1000)) + (b.kind.gained ? String(format: "  %+.1f dB", b.gain) : "")
            ctx.draw(Text(t).font(.system(size: 13, weight: .bold)).foregroundStyle(Color.white), at: CGPoint(x: max(70, min(w - 70, Double(p.x))), y: Double(p.y) > 60 ? Double(p.y) - 40 : Double(p.y) + 40))
        }
    }
}
