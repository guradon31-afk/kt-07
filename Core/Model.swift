import Foundation

let sampleRate = 48_000.0

struct TempoEvent: Codable, Equatable { var beat: Double; var bpm: Double }
struct MeterEvent: Codable, Equatable { var beat: Double; var num: Int; var den: Int }

struct Note: Codable, Equatable, Identifiable {
    var id = UUID()
    var beat: Double
    var length: Double
    var pitch: Int
    var velocity: Double = 0.8
    var lyric: String?          // 歌詞（ひらがな）
}

struct Media: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var file: String            // プロジェクトフォルダ内のファイル名
    var duration: Double
    var hasVideo: Bool
    var made = false            // 加工で作った音（一覧には出さない）
    var still = false           // 画像
    var silent = false          // 音が入っていない
    var clear: Bool?            // 透明な所がある映像
    var origin: UUID?           // 声だけを抜き出したときの、元の動画
    var solid: Bool { still && file.hasSuffix(".kmesh") }     // 3Dモデル
    var hasSound: Bool { !made && !still && !silent }
}

struct Clip: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var media: UUID
    var start: Double           // 秒（素材ファイルの先頭から）
    var vowel: Double           // ここまでは等速、ここから先を伸ばす
    var end: Double
    var root: Double = 60       // 元の音程（MIDI番号、小数可）
    var edit: VoiceEdit?        // 声の加工。mediaは加工済みの音を指す
    var raw: RawClip?           // 加工前の切り出し
    var folder: String?         // まとめて入れておくフォルダ
    var vocal: Vocal?           // 声の強さ。まだ測っていなければnil
}

enum PlayMode: String, Codable, CaseIterable, Identifiable {
    case tune, speed, oneShot, synth, song, items
    var id: String { rawValue }
    var label: String {
        switch self {
        case .tune: return "音程合わせ（声質を保つ）"
        case .speed: return "再生速度で音程を変える"
        case .oneShot: return "そのまま鳴らす（打楽器）"
        case .synth: return "シンセで鳴らす（素材なし）"
        case .song: return "曲をそのまま流す"
        case .items: return "音声トラック（アイテムを並べる）"
        }
    }
}

struct Effects: Codable, Hashable {
    var kero = Kero()           // 音程の自動補正
    var eq = EQ()
    var attack = 0.0            // 出だしの強さ（-100〜100%）
    var sustain = 0.0           // 余韻の強さ（-100〜100%）
    var ott = OTT()
    var shock = Shock()
    var chorus = Chorus()
    var reverb = Reverb()
    var peak = Peak()
    var max = LoudMax()
    var order = FX.standard     // かける順番
    var comp = false
    var threshold = -18.0, ratio = 3.0, makeup = 0.0
    var added: [FX]?            // 一覧に足したもの
    var resting: [FX]?          // 切ってあるもの（切り替えを持たない効果だけ）
}

struct Track: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var clip: UUID?
    var mode: PlayMode = .tune
    var notes: [Note] = []
    var transpose = 0
    var flatten = true
    var stretch = true          // 音符の長さまで素材を伸ばす
    var choke = false           // 次の音で前の音を切る
    var formant = 0.0           // 半音
    var attack = 0.003, release = 0.02
    var offset = 0.0            // 秒（song用）
    var volume = 0.0            // dB
    var pan = 0.0
    var mute = false, solo = false
    var fx = Effects()
    var items: [Item] = []
    var fadeOn = false          // トラック共通のフェードを全アイテム・全音符に使う
    var fadeIn = Fade(), fadeOut = Fade()
    var video = TrackVideo()
    var synth = Synth()
    var voiceOf: UUID?          // 歌詞から並べたトラックなら、もとのMIDIトラック
    var sends: [Send] = []
    var toMaster = true         // マスターへも出す
    var film: Int?              // レイヤーに置いた動画の音を入れるトラックなら、その番号

    /// 音量・パン以外（＝鳴らし直しが必要な設定）が同じか
    func sameSound(_ o: Track) -> Bool {
        var a = self, b = o
        for k in [\Track.volume, \Track.pan] { a[keyPath: k] = 0; b[keyPath: k] = 0 }
        for k in [\Track.mute, \Track.solo] { a[keyPath: k] = false; b[keyPath: k] = false }
        a.fx.added = nil; b.fx.added = nil
        a.sends = []; b.sends = []; a.toMaster = true; b.toMaster = true
        a.name = ""; b.name = ""; a.video = TrackVideo(); b.video = TrackVideo()
        return a == b
    }
}

struct Project: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var tempo = [TempoEvent(beat: 0, bpm: 140)]
    var meter = [MeterEvent(beat: 0, num: 4, den: 4)]
    var media: [Media] = []
    var clips: [Clip] = []
    var tracks: [Track] = []
    var master = 0.0
    var eq = EQ()               // マスターのイコライザー
    var ott = OTT()             // マスターのOTT
    var shock = Shock()         // マスターの音圧アップ
    var peak = Peak()           // マスターのリミッター
    var max = LoudMax()
    var masterOrder = FX.master
    var voiceOnly: Bool?        // 映像を使わない
    var masterAdded: [FX]?, masterResting: [FX]?
    var overlap = Overlap.crossfade
    var timebase = Timebase.position
    var video = VideoSettings()
    var objects: [VisualObject] = []    // レイヤーに置いた映像・画像・文字

    func seconds(_ beat: Double) -> Double {
        var t = 0.0
        for (i, e) in tempo.enumerated() {
            let next = i + 1 < tempo.count ? tempo[i + 1].beat : .infinity
            if beat <= next { return t + (beat - e.beat) * 60 / e.bpm }
            t += (next - e.beat) * 60 / e.bpm
        }
        return t
    }

    func beat(_ seconds: Double) -> Double {
        var t = 0.0
        for (i, e) in tempo.enumerated() {
            let next = i + 1 < tempo.count ? tempo[i + 1].beat : .infinity
            let span = (next - e.beat) * 60 / e.bpm
            if seconds <= t + span { return e.beat + (seconds - t) * e.bpm / 60 }
            t += span
        }
        return 0
    }

    /// 小節線の位置。拍子の変更に追従する
    func bars(until limit: Double) -> [Double] {
        var out: [Double] = []
        for (i, m) in meter.enumerated() {
            let next = i + 1 < meter.count ? min(meter[i + 1].beat, limit) : limit
            let len = Double(m.num) * 4 / Double(m.den)
            guard len > 0 else { continue }
            var b = m.beat
            while b < next - 1e-6 { out.append(b); b += len }
        }
        return out
    }

    var masterFX: MasterFX {
        get { MasterFX(eq: eq, ott: ott, shock: masterResting?.contains(.shock) == true ? Shock() : shock, peak: peak, max: max, order: masterOrder) }
        set { eq = newValue.eq; ott = newValue.ott; shock = newValue.shock; peak = newValue.peak; max = newValue.max; masterOrder = newValue.order }
    }
    /// マスター音量。音圧アップの後に掛かる
    var masterGain: Float { Float(pow(10, master / 20)) }

    func gains() -> [(Float, Float)] {
        return zip(tracks, audible()).map { t, on in
            if !on || !t.toMaster { return (0, 0) }
            let g = pow(10, t.volume / 20)
            // 中央で0dBになるパン
            return (Float(g * min(1, 1 - t.pan)), Float(g * min(1, 1 + t.pan)))
        }
    }
}

func noteName(_ p: Int) -> String {
    let n = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    return n[((p % 12) + 12) % 12] + String(Int((Double(p) / 12).rounded(.down)) - 1)
}
func hz(_ midi: Double) -> Double { 440 * pow(2, (midi - 69) / 12) }
func midi(_ hz: Double) -> Double { 69 + 12 * log2(hz / 440) }
