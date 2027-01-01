import SwiftUI

struct FilterSheet: View {
    @Binding var filter: Filter
    private func color(_ k: WritableKeyPath<Filter, Paint>) -> Binding<Color> {
        Binding(get: { let c = filter[keyPath: k]; return Color(red: c.r, green: c.g, blue: c.b) }, set: { v in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(v).getRed(&r, green: &g, blue: &b, alpha: &a)
            filter[keyPath: k] = Paint(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b)))
        })
    }
    private func value(_ i: Int) -> Binding<Double> {
        Binding(get: { filter.values.indices.contains(i) ? filter.values[i] : 0 }, set: { if filter.values.indices.contains(i) { filter.values[i] = $0 } })
    }
    private func last(_ i: Int) -> Binding<Double> {
        Binding(get: { if let e = filter.ends, e.indices.contains(i) { return e[i] }; return 0 }, set: { if let e = filter.ends, e.indices.contains(i) { filter.ends![i] = $0 } })
    }
    private var changes: Binding<Bool> { Binding(get: { filter.ends != nil }, set: { filter.ends = $0 ? filter.values : nil }) }
    var body: some View {
        let k = filter.kind, all = Array(k.controls.enumerated())
        Form {
            Section {
                if !k.picks.isEmpty { Picker("種類", selection: $filter.pick) { ForEach(Array(k.picks.enumerated()), id: \.offset) { Text($0.element).tag($0.offset) } } }
                if let f = k.flag { Toggle(f, isOn: $filter.flag) }
                if k.colors == 1 { Toggle("色を決める（切ると元の色）", isOn: $filter.tinted) }
                if k.colors > 1 || (k.colors == 1 && filter.tinted) { ColorPicker(k.colors == 3 ? "始まりの色" : "色", selection: color(\.tint), supportsOpacity: false) }
                if k.colors == 3 { ColorPicker("終わりの色", selection: color(\.other), supportsOpacity: false) }
            } footer: { if !k.note.isEmpty { Text(k.note) } }
            if !all.isEmpty {
                Section(filter.ends == nil ? "設定" : "始まりの値") {
                    ForEach(all, id: \.offset) { i, c in Knob(title: c.name, value: value(i), range: c.low...c.high, format: "%.\(c.digits)f") }
                }
                Section {
                    Toggle("始まりから終わりまで変化させる", isOn: changes)
                    if filter.ends != nil { EasePicker(ease: $filter.ease) }
                }
                if filter.ends != nil {
                    Section("終わりの値") {
                        ForEach(all, id: \.offset) { i, c in Knob(title: c.name, value: last(i), range: c.low...c.high, format: "%.\(c.digits)f") }
                    }
                }
            }
            Section { Button("初期値に戻す") { var n = Filter(k); n.id = filter.id; filter = n } }
        }
        .navigationTitle(k.label).navigationBarTitleDisplayMode(.inline)
    }
}
