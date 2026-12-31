import SwiftUI

/// フェードの曲線。risingがfalseなら左右を裏返す
func fadePath(_ f: Fade, in r: CGRect, rising: Bool, closed: Bool = false) -> Path {
    var p = Path()
    for k in 0...32 {
        let x = Double(k) / 32, g = f.gain(rising ? x : 1 - x)
        let pt = CGPoint(x: Double(r.minX) + x * Double(r.width), y: Double(r.maxY) - g * Double(r.height))
        if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
    }
    if closed {
        // 曲線より上（音が小さくなる側）を囲む
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.closeSubpath()
    }
    return p
}

struct FadeEditor: View {
    let title: String
    let rising: Bool
    @Binding var fade: Fade
    @State private var from: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title); Spacer(); Button("消す") { fade.length = 0 }.buttonStyle(.bordered).controlSize(.small).disabled(fade.length == 0) }
            NumberRow(title: "長さ（秒）", value: $fade.length, step: 0.01, range: 0...60)
            HStack(spacing: 10) {
                Canvas { ctx, s in
                    let r = CGRect(x: 2, y: 2, width: s.width - 4, height: s.height - 4)
                    ctx.stroke(fadePath(fade, in: r, rising: rising), with: .color(.red), lineWidth: 2)
                }
                .frame(width: 110, height: 70).background(Color(white: 0.1), in: .rect(cornerRadius: 6))
                .gesture(DragGesture(minimumDistance: 3).onChanged { g in
                    if from == nil { from = fade.curve }
                    fade.curve = max(-1, min(1, (from ?? 0) - Double(g.translation.height) / 60))
                }.onEnded { _ in from = nil })
                .accessibilityLabel(title + "の曲線")
                VStack(alignment: .leading) {
                    Text(String(format: "曲がり具合 %.2f", fade.curve)).font(.caption).monospacedDigit()
                    Slider(value: $fade.curve, in: -1...1)
                    Button("曲がりを0に戻す") { fade.curve = 0 }.font(.caption).buttonStyle(.borderless)
                }
            }
            HStack(spacing: 4) {
                ForEach(FadeShape.allCases) { s in
                    Button { fade.shape = s } label: {
                        Canvas { ctx, z in
                            let r = CGRect(x: 5, y: 6, width: z.width - 10, height: z.height - 12)
                            ctx.stroke(fadePath(Fade(length: 1, shape: s), in: r, rising: rising), with: .color(.primary), lineWidth: 1.5)
                        }
                        .frame(maxWidth: .infinity).frame(height: 36)
                        .background(fade.shape == s ? Color.accentColor.opacity(0.5) : Color(white: 0.2), in: .rect(cornerRadius: 5))
                    }
                    .buttonStyle(.plain).accessibilityLabel(s.label)
                    .accessibilityAddTraits(fade.shape == s ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// 直接入力と±ボタンの両方で変えられる数値
struct NumberRow: View {
    let title: String
    @Binding var value: Double
    var step = 0.1
    var range: ClosedRange<Double> = -100_000...100_000
    var digits = 3
    private func set(_ v: Double) { value = max(range.lowerBound, min(range.upperBound, v)) }
    var body: some View {
        HStack {
            Text(title).lineLimit(1).minimumScaleFactor(0.7)
            Spacer()
            TextField(title, value: Binding(get: { value }, set: { set($0) }), format: .number.grouping(.never).precision(.fractionLength(0...digits)))
                .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing).frame(width: 84)
            Stepper(title, onIncrement: { set(value + step) }, onDecrement: { set(value - step) }).labelsHidden()
        }
    }
}
