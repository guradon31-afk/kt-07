import UIKit
import ImageIO
import CoreText

/// 文字・図形・画像を、使う大きさの透明つき画像にする
enum Drawing {
    /// 見た目が同じものを見分けるための印
    struct Key: Hashable {
        var kind: ObjectKind, media: UUID?, caption: Caption?, figure: Figure?, color: Paint?
        var w: Int, h: Int, fonts = 0
        init(_ o: VisualObject, _ l: Layer, _ cw: Double, _ ch: Double) {
            kind = o.kind; media = o.kind == .image ? o.media : nil
            var c = o.caption; c.size = 0; caption = o.kind == .text ? c : nil
            if o.kind == .text, c.font != nil { fonts = FontShelf.stamp }
            figure = o.kind == .shape ? o.figure : nil; color = o.kind == .shape ? o.color : nil
            // 拡大する動きのときだけ細かく作る。少しずつ変わる大きさでは作り直さない
            let g = max(1, o.video.motion.on ? o.video.motion.scale : 1, o.leave.on ? o.leave.scale : 1, o.keys.map { $0.pose.scale * max(1, $0.pose.wide) }.max() ?? 1) * max(1, o.kind == .shape ? 1 : o.video.zoom)
            let k = min(g, 3)
            w = max(2, min(4096, Int((o.video.w * cw * k).rounded(.up)))); h = max(2, min(4096, Int((o.video.h * ch * k).rounded(.up))))
        }
    }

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
    private static func text(_ c: Caption, _ size: CGFloat, edge: Bool) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.alignment = c.lineup == .left ? .left : c.lineup == .right ? .right : .center; p.lineSpacing = size * max(0, c.leading)
        let col = edge ? c.edge : c.color
        var a: [NSAttributedString.Key: Any] = [.font: font(c, size), .paragraphStyle: p, .kern: size * c.spacing, .foregroundColor: UIColor(red: col.r, green: col.g, blue: col.b, alpha: 1)]
        if edge { a[.strokeColor] = a[.foregroundColor]; a[.strokeWidth] = -c.width * 200 }       // 内側は上から塗るので、太さは2倍
        return NSAttributedString(string: c.text.isEmpty ? " " : c.text, attributes: a)
    }
    /// 縁を含めた大きさ（文字の大きさを100としたとき）
    private static func box(_ c: Caption) -> CGSize {
        let r = text(c, 100, edge: false).boundingRect(with: CGSize(width: 100_000, height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let m = margin(c)
        return CGSize(width: ceil(r.width) + m.width * 2, height: ceil(r.height) + m.height * 2)
    }
    /// 文字のまわりの余白。飾りの大きいフォントは行の枠からはみ出すので、切れないように広く取る
    private static func margin(_ c: Caption) -> CGSize {
        let m = (c.width * 200 + 8) / 2
        guard c.font != nil else { return CGSize(width: m, height: m) }
        let f = font(c, 100) as CTFont, line = CTFontGetAscent(f) + CTFontGetDescent(f)
        var side: CGFloat = 0, up: CGFloat = 0
        for l in c.text.split(whereSeparator: \.isNewline) {
            var one = c; one.text = String(l)
            let t = CTLineCreateWithAttributedString(text(one, 100, edge: false))
            let ink = CTLineGetBoundsWithOptions(t, .useGlyphPathBounds)
            guard !ink.isNull, !ink.isInfinite else { continue }
            let wide = CTLineGetTypographicBounds(t, nil, nil, nil)
            side = max(side, -ink.minX, ink.maxX - wide)
            up = max(up, ink.maxY - CTFontGetAscent(f), -ink.minY - CTFontGetDescent(f))
        }
        return CGSize(width: m + min(300, ceil(side)), height: m + min(300, line, ceil(up)))
    }
    static func wrap(_ o: inout VisualObject, _ s: VideoSettings) {
        let b = box(o.caption), k = o.caption.size * Double(s.height) / 100
        let cx = o.video.x + o.video.w / 2, cy = o.video.y + o.video.h / 2
        o.video.w = b.width * k / Double(s.width); o.video.h = b.height * k / Double(s.height)
        o.video.x = cx - o.video.w / 2; o.video.y = cy - o.video.h / 2
    }

    static func make(_ k: Key, file: URL?) -> Still? {
        switch k.kind {
        case .movie, .cross: return nil
        case .image:
            guard let file, let s = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let i = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(k.w, k.h), kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
            return paint(i.width, i.height) { c in c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)) }
        case .shape:
            let col = k.color ?? Paint()
            return paint(k.w, k.h) { c in
                c.setFillColor(red: col.r, green: col.g, blue: col.b, alpha: 1)
                let r = CGRect(x: 0, y: 0, width: k.w, height: k.h)
                if k.figure == .round { c.fillEllipse(in: r) } else { c.fill(r) }
            }
        case .text:
            guard let cap = k.caption else { return nil }
            let b = box(cap), z = min(CGFloat(k.w) / b.width, CGFloat(k.h) / b.height)
            let w = Int((b.width * z).rounded(.up)), h = Int((b.height * z).rounded(.up))
            return paint(max(2, w), max(2, h)) { c in
                c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: z, y: -z)
                c.setLineJoin(.round)
                UIGraphicsPushContext(c); defer { UIGraphicsPopContext() }
                let m = margin(cap), r = CGRect(x: m.width, y: m.height, width: b.width - m.width * 2, height: b.height - m.height * 2)
                if cap.width > 0 { text(cap, 100, edge: true).draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil) }
                text(cap, 100, edge: false).draw(with: r, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
        }
    }
    private static func paint(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> Still? {
        let w = (w + 1) & ~1, h = (h + 1) & ~1
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let d = c.data else { return nil }
        c.clear(CGRect(x: 0, y: 0, width: w, height: h))
        draw(c); c.flush()
        return Still(rgba: d.assumingMemoryBound(to: UInt8.self), stride: c.bytesPerRow, w, h)
    }

    static func image(_ p: Still) -> CGImage? {
        var d = Data(count: p.w * p.h * 4)
        d.withUnsafeMutableBytes { b in if let a = b.bindMemory(to: UInt8.self).baseAddress { kp_rgba(p.image, a, Int32(p.w * 4)) } }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let from = CGDataProvider(data: d as CFData) else { return nil }
        return CGImage(width: p.w, height: p.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: p.w * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: from, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// その時刻の画面を、書き出しと同じ大きさの画像にする
    static func snapshot(_ p: Project, _ dir: URL, at t: Double, png: Bool) async throws -> URL {
        let s = p.video, reel = Reel(limitMB: max(100, min(400, MediaIO.freeMemory / 4)), fps: 60)
        await reel.open(p.shownMedia, in: dir)
        let c = Still(s.width, s.height); c.fill(s)
        c.draw(Stage(p).layers(t)) { reel.frame($0, Double(s.width), Double(s.height), wait: true) }
        if let e = reel.error { throw e }
        try FileManager.default.createDirectory(at: Filmer.folder, withIntermediateDirectories: true)
        let name = p.name.replacingOccurrences(of: "/", with: "-"), ms = Int((t * 1000).rounded())
        let to = Filmer.folder.appendingPathComponent(String(format: "%@_%d-%02d-%03d.%@", name.isEmpty ? "frame" : name, ms / 60000, ms / 1000 % 60, ms % 1000, png ? "png" : "jpg"))
        guard let i = image(c), let d = png ? UIImage(cgImage: i).pngData() : UIImage(cgImage: i).jpegData(compressionQuality: 0.95) else { throw AppError("画像を作れませんでした") }
        try d.write(to: to, options: .atomic)
        return to
    }
}
