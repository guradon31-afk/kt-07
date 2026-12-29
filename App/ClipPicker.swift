import SwiftUI

/// 切り出した素材を、聞きながら選ぶ画面
struct ClipPicker: View {
    let editor: Editor
    let title: String
    let verb: String                        // 決定ボタンの言葉
    var stay = false                        // 決めたあとも開いたままにできるか
    let act: (Clip) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var picked: UUID?
    @State private var find = ""
    @State private var folder: String?
    @State private var library = false
    @State private var placed = 0
    @AppStorage("pick.stay") private var keep = true

    private struct Row: Identifiable { var id: String; var title: String; var clips: [Clip] }
    private var shelves: [Shelved] { editor.project.shelves }
    private var clips: [Clip] {
        let all = folder == nil ? editor.project.clips : editor.project.clips.filter { ($0.folder ?? "") == folder }
        return find.isEmpty ? all : all.filter { $0.name.localizedStandardContains(find) }
    }
    /// 1文字の素材は文字ごと、ほかはまとめて並べる
    private var rows: [Row] {
        let list = clips, power = editor.project.strengths()
        let kana = Dictionary(grouping: list.filter { $0.kana != nil }, by: { $0.kana! })
        let order = kana.keys.map { (k: String) -> (Int, String) in (Mora.split(k).first?.rank ?? 9999, k) }.sorted { $0 < $1 }
        var out = order.map { o in Row(id: "k" + o.1, title: o.1, clips: kana[o.1]!.sorted { (power[$0.id] ?? 0, $1.name) > (power[$1.id] ?? 0, $0.name) }) }
        let rest = list.filter { $0.kana == nil }
        if !rest.isEmpty { out.insert(Row(id: "rest", title: out.isEmpty ? "" : "そのほかの素材", clips: rest), at: 0) }
        return out
    }

    var body: some View {
        let rows = rows
        NavigationStack {
            VStack(spacing: 0) {
                if shelves.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            chip("全部", folder == nil) { folder = nil }
                            ForEach(shelves) { s in chip(s.folder ?? "フォルダなし", folder == (s.folder ?? "")) { folder = s.folder ?? "" } }
                        }.padding(.horizontal)
                    }.padding(.vertical, 8)
                }
                if editor.project.clips.isEmpty { ContentUnavailableView("素材がありません", systemImage: "waveform", description: Text("「素材」タブで切り出すか、右上からライブラリの素材を入れてください")) }
                else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(rows) { r in
                                VStack(alignment: .leading, spacing: 6) {
                                    if !r.title.isEmpty { Text(r.title).font(.headline) }
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: r.id == "rest" ? 150 : 76), spacing: 8)], spacing: 8) { ForEach(r.clips) { c in cell(c) } }
                                }
                            }
                        }.padding()
                    }
                }
                bar
            }
            .searchable(text: $find, placement: .navigationBarDrawer(displayMode: .always), prompt: "素材を探す")
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("閉じる") { editor.player.stopPreview(); dismiss() } }
                ToolbarItem(placement: .primaryAction) { Button("ライブラリ", systemImage: "books.vertical") { library = true } }
            }
            .sheet(isPresented: $library) { LibraryView(editor: editor) }
        }
    }
    private func chip(_ s: String, _ on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) { Text(s).font(.callout).lineLimit(1).frame(maxWidth: 200).fixedSize(horizontal: true, vertical: false).padding(.horizontal, 12).padding(.vertical, 6).background(on ? Color.accentColor : Color(white: 0.22), in: .capsule) }.buttonStyle(.plain)
    }
    private func cell(_ c: Clip) -> some View {
        let on = picked == c.id
        return Button { picked = c.id; editor.hear(c) } label: {
            VStack(spacing: 2) {
                Text(c.name).font(.callout.bold()).lineLimit(1).minimumScaleFactor(0.7)
                Text(String(format: "%@ %.2f秒", noteName(Int(c.root.rounded())), c.end - c.start)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 46).padding(.horizontal, 4)
            .background(on ? Color.accentColor.opacity(0.45) : Color(white: 0.18), in: .rect(cornerRadius: 8))
            .overlay { if on { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2) } }
        }.buttonStyle(.plain).accessibilityHint("押すと鳴ります")
    }
    private var bar: some View {
        let c = editor.project.clips.first { $0.id == picked }
        return VStack(spacing: 6) {
            HStack(spacing: 14) {
                Button("もう一度聞く", systemImage: "play.circle.fill") { if let c { editor.hear(c) } }.labelStyle(.iconOnly).font(.title).disabled(c == nil)
                Text(c?.name ?? "素材を押すと鳴ります").font(.headline).lineLimit(1).foregroundStyle(c == nil ? Color.secondary : Color.primary)
                Spacer()
                Button(verb) {
                    guard let c else { return }
                    act(c)
                    if stay && keep { placed += 1 } else { editor.player.stopPreview(); dismiss() }
                }.buttonStyle(.borderedProminent).disabled(c == nil)
            }
            if stay { Toggle(placed > 0 ? "続けて並べる（\(placed)個置きました）" : "続けて並べる（置くたびに赤い線が後ろへ進む）", isOn: $keep).font(.caption) }
        }.padding(.horizontal).padding(.vertical, 10).background(Color(white: 0.12))
    }
}
