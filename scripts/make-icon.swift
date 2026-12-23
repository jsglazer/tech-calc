// make-icon.swift: draws the TechCalc app icon with CoreGraphics, in the style of the other Dev apps'.
//
//   swift scripts/make-icon.swift        (from the repo root; rewrites AppIcon.png and both asset catalogs)
//
// Design: deep-blue tile with a faint grid and circuit traces, and a glowing calculator with a
// curve plotted on its screen and a lit = key. iOS gets a full-bleed opaque square (the system
// masks it); macOS gets the rounded tile inside the 1024 grid, with a shadow.
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

let blue: UInt32 = 0x5CA8FF
let blueDeep: UInt32 = 0x2F74E0
let white: UInt32 = 0xF4F9FF
let top: UInt32 = 0x123F9C
let bottom: UInt32 = 0x040A1F

/// `scale` is pixels per design unit: CoreGraphics shadows ignore the transform, so they scale by hand.
func draw(_ ctx: CGContext, scale: CGFloat, mac: Bool) {
    func glow(_ blur: CGFloat, _ c: CGColor) { ctx.setShadow(offset: .zero, blur: blur * scale, color: c) }
    func line(_ points: [CGPoint], _ c: CGColor, _ width: CGFloat) {
        ctx.addLines(between: points)
        ctx.setStrokeColor(c)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }
    func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }
    // top-left origin, 1024 × 1024 design space
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let tile = mac ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: 1024, height: 1024)
    let tilePath = mac ? rounded(tile, 185) : CGPath(rect: tile, transform: nil)
    if mac {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale, color: color(0x000000, 0.45))
        ctx.addPath(tilePath)
        ctx.setFillColor(color(bottom))
        ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.addPath(tilePath)
    ctx.clip()
    let bg = CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bg, start: pt(0, tile.minY), end: pt(0, tile.maxY), options: [])
    let halo = CGGradient(colorsSpace: space, colors: [color(blue, 0.38), color(blue, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(halo, startCenter: pt(512, 500), startRadius: 0, endCenter: pt(512, 500), endRadius: 450, options: [])

    for g in stride(from: tile.minX, through: tile.maxX, by: 64) {
        line([pt(g, tile.minY), pt(g, tile.maxY)], color(blue, 0.08), 2)
        line([pt(tile.minX, g), pt(tile.maxX, g)], color(blue, 0.08), 2)
    }

    // circuit traces, ending in nodes
    let traces: [[CGPoint]] = [
        [pt(296, 370), pt(235, 370), pt(195, 330)],
        [pt(296, 512), pt(185, 512)],
        [pt(296, 655), pt(235, 655), pt(195, 695)],
        [pt(728, 440), pt(789, 440), pt(829, 400)],
        [pt(728, 600), pt(839, 600)],
        [pt(440, 800), pt(440, 866)],
        [pt(584, 800), pt(584, 866)]
    ]
    for t in traces {
        line(t, color(blueDeep), 11)
        guard let end = t.last else { continue }
        let node = CGRect(x: end.x - 18, y: end.y - 18, width: 36, height: 36)
        ctx.setFillColor(color(bottom))
        ctx.fillEllipse(in: node)
        ctx.setStrokeColor(color(blue))
        ctx.setLineWidth(9)
        ctx.strokeEllipse(in: node)
    }

    // the calculator
    let body = rounded(CGRect(x: 296, y: 190, width: 432, height: 610), 52)
    ctx.addPath(body)
    ctx.setFillColor(color(0x081638, 0.96))
    ctx.fillPath()
    ctx.saveGState()
    glow(28, color(blue, 0.9))
    ctx.addPath(body)
    ctx.setStrokeColor(color(blue))
    ctx.setLineWidth(13)
    ctx.strokePath()
    ctx.restoreGState()

    // its screen, with axes and a plotted curve
    let screen = CGRect(x: 336, y: 230, width: 352, height: 206)
    ctx.addPath(rounded(screen, 24))
    ctx.setFillColor(color(blue, 0.20))
    ctx.fillPath()
    line([pt(360, 333), pt(664, 333)], color(blue, 0.6), 7)
    line([pt(512, 250), pt(512, 416)], color(blue, 0.6), 7)
    let curve = stride(from: CGFloat(-1), through: 1, by: 0.02).map { pt(512 + $0 * 140, 333 - sin($0 * .pi) * 66) }
    ctx.saveGState()
    glow(36, color(blue, 1))
    line(curve, color(white), 26)
    ctx.restoreGState()

    // the keys: three columns by three rows, the last one lit
    let key = CGSize(width: 100, height: 82)
    for row in 0..<3 {
        for column in 0..<3 {
            let rect = CGRect(x: 336 + CGFloat(column) * 126, y: 472 + CGFloat(row) * 102, width: key.width, height: key.height)
            let isEquals = row == 2 && column == 2
            ctx.saveGState()
            if isEquals { glow(36, color(blue, 1)) }
            ctx.addPath(rounded(rect, 20))
            ctx.setFillColor(isEquals ? color(white) : color(blue, column == 2 ? 0.75 : 0.42))
            ctx.fillPath()
            ctx.restoreGState()
            let c = pt(rect.midX, rect.midY)
            let ink = color(0x081638)
            switch (row, column) {
            case (0, 2):
                line([pt(c.x - 20, c.y), pt(c.x + 20, c.y)], ink, 13)
                line([pt(c.x, c.y - 20), pt(c.x, c.y + 20)], ink, 13)
            case (1, 2):
                line([pt(c.x - 20, c.y), pt(c.x + 20, c.y)], ink, 13)
            case (2, 2):
                line([pt(c.x - 21, c.y - 12), pt(c.x + 21, c.y - 12)], ink, 13)
                line([pt(c.x - 21, c.y + 12), pt(c.x + 21, c.y + 12)], ink, 13)
            default: break
            }
        }
    }
}

func render(_ size: Int, mac: Bool, to path: String) throws {
    // iOS rejects icons with an alpha channel.
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)!
    let scale = CGFloat(size) / 1024
    ctx.scaleBy(x: scale, y: scale)
    draw(ctx, scale: scale, mac: mac)
    try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: path))
}

let catalog = "Assets.xcassets/AppIcon.appiconset/AppIcon"
for size in [16, 32, 64, 128, 256, 512, 1024] {
    try render(size, mac: true, to: "Sources/TechCalcMac/\(catalog)-\(size).png")
}
try render(1024, mac: false, to: "Sources/TechCalcIOS/\(catalog)-1024.png")
try render(1024, mac: true, to: "AppIcon.png")
