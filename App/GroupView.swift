import SwiftUI

/// グループの中にあるものの枠を、見えている場所に重ねる
struct Held: ViewModifier {
    let hull: Hull?, size: CGSize
    func body(content: Content) -> some View {
        let h = hull ?? Hull(), k = CGFloat(max(0.01, h.scale))
        content
            .scaleEffect(x: h.flipX ? -k : k, y: h.flipY ? -k : k)
            .rotationEffect(.degrees(h.turn))
            .offset(x: CGFloat(h.x) * size.width, y: CGFloat(h.y) * size.height)
    }
}

/// グループ制御の設定
struct GroupSection: View {
    let editor: Editor
    let id: UUID
    private var o: VisualObject { editor.object(id) ?? VisualObject() }
    private func bind<T>(_ k: WritableKeyPath<Crew, T>) -> Binding<T> {
        Binding(get: { (o.group ?? Crew())[keyPath: k] }, set: { v in editor.editObject(id) { var g = $0.group ?? Crew(); g[keyPath: k] = v; $0.group = g } })
    }
    private func own<T>(_ k: WritableKeyPath<VisualObject, T>) -> Binding<T> {
        Binding(get: { o[keyPath: k] }, set: { v in editor.editObject(id) { $0[keyPath: k] = v } })
    }
    /// 画面の中央からのずれ
    private func shift(_ p: WritableKeyPath<TrackVideo, Double>, _ n: WritableKeyPath<TrackVideo, Double>) -> Binding<Double> {
        Binding(get: { o.video[keyPath: p] + o.video[keyPath: n] / 2 - 0.5 }, set: { v in editor.editObject(id) { $0.video[keyPath: p] = v + 0.5 - $0.video[keyPath: n] / 2 } })
    }
    private var zoom: Binding<Double> {
        Binding(get: { o.video.w }, set: { v in editor.editObject(id) { $0.resize(max(0.01, v) / max(0.001, $0.video.w)) } })
    }
    var body: some View {
        let n = o.group?.count ?? 0, a = o.layer + 1
        Section {
            Stepper("レイヤー：\(o.layer)", value: own(\.layer), in: 1...100)
            Stepper(n == 0 ? "対象：\(a)より手前の全部" : n == 1 ? "対象：レイヤー\(a)だけ" : "対象：レイヤー\(a)〜\(a + n - 1)", value: bind(\.count), in: 0...99)
            Toggle("奥のグループの影響も受ける", isOn: bind(\.nested))
            Toggle("音に合わせて映るトラックも動かす", isOn: bind(\.tracks))
        } header: { Text("まとめて動かすもの") } footer: { Text("このグループより番号の大きいレイヤーが対象です。0個にすると全部になります。下の効果は、中身の1つずつにかかります") }
        Section("位置と大きさ") {
            Button("元に戻す") { editor.editObject(id) { $0.video.x = 0; $0.video.y = 0; $0.video.w = 1; $0.video.h = 1; $0.turn = 0; $0.tiltX = 0; $0.tiltY = 0; $0.z = 0; $0.flipX = false; $0.flipY = false; $0.video.opacity = 1 } }
            Knob(title: "横の位置", value: shift(\.x, \.w), range: -2...2, format: "%.3f")
            Knob(title: "縦の位置", value: shift(\.y, \.h), range: -2...2, format: "%.3f")
            Knob(title: "拡大率（倍）", value: zoom, range: 0.01...8, format: "%.2f")
            Knob(title: "回転（度）", value: own(\.turn), range: -360...360, format: "%.0f")
            Knob(title: "X軸回転（手前・奥へ倒す）", value: own(\.tiltX), range: -180...180, format: "%.0f")
            Knob(title: "Y軸回転（横を向かせる）", value: own(\.tiltY), range: -180...180, format: "%.0f")
            Knob(title: "奥行き（大きいほど遠い）", value: own(\.z), range: -1000...4000, format: "%.0f")
            Knob(title: "不透明度", value: own(\.video.opacity), range: 0...1, format: "%.2f")
            Toggle("左右反転", isOn: own(\.flipX)); Toggle("上下反転", isOn: own(\.flipY))
        }
    }
}

/// モーションブラー
struct SmearSection: View {
    @Binding var look: Look
    private func bind<T>(_ k: WritableKeyPath<Smear, T>) -> Binding<T> {
        Binding(get: { (look.smear ?? Smear())[keyPath: k] }, set: { v in var s = look.smear ?? Smear(); s[keyPath: k] = v; look.smear = s })
    }
    var body: some View {
        Section {
            Group {
                Knob(title: "間隔（長いほど残る）", value: bind(\.span), range: 0.1...25)
                Stepper("重ねる枚数：\(look.smear?.count ?? 24)", value: bind(\.count), in: 8...64, step: 4)
                Toggle("残像にする（今の絵ははっきり描く）", isOn: bind(\.ghost))
            }
        } footer: { Group { Text("位置・大きさ・回転の動きに尾が付きます。枚数が少ないと尾が段になり、多いと重くなります。再生中のプレビューは粗く表示します") } }
    }
}
