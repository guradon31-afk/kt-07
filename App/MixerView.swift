import SwiftUI

func trackColor(_ i: Int) -> Color { Color(hue: (0.56 + Double(i) * 0.618).truncatingRemainder(dividingBy: 1), saturation: 0.55, brightness: 0.8) }

/// 下に並ぶミキサー。配置画面の下段と、全画面のタブの両方で使う
struct MixerView: View {
    let editor: Editor
    @State private var fx: Track?
    @State private var masterFX = false
    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    master
                    ForEach(Array(editor.project.tracks.enumerated()), id: \.element.id) { i, t in strip(i, t).id(t.id) }
                }.padding(.horizontal, 6).padding(.vertical, 4)
            }
            .onChange(of: editor.selected) { _, id in withAnimation { reader.scrollTo(id) } }
        }
        .sheet(isPresented: $masterFX) {
            Form {
                OTTSection(o: Binding(get: { editor.project.ott }, set: { v in editor.edit { $0.ott = v } }))
                ShockSection(shock: Binding(get: { editor.project.shock }, set: { v in editor.edit { $0.shock = v } }))
                PeakSection(peak: Binding(get: { editor.project.peak }, set: { v in editor.edit { $0.peak = v } }))
            }
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $fx) { t in EffectsSheet(editor: editor, id: t.id).presentationDetents([.medium, .large]) }
    }
    private var master: some View {
        VStack(spacing: 4) {
            Fader(value: Binding(get: { editor.project.master }, set: { v in editor.edit { $0.master = v } }),
                  level: { editor.player.masterMeter }, active: editor.playing)
            TrackFlag(text: "FX", label: "マスターのエフェクト", on: !editor.project.shock.isOff || editor.project.peak.on || editor.project.ott.on, color: .green, width: 52, height: 24) { masterFX = true }
            Text("マスター").font(.caption2.bold())
        }
        .frame(width: 70).padding(5).background(Color(white: 0.24), in: .rect(cornerRadius: 6))
    }
    private func strip(_ i: Int, _ t: Track) -> some View {
        VStack(spacing: 4) {
            PanBar(value: Binding(get: { t.pan }, set: { v in editor.editTrack(t.id) { $0.pan = v } }))
            HStack(alignment: .top, spacing: 4) {
                Fader(value: editor.bind(t.id, \.volume, 0), level: { editor.player.meter(i) }, active: editor.playing)
                VStack(spacing: 5) {
                    TrackFlag(text: "M", label: "ミュート", on: t.mute, color: .red) { editor.editTrack(t.id) { $0.mute.toggle() } }
                    TrackFlag(text: "S", label: "ソロ", on: t.solo, color: .yellow) { editor.editTrack(t.id) { $0.solo.toggle() } }
                    TrackFlag(text: "FX", label: "エフェクト", on: t.fx != Effects(), color: .green) { fx = t }
                }
            }
            Text("\(i + 1) \(t.name)").font(.caption2).lineLimit(1).frame(maxWidth: .infinity)
                .padding(.vertical, 2).background(trackColor(i).opacity(0.55), in: .rect(cornerRadius: 3))
                .onTapGesture { editor.selected = t.id }
        }
        .frame(width: 96).padding(5)
        .background(Color(white: t.id == editor.selected ? 0.28 : 0.16), in: .rect(cornerRadius: 6))
    }
}

struct TrackFlag: View {
    let text: String, label: String
    let on: Bool
    let color: Color
    var width: CGFloat = 32
    var height: CGFloat = 28
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(text).font(.caption2.bold()).frame(width: width, height: height)
                .foregroundStyle(on ? Color.black : Color.white)
                .background(on ? color : Color(white: 0.34), in: .rect(cornerRadius: 4))
        }
        .buttonStyle(.plain).accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// 横にドラッグするパン。2回タップで中央
struct PanBar: View {
    @Binding var value: Double
    @State private var from: Double?
    var body: some View {
        GeometryReader { g in
            let w = Double(g.size.width), half = w / 2, size = abs(value) * half
            ZStack(alignment: .leading) {
                Color(white: 0.08)
                Color.orange.opacity(0.7).frame(width: CGFloat(max(2, size))).offset(x: CGFloat(value < 0 ? half - size : half))
                Text(value == 0 ? "中央" : String(format: "%@%.0f", value < 0 ? "左" : "右", abs(value) * 100))
                    .font(.system(size: 10)).frame(maxWidth: .infinity)
            }
            .clipShape(.rect(cornerRadius: 3)).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4).onChanged { d in
                if from == nil { from = value }
                let v = max(-1, min(1, (from ?? 0) + Double(d.translation.width) / half))
                value = abs(v) < 0.06 ? 0 : v
            }.onEnded { _ in from = nil })
            .onTapGesture(count: 2) { value = 0 }
        }
        .frame(height: 20)
        .accessibilityElement().accessibilityLabel("パン").accessibilityValue(String(format: "%.0f", value * 100))
        .accessibilityAdjustableAction { value = max(-1, min(1, value + ($0 == .increment ? 0.1 : -0.1))) }
    }
}

/// 横にドラッグする音量。2回タップで0dB
struct VolumeBar: View {
    @Binding var value: Double
    @State private var from: Double?
    var body: some View {
        GeometryReader { g in
            let w = Double(g.size.width)
            ZStack(alignment: .leading) {
                Color(white: 0.08)
                Color(white: 0.5).frame(width: CGFloat(max(0, min(1, (value + 48) / 60)) * w))
                Text(String(format: "%+.1f", value)).font(.system(size: 10)).monospacedDigit().frame(maxWidth: .infinity)
            }
            .clipShape(.rect(cornerRadius: 3)).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4).onChanged { d in
                if from == nil { from = value }
                value = max(-48, min(12, (from ?? 0) + Double(d.translation.width) / w * 60))
            }.onEnded { _ in from = nil })
            .onTapGesture(count: 2) { value = 0 }
        }
        .accessibilityElement().accessibilityLabel("音量").accessibilityValue(String(format: "%.1fデシベル", value))
        .accessibilityAdjustableAction { value = max(-48, min(12, value + ($0 == .increment ? 1 : -1))) }
    }
}

struct Meter: View {
    let level: () -> Float
    let active: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05, paused: !active)) { tl in
            let _ = tl.date
            let db = 20 * log10(max(Double(level()), 1e-4))
            Canvas { ctx, s in
                ctx.fill(Path(CGRect(origin: .zero, size: s)), with: .color(.black))
                let h = Double(s.height) * max(0, min(1, (db + 60) / 60))
                ctx.fill(Path(CGRect(x: 0, y: Double(s.height) - h, width: Double(s.width), height: h)),
                         with: .color(db > -0.5 ? Color.red : db > -9 ? Color.yellow : Color.green))
            }
        }
    }
}

/// 縦のフェーダーとメーター。2回タップで0dBに戻る
struct Fader: View {
    @Binding var value: Double
    let level: () -> Float
    let active: Bool
    @State private var from: Double?
    private let range = -48.0...12.0
    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { g in
                let h = max(1, Double(g.size.height) - 22)
                let y = (range.upperBound - value) / 60 * h
                HStack(spacing: 5) {
                    Meter(level: level, active: active).frame(width: 8)
                    ZStack(alignment: .top) {
                        Capsule().fill(.black).frame(width: 4).frame(maxHeight: .infinity)
                        Rectangle().fill(Color(white: 0.5)).frame(width: 22, height: 1).offset(y: CGFloat(12.0 / 60 * h + 11))
                        RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.78)).frame(width: 34, height: 22)
                            .overlay(Rectangle().fill(.black).frame(height: 1.5)).offset(y: CGFloat(y))
                    }.frame(width: 36)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4).onChanged { d in
                    if from == nil { from = value }
                    value = min(range.upperBound, max(range.lowerBound, (from ?? 0) - Double(d.translation.height) / h * 60))
                }.onEnded { _ in from = nil })
                .onTapGesture(count: 2) { value = 0 }
            }
            Text(String(format: "%+.1f", value)).font(.system(size: 10)).monospacedDigit()
        }
        .accessibilityElement().accessibilityLabel("音量").accessibilityValue(String(format: "%.1fデシベル", value))
        .accessibilityAdjustableAction { value = min(12, max(-48, value + ($0 == .increment ? 1 : -1))) }
    }
}

/// ABCDとノブ1つの音圧アップ
struct ShockSection: View {
    @Binding var shock: Shock
    var body: some View {
        Section {
            Picker("種類", selection: $shock.kind) { ForEach(Shock.Kind.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
            Knob(title: "強さ（%）", value: $shock.amount, range: 0...100, format: "%.0f")
            HStack {
                ForEach([0.0, 25, 50, 100], id: \.self) { v in Button(String(format: "%.0f", v)) { shock.amount = v }.buttonStyle(.bordered) }
            }
            Stepper("重ねがけ: \(shock.stack)回", value: $shock.stack, in: 1...ShockChain.most)
        } header: { Text("音圧アップ") } footer: { Text(shock.kind.label + "：" + shock.kind.note) }
    }
}

struct OTTSection: View {
    @Binding var o: OTT
    var body: some View {
        Section {
            Toggle("使う", isOn: $o.on)
            if o.on {
                Knob(title: "Depth 混ぜ具合（%）", value: $o.depth, range: 0...100, format: "%.0f")
                HStack {
                    ForEach([10.0, 20, 30, 50, 100], id: \.self) { v in Button(String(format: "%.0f", v)) { o.depth = v }.buttonStyle(.bordered) }
                }
                Knob(title: "Time 反応の遅さ（%）", value: $o.time, range: 10...1000, format: "%.0f")
                Knob(title: "In Gain（dB）", value: $o.input, range: -24...24)
                Knob(title: "Out Gain（dB）", value: $o.output, range: -24...24)
                DisclosureGroup("帯域と強さ") {
                    Knob(title: "H 高音（dB）", value: $o.high, range: -24...12)
                    Knob(title: "M 中音（dB）", value: $o.mid, range: -24...12)
                    Knob(title: "L 低音（dB）", value: $o.low, range: -24...12)
                    Knob(title: "Upwd 持ち上げ（%）", value: $o.up, range: 0...100, format: "%.0f")
                    Knob(title: "Dnwd つぶし（%）", value: $o.down, range: 0...100, format: "%.0f")
                }
                Button("OTTを初期値に戻す") { o = OTT(on: true) }
            }
        } header: { Text("OTT") } footer: { Text("声には10〜30%から。上げすぎると耳に痛い音になります") }
    }
}

struct PeakSection: View {
    @Binding var peak: Peak
    var body: some View {
        Section {
            Toggle("使う", isOn: $peak.on)
            if peak.on {
                Knob(title: "しきい値（dB）", value: $peak.threshold, range: -30...0)
                Knob(title: "天井（dB）", value: $peak.ceiling, range: -30...0)
                Knob(title: "戻り（ms）", value: $peak.release, range: 1...1000, format: "%.0f")
            }
        } header: { Text("リミッター（W1）") } footer: { Text("しきい値を下げるほど音が大きくなります。まずは-3〜-6dBから") }
    }
}

struct ChorusSection: View {
    @Binding var c: Chorus
    var body: some View {
        Section {
            Toggle("使う", isOn: $c.on)
            if c.on {
                Stepper("声の数: \(c.voices)", value: $c.voices, in: 1...6)
                Knob(title: "コーラスの量（%）", value: $c.wet, range: 0...100, format: "%.0f")
                Knob(title: "原音の量（%）", value: $c.dry, range: 0...100, format: "%.0f")
                Knob(title: "音程の揺れ（%）", value: $c.depth, range: 0...100, format: "%.0f")
                Knob(title: "揺れの速さ（Hz）", value: $c.rate, range: 0.05...8, format: "%.2f")
                Knob(title: "左右の広がり（%）", value: $c.width, range: 0...100, format: "%.0f")
                DisclosureGroup("細かい設定") {
                    Knob(title: "音量の揺れ（%）", value: $c.levelDepth, range: 0...100, format: "%.0f")
                    Knob(title: "音量の揺れの速さ（Hz）", value: $c.levelRate, range: 0.05...8, format: "%.2f")
                    Knob(title: "遅れ（ms）", value: $c.preDelay, range: 0...500, format: "%.0f")
                    Knob(title: "低音カット（Hz）", value: $c.lowCut, range: 20...1000, format: "%.0f")
                    Knob(title: "高音カット（Hz）", value: $c.highCut, range: 1000...20000, format: "%.0f")
                }
            }
        } header: { Text("コーラス") }
    }
}

struct ReverbSection: View {
    @Binding var r: Reverb
    var body: some View {
        Section {
            Toggle("使う", isOn: $r.on)
            if r.on {
                Picker("種類", selection: Binding(get: { r.kind }, set: { r.kind = $0; r.decay = $0.seconds })) { ForEach(Reverb.Kind.allCases) { Text($0.label).tag($0) } }
                Knob(title: "響きの量（%）", value: $r.wet, range: 0...100, format: "%.0f")
                Knob(title: "原音の量（%）", value: $r.dry, range: 0...100, format: "%.0f")
                Knob(title: "響きの長さ（秒）", value: $r.decay, range: 0.1...10)
                Knob(title: "高音の減り方（%）", value: $r.damping, range: 0...100, format: "%.0f")
                Knob(title: "響き始めの遅れ（ms）", value: $r.preDelay, range: 0...500, format: "%.0f")
                DisclosureGroup("細かい設定") {
                    Knob(title: "遅れのくり返し（%）", value: $r.feedback, range: 0...90, format: "%.0f")
                    Knob(title: "初期反射（%）", value: $r.early, range: 0...100, format: "%.0f")
                    Knob(title: "密度（%）", value: $r.diffusion, range: 0...100, format: "%.0f")
                    Knob(title: "左右の広がり（%）", value: $r.width, range: 0...100, format: "%.0f")
                    Knob(title: "低音カット（Hz）", value: $r.lowCut, range: 20...1000, format: "%.0f")
                    Knob(title: "高音カット（Hz）", value: $r.highCut, range: 1000...20000, format: "%.0f")
                }
            }
        } header: { Text("リバーブ") }
    }
}

struct EffectsSheet: View {
    let editor: Editor
    let id: UUID
    var body: some View {
        Form {
            Section("イコライザー") {
                Knob(title: "低音カット（Hz）", value: editor.bind(id, \.fx.lowCut, 20), range: 20...500, format: "%.0f")
                Knob(title: "低音（dB）", value: editor.bind(id, \.fx.low, 0), range: -18...18)
                Knob(title: "中音（dB）", value: editor.bind(id, \.fx.mid, 0), range: -18...18)
                Knob(title: "中音の位置（Hz）", value: editor.bind(id, \.fx.midFreq, 1500), range: 200...6000, format: "%.0f")
                Knob(title: "高音（dB）", value: editor.bind(id, \.fx.high, 0), range: -18...18)
            }
            Section {
                Knob(title: "アタック（%）", value: editor.bind(id, \.fx.attack, 0), range: -100...100, format: "%+.0f")
                HStack {
                    ForEach([0.0, 10, 30, 60, 100], id: \.self) { v in
                        Button(String(format: "%.0f", v)) { editor.editTrack(id) { $0.fx.attack = v } }.buttonStyle(.bordered)
                    }
                }
                Knob(title: "余韻（%）", value: editor.bind(id, \.fx.sustain, 0), range: -100...100, format: "%+.0f")
            } header: { Text("アタック") } footer: { Text("右へ回すほど、音の出だしだけが強くなります。マイナスにすると柔らかくなります") }
            OTTSection(o: editor.bind(id, \.fx.ott, OTT()))
            ShockSection(shock: editor.bind(id, \.fx.shock, Shock()))
            Section("コンプレッサー") {
                Toggle("使う", isOn: editor.bind(id, \.fx.comp, false))
                Knob(title: "かかり始め（dB）", value: editor.bind(id, \.fx.threshold, -18), range: -48...0)
                Knob(title: "強さ（比率）", value: editor.bind(id, \.fx.ratio, 3), range: 1...20)
                Knob(title: "持ち上げ（dB）", value: editor.bind(id, \.fx.makeup, 0), range: 0...18)
            }
            ChorusSection(c: editor.bind(id, \.fx.chorus, Chorus()))
            ReverbSection(r: editor.bind(id, \.fx.reverb, Reverb()))
            PeakSection(peak: editor.bind(id, \.fx.peak, Peak()))
            Section {
                Toggle("音圧アップとリミッターを先にかける", isOn: editor.bind(id, \.fx.loudFirst, false))
            } header: { Text("順番") } footer: { Text("オンにすると、音圧を上げてからコーラスとリバーブをかけます。響きがつぶれず自然に残ります") }
            Button("全部元に戻す") { editor.editTrack(id) { $0.fx = Effects() } }
        }
    }
}
