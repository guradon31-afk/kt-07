import SwiftUI

/// 数字の入力欄。確定したときだけ値を変える
struct NumberField: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var format = "%.1f"
    @State private var text = ""
    @FocusState private var on: Bool
    private var shown: String { let s = String(format: format, value); return Double(s) == 0 ? s.replacingOccurrences(of: "-", with: "") : s }
    var body: some View {
        TextField("", text: $text)
            .keyboardType(.numbersAndPunctuation).submitLabel(.done).autocorrectionDisabled()
            .focused($on).monospacedDigit()
            .onAppear { text = shown }
            .onChange(of: value) { _, _ in if !on { text = shown } }
            .onChange(of: on) { _, now in if now { text = "" } else { commit() } }
            .onSubmit { on = false }
    }
    /// 全角や長音の横棒で打っても数字として読む
    static func read(_ text: String) -> Double? {
        var s = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? text
        for (a, b) in [("ー", "-"), ("ｰ", "-"), ("−", "-"), ("–", "-"), ("—", "-"), (",", "."), (" ", "")] { s = s.replacingOccurrences(of: a, with: b) }
        guard let v = Double(s), v.isFinite else { return nil }
        return v
    }
    private func commit() {
        if let v = Self.read(text) { value = max(range.lowerBound, min(range.upperBound, v)) }
        text = shown
    }
}

/// 押し続けると進み続ける小さなボタン
struct NudgeButton: View {
    let icon: String, label: String
    let act: () -> Void
    var body: some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 13, weight: .bold)).frame(width: 34, height: 32).background(Color(white: 0.28), in: .rect(cornerRadius: 6)) }
            .buttonStyle(.borderless).buttonRepeatBehavior(.enabled).accessibilityLabel(label)
    }
}

extension Editor {
    var fps: Double { Double(max(1, project.video.fps)) }
    /// 今のコマ（最初が0）
    var frame: Int { let _ = cursor; return Int((player.seconds * fps).rounded()) }
    func go(_ f: Int) { if playing { toggle() }; seek(Double(max(0, f)) / fps) }
}

/// プレビューの下のコマ送り。ボタンで1コマ、真ん中をなぞると続けて送る
struct JogBar: View {
    let editor: Editor
    let moved: () -> Void
    @State private var from: Int?
    @State private var typing = false
    @State private var text = ""
    private func go(_ f: Int) { editor.go(f); moved() }
    private var last: Int { VideoSettings.frames(editor.length, editor.project.video.fps) }
    var body: some View {
        HStack(spacing: 6) {
            NudgeButton(icon: "backward.end.fill", label: "1コマ目へ") { go(0) }
            NudgeButton(icon: "chevron.left", label: "1コマ戻る") { go(editor.frame - 1) }
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in wheel(editor.frame) }
            NudgeButton(icon: "chevron.right", label: "1コマ進む") { go(editor.frame + 1) }
            NudgeButton(icon: "forward.end.fill", label: "最後のコマへ") { go(last - 1) }
        }
        .padding(.horizontal, 10).padding(.top, 6)
        .alert("何コマ目へ移動しますか？", isPresented: $typing) {
            TextField("1〜\(last)", text: $text).keyboardType(.numbersAndPunctuation)
            Button("移動") { if let v = NumberField.read(text), abs(v) < 1e8 { go(Int(v) - 1) } }
            Button("キャンセル", role: .cancel) {}
        }
    }
    private func wheel(_ f: Int) -> some View {
        Canvas { c, s in
            let gap = 9.0, mid = Double(s.width) / 2, n = Int(mid / gap) + 1
            for k in (f - n)...(f + n) where k >= 0 {
                let x = mid + Double(k - f) * gap, long = k % 5 == 0
                c.fill(Path(CGRect(x: x, y: long ? 2 : 7, width: 1, height: Double(s.height) - (long ? 4 : 14))), with: .color(.white.opacity(long ? 0.4 : 0.2)))
            }
        }
        .overlay {
            Text("\(f + 1) / \(last)").font(.caption.bold()).monospacedDigit().lineLimit(1).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 4).background(Color(white: 0.12), in: .capsule)
        }
        .frame(maxWidth: .infinity).frame(height: 32).background(Color(white: 0.12), in: .rect(cornerRadius: 6)).contentShape(Rectangle())
        .onTapGesture { text = ""; typing = true }
        .gesture(DragGesture(minimumDistance: 3).onChanged { d in
            let a = from ?? editor.frame; from = a
            let to = max(0, a - Int((Double(d.translation.width) / 9).rounded()))
            if to != editor.frame { go(to) }
        }.onEnded { _ in from = nil })
        .accessibilityElement().accessibilityLabel("コマ").accessibilityValue("\(f + 1)コマ目")
        .accessibilityAdjustableAction { go(editor.frame + ($0 == .increment ? 1 : -1)) }
    }
}

/// 名前、◀、数字、▶、なぞって変える目盛り
private struct ValueRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step = 1.0
    var format = "%.1f"
    var drag = 1.0                  // 1ポイントなぞったときの変化
    var color = Color.white
    @State private var from: Double?
    @State private var typing = false
    @State private var text = ""
    private func set(_ v: Double) { value = max(range.lowerBound, min(range.upperBound, v)) }
    var body: some View {
        HStack(spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).frame(width: 38, alignment: .leading)
            NudgeButton(icon: "chevron.left", label: "\(title)を減らす") { set(value - step) }
            Button { text = ""; typing = true } label: {
                Text(String(format: format, abs(value) < 1e-6 ? 0 : value)).font(.subheadline.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(color)
                    .frame(width: 70, height: 32).background(Color(white: 0.2), in: .rect(cornerRadius: 6))
            }.buttonStyle(.borderless).accessibilityLabel("\(title)を入力").accessibilityValue(String(format: format, value))
            NudgeButton(icon: "chevron.right", label: "\(title)を増やす") { set(value + step) }
            ruler
        }
        .frame(height: 36)
        .alert("\(title)を入力", isPresented: $typing) {
            TextField(String(format: format, value), text: $text).keyboardType(.numbersAndPunctuation)
            Button("決定") { if let v = NumberField.read(text) { set(v) } }
            Button("キャンセル", role: .cancel) {}
        }
    }
    private var ruler: some View {
        Canvas { c, s in
            let gap = 7.0, mid = Double(s.width) / 2, off = (value / drag).truncatingRemainder(dividingBy: gap * 5)
            var x = mid - off - gap * 5 * ((mid / (gap * 5)).rounded(.up) + 1)
            var n = 0
            while x < Double(s.width) {
                if x > 0 { c.fill(Path(CGRect(x: x, y: 4, width: 1, height: Double(s.height) - 8)), with: .color(.white.opacity(n % 5 == 0 ? 0.45 : 0.18))) }
                x += gap; n += 1
            }
            c.fill(Path(CGRect(x: mid - 1, y: 0, width: 2, height: Double(s.height))), with: .color(.accentColor))
        }
        .frame(maxWidth: .infinity).frame(height: 32).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { d in
            let a = from ?? value; from = a
            set(a - Double(d.translation.width) * drag)
        }.onEnded { _ in from = nil })
        .accessibilityElement().accessibilityLabel("\(title)の目盛り").accessibilityValue(String(format: format, value))
        .accessibilityAdjustableAction { set(value + ($0 == .increment ? step : -step)) }
    }
}

/// 選んだものの位置・回転・大きさ・傾斜を、数字とボタンで細かく直す
struct SpotPad: View {
    let editor: Editor
    let id: UUID
    @State private var mode = Mode.move
    @State private var easing = false
    @State private var from: Spot?
    @State private var angle: Double?
    @AppStorage("spot.step") private var step = 1.0
    @AppStorage("spot.corner") private var corner = false
    @AppStorage("spot.link") private var link = true
    enum Mode: CaseIterable {
        case move, turn, size, skew, clear, aim, time
        var icon: String {
            switch self { case .move: return "arrow.up.and.down.and.arrow.left.and.right"; case .turn: return "arrow.triangle.2.circlepath"; case .size: return "arrow.up.left.and.arrow.down.right"; case .skew: return "skew"; case .clear: return "circle.lefthalf.filled"; case .aim: return "scope"; case .time: return "clock" }
        }
        var label: String { switch self { case .move: return "移動"; case .turn: return "回転"; case .size: return "大きさ"; case .skew: return "傾斜"; case .clear: return "不透明度"; case .aim: return "見る点"; case .time: return "時間" } }
    }
    private var o: VisualObject { editor.object(id) ?? VisualObject() }
    /// 今の画面で打つキーの項目。「時間」にはない
    private var part: Part? { switch mode { case .move: return .move; case .turn: return .turn; case .size: return .size; case .skew: return .skew; case .clear: return .clear; case .aim: return .aim; case .time: return nil } }
    private var modes: [Mode] { o.kind == .camera ? [.move, .aim, .turn, .time] : Mode.allCases.filter { $0 != .aim } }
    private var keys: [KeyFrame] { part.map { o.keys($0) } ?? o.keys }
    private var fps: Double { Double(max(1, editor.project.video.fps)) }
    /// 赤い線の、先頭からの拍
    private var now: Double { let _ = editor.cursor; return max(0, min(o.length, editor.project.beat(editor.player.seconds) - o.beat)) }
    private var frame: Int { let _ = editor.cursor; return Int((editor.player.seconds * fps).rounded()) }

    private func still() { if editor.playing { editor.toggle(); go(frame) } }
    private func go(_ f: Int) { if editor.playing { editor.toggle() }; editor.seek(Double(max(0, f)) / fps) }
    private func change(_ f: (inout Spot) -> Void) {
        still()
        let b = now, s = editor.project.video
        editor.editObject(id) { $0.setSpot(b, s, f) }
    }
    private func bind(_ k: WritableKeyPath<Spot, Double>, plus: Double = 0, times: Double = 1) -> Binding<Double> {
        Binding(get: { o.spot(now, editor.project.video)[keyPath: k] * times + plus }, set: { v in change { $0[keyPath: k] = (v - plus) / times } })
    }
    /// X軸・Y軸の回転。回転のキーとは別の項目なので、打つキーも別になる
    private func tilt(_ k: WritableKeyPath<Spot, Double>) -> Binding<Double> { bind(k) }
    private func size(_ k: WritableKeyPath<Spot, Double>) -> Binding<Double> {
        let other: WritableKeyPath<Spot, Double> = k == \Spot.w ? \Spot.h : \Spot.w
        return Binding(get: { o.spot(now, editor.project.video)[keyPath: k] }, set: { v in change { s in
            let r = max(1, v) / max(0.001, s[keyPath: k]); s[keyPath: k] = max(1, v)
            if link || o.kind == .text { s[keyPath: other] *= r }
        } })
    }

    var body: some View {
        VStack(spacing: 6) {
            clock
            strip
            HStack(alignment: .top, spacing: 8) {
                side
                if easing, let k = segment { curve(k); shapes(k) } else {
                VStack(spacing: 4) { center }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).id(mode)
                VStack(spacing: 2) { ForEach(modes, id: \.self) { m in pick(m) } }
                }
            }
        }
        .padding(.horizontal, 8).padding(.top, 4)
        .onChange(of: keys.count) { _, n in if n < 2 { easing = false } }
    }

    // MARK: コマ送り

    private var clock: some View {
        let keys = keys, t = now, first = editor.project.frame(o.beat), last = editor.project.frame(o.beat + o.length)
        let label: String = editor.playing ? "再生中" : "\(frame - first + 1) / \(last - first)コマ"
        return HStack(spacing: 5) {
            NudgeButton(icon: "backward.end.fill", label: "オブジェクトの先頭へ") { go(editor.project.frame(o.beat)) }
            NudgeButton(icon: "chevron.left.2", label: "前のキーへ") { if let k = keys.last(where: { $0.at < t - 0.02 }) { jump(k) } }.disabled(!keys.contains { $0.at < t - 0.02 })
            NudgeButton(icon: "chevron.left", label: "1コマ戻る") { go(frame - 1) }
            Text(label).font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity)
            NudgeButton(icon: "chevron.right", label: "1コマ進む") { go(frame + 1) }
            NudgeButton(icon: "chevron.right.2", label: "次のキーへ") { if let k = keys.first(where: { $0.at > t + 0.02 }) { jump(k) } }.disabled(!keys.contains { $0.at > t + 0.02 })
            NudgeButton(icon: "forward.end.fill", label: "オブジェクトの終わりへ") { go(editor.project.frame(o.beat + o.length) - 1) }
        }
    }
    private func jump(_ k: KeyFrame) { if editor.playing { editor.toggle() }; editor.seek(editor.project.seconds(o.beat + k.at)) }
    /// オブジェクト全体を横幅いっぱいに縮めた帯。なぞると赤い線が動く
    private var strip: some View {
        GeometryReader { g in
            let w = Double(g.size.width), len = max(1e-6, o.length)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5).fill(Color.blue.opacity(0.4))
                // 今の項目のキーを黄色で、ほかの項目のキーは小さく薄く出す
                ForEach(o.keys) { k in
                    let mine = part == nil || k.part == part, x: Double = k.at / len * w - (mine ? 6.5 : 4)
                    Image(systemName: "diamond.fill").font(.system(size: mine ? 12 : 7)).foregroundStyle(mine ? Color.yellow : Color.white.opacity(0.45)).offset(x: CGFloat(x), y: mine ? 0 : 9).zIndex(mine ? 1 : 0)
                }
                TimelineView(.periodic(from: .now, by: 1 / 20)) { _ in
                    Rectangle().fill(Color.red).frame(width: 2).offset(x: line(w, len))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let b = o.beat + max(0, min(1, Double(d.location.x) / w)) * len
                go(max(editor.project.frame(o.beat), min(editor.project.frame(o.beat + o.length) - 1, editor.project.frame(b))))
            })
        }
        .frame(height: 26).accessibilityLabel("時間の帯")
    }

    private func line(_ w: Double, _ len: Double) -> CGFloat {
        let at = (editor.project.beat(editor.player.seconds) - o.beat) / len * w
        return CGFloat(max(0, min(w - 2, at)))
    }

    // MARK: 左右のボタン

    private var side: some View {
        let keys = keys, t = now, here = keys.first { abs($0.at - t) < 0.02 }
        return VStack(spacing: 6) {
            Button { still(); if let h = here { editor.editObject(id) { $0.removeKey(h.id) } } else if let part { editor.pose(id, part) } } label: { icon(here == nil ? "diamond" : "diamond.fill", .yellow) }
                .disabled(part == nil)
                .accessibilityLabel(here == nil ? "ここにキーを追加" : "ここのキーを消す")
            Button { still(); easing.toggle() } label: { icon("point.topleft.down.to.point.bottomright.curvepath", easing ? .green : .white) }
                .disabled(part == nil || keys.count < 2).accessibilityLabel("次のキーまでのイージング")
            Menu {
                Picker("◀▶で動く量", selection: $step) { Text("0.1ずつ").tag(0.1); Text("1ずつ").tag(1.0); Text("10ずつ").tag(10.0) }
                Picker("位置の数え方", selection: $corner) { Text("画面の中央が0").tag(false); Text("左上が0").tag(true) }
                Button("画面の中央に置く") { change { $0.x = 0; $0.y = 0 } }
                Button("回転・傾斜・奥行きを0に戻す") { change { $0.turn = 0; $0.tiltX = 0; $0.tiltY = 0; $0.skewX = 0; $0.skewY = 0; $0.z = o.kind == .camera ? -1024 : 0 } }
            } label: { icon("ellipsis.circle", .white) }.accessibilityLabel("刻みと原点")
            if let part { Text("\(part.label)\n\(keys.count)個").font(.system(size: 9)).multilineTextAlignment(.center).foregroundStyle(keys.isEmpty ? Color.secondary : Color.yellow).frame(width: 40) }
            Text(step < 1 ? "±0.1" : String(format: "±%.0f", step)).font(.caption2).foregroundStyle(.secondary)
        }.buttonStyle(.borderless)
    }
    private func icon(_ n: String, _ c: Color) -> some View { Image(systemName: n).font(.system(size: 18)).foregroundStyle(c).frame(width: 36, height: 32).background(Color(white: 0.16), in: .rect(cornerRadius: 7)) }
    /// その項目にキーがあるか
    private func dotted(_ m: Mode) -> Bool {
        switch m { case .move: return o.has(.move); case .turn: return o.has(.turn); case .size: return o.has(.size); case .skew: return o.has(.skew); case .clear: return o.has(.clear); case .aim: return o.has(.aim); case .time: return false }
    }
    private func pick(_ m: Mode) -> some View {
        Button { mode = m } label: { icon(m.icon, mode == m ? .green : .white).overlay(alignment: .topTrailing) { if dotted(m) { Circle().fill(Color.yellow).frame(width: 7, height: 7).padding(3) } } }.buttonStyle(.borderless).accessibilityLabel(m.label).accessibilityAddTraits(mode == m ? .isSelected : [])
    }

    // MARK: イージング

    /// 赤い線がある、キーとキーの間
    private var segment: Int? {
        let k = keys, t = now
        return k.count < 2 ? nil : min(k.count - 2, k.lastIndex { $0.at <= t + 0.001 } ?? 0)
    }
    private func ease(_ k: Int) -> Binding<Ease> {
        Binding(get: { let q = keys; return q.indices.contains(k) ? q[k].ease : Ease() }, set: { v in if let part { editor.ease(id, part, k, v) } })
    }
    private func curve(_ k: Int) -> some View {
        let e = ease(k), a = keys[k].at, b = keys[k + 1].at, u = (now - a) / max(1e-9, b - a)
        return VStack(spacing: 4) {
            EaseGraph(ease: e, now: u >= 0 && u <= 1 ? u : nil).frame(minHeight: 110, maxHeight: .infinity)
            if e.wrappedValue.kind != .linear, e.wrappedValue.kind != .curve {
                Picker("向き", selection: e.side) { ForEach(EaseSide.allCases) { Text($0.label).tag($0) } }.pickerStyle(.segmented)
            }
            HStack {
                Text("\(part?.label ?? "") \(k + 1)→\(k + 2)：\(e.wrappedValue.kind.label)").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Button("全部に使う") { if let part { editor.ease(id, part, nil, e.wrappedValue) } }.font(.caption).buttonStyle(.bordered)
            }
        }
    }
    /// 形の見本。押すとその動きになる
    private func shapes(_ k: Int) -> some View {
        let e = ease(k), kinds: [EaseKind] = [.curve] + EaseKind.allCases.filter { $0 != .curve }
        return ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 5) {
                ForEach(kinds) { x in
                    let on = e.wrappedValue.kind == x
                    Button { e.wrappedValue.kind = x } label: {
                        VStack(spacing: 1) {
                            Canvas { c, s in
                                var v = e.wrappedValue; v.kind = x
                                var p = Path()
                                for i in 0...30 {
                                    let t: Double = Double(i) / 30, x: Double = 0.1 + t * 0.8, y: Double = 0.82 - v.at(t) * 0.64
                                    let q = CGPoint(x: x * Double(s.width), y: y * Double(s.height))
                                    if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                                }
                                c.stroke(p, with: .color(on ? .green : .white), lineWidth: 2)
                            }.frame(width: 46, height: 34)
                            Text(x == .linear ? "一定" : x == .curve ? "自分で" : x.rawValue).font(.system(size: 9)).foregroundStyle(on ? Color.green : Color.secondary)
                        }.background(Color(white: on ? 0.24 : 0.14), in: .rect(cornerRadius: 7))
                    }.buttonStyle(.borderless).accessibilityLabel(x.label)
                }
            }
        }.frame(width: 48)
    }

    // MARK: 数字

    @ViewBuilder private var center: some View {
        let s = editor.project.video, sw = Double(s.width), sh = Double(s.height), far = -20_000.0...20_000.0
        switch mode {
        case .move:
            ValueRow(title: "X", value: bind(\.x, plus: corner ? sw / 2 : 0), range: far, step: step, drag: 2, color: .green)
            ValueRow(title: "Y", value: bind(\.y, plus: corner ? sh / 2 : 0), range: far, step: step, drag: 2, color: .green)
            ValueRow(title: "Z", value: bind(\.z), range: (o.kind == .camera ? -20_000 : -1000)...20_000, step: step, drag: 4)
            pad(sw, sh)
        case .turn:
            ValueRow(title: "回転", value: bind(\.turn), range: -3600...3600, step: step, format: "%.1f", drag: 0.5, color: .green)
            if o.kind != .camera {
                ValueRow(title: "X軸", value: tilt(\.tiltX), range: -3600...3600, step: step, drag: 0.5)
                ValueRow(title: "Y軸", value: tilt(\.tiltY), range: -3600...3600, step: step, drag: 0.5)
            }
            dial
        case .size:
            ValueRow(title: "幅", value: size(\.w), range: 1...40_000, step: step, drag: 2, color: .green)
            ValueRow(title: "高さ", value: size(\.h), range: 1...40_000, step: step, drag: 2, color: .green)
            if o.kind != .text { Toggle("縦横の比を保つ", isOn: $link).font(.caption).padding(.trailing, 4) }
            HStack {
                ForEach([0.5, 0.9, 1.1, 2.0], id: \.self) { k in Button(String(format: "×%g", k)) { change { $0.w *= k; $0.h *= k } }.buttonStyle(.bordered).font(.caption) }
            }
        case .skew:
            ValueRow(title: "X傾斜", value: bind(\.skewX), range: -85...85, step: step, drag: 0.25, color: .green)
            ValueRow(title: "Y傾斜", value: bind(\.skewY), range: -85...85, step: step, drag: 0.25, color: .green)
            Text("角度（度）です。Xは横に、Yは縦に傾きます").font(.caption2).foregroundStyle(.secondary)
        case .clear:
            ValueRow(title: "濃さ%", value: bind(\.opacity, times: 100), range: 0...100, step: step, drag: 0.5, color: .green)
            Text("0で見えなくなります").font(.caption2).foregroundStyle(.secondary)
        case .aim:
            ValueRow(title: "横", value: bind(\.aimX), range: far, step: step, drag: 2, color: .green)
            ValueRow(title: "縦", value: bind(\.aimY), range: far, step: step, drag: 2, color: .green)
            ValueRow(title: "奥行き", value: bind(\.aimZ), range: far, step: step, drag: 4)
            Text("カメラが向く点です。0なら画面の中央（レイヤーを決めてあるときは、その相手の中心）").font(.caption2).foregroundStyle(.secondary)
        case .time: time
        }
    }
    private func pad(_ sw: Double, _ sh: Double) -> some View {
        RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.25))
            .overlay { Text("ここをなぞって移動").font(.caption).foregroundStyle(.secondary) }
            .contentShape(Rectangle()).frame(minHeight: 44, maxHeight: .infinity)
            .gesture(DragGesture(minimumDistance: 2).onChanged { d in
                still()
                let a = from ?? o.spot(now, editor.project.video); from = a
                // 画面の見た目と同じ速さで動かす
                let k = max(sw, sh) / 390 / (o.kind == .camera ? 1 : depth(a.z))
                change { $0.x = (a.x + Double(d.translation.width) * k).rounded(); $0.y = (a.y + Double(d.translation.height) * k).rounded() }
            }.onEnded { _ in from = nil })
            .accessibilityHidden(true)
    }
    private var dial: some View {
        GeometryReader { g in
            let r = max(20, min(Double(g.size.width), Double(g.size.height)) / 2 - 14), c = CGPoint(x: g.size.width / 2, y: g.size.height / 2), a = o.spot(now, editor.project.video).turn * .pi / 180
            let tip = CGPoint(x: Double(c.x) + cos(a) * r, y: Double(c.y) + sin(a) * r)
            ZStack {
                Circle().stroke(Color.white.opacity(0.3), lineWidth: 4).frame(width: r * 2, height: r * 2).position(c)
                Circle().fill(Color.white).frame(width: 26, height: 26).position(tip)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { d in
                let t = atan2(Double(d.location.y - c.y), Double(d.location.x - c.x)) * 180 / .pi
                guard let last = angle else { angle = t; return }
                var e = t - last; if e > 180 { e -= 360 } else if e < -180 { e += 360 }        // 何周でも回せる
                angle = t; change { $0.turn += e }
            }.onEnded { _ in angle = nil; change { $0.turn = $0.turn.rounded() } })
        }.frame(minHeight: 80).accessibilityHidden(true)
    }
    /// 置いた時刻と長さをコマで
    @ViewBuilder private var time: some View {
        let p = editor.project
        ValueRow(title: "開始", value: Binding(get: { Double(p.frame(o.beat)) }, set: { v in let b = p.beat(frame: Int(max(0, v.rounded()))); keepLength(b) }), range: 0...1_000_000, step: max(1, step.rounded()), format: "%.0f", drag: 0.5, color: .green)
        ValueRow(title: "長さ", value: Binding(get: { Double(p.frame(o.beat + o.length) - p.frame(o.beat)) }, set: { v in
            let end = p.beat(frame: p.frame(o.beat) + Int(max(1, v.rounded()))); editor.editObject(id) { $0.length = max(0.001, end - $0.beat) }
        }), range: 1...1_000_000, step: max(1, step.rounded()), format: "%.0f", drag: 0.5, color: .green)
        if o.kind == .movie {
            ValueRow(title: "頭出し", value: Binding(get: { (o.offset * fps).rounded() }, set: { v in editor.editObject(id) { $0.offset = max(0, v.rounded() / fps) } }), range: 0...10_000_000, step: max(1, step.rounded()), format: "%.0f", drag: 0.5)
        }
        Text("単位はコマ（毎秒\(p.video.fps)コマ）。◀▶で1コマずつずれます").font(.caption2).foregroundStyle(.secondary)
    }
    /// 秒での長さを保って動かす
    private func keepLength(_ b: Double) {
        let p = editor.project, sec = p.seconds(o.beat + o.length) - p.seconds(o.beat)
        editor.editObject(id) { $0.beat = b; $0.length = p.beat(p.seconds(b) + sec) - b }
    }
}
