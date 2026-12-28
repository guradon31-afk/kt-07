import SwiftUI

struct HarmonySheet: View {
    let editor: Editor
    let track: Track
    @Environment(\.dismiss) private var dismiss
    @State private var plan = HarmonyPlan()
    @State private var guess: MusicKey?
    private var usable: Bool { track.mode == .items ? !track.items.isEmpty : track.mode == .tune || track.mode == .speed ? !track.notes.isEmpty : false }
    var body: some View {
        NavigationStack {
            Form {
                Section("重ねる音") {
                    ForEach(HarmonyPlan.Part.allCases) { p in
                        Toggle(p.label, isOn: Binding(get: { plan.parts.contains(p) }, set: { on in
                            if on { plan.parts.append(p) } else { plan.parts.removeAll { $0 == p } }
                        }))
                    }
                }
                Section {
                    Picker("調", selection: $plan.key) {
                        Text("自動（\(guess?.label ?? "推定できません")）").tag(MusicKey?.none)
                        ForEach(MusicKey.all, id: \.self) { Text($0.label).tag(MusicKey?.some($0)) }
                    }
                    Toggle("伴奏とぶつかる音を避ける", isOn: $plan.chords)
                } footer: { Text("音階に合わせて、1音ごとに幅を変えます。違和感があるときは調を選び直してください") }
                Section("混ぜ方") {
                    Knob(title: "元の声との音量差（dB）", value: $plan.volume, range: -24...0)
                    Knob(title: "左右への振り分け（%）", value: $plan.spread, range: 0...100, format: "%.0f")
                }
                if !usable { Text("音程のあるMIDIトラックか、音声トラックで使えます").foregroundStyle(.orange) }
            }
            .navigationTitle("ハモリを作る").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("作る") { editor.addHarmony(track, plan); dismiss() }.disabled(!usable || plan.parts.isEmpty || (plan.key == nil && guess == nil))
                }
            }
            .onAppear { guess = editor.project.guessKey() }
        }
    }
}
