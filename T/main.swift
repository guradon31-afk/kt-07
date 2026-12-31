import UIKit
struct AppError: LocalizedError { var errorDescription: String?; init(_ s: String) { errorDescription = s } }
setvbuf(stdout, nil, _IONBF, 0)
var cells: [(String, Caption, Double?)] = []
func cap(_ t: String, _ f: (inout Caption) -> Void) -> Caption { var c = Caption(); c.text = t; f(&c); return c }
func run() async {
    let a = await FontShelf.shared.add([URL(fileURLWithPath: CommandLine.arguments[1])])
    print("ADD", a.faces, a.note ?? "-")
    let again = await FontShelf.shared.add([URL(fileURLWithPath: CommandLine.arguments[1])]); print("AGAIN", again.faces, again.note ?? "-")
    print("MISSING", FontShelf.missing("あ亜𠮷鬱", in: a.faces.first?.id ?? ""), "LABEL", FontShelf.label(a.faces.first?.id ?? ""))
    let mine = a.faces.first?.id, two = a.faces.last?.id
    let t = "音が、「ドーン」。\nabc 12っ"
    cells = [("plain", cap(t) { _ in }, nil), ("left font1", cap(t) { $0.font = mine; $0.lineup = .left }, nil), ("font2", cap(t) { $0.font = two; $0.leading = 0.6 }, nil),
        ("rim", cap(t) { $0.rim.on = true; $0.rim.color = Paint(r: 1, g: 0.1, b: 0.3); $0.edge = Paint(r: 0, g: 0, b: 0.4) }, nil),
        ("shade", cap(t) { $0.shade.on = true; $0.width = 0.03; $0.shade.x = 0.15; $0.shade.y = 0.15 }, nil),
        ("tall", cap(t) { $0.tall = true; $0.lineup = .left }, nil), ("tall font1 rim shade", cap(t) { $0.tall = true; $0.lineup = .right; $0.font = mine; $0.rim.on = true; $0.rim.color = Paint(r: 1, g: 0.1, b: 0.3); $0.shade.on = true }, nil),
        ("tall serif gap", cap(t) { $0.tall = true; $0.face = .serif; $0.leading = 0.5; $0.spacing = 0.2 }, nil)]
    for s in Typing.Style.allCases { for tall in [false, true] {
        let c = cap("あいう\nえお") { $0.tall = tall; $0.rim.on = true; $0.rim.color = Paint(r: 1, g: 0.1, b: 0.3); $0.typing = Typing(on: true, style: s, each: 0.1, fade: 0.3) }
        cells.append(("\(s) \(tall)", c, c.typing.reveal(0.35, 5)))
    } }
    for (n, tall) in [("done", false), ("done", true)] { cells.append((n, cap("あいう\nえお") { $0.tall = tall; $0.rim.on = true; $0.rim.color = Paint(r: 1, g: 0.1, b: 0.3); $0.typing.on = true; $0.typing.style = .slam }, nil)) }
    let W = 1500, H = 1500, cw = 250, ch = 250
    let g = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.setFillColor(red: 0.45, green: 0.6, blue: 0.5, alpha: 1); g.fill(CGRect(x: 0, y: 0, width: W, height: H))
    for (i, x) in cells.enumerated() {
        let b = Lettering.box(x.1), z = min(CGFloat(cw - 10) / b.width, CGFloat(ch - 30) / b.height), w = Int(b.width * z), h = Int(b.height * z)
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: g.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: z, y: -z)
        let t0 = Date(); Lettering.draw(x.1, b, z, x.2, c); let ms = Date().timeIntervalSince(t0) * 1000
        print("CELL", i, x.0, Int(b.width), Int(b.height), String(format: "%.1fms", ms), x.2 ?? -1)
        let r = CGRect(x: i % 6 * cw + 5, y: H - (i / 6 + 1) * ch + 5, width: w, height: h)
        g.draw(c.makeImage()!, in: r); g.setStrokeColor(red: 1, green: 1, blue: 0, alpha: 1); g.stroke(r)
        UIGraphicsPushContext(g); g.saveGState(); g.translateBy(x: 0, y: CGFloat(H)); g.scaleBy(x: 1, y: -1)
        NSAttributedString(string: "\(i) \(x.0)", attributes: [.font: UIFont.systemFont(ofSize: 14), .foregroundColor: UIColor.white]).draw(at: CGPoint(x: i % 6 * cw + 5, y: i / 6 * ch + 2)); g.restoreGState(); UIGraphicsPopContext()
    }
    let d = UIImage(cgImage: g.makeImage()!).jpegData(compressionQuality: 0.75)!.base64EncodedString()
    var k = d.startIndex; while k < d.endIndex { let e = d.index(k, offsetBy: 2000, limitedBy: d.endIndex) ?? d.endIndex; print("PIC:" + d[k..<e]); k = e }
    exit(0)
}
Task { await run() }
RunLoop.main.run()
