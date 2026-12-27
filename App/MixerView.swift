import SwiftUI

struct MixerView: View {
    let editor: Editor
    @State private var fx: Track?
    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(editor.project.tracks.enumerated()), id: \.element.id) { i, t in strip(i, t) }
                VStack {
                    Text("全体").font(.caption.bold())
                    Fader(value: Binding(get: { editor.project.master }, set: { v in editor.edit { $0.master = v } }),
                          level: { editor.player.masterMeter }, active: editor.playing)
                }
                .frame(width: 76).padding(6).background(Color(white: 0.2), in: .rect(cornerRadius: 8))
            }.padding(8)
        }
        .sheet(item: $fx) { t in EffectsSheet(editor: editor, id: t.id).presentationDetents([.medium, .large]) }
    }
    private func strip(_ i: Int, _ t: Track) -> some View {
        VStack(spacing: 6) {
            Text(t.name).font(.caption).lineLimit(1)
            HStack(spacing: 4) {
                flag("M", t.mute, .red) { editor.editTrack(t.id) { $0.mute.toggle() } }
                flag("S", t.solo, .yellow) { editor.editTrack(t.id) { $0.solo.toggle() } }
            }
            Button("FX") { fx = t }.buttonStyle(.bordered).controlSize(.small)
                .tint(t.fx == Effects() ? .gray : .green)
            Text(t.pan == 0 ? "中央" : String(format: "%@%.0f", t.pan < 0 ? "左" : "右", abs(t.pan) * 100)).font(.caption2)
            Slider(value: Binding(get: { t.pan }, set: { v in editor.editTrack(t.id) { $0.pan = abs(v) < 0.06 ? 0 : v } }), in: -1...1)
            Fader(value: editor.bind(t.id, \.volume, 0), level: { editor.player.meter(i) }, active: editor.playing)
        }
        .frame(width: 84).padding(6).background(Color(white: 0.13), in: .rect(cornerRadius: 8))
    }
    private func flag(_ s: String, _ on: Bool, _ c: Color, _ act: @escaping () -> Void) -> some View {
        Button(s, action: act).font(.caption.bold()).frame(width: 36, height: 30)
            .foregroundStyle(on ? Color.black : Color.white).background(on ? c : Color(white: 0.3), in: .rect(cornerRadius: 5))
            .accessibilityLabel(s == "M" ? "ミュート" : "ソロ").accessibilityAddTraits(on ? .isSelected : [])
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
        VStack(spacing: 4) {
            GeometryReader { g in
                let full = Double(g.size.height)
                let h = full - 24
                let y = (range.upperBound - value) / 60 * h
                HStack(spacing: 10) {
                    TimelineView(.animation(minimumInterval: 0.05, paused: !active)) { _ in
                        let db = 20 * log10(max(Double(level()), 1e-4))
                        ZStack(alignment: .bottom) {
                            Color.black
                            Rectangle().fill(db > -0.5 ? Color.red : db > -9 ? Color.yellow : Color.green)
                                .frame(height: CGFloat(full * max(0, min(1, (db + 60) / 60))))
                        }
                    }.frame(width: 8)
                    ZStack(alignment: .top) {
                        Capsule().fill(.black).frame(width: 4).frame(maxHeight: .infinity)
                        RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.75)).frame(width: 40, height: 24)
                            .overlay(Rectangle().fill(.black).frame(height: 1.5)).offset(y: CGFloat(y))
                    }.frame(width: 44)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4).onChanged { d in
                    if from == nil { from = value }
                    value = min(range.upperBound, max(range.lowerBound, from! - Double(d.translation.height) / h * 60))
                }.onEnded { _ in from = nil })
                .onTapGesture(count: 2) { value = 0 }
            }
            Text(String(format: "%+.1f", value)).font(.caption2).monospacedDigit()
        }
        .accessibilityElement().accessibilityLabel("音量").accessibilityValue(String(format: "%.1fデシベル", value))
        .accessibilityAdjustableAction { value = min(12, max(-48, value + ($0 == .increment ? 1 : -1))) }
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
            Section("コンプレッサー") {
                Toggle("使う", isOn: editor.bind(id, \.fx.comp, false))
                Knob(title: "かかり始め（dB）", value: editor.bind(id, \.fx.threshold, -18), range: -48...0)
                Knob(title: "強さ（比率）", value: editor.bind(id, \.fx.ratio, 3), range: 1...20)
                Knob(title: "持ち上げ（dB）", value: editor.bind(id, \.fx.makeup, 0), range: 0...18)
            }
            Button("元に戻す") { editor.editTrack(id) { $0.fx = Effects() } }
        }
    }
}
