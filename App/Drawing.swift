import UIKit
import ImageIO

/// 文字・図形・画像を、使う大きさの透明つき画像にする
enum Drawing {
    /// 見た目が同じものを見分けるための印
    struct Key: Hashable {
        var kind: ObjectKind, media: UUID?, caption: Caption?, figure: Figure?, color: Paint?
        var w: Int, h: Int, fonts = 0, reveal: Double?
        init(_ o: VisualObject, _ l: Layer, _ cw: Double, _ ch: Double) {
            kind = o.kind; media = o.kind == .image ? o.media : nil
            var c = o.caption; c.size = 0; caption = o.kind == .text ? c : nil
            if o.kind == .text {
                reveal = l.reveal
                // 出きったあとは、時間の設定が違っても同じ絵
                if reveal == nil { let q = c.typing; c.typing = Typing(); c.typing.on = q.on; c.typing.style = q.style }
                c.typing.skip = 0; caption = c
            }
            if o.kind == .text, c.font != nil { fonts = FontShelf.stamp }
            figure = o.kind == .shape ? o.figure : nil; color = o.kind == .shape ? o.color : nil
            // 拡大する動きのときだけ細かく作る。少しずつ変わる大きさでは作り直さない
            let g = max(1, o.video.motion.on ? o.video.motion.scale : 1, o.leave.on ? o.leave.scale : 1, o.keys.map { $0.pose.scale * max(1, $0.pose.wide) }.max() ?? 1) * max(1, o.kind == .shape ? 1 : o.video.zoom)
            // カメラで近づくときは、2倍ごとに細かくする
            let near = l.gain > 1.05 ? pow(2, ceil(log2(l.gain) - 0.07)) : 1, k = min(g * near, max(3, min(4, near)))
            w = max(2, min(4096, Int((o.video.w * cw * k).rounded(.up)))); h = max(2, min(4096, Int((o.video.h * ch * k).rounded(.up))))
        }
    }

    static func wrap(_ o: inout VisualObject, _ s: VideoSettings) {
        let b = Lettering.box(o.caption), k = o.caption.size * Double(s.height) / 100
        let cx = o.video.x + o.video.w / 2, cy = o.video.y + o.video.h / 2
        o.video.w = b.width * k / Double(s.width); o.video.h = b.height * k / Double(s.height)
        o.video.x = cx - o.video.w / 2; o.video.y = cy - o.video.h / 2
    }

    static func make(_ k: Key, file: URL?) -> Still? {
        switch k.kind {
        case .movie, .cross, .group, .camera, .model, .wave: return nil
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
            let b = Lettering.box(cap), z = min(CGFloat(k.w) / b.width, CGFloat(k.h) / b.height)
            let w = Int((b.width * z).rounded(.up)), h = Int((b.height * z).rounded(.up))
            return paint(max(2, w), max(2, h)) { c in
                c.translateBy(x: 0, y: CGFloat((h + 1) & ~1)); c.scaleBy(x: z, y: -z)
                Lettering.draw(cap, b, z, k.reveal, c)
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

    /// 透明度つきの画像。色に透明度は掛かっていない
    static func clearImage(_ rgba: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let from = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: from, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// その時刻の画面を、書き出しと同じ大きさの画像にする
    static func snapshot(_ p: Project, _ dir: URL, at t: Double, png: Bool, hall: Hall? = nil) async throws -> URL {
        let s = p.video, reel = Reel(limitMB: max(100, min(400, MediaIO.freeMemory / 4)), fps: 60)
        await reel.open(p.shownMedia, in: dir)
        reel.hall = hall
        let c = Still(s.width, s.height), list = Stage(p).layers(t); var cut: CGImage?
        let paint: (Still) -> Void = { d in d.draw(list) { reel.frame($0, Double(s.width), Double(s.height), wait: true) } }
        if s.clear == true, png { cut = clearImage(Still.matte(mult: false, (c, Still(s.width, s.height)), draw: paint), c.w, c.h) } else { c.fill(s); paint(c) }
        if let e = reel.error { throw e }
        try FileManager.default.createDirectory(at: Filmer.folder, withIntermediateDirectories: true)
        let name = p.name.replacingOccurrences(of: "/", with: "-"), ms = Int((t * 1000).rounded())
        let to = Filmer.folder.appendingPathComponent(String(format: "%@_%d-%02d-%03d.%@", name.isEmpty ? "frame" : name, ms / 60000, ms / 1000 % 60, ms % 1000, png ? "png" : "jpg"))
        guard let i = cut ?? image(c), let d = png ? UIImage(cgImage: i).pngData() : UIImage(cgImage: i).jpegData(compressionQuality: 0.95) else { throw AppError("画像を作れませんでした") }
        try d.write(to: to, options: .atomic)
        return to
    }
}
