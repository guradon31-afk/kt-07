import UIKit
import CoreText

/// 文字を描く。長さはどれも、文字の大きさを100としたときの値
enum Lettering {
    private static let em: CGFloat = 100
    private static let big = CGSize(width: 100_000, height: 100_000)
    private static let how: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    static func font(_ f: Typeface, _ size: CGFloat) -> UIFont {
        switch f {
        case .gothic: return .systemFont(ofSize: size, weight: .medium)
        case .bold: return .systemFont(ofSize: size, weight: .black)
        case .rounded: return UIFont.systemFont(ofSize: size, weight: .bold).fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? .boldSystemFont(ofSize: size)
        case .serif: return UIFont(name: "HiraMinProN-W6", size: size) ?? .systemFont(ofSize: size)
        }
    }
    static func font(_ c: Caption, _ size: CGFloat) -> UIFont {
        if let n = c.font, let f = UIFont(name: n, size: size) { return f }
        return font(c.face, size)
    }

    /// 1回の塗り。外の縁・縁・中身の順に重ねる
    private struct Coat { var color: Paint; var stroke: CGFloat }
    private static func coats(_ c: Caption) -> [Coat] {
        var out: [Coat] = []
        if c.rim.on, c.rim.width > 0 { out.append(Coat(color: c.rim.color, stroke: c.width + c.rim.width)) }
        if c.width > 0 { out.append(Coat(color: c.edge, stroke: c.width)) }
        return out + [Coat(color: c.color, stroke: 0)]
    }
    /// alpha: 文字の範囲ごとの濃さ。nilなら全部そのまま
    private static func text(_ c: Caption, _ s: String, _ coat: Coat, _ alpha: [(NSRange, CGFloat)]? = nil) -> NSAttributedString {
        func color(_ a: CGFloat) -> UIColor { UIColor(red: coat.color.r, green: coat.color.g, blue: coat.color.b, alpha: a) }
        func ink(_ a: CGFloat) -> [NSAttributedString.Key: Any] {
            let u = color(a); var d: [NSAttributedString.Key: Any]
            if c.tall { d = [NSAttributedString.Key(kCTForegroundColorAttributeName as String): u.cgColor]; if coat.stroke > 0 { d[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = u.cgColor } }
            else { d = [.foregroundColor: u]; if coat.stroke > 0 { d[.strokeColor] = u } }
            return d
        }
        var a: [NSAttributedString.Key: Any] = [.font: font(c, em), .kern: em * c.spacing]
        if coat.stroke > 0 { a[.strokeWidth] = -coat.stroke * 200 }       // 内側は上から塗るので、太さは2倍
        if c.tall { a[NSAttributedString.Key(kCTVerticalFormsAttributeName as String)] = true }
        else {
            let p = NSMutableParagraphStyle(); p.alignment = c.lineup == .left ? .left : c.lineup == .right ? .right : .center; p.lineSpacing = em * max(0, c.leading)
            a[.paragraphStyle] = p
        }
        a.merge(ink(alpha == nil ? 1 : 0)) { $1 }
        let t = NSMutableAttributedString(string: s, attributes: a)
        for (r, k) in alpha ?? [] { t.addAttributes(ink(k), range: r) }
        return t
    }
    private static func whole(_ c: Caption) -> String { c.text.isEmpty ? " " : c.text }

    // MARK: 大きさ

    /// 縁や影を含めた大きさ
    static func box(_ c: Caption) -> CGSize {
        let b = body(c), m = margin(c)
        return CGSize(width: b.width + m.width * 2, height: b.height + m.height * 2)
    }
    private static func body(_ c: Caption) -> CGSize {
        if c.tall {
            let l = columns(c)
            return CGSize(width: em * CGFloat(l.count) + em * max(0, c.leading) * CGFloat(l.count - 1), height: ceil(max(em / 2, l.map { length($0.text, c) }.max() ?? 0)))
        }
        let r = text(c, whole(c), Coat(color: c.color, stroke: 0)).boundingRect(with: big, options: how, context: nil)
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }
    /// 文字のまわりの余白。飾りの大きいフォントは行の枠からはみ出すので、切れないように広く取る
    private static func margin(_ c: Caption) -> CGSize {
        let edge = (c.width + (c.rim.on ? c.rim.width : 0)) * 100 + 4
        var w = edge, h = edge
        if c.shade.on { w += (abs(c.shade.x) + c.shade.blur) * 100; h += (abs(c.shade.y) + c.shade.blur) * 100 }
        w += c.typing.room.0 * 100; h += c.typing.room.1 * 100
        if c.tall { h += 14 }        // 縦書きは、フォントによって字が少し下に寄る
        guard c.font != nil else { return CGSize(width: w, height: h) }
        let f = font(c, em) as CTFont, up = CTFontGetAscent(f), down = CTFontGetDescent(f)
        var side: CGFloat = 0, over: CGFloat = 0
        var flat = c; flat.tall = false
        for l in c.text.split(whereSeparator: \.isNewline) {
            let t = CTLineCreateWithAttributedString(text(flat, String(l), Coat(color: c.color, stroke: 0)))
            let ink = CTLineGetBoundsWithOptions(t, .useGlyphPathBounds)
            guard !ink.isNull, !ink.isInfinite else { continue }
            side = max(side, -ink.minX, ink.maxX - CTLineGetTypographicBounds(t, nil, nil, nil))
            over = max(over, ink.maxY - up, -ink.minY - down)
        }
        if c.tall { let m = max(side, over); side = m; over = m }
        return CGSize(width: w + min(200, ceil(side)), height: h + min(200, ceil(over)))
    }

    // MARK: 縦書き

    private static func columns(_ c: Caption) -> [(text: String, from: Int)] {
        var out: [(text: String, from: Int)] = [], at = 0, one = ""
        for ch in whole(c) {
            if ch.isNewline { out.append((one, at)); at += one.utf16.count + String(ch).utf16.count; one = "" } else { one.append(ch) }
        }
        out.append((one, at)); return out
    }
    private static func length(_ s: String, _ c: Caption) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let l = CTLineCreateWithAttributedString(text(c, s, Coat(color: c.color, stroke: 0)))
        return CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) - em * c.spacing       // 最後の字の後ろの間隔は数えない
    }
    /// 列の中心と、書き始めの高さ
    private static func place(_ k: Int, _ long: CGFloat, _ c: Caption, _ r: CGRect) -> CGPoint {
        let x = r.maxX - em / 2 - CGFloat(k) * em * (1 + max(0, c.leading)), spare = r.height - long
        return CGPoint(x: x, y: r.minY + (c.lineup == .left ? 0 : c.lineup == .right ? spare : spare / 2))
    }

    // MARK: 描く

    /// 1文字ずつの真ん中の位置
    private static func centers(_ c: Caption, _ letters: [NSRange], _ r: CGRect) -> [CGPoint] {
        let plain = Coat(color: c.color, stroke: 0)
        if c.tall {
            var out = [CGPoint](repeating: CGPoint(x: r.midX, y: r.midY), count: letters.count)
            let l = columns(c)
            for (k, col) in l.enumerated() where !col.text.isEmpty {
                let line = CTLineCreateWithAttributedString(text(c, col.text, plain)), at = place(k, length(col.text, c), c, r), end = col.from + col.text.utf16.count
                for (i, q) in letters.enumerated() where q.location >= col.from && q.location < end {
                    let a = CTLineGetOffsetForStringIndex(line, q.location - col.from, nil), b = CTLineGetOffsetForStringIndex(line, q.location + q.length - col.from, nil)
                    out[i] = CGPoint(x: at.x, y: at.y + (a + b - em * c.spacing) / 2)
                }
            }
            return out
        }
        let store = NSTextStorage(attributedString: text(c, whole(c), plain)), set = NSLayoutManager(), room = NSTextContainer(size: CGSize(width: r.width, height: big.height))
        room.lineFragmentPadding = 0; set.usesFontLeading = true; set.addTextContainer(room); store.addLayoutManager(set)
        return withExtendedLifetime(store) {
            letters.map { q in
                let g = set.boundingRect(forGlyphRange: set.glyphRange(forCharacterRange: q, actualCharacterRange: nil), in: room)
                return CGPoint(x: r.minX + g.midX, y: r.minY + g.midY)
            }
        }
    }
    private static func lay(_ c: Caption, _ coat: Coat, _ alpha: [(NSRange, CGFloat)]?, _ r: CGRect, _ g: CGContext) {
        if !c.tall { text(c, whole(c), coat, alpha).draw(with: r, options: how, context: nil); return }
        let l = columns(c)
        for (k, col) in l.enumerated() where !col.text.isEmpty {
            let span = NSRange(location: col.from, length: col.text.utf16.count)
            let mine = alpha.map { $0.filter { NSLocationInRange($0.0.location, span) }.map { (NSRange(location: $0.0.location - col.from, length: $0.0.length), $0.1) } }
            if let mine, mine.isEmpty { continue }
            let at = place(k, length(col.text, c), c, r)
            g.saveGState()
            // 横に書いた行を、右へ90度回して縦にする
            g.translateBy(x: at.x, y: at.y); g.scaleBy(x: 1, y: -1); g.rotate(by: -.pi / 2)
            g.textMatrix = .identity; g.textPosition = .zero
            CTLineDraw(CTLineCreateWithAttributedString(text(c, col.text, coat, mine)), g)
            g.restoreGState()
        }
    }

    /// b: boxの大きさ、z: 100を何ドットで描くかの倍率、at: 1文字ずつ出している途中の時刻
    static func draw(_ c: Caption, _ b: CGSize, _ z: CGFloat, _ at: Double?, _ g: CGContext) {
        let m = margin(c), r = CGRect(x: m.width, y: m.height, width: b.width - m.width * 2, height: b.height - m.height * 2)
        g.setLineJoin(.round)
        UIGraphicsPushContext(g); defer { UIGraphicsPopContext() }
        if c.shade.on {
            // 縁まで描き終えた形に、まとめて影をつける。影の向きは画面の上が正
            let s = c.shade, col = UIColor(red: s.color.r, green: s.color.g, blue: s.color.b, alpha: s.opacity).cgColor
            g.setShadow(offset: CGSize(width: s.x * 100 * z, height: -s.y * 100 * z), blur: s.blur * 100 * z, color: col)
            g.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer { if c.shade.on { g.endTransparencyLayer() } }
        guard let at else { for k in coats(c) { lay(c, k, nil, r, g) }; return }

        let letters = c.letters.map { NSRange($0, in: c.text) }
        var calm: [(NSRange, CGFloat)] = [], moving: [(Int, Typing.Pose)] = []
        for i in letters.indices {
            guard let p = c.typing.pose(i, at) else { continue }
            if p.still { calm.append((letters[i], p.opacity)) } else { moving.append((i, p)) }
        }
        let mid = moving.isEmpty ? [] : centers(c, letters, r)
        for k in coats(c) {
            if !calm.isEmpty { lay(c, k, calm, r, g) }
            for (i, p) in moving {
                g.saveGState()
                g.translateBy(x: mid[i].x, y: mid[i].y + p.y * 100); g.scaleBy(x: p.scale, y: p.scale); g.translateBy(x: -mid[i].x, y: -mid[i].y)
                lay(c, k, [(letters[i], p.opacity)], r, g)
                g.restoreGState()
            }
        }
    }
}
