// Draws the AppScope brand artwork from one set of shapes:
//   branding/AppIcon.iconset/*.png  (every macOS icon size; `iconutil` turns it into AppIcon.icns)
//   branding/icon-1024.png, icon.svg            the app icon
//   branding/glyph.svg, glyph-mono.svg          the mark without its tile (for blue bars / light pages)
//   branding/wordmark-dark.{svg,png}, wordmark-light.{svg,png}
// Run with `make brand`. Keep the geometry here in step with BrandMark in Sources/AppScopeApp/Theme.swift.
//
// The mark is a magnifying lens over a process list with one row in accent orange: "look inside a
// running app". It is an original mark and contains no third-party logos
// or look-alikes of them.

import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "branding")

// MARK: Palette

struct RGB { let r, g, b: Double; var hex: String { String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255)) } }
let brandBlue = RGB(r: 0x1E / 255.0, g: 0x3A / 255.0, b: 0x5F / 255.0)
let blueTop = RGB(r: 0x2D / 255.0, g: 0x5A / 255.0, b: 0x8A / 255.0)
let blueBottom = RGB(r: 0x14 / 255.0, g: 0x28 / 255.0, b: 0x3F / 255.0)
let brandAccent = RGB(r: 0xE8 / 255.0, g: 0x59 / 255.0, b: 0x0C / 255.0)
let white = RGB(r: 1, g: 1, b: 1)

// MARK: Geometry (1024-unit canvas, y down; macOS icon grid: 824-unit tile at 100)

let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tileRadius: CGFloat = 185
/// Process rows: x, y, width (height and radius fixed). Row 1 is the highlighted (accent) one.
let rows: [(x: CGFloat, y: CGFloat, w: CGFloat)] = [(214, 286, 470), (214, 386, 560), (214, 486, 400), (214, 586, 190)]
let rowHeight: CGFloat = 58
let selectedRow = 1
let lensCenter = CGPoint(x: 590, y: 500)
let lensRadius: CGFloat = 178
let lensStroke: CGFloat = 46
/// Rows inside the lens are drawn brighter, not bigger: a magnified copy never lines up cleanly.
let magnify: CGFloat = 1.0
// Starts inside the ring so the round cap never shows within the lens.
let handleFrom = CGPoint(x: lensCenter.x + 214 * 0.7071, y: lensCenter.y + 214 * 0.7071)
let handleTo = CGPoint(x: 806, y: 716)
let handleWidth: CGFloat = 66

// MARK: Drawing

func cg(_ c: RGB, _ a: Double = 1) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: a) }

/// Draws the mark; `withTile` adds the blue icon tile (else the glyph alone, for colored bars).
func drawMark(_ ctx: CGContext, withTile: Bool, glyphColor: RGB = white, small: Bool = false) {
    if withTile {
        let path = CGPath(roundedRect: tile, cornerWidth: tileRadius, cornerHeight: tileRadius, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
        ctx.addPath(path); ctx.setFillColor(cg(blueBottom)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [cg(blueTop), cg(blueBottom)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: tile.maxY), options: [])
        ctx.restoreGState()
    }

    func drawRows(scale: CGFloat, alpha: Double) {
        for (i, r) in rows.enumerated() where !(small && i == 3) {
            var rect = CGRect(x: r.x, y: r.y, width: r.w, height: rowHeight)
            if scale != 1 {
                rect = CGRect(x: lensCenter.x + (rect.minX - lensCenter.x) * scale, y: lensCenter.y + (rect.minY - lensCenter.y) * scale,
                              width: rect.width * scale, height: rect.height * scale)
            }
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil))
            ctx.setFillColor(i == selectedRow ? cg(brandAccent) : cg(glyphColor, alpha))
            ctx.fillPath()
        }
    }

    drawRows(scale: 1, alpha: 0.38)

    // Inside the lens: the same rows, brighter.
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: lensCenter.x - lensRadius, y: lensCenter.y - lensRadius, width: lensRadius * 2, height: lensRadius * 2))
    ctx.clip()
    drawRows(scale: magnify, alpha: 0.85)
    ctx.restoreGState()

    // Lens ring and handle.
    ctx.setStrokeColor(cg(glyphColor))
    ctx.setLineWidth(lensStroke)
    ctx.strokeEllipse(in: CGRect(x: lensCenter.x - lensRadius, y: lensCenter.y - lensRadius, width: lensRadius * 2, height: lensRadius * 2))
    ctx.setLineCap(.round)
    ctx.setLineWidth(handleWidth)
    ctx.move(to: handleFrom); ctx.addLine(to: handleTo); ctx.strokePath()
}

func render(size: Int, crop: CGRect = CGRect(x: 0, y: 0, width: 1024, height: 1024), draw: (CGContext) -> Void) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    // y-down coordinates on the 1024 canvas.
    let s = CGFloat(size) / crop.width
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: s, y: -s)
    ctx.translateBy(x: -crop.minX, y: -crop.minY)
    draw(ctx)
    return png(ctx.makeImage()!)
}

func png(_ image: CGImage) -> Data {
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

func write(_ data: Data, _ name: String) {
    let url = out.appendingPathComponent(name)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url) // non-atomic: atomic writes stage in a temp folder some sandboxes block
}

// MARK: SVG (same geometry)

func svgRows(scale: CGFloat, alpha: Double, glyph: RGB) -> String {
    rows.enumerated().map { i, r in
        let x = lensCenter.x + (r.x - lensCenter.x) * scale, y = lensCenter.y + (r.y - lensCenter.y) * scale
        let w = r.w * scale, h = rowHeight * scale
        let fill = i == selectedRow ? "fill=\"\(brandAccent.hex)\"" : "fill=\"\(glyph.hex)\" fill-opacity=\"\(alpha)\""
        return "<rect x=\"\(f(x))\" y=\"\(f(y))\" width=\"\(f(w))\" height=\"\(f(h))\" rx=\"\(f(h / 2))\" \(fill)/>"
    }.joined(separator: "\n    ")
}

func f(_ v: CGFloat) -> String { String(format: "%.1f", Double(v)) }

func svgMark(withTile: Bool, glyph: RGB = white, viewBox: String = "0 0 1024 1024") -> String {
    let lens = "cx=\"\(f(lensCenter.x))\" cy=\"\(f(lensCenter.y))\" r=\"\(f(lensRadius))\""
    var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(viewBox)\">\n"
    s += "  <title>\(withTile ? "AppScope app icon" : "AppScope mark")</title>\n  <defs>\n"
    if withTile {
        s += "    <linearGradient id=\"bg\" x1=\"0\" y1=\"0\" x2=\"0\" y2=\"1\"><stop offset=\"0\" stop-color=\"\(blueTop.hex)\"/><stop offset=\"1\" stop-color=\"\(blueBottom.hex)\"/></linearGradient>\n"
    }
    s += "    <clipPath id=\"lens\"><circle \(lens)/></clipPath>\n  </defs>\n"
    if withTile {
        s += "  <rect x=\"\(f(tile.minX))\" y=\"\(f(tile.minY))\" width=\"\(f(tile.width))\" height=\"\(f(tile.height))\" rx=\"\(f(tileRadius))\" fill=\"url(#bg)\"/>\n"
    }
    s += "  <g>\n    \(svgRows(scale: 1, alpha: 0.38, glyph: glyph))\n  </g>\n"
    s += "  <g clip-path=\"url(#lens)\">\n"
    s += "    \(svgRows(scale: magnify, alpha: 0.85, glyph: glyph))\n  </g>\n"
    s += "  <circle \(lens) fill=\"none\" stroke=\"\(glyph.hex)\" stroke-width=\"\(f(lensStroke))\"/>\n"
    s += "  <line x1=\"\(f(handleFrom.x))\" y1=\"\(f(handleFrom.y))\" x2=\"\(f(handleTo.x))\" y2=\"\(f(handleTo.y))\" stroke=\"\(glyph.hex)\" stroke-width=\"\(f(handleWidth))\" stroke-linecap=\"round\"/>\n"
    return s + "</svg>\n"
}

// MARK: Wordmark

/// The glyph's bounding box on the canvas (rows + lens + handle), for cropping.
let glyphBox = CGRect(x: 190, y: 270, width: 650, height: 480)

func wordmarkSVG(dark: Bool) -> String {
    let text = dark ? white : brandBlue
    let sub = dark ? "#FFFFFF" : "#5B6472"
    let bg = dark ? "<rect width=\"760\" height=\"160\" rx=\"16\" fill=\"\(brandBlue.hex)\"/>\n  <rect y=\"152\" width=\"760\" height=\"8\" fill=\"\(brandAccent.hex)\"/>\n" : ""
    // Glyph scaled into a 120×120 slot.
    let scale = 120 / glyphBox.width
    let inner = svgMark(withTile: false, glyph: dark ? white : brandBlue)
        .components(separatedBy: "\n").dropFirst().dropLast(2).joined(separator: "\n")
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 760 160">
      <title>AppScope</title>
      \(bg)<g transform="translate(24,\(f(80 - glyphBox.height * scale / 2))) scale(\(String(format: "%.4f", Double(scale)))) translate(\(f(-glyphBox.minX)),\(f(-glyphBox.minY)))">
    \(inner)
      </g>
      <text x="168" y="86" font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-size="54" fill="\(text.hex)"><tspan font-weight="700">AppScope</tspan></text>
      <text x="170" y="122" font-family="Helvetica Neue, Helvetica, Arial, sans-serif" font-size="20" fill="\(sub)" fill-opacity="\(dark ? "0.8" : "1")">Process inspector · Platform Engineering</text>
    </svg>

    """
}

func wordmarkPNG(dark: Bool) -> Data {
    let w = 1520, h = 320, k: CGFloat = 2 // 2× the SVG's 760×160
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: k, y: -k)
    if dark {
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 760, height: 160), cornerWidth: 16, cornerHeight: 16, transform: nil))
        ctx.setFillColor(cg(brandBlue)); ctx.fillPath()
        ctx.setFillColor(cg(brandAccent)); ctx.fill(CGRect(x: 0, y: 152, width: 760, height: 8))
    }
    ctx.saveGState()
    let scale = 120 / glyphBox.width
    ctx.translateBy(x: 24, y: 80 - glyphBox.height * scale / 2)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: -glyphBox.minX, y: -glyphBox.minY)
    drawMark(ctx, withTile: false, glyphColor: dark ? white : brandBlue)
    ctx.restoreGState()

    func text(_ parts: [(String, String)], size: CGFloat, color: CGColor, at p: CGPoint) {
        let s = NSMutableAttributedString()
        for (t, font) in parts {
            s.append(NSAttributedString(string: t, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName(font as CFString, size, nil),
                kCTForegroundColorAttributeName as NSAttributedString.Key: color]))
        }
        let line = CTLineCreateWithAttributedString(s)
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: p.x, y: p.y); ctx.scaleBy(x: 1, y: -1) // text draws y-up
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
    text([("AppScope", "HelveticaNeue-Bold")], size: 54, color: dark ? cg(white) : cg(brandBlue), at: CGPoint(x: 168, y: 86))
    text([("Process inspector · Platform Engineering", "HelveticaNeue")], size: 20,
         color: dark ? cg(white, 0.8) : CGColor(srgbRed: 0x5B / 255, green: 0x64 / 255, blue: 0x72 / 255, alpha: 1), at: CGPoint(x: 170, y: 122))
    return png(ctx.makeImage()!)
}

// MARK: Output

let iconSizes: [(name: String, px: Int)] = [
    ("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
    ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024),
]
for (name, px) in iconSizes {
    write(render(size: px) { drawMark($0, withTile: true, small: px <= 32) }, "AppIcon.iconset/icon_\(name).png")
}
write(render(size: 1024) { drawMark($0, withTile: true) }, "icon-1024.png")
write(render(size: 512, crop: glyphBox.insetBy(dx: -40, dy: -125)) { drawMark($0, withTile: false) }, "glyph-512.png")
write(Data(svgMark(withTile: true).utf8), "icon.svg")
let gb = glyphBox.insetBy(dx: -10, dy: -10)
write(Data(svgMark(withTile: false, viewBox: "\(f(gb.minX)) \(f(gb.minY)) \(f(gb.width)) \(f(gb.height))").utf8), "glyph.svg")
write(Data(svgMark(withTile: false, glyph: brandBlue, viewBox: "\(f(gb.minX)) \(f(gb.minY)) \(f(gb.width)) \(f(gb.height))").utf8), "glyph-mono.svg")
write(Data(wordmarkSVG(dark: true).utf8), "wordmark-dark.svg")
write(Data(wordmarkSVG(dark: false).utf8), "wordmark-light.svg")
write(wordmarkPNG(dark: true), "wordmark-dark.png")
write(wordmarkPNG(dark: false), "wordmark-light.png")
print("Wrote brand artwork to \(out.path)")
