import SwiftUI

/// 重ねがけする効果の一覧。上から順にかかる
struct FilterSection: View {
    @Binding var look: Look
    private var list: Binding<[Filter]> { Binding(get: { look.filters ?? [] }, set: { look.filters = $0.isEmpty ? nil : $0 }) }
    var body: some View {
        Section {
            ForEach(list) { f in
                NavigationLink { FilterSheet(filter: f) } label: {
                    HStack {
                        Button(f.wrappedValue.on ? "効果を切る" : "効果を入れる", systemImage: f.wrappedValue.on ? "eye" : "eye.slash") { f.wrappedValue.on.toggle() }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(f.wrappedValue.on ? Color.accentColor : .secondary)
                        Text(f.wrappedValue.kind.label).foregroundStyle(f.wrappedValue.on ? .primary : .secondary)
                        if f.wrappedValue.ends != nil { Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                .contextMenu {
                    Button("上へ", systemImage: "arrow.up") { move(f.wrappedValue.id, -1) }
                    Button("下へ", systemImage: "arrow.down") { move(f.wrappedValue.id, 1) }
                    Button("複製", systemImage: "plus.square.on.square") { copy(f.wrappedValue.id) }
                    Button("削除", systemImage: "trash", role: .destructive) { list.wrappedValue.removeAll { $0.id == f.wrappedValue.id } }
                }
            }
            .onDelete { list.wrappedValue.remove(atOffsets: $0) }
            .onMove { list.wrappedValue.move(fromOffsets: $0, toOffset: $1) }
            Menu("効果を追加", systemImage: "plus") {
                ForEach(Filter.Kind.groups, id: \.0) { g in
                    Menu(g.0) { ForEach(g.1) { k in Button(k.label) { list.wrappedValue.append(Filter(k)) } } }
                }
            }
        } header: { Text("重ねがけする効果") } footer: { Text("上から順にかかります。長押しで順番の入れ替えや複製、左へ払うと削除できます") }
    }
    private func move(_ id: UUID, _ d: Int) {
        var l = list.wrappedValue
        guard let i = l.firstIndex(where: { $0.id == id }), l.indices.contains(i + d) else { return }
        l.swapAt(i, i + d); list.wrappedValue = l
    }
    private func copy(_ id: UUID) {
        var l = list.wrappedValue
        guard let i = l.firstIndex(where: { $0.id == id }) else { return }
        var n = l[i]; n.id = UUID(); l.insert(n, at: i + 1); list.wrappedValue = l
    }
}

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
                Toggle("使う", isOn: $filter.on)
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
