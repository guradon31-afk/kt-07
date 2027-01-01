import SwiftUI

/// カメラ制御の設定
struct CameraSection: View {
    let editor: Editor
    let id: UUID
    private var o: VisualObject { editor.object(id) ?? VisualObject() }
    private func bind<T>(_ k: WritableKeyPath<Lens, T>) -> Binding<T> {
        Binding(get: { (o.lens ?? Lens())[keyPath: k] }, set: { v in editor.editObject(id) { var g = $0.lens ?? Lens(); g[keyPath: k] = v; $0.lens = g } })
    }
    private func own<T>(_ k: WritableKeyPath<VisualObject, T>) -> Binding<T> {
        Binding(get: { o[keyPath: k] }, set: { v in editor.editObject(id) { $0[keyPath: k] = v } })
    }
    /// 画面の中央からの距離を、長さの単位で
    private func place(_ k: WritableKeyPath<TrackVideo, Double>, tall: Bool) -> Binding<Double> {
        let s = editor.project.video, n = tall ? s.tall : s.tall * Double(s.width) / Double(max(1, s.height))
        return Binding(get: { o.video[keyPath: k] * n }, set: { v in editor.editObject(id) { $0.video[keyPath: k] = v / n } })
    }
    var body: some View {
        let g = o.lens ?? Lens(), a = o.layer + 1, n = g.count
        Section {
            Menu("カメラの動きを付ける", systemImage: "wand.and.stars") { ForEach(Shot.allCases) { s in Button(s.label) { editor.editObject(id) { $0.film(s) } } } }
            Button("置き方と動きを元に戻す") { editor.editObject(id) { $0.keys = []; $0.video.x = 0; $0.video.y = 0; $0.z = -1024; $0.turn = 0; var l = Lens(); l.count = g.count; l.near = g.near; l.tracks = g.tracks; $0.lens = l } }
        } footer: { Text("映しているものに奥行きの差を付けると、立体的に動きます。奥行きは、それぞれの「位置」で変えられます") }
        Section("カメラの位置") {
            Knob(title: "横", value: place(\.x, tall: false), range: -4000...4000, format: "%.0f")
            Knob(title: "縦（大きいほど下）", value: place(\.y, tall: true), range: -4000...4000, format: "%.0f")
            Knob(title: "前後（標準は-1024。0に近いほど寄る）", value: own(\.z), range: -8000...4000, format: "%.0f")
            Knob(title: "傾き（度）", value: own(\.turn), range: -360...360, format: "%.0f")
        }
        Section {
            Knob(title: "左右に回り込む（度）", value: bind(\.roundY), range: -360...360, format: "%.0f")
            Knob(title: "上下に回り込む（度）", value: bind(\.roundX), range: -180...180, format: "%.0f")
        } header: { Text("見る点のまわりを回る") } footer: { Text("見る点との距離を保ったまま、カメラごと回ります。動かすには「動き」の「まわりを回る」にキーを打つか、上の「まわりを1周する」を選びます") }
        Section {
            Picker("見る相手", selection: bind(\.target)) {
                Text("画面の中央").tag(0)
                ForEach(targets, id: \.0) { t in Text("レイヤー\(t.0)（\(t.1)）").tag(t.0) }
            }
            Knob(title: "見る点の横", value: bind(\.aimX), range: -4000...4000, format: "%.0f")
            Knob(title: "見る点の縦", value: bind(\.aimY), range: -4000...4000, format: "%.0f")
            Knob(title: "見る点の奥行き", value: bind(\.aimZ), range: -4000...4000, format: "%.0f")
        } header: { Text("見る点") } footer: { Text("カメラはいつもこの点を向きます。レイヤーを選ぶと、その相手を追いかけます") }
        Section {
            Knob(title: "視野角（度。0で標準）", value: bind(\.fov), range: 0...150, format: "%.0f")
            Knob(title: "深度ぼけ", value: bind(\.haze), range: 0...100, format: "%.0f")
        } header: { Text("レンズ") } footer: { Text("視野角を広げて近づくと、遠近が強くなります。深度ぼけは、見る点から前後に離れたものほどぼかします") }
        Section {
            Stepper("レイヤー：\(o.layer)", value: own(\.layer), in: 1...100)
            Stepper(n == 0 ? "映すもの：\(a)より手前の全部" : n == 1 ? "映すもの：レイヤー\(a)だけ" : "映すもの：レイヤー\(a)〜\(a + n - 1)", value: bind(\.count), in: 0...99)
            Toggle("音に合わせて映るトラックも映す", isOn: bind(\.tracks))
            Toggle("カメラに近いものを手前に描く", isOn: bind(\.near))
        } header: { Text("対象") } footer: { Text("文字などを画面に貼り付けたままにするには、そのものの「位置」で「カメラに映さない」を入れます") }
    }
    private var targets: [(Int, String)] {
        var out: [(Int, String)] = []
        for q in editor.project.objects.sorted(by: { ($0.layer, $0.beat) < ($1.layer, $1.beat) }) where q.kind != .cross && q.kind != .camera && !out.contains(where: { $0.0 == q.layer }) { out.append((q.layer, q.kind == .text ? q.caption.text : q.name)) }
        let now = o.lens?.target ?? 0
        if now > 0, !out.contains(where: { $0.0 == now }) { out.append((now, "空き")) }
        return out
    }
}
