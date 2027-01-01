import SwiftUI

/// コピーした効果の構成。プロジェクトを開き直しても残る（アプリを終えると消える）
@MainActor @Observable final class Recipes {
    static let shared = Recipes()
    var sound: Effects?
    var film: Dress?
}
extension Effects {
    var summary: String { let l = rack(); return l.isEmpty ? "なし" : l.prefix(3).map(\.label).joined(separator: "・") + (l.count > 3 ? " ほか\(l.count - 3)個" : "") }
}
extension Dress {
    var names: [String] { basics.map(\.label) + (look.filters ?? []).map(\.kind.label) }
    var summary: String { let l = names; return l.isEmpty ? (look.blend == .normal ? "なし" : look.blend.label) : l.prefix(3).joined(separator: "・") + (l.count > 3 ? " ほか\(l.count - 3)個" : "") }
}
@MainActor extension Editor {
    func pasteSound(_ items: Set<UUID>, tracks: Set<UUID> = [], master: Bool = false, replace: Bool) {
        guard let s = Recipes.shared.sound else { return }
        edit { p in
            for t in p.tracks.indices {
                if tracks.contains(p.tracks[t].id) { p.tracks[t].fx.paste(s, replace: replace) }
                for i in p.tracks[t].items.indices where items.contains(p.tracks[t].items[i].id) { var f = p.tracks[t].items[i].fx ?? Effects(); f.paste(s, replace: replace); p.tracks[t].items[i].fx = f }
            }
            if master { var m = p.masterRack; m.paste(s, replace: replace, FX.master); p.masterRack = m }
        }
    }
    /// ids にはレイヤーのものと、トラックの両方を渡せる
    func pasteFilm(_ ids: Set<UUID>, replace: Bool) {
        guard let d = Recipes.shared.film else { return }
        edit { p in
            for i in p.objects.indices where ids.contains(p.objects[i].id) && p.objects[i].kind != .cross && p.objects[i].kind != .camera { p.objects[i].dress.paste(d.fit(p.objects[i].kind), replace: replace) }
            for i in p.tracks.indices where ids.contains(p.tracks[i].id) { p.tracks[i].video.dress.paste(d, replace: replace) }
        }
    }
}

/// 道具の列のボタン
struct Tool: View {
    let title: String, icon: String
    var on = false
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.system(size: 17)).frame(height: 21)
            Text(title).font(.system(size: 10)).lineLimit(1).fixedSize()
        }
        .frame(minWidth: 50).padding(.horizontal, 3).padding(.vertical, 4)
        .foregroundStyle(on ? Color.accentColor : Color.primary).contentShape(Rectangle())
    }
}

/// 一覧の1行。目で入り切り、タップで細かい設定
private struct RackRow: View {
    let title: String
    let on: Bool
    var mark: String?
    let flip: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(on ? "効果を切る" : "効果を入れる", systemImage: on ? "eye" : "eye.slash", action: flip)
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(on ? Color.accentColor : Color.secondary)
            Text(title).foregroundStyle(on ? Color.primary : Color.secondary)
            if let mark { Image(systemName: mark).font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// 効果を選んで足す一覧
struct EffectShelf: View {
    struct Entry: Identifiable { let id: String, name: String, note: String, have: Bool, add: () -> Void }
    let groups: [(String, [Entry])]
    @State private var word = ""
    @State private var added: [String] = []
    @Environment(\.dismiss) private var dismiss
    private func hits(_ l: [Entry]) -> [Entry] { word.isEmpty ? l : l.filter { $0.name.localizedCaseInsensitiveContains(word) || $0.note.localizedCaseInsensitiveContains(word) } }
    var body: some View {
        NavigationStack {
            List {
                ForEach(groups, id: \.0) { g in
                    let l = hits(g.1)
                    if !l.isEmpty { Section(g.0) { ForEach(l) { row($0) } } }
                }
            }
            .searchable(text: $word, placement: .navigationBarDrawer(displayMode: .always), prompt: "名前やはたらきで探す")
            .navigationTitle(added.isEmpty ? "効果を追加" : "\(added.count)個追加しました").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完了") { dismiss() } }
        }.presentationDetents([.large])
    }
    private func row(_ e: Entry) -> some View {
        let n = added.filter { $0 == e.id }.count
        return Button { e.add(); added.append(e.id) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) { Text(e.name).foregroundStyle(e.have ? Color.secondary : Color.primary); if !e.note.isEmpty { Text(e.note).font(.caption).foregroundStyle(.secondary) } }
                Spacer()
                if e.have { Text("追加済み").font(.caption).foregroundStyle(.secondary) }
                else { if n > 0 { Text("\(n)").font(.caption).foregroundStyle(.green) }; Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor) }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(e.have)
    }
}

// MARK: 音

struct SoundRack: View {
    @Binding var fx: Effects
    var title = "エフェクト"
    let editor: Editor
    var track: UUID?             // トラックのエフェクトなら、音符を受け取れる
    var scope: EQScope?          // 音の成分を見るトラック
    var all = FX.standard
    var alone = false            // 単独の画面として出しているか
    @State private var adding = false
    @Environment(\.dismiss) private var dismiss
    private var list: [FX] { fx.rack(all) }
    var body: some View {
        if alone { NavigationStack { form.toolbar { ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } } } } } else { form }
    }
    private var form: some View {
        Form {
            Section {
                ForEach(list) { x in
                    NavigationLink { detail(x) } label: { RackRow(title: x.label, on: fx.lit(x)) { fx.set(x, !fx.lit(x)) } }
                }
                .onDelete { s in let l = list; for i in s { fx.remove(l[i]) } }
                .onMove { a, b in fx.move(a, b, all) }
                Button("効果を追加", systemImage: "plus") { adding = true }
            } footer: { Text(list.isEmpty ? "まだ何もかかっていません" : "上から順にかかります。目で入り切り、長押しドラッグで並べ替え、左へ払うと外せます") }
            Section("構成のコピー") {
                Button("この構成をコピー", systemImage: "doc.on.doc") { Recipes.shared.sound = fx }.disabled(list.isEmpty)
                if let s = Recipes.shared.sound {
                    LabeledContent("コピー中", value: s.summary).font(.callout)
                    Button("ここに貼り付け（今のものに足す）", systemImage: "plus.square.on.square") { fx.paste(s, replace: false, all) }
                    Button("ここに貼り付け（入れ替える）", systemImage: "arrow.triangle.2.circlepath") { fx.paste(s, replace: true, all) }
                    NavigationLink { SoundSpread(editor: editor) } label: { Label("貼り付け先をまとめて選ぶ", systemImage: "checklist") }
                }
            }
            if !list.isEmpty {
                Section {
                    if all.count == FX.standard.count, list.count > 1 {
                        Menu("順番をおすすめに直す", systemImage: "arrow.up.arrow.down") { Button("標準") { fx.arrange(FX.standard.filter(fx.has)) }; Button("声を前に出す") { fx.arrange(FX.voice.filter(fx.has)) } }
                    }
                    Button("全部外す", role: .destructive) { for x in list { fx.remove(x) } }
                }
            }
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) { EffectShelf(groups: entries) }
    }
    private var entries: [(String, [EffectShelf.Entry])] {
        FX.groups.map { g in (g.0, g.1.filter(all.contains).map { x in EffectShelf.Entry(id: x.rawValue, name: x.label, note: x.note, have: fx.has(x)) { fx.add(x) } }) }
    }
    private func detail(_ x: FX) -> some View { SoundDetail(fx: $fx, x: x, editor: editor, track: track, scope: scope ?? track.map { EQScope(editor: editor, track: $0) }) }
}
private struct SoundDetail: View {
    @Binding var fx: Effects
    let x: FX
    let editor: Editor
    let track: UUID?
    let scope: EQScope?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form {
            Section { Toggle("使う", isOn: Binding(get: { fx.lit(x) }, set: { fx.set(x, $0) })) }
            section
            Section { Button("この効果を外す", role: .destructive) { dismiss(); fx.remove(x) } }
        }.navigationTitle(x.label).navigationBarTitleDisplayMode(.inline)
    }
    @ViewBuilder private var section: some View {
        switch x {
        case .kero: KeroSection(k: $fx.kero, editor: editor, track: track)
        case .eq: EQSection(eq: $fx.eq, scope: scope)
        case .attack: attack
        case .comp: comp
        case .ott: OTTSection(o: $fx.ott)
        case .chorus: ChorusSection(c: $fx.chorus)
        case .reverb: ReverbSection(r: $fx.reverb)
        case .shock: ShockSection(shock: $fx.shock)
        case .peak: PeakSection(peak: $fx.peak)
        case .max: MaxSection(m: $fx.max)
        }
    }
    private var attack: some View {
        Section {
            Knob(title: "アタック（%）", value: $fx.attack, range: -100...100, format: "%+.0f")
            HStack { ForEach([0.0, 10, 30, 60, 100], id: \.self) { v in Button(String(format: "%.0f", v)) { fx.attack = v }.buttonStyle(.bordered) } }
            Knob(title: "余韻（%）", value: $fx.sustain, range: -100...100, format: "%+.0f")
        } footer: { Text("右へ回すほど、音の出だしだけが強くなります（Attack Knob型。100%が最大で、出だしの音量は最大5.9倍）。マイナスにすると柔らかくなります") }
    }
    private var comp: some View {
        Section {
            Knob(title: "かかり始め（dB）", value: $fx.threshold, range: -48...0)
            Knob(title: "強さ（比率）", value: $fx.ratio, range: 1...20)
            Knob(title: "持ち上げ（dB）", value: $fx.makeup, range: 0...18)
        }
    }
}

/// 貼り付け先を選ぶときの1行
private struct Choice: View {
    let name: String, note: String, on: Bool
    let act: () -> Void
    var body: some View {
        Button(action: act) {
            HStack {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading) { Text(name).lineLimit(1); Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
private struct PasteBar: View {
    let count: Int
    let go: (Bool) -> Void
    var body: some View {
        HStack {
            Button("足す") { go(false) }.buttonStyle(.bordered)
            Button("入れ替える") { go(true) }.buttonStyle(.borderedProminent)
            Spacer(); Text("\(count)個に貼り付け").font(.caption).foregroundStyle(.secondary)
        }.disabled(count == 0).padding().background(.bar)
    }
}
private extension Set { mutating func flip(_ e: Element) { if contains(e) { remove(e) } else { insert(e) } } }

private struct SoundSpread: View {
    let editor: Editor
    @State private var tracks: Set<UUID> = []
    @State private var items: Set<UUID> = []
    @State private var master = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let p = editor.project
        List {
            Section("トラック") {
                ForEach(p.tracks) { t in Choice(name: t.name, note: t.fx.summary, on: tracks.contains(t.id)) { tracks.flip(t.id) } }
                Choice(name: "マスター", note: p.masterRack.summary, on: master) { master.toggle() }
            }
            ForEach(p.tracks.filter { !$0.items.isEmpty }) { t in
                Section {
                    DisclosureGroup("「\(t.name)」の音声（\(t.items.count)個）") {
                        Button("全部選ぶ") { items.formUnion(t.items.map(\.id)) }
                        ForEach(t.items) { i in Choice(name: i.take.name, note: String(format: "%.1f拍目・", i.beat + 1) + (i.fx?.summary ?? "なし"), on: items.contains(i.id)) { items.flip(i.id) } }
                    }
                }
            }
        }
        .navigationTitle("貼り付け先").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { PasteBar(count: tracks.count + items.count + (master ? 1 : 0)) { r in editor.pasteSound(items, tracks: tracks, master: master, replace: r); dismiss() } }
    }
}

// MARK: 映像

struct DressSection: View {
    let editor: Editor
    let id: UUID
    @Binding var dress: Dress
    let group: Bool
    @State private var adding = false
    private var filters: [Filter] { dress.look.filters ?? [] }
    private func put(_ l: [Filter]) { dress.look.filters = l.isEmpty ? nil : l }
    private func bind(_ f: Filter) -> Binding<Filter> {
        Binding(get: { filters.first { $0.id == f.id } ?? f }, set: { v in var l = filters; if let i = l.firstIndex(where: { $0.id == f.id }) { l[i] = v; put(l) } })
    }
    var body: some View {
        Section {
            ForEach(dress.basics) { b in
                NavigationLink { BasicSheet(basic: b, dress: $dress) } label: { RackRow(title: b.label, on: dress.lit(b)) { dress.set(b, !dress.lit(b)) } }
            }
            .onDelete { s in let l = dress.basics; for i in s { dress.remove(l[i]) } }
            ForEach(filters) { f in
                NavigationLink { FilterPage(filter: bind(f), remove: { put(filters.filter { $0.id != f.id }) }) } label: { RackRow(title: f.kind.label, on: f.on, mark: f.ends == nil ? nil : "arrow.right") { bind(f).wrappedValue.on.toggle() } }
                    .contextMenu {
                        Button("複製", systemImage: "plus.square.on.square") { var l = filters; if let i = l.firstIndex(where: { $0.id == f.id }) { var n = l[i]; n.id = UUID(); l.insert(n, at: i + 1); put(l) } }
                        Button("外す", systemImage: "trash", role: .destructive) { put(filters.filter { $0.id != f.id }) }
                    }
            }
            .onDelete { s in var l = filters; l.remove(atOffsets: s); put(l) }
            .onMove { a, b in var l = filters; l.move(fromOffsets: a, toOffset: b); put(l) }
            Button("効果を追加", systemImage: "plus") { adding = true }
                .sheet(isPresented: $adding) { EffectShelf(groups: entries) }
        } footer: { Text(dress.count == 0 ? "まだ何もかかっていません" : "上から順にかかります。目で入り切り、タップで細かい設定、左へ払うと外せます。光やぼかしなどは何個でも重ねられ、ドラッグで順番を変えられます") }
        if dress.look.solid?.on == true, let o = editor.object(id) {
            Section {
                Button("斜めに向ける", systemImage: "cube") { editor.editObject(id) { $0.clearKeys(.tilt, at: 0); $0.tiltX = -20; $0.tiltY = 35 } }
                Button("くるくる回す（1周）", systemImage: "rotate.3d") {
                    editor.editObject(id) { o in
                        o.keys.removeAll { $0.part == .tilt }; o.tiltY = 0; let e = Ease(kind: .linear)
                        o.keys += [KeyFrame(at: 0, part: .tilt, pose: Pose(), ease: e), KeyFrame(at: o.length, part: .tilt, pose: Pose(tiltY: 360), ease: e)]; o.keys.sort { $0.at < $1.at }
                    }
                }
                if o.tilts { Button("正面に戻す", systemImage: "arrow.uturn.backward") { editor.editObject(id) { $0.keys.removeAll { $0.part == .tilt }; $0.tiltX = 0; $0.tiltY = 0 } } }
            } header: { Text("立体の向き") } footer: { Text("細かい向きは「位置」のX軸回転・Y軸回転、動きは「動き」の「立体回転」で変えられます") }
        }
        if !group { Section { Picker("合成モード", selection: $dress.look.blend) { ForEach(Blend.allCases) { Text($0.label).tag($0) } } } }
        Section("構成のコピー") {
            Button("この構成をコピー", systemImage: "doc.on.doc") { Recipes.shared.film = dress }.disabled(dress.isEmpty)
            if let d = Recipes.shared.film {
                LabeledContent("コピー中", value: d.summary).font(.callout)
                Button("ここに貼り付け（今のものに足す）", systemImage: "plus.square.on.square") { editor.pasteFilm([id], replace: false) }
                Button("ここに貼り付け（入れ替える）", systemImage: "arrow.triangle.2.circlepath") { editor.pasteFilm([id], replace: true) }
                NavigationLink { SpreadView(editor: editor, skip: id) } label: { Label("貼り付け先をまとめて選ぶ", systemImage: "checklist") }
            }
            if !dress.isEmpty { Button("効果を全部外す", role: .destructive) { dress.clear() } }
        }
    }
    private var entries: [(String, [EffectShelf.Entry])] {
        let model = editor.object(id)?.kind == .model, own = dress.offered.filter { group ? [.enter, .leave, .smear].contains($0) : !model || ![.solid, .smear, .tile].contains($0) }
        let a = own.map { b in EffectShelf.Entry(id: b.rawValue, name: b.label, note: b.note, have: dress.has(b)) { dress.add(b) } }
        return [("動き・色・切り抜き（1つずつ）", a)] + Filter.Kind.groups.map { g in
            (g.0, g.1.map { k in EffectShelf.Entry(id: "\(k)", name: k.label, note: k.note, have: false) { put(filters + [Filter(k)]) } })
        }
    }
}
private struct FilterPage: View {
    @Binding var filter: Filter
    let remove: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        FilterSheet(filter: $filter).toolbar {
            ToolbarItem(placement: .topBarTrailing) { Button("入り切り", systemImage: filter.on ? "eye" : "eye.slash") { filter.on.toggle() } }
            ToolbarItem(placement: .topBarTrailing) { Button("外す", systemImage: "trash", role: .destructive) { dismiss(); remove() } }
        }
    }
}

/// 1つだけ付けられる効果の設定
struct BasicSheet: View {
    let basic: Basic
    @Binding var dress: Dress
    @Environment(\.dismiss) private var dismiss
    private func color(_ k: WritableKeyPath<Look, Paint>) -> Binding<Color> {
        Binding(get: { let c = dress.look[keyPath: k]; return Color(red: c.r, green: c.g, blue: c.b) }, set: { v in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(v).getRed(&r, green: &g, blue: &b, alpha: &a)
            dress.look[keyPath: k] = Paint(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b)))
        })
    }
    private var on: Bool { dress.has(basic) && dress.lit(basic) }
    var body: some View {
        Form {
            Section { Toggle("使う", isOn: Binding(get: { on }, set: { v in if v { dress.add(basic) } else { dress.set(basic, false) } })) }
            if dress.has(basic) {
                page
                Section { Button("この効果を外す", role: .destructive) { dismiss(); dress.remove(basic) } }
            }
        }.navigationTitle(basic.label).navigationBarTitleDisplayMode(.inline)
    }
    @ViewBuilder private var page: some View {
        switch basic {
        case .enter: MotionSection(title: "動き", note: "現れた瞬間（トラックでは音が鳴った瞬間）はこの状態で、決めた時間をかけて元の位置に戻ります", motion: $dress.motion)
        case .leave: MotionSection(title: "動き", note: "終わりの手前から、決めた時間をかけてこの状態になって消えます", motion: Binding(get: { dress.leave ?? Dress.plainLeave }, set: { if dress.leave != nil { dress.leave = $0 } }))
        case .smear: SmearSection(look: $dress.look)
        case .tune: tune
        case .solid: solid
        case .blur: Section { Knob(title: "ぼかし", value: $dress.look.blur, range: 0...0.15, format: "%.3f"); Knob(title: "モザイク", value: $dress.look.mosaic, range: 0...0.3, format: "%.3f") }
        case .crop:
            Section("切り落とす幅") {
                Knob(title: "左", value: $dress.look.left, range: 0...1, format: "%.2f"); Knob(title: "右", value: $dress.look.right, range: 0...1, format: "%.2f")
                Knob(title: "上", value: $dress.look.top, range: 0...1, format: "%.2f"); Knob(title: "下", value: $dress.look.bottom, range: 0...1, format: "%.2f")
            }
        case .key:
            Section {
                ColorPicker("抜く色", selection: color(\.keyColor), supportsOpacity: false)
                Knob(title: "範囲", value: $dress.look.keyRange, range: 0...1, format: "%.2f"); Knob(title: "境目のなめらかさ", value: $dress.look.keySoft, range: 0...0.5, format: "%.2f")
            }
        case .shadow: Section { Knob(title: "横のずれ", value: $dress.look.shadowX, range: -0.1...0.1, format: "%.3f"); Knob(title: "縦のずれ", value: $dress.look.shadowY, range: -0.1...0.1, format: "%.3f"); Knob(title: "濃さ", value: $dress.look.shadowAlpha, range: 0...1, format: "%.2f") }
        case .shake: Section { Knob(title: "横の揺れ", value: $dress.look.shakeX, range: 0...0.2, format: "%.3f"); Knob(title: "縦の揺れ", value: $dress.look.shakeY, range: 0...0.2, format: "%.3f"); Knob(title: "速さ（毎秒）", value: $dress.look.shakeRate, range: 1...60, format: "%.0f") }
        case .tile: Section { Stepper("横：\(dress.look.across)個", value: $dress.look.across, in: 1...9); Stepper("縦：\(dress.look.down)個", value: $dress.look.down, in: 1...9) }
        }
    }
    private func own<T>(_ k: WritableKeyPath<Solid, T>) -> Binding<T> {
        Binding(get: { (dress.look.solid ?? Solid())[keyPath: k] }, set: { v in var s = dress.look.solid ?? Solid(); s[keyPath: k] = v; dress.look.solid = s })
    }
    private var side: Binding<Color> {
        Binding(get: { let c = (dress.look.solid ?? Solid()).color; return Color(red: c.r, green: c.g, blue: c.b) }, set: { v in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(v).getRed(&r, green: &g, blue: &b, alpha: &a)
            own(\.color).wrappedValue = Paint(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b)))
        })
    }
    @ViewBuilder private var solid: some View {
        let s = dress.look.solid ?? Solid()
        Section {
            Knob(title: "厚み", value: own(\.depth), range: 1...600, format: "%.0f")
            Picker("元の位置に置く面", selection: own(\.front)) { Text("厚みの真ん中").tag(false); Text("表の面").tag(true) }
        } footer: { Text("正面からだと厚みが見えません。前の画面の「斜めに向ける」「くるくる回す」を使うか、カメラ制御で回り込んでください") }
        Section("側面") {
            Picker("色", selection: own(\.tinted)) { Text("絵のふちの色").tag(false); Text("決めた色").tag(true) }.pickerStyle(.segmented)
            if s.tinted { ColorPicker("側面の色", selection: side, supportsOpacity: false) }
        }
        Section {
            Knob(title: "明るさの差", value: own(\.shade), range: 0...1, format: "%.2f")
            Knob(title: "光の向き・横（負が左）", value: own(\.lightX), range: -4...4, format: "%.2f")
            Knob(title: "光の向き・縦（負が上）", value: own(\.lightY), range: -4...4, format: "%.2f")
            Toggle("表と裏の面にも光を当てる", isOn: own(\.face))
        } header: { Text("光") } footer: { Text("横と縦を0にすると、正面から当たります") }
        Section { Knob(title: "形とみなす濃さ", value: own(\.level), range: 0.02...0.98, format: "%.2f") } footer: { Text("半透明の絵で、形が大きすぎたり欠けたりするときに変えます") }
    }
    private var tune: some View {
        Section {
            Knob(title: "明るさ", value: $dress.look.bright, range: -1...1, format: "%.2f")
            Knob(title: "コントラスト", value: $dress.look.contrast, range: 0...3, format: "%.2f")
            Knob(title: "彩度", value: $dress.look.saturation, range: 0...3, format: "%.2f")
            Knob(title: "色相（度）", value: $dress.look.hue, range: -180...180, format: "%.0f")
            Toggle("単色化", isOn: $dress.look.mono)
            if dress.look.mono { ColorPicker("単色の色", selection: color(\.tone), supportsOpacity: false) }
        }
    }
}

/// 道具の列から開く、コピーと貼り付け
struct DressMenu: View {
    let editor: Editor
    let ids: Set<UUID>
    let choose: () -> Void
    var body: some View {
        let d = ids.first.flatMap { editor.object($0)?.dress }
        Button("効果をコピー", systemImage: "doc.on.doc") { Recipes.shared.film = d }.disabled(d?.isEmpty != false)
        Section(Recipes.shared.film.map { "コピー中：" + $0.summary } ?? "まだコピーしていません") {
            Button("貼り付け（今のものに足す）", systemImage: "plus.square.on.square") { editor.pasteFilm(ids, replace: false) }
            Button("貼り付け（入れ替える）", systemImage: "arrow.triangle.2.circlepath") { editor.pasteFilm(ids, replace: true) }
            Button("貼り付け先をまとめて選ぶ…", systemImage: "checklist", action: choose)
        }.disabled(Recipes.shared.film == nil)
    }
}
/// 効果を貼り付ける相手を、まとめて選ぶ
struct SpreadView: View {
    let editor: Editor
    let skip: UUID?
    @State private var picked: Set<UUID> = []
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        let p = editor.project, objects = p.objects.filter { $0.kind != .cross && $0.kind != .camera && $0.id != skip }.sorted { ($0.layer, $0.beat) < ($1.layer, $1.beat) }, tracks = p.tracks.filter { p.hasFilm($0) && $0.id != skip }
        List {
            if let d = Recipes.shared.film { Section { LabeledContent("貼り付けるもの", value: d.summary) } }
            if !objects.isEmpty {
                Section("レイヤーに置いたもの") {
                    Button("全部選ぶ") { picked.formUnion(objects.map(\.id)) }
                    ForEach(objects) { o in Choice(name: o.kind == .text ? o.caption.text : o.name, note: String(format: "レイヤー%d・%.1f拍目・", o.layer, o.beat + 1) + o.dress.summary, on: picked.contains(o.id)) { picked.flip(o.id) } }
                }
            }
            if !tracks.isEmpty { Section("音に合わせて映るトラック") { ForEach(tracks) { t in Choice(name: t.name, note: t.video.dress.summary, on: picked.contains(t.id)) { picked.flip(t.id) } } } }
            if objects.isEmpty, tracks.isEmpty { Text("ほかに貼り付けられるものがありません").foregroundStyle(.secondary) }
        }
        .navigationTitle("貼り付け先").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { PasteBar(count: picked.count) { r in editor.pasteFilm(picked, replace: r); dismiss() } }
    }
}
