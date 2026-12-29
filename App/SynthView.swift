import SwiftUI

extension Editor {
    /// シンセのトラックなら、その高さの音を短く鳴らす。再生中は鳴らさない
    func play(_ pitch: Int, in id: UUID) {
        guard !playing, let t = track(id), t.mode == .synth else { return }
        let p = t.synth.tone == .drums ? pitch : pitch + t.transpose
        try? player.preview(t.synth.note(Double(p), held: 0.35).map { $0 * 1.5 })
    }
}

struct SynthSection: View {
    @Binding var synth: Synth
    let hear: () -> Void
    var body: some View {
        Picker("音色", selection: Binding(get: { synth.tone }, set: { synth = Synth($0); hear() })) { ForEach(Synth.Tone.allCases) { Text($0.label).tag($0) } }
        Button("試しに鳴らす", systemImage: "play.circle") { hear() }
        if synth.tone == .drums { Text("キック36、スネア38、ハイハット42・46など、MIDIの標準の並びで鳴ります").font(.caption).foregroundStyle(.secondary) }
        DisclosureGroup("音作り") {
            Knob(title: "明るさ", value: $synth.bright, range: 0...1, format: "%.2f")
            if synth.tone != .drums {
                Knob(title: "立ち上がり（秒）", value: $synth.attack, range: 0.001...1, format: "%.3f")
                Knob(title: "減衰（秒）", value: $synth.decay, range: 0.02...5, format: "%.2f")
                Knob(title: "伸ばしている間の大きさ", value: $synth.sustain, range: 0...1, format: "%.2f")
                Knob(title: "離したあとの余韻（秒）", value: $synth.release, range: 0.005...3, format: "%.3f")
                Knob(title: "音の厚み（セント）", value: $synth.spread, range: 0...50, format: "%.0f")
                if ![.piano, .organ, .bell, .electric].contains(synth.tone) { Knob(title: "ビブラート（セント）", value: $synth.vibrato, range: 0...50, format: "%.0f") }
            }
            Button("この音色の初期値に戻す") { synth = Synth(synth.tone) }
        }
    }
}
