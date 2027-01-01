import SwiftUI

/// プロジェクトを作る前に決めること。あとから直すときも同じ画面を使う
struct SetupSheet: View {
    let title: String, verb: String
    @State var name = ""
    @State var only = false
    @State var video = VideoSettings()
    let done: (String, Bool, VideoSettings) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("名前", text: $name) }
                Section {
                    Picker("作るもの", selection: $only) { Text("動画も作る").tag(false); Text("音声だけ").tag(true) }.pickerStyle(.segmented)
                } header: { Text("作るもの") } footer: { Text(only ? "「映像」画面を隠して、音作りだけの画面にします。あとから動画も作るように変えられます" : "音に合わせて動画も作れます") }
                if !only { FrameForm(video: $video) }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(verb) { done(name.trimmingCharacters(in: .whitespaces), only, video); dismiss() } }
            }
        }
    }
}

/// 画面の大きさ・コマ数・背景
struct FrameForm: View {
    @Binding var video: VideoSettings
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 8)]
    private var color: Binding<Color> {
        Binding(get: { Color(red: video.red, green: video.green, blue: video.blue) }, set: { c in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0; UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
            video.red = min(1, max(0, r)); video.green = min(1, max(0, g)); video.blue = min(1, max(0, b))
        })
    }
    private var clear: Binding<Bool> {
        Binding(get: { video.clear == true }, set: { on in
            var v = video; v.clear = on ? true : nil
            if on, v.format == .mp4 { v.output = .alpha } else if !on, v.format == .alpha { v.output = nil }
            video = v
        })
    }
    var body: some View {
        Section("画面の大きさ") {
            LazyVGrid(columns: columns, spacing: 8) { ForEach(VideoSettings.sizes, id: \.name) { z in card(z.name, z.w, z.h) } }
                .padding(.vertical, 4)
            HStack {
                Text("自由な大きさ"); Spacer()
                SizeField(title: "横", value: $video.width); Text("×"); SizeField(title: "縦", value: $video.height)
                Button("縦横を入れ替える", systemImage: "arrow.left.arrow.right") { var v = video; v.width = video.height; v.height = video.width; video = v }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            Picker("コマ数（毎秒）", selection: $video.fps) { ForEach([24, 30, 60], id: \.self) { Text("\($0)").tag($0) } }
        }
        Section {
            Toggle("背景を透明にする", isOn: clear)
            ColorPicker("背景の色", selection: color, supportsOpacity: false)
        } header: { Text("背景") } footer: { Text(clear.wrappedValue ? "編集中は市松模様で見えます。透過MOV・ProRes・GIF・PNGの画像で、透明のまま書き出せます。背景の色はMP4にするときだけ使います" : "") }
    }
    private func card(_ name: String, _ w: Int, _ h: Int) -> some View {
        let on = video.width == w && video.height == h, k = 34 / Double(max(w, h))
        return Button { var v = video; v.width = w; v.height = h; video = v } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 2).frame(width: CGFloat(Double(w) * k), height: CGFloat(Double(h) * k)).frame(height: 36)
                Text(name).font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
                Text(verbatim: "\(w)×\(h)").font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 6)
            .background(on ? Color.accentColor.opacity(0.3) : Color(white: 0.2), in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(on ? Color.accentColor : .clear, lineWidth: 2) }
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
/// 大きさの数字。打っている途中は、使える値になったときだけ反映する
private struct SizeField: View {
    let title: String
    @Binding var value: Int
    @State private var text = ""
    @FocusState private var typing: Bool
    var body: some View {
        TextField(title, text: $text).keyboardType(.numberPad).multilineTextAlignment(.center).monospacedDigit().focused($typing)
            .frame(width: 58).padding(.vertical, 5).background(Color(white: 0.2), in: .rect(cornerRadius: 6))
            .onAppear { text = String(value) }
            .onChange(of: text) { _, t in if typing, let n = Int(t), n >= 16, n <= 4096 { value = VideoSettings.even(n) } }
            .onChange(of: value) { _, v in if !typing { text = String(v) } }
            .onChange(of: typing) { _, on in if !on { text = String(value) } }
    }
}
