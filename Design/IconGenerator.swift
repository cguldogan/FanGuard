//
//  IconGenerator.swift
//  FanGuard design assets
//
//  Renders the FanGuard app icon and marketing logo with CoreGraphics.
//  Usage: swift Design/IconGenerator.swift <output-dir>
//

import AppKit
import CoreGraphics

// MARK: - Palette

struct Palette {
    static let bgTop = CGColor(srgbRed: 0.07, green: 0.11, blue: 0.20, alpha: 1)      // deep navy
    static let bgBottom = CGColor(srgbRed: 0.02, green: 0.30, blue: 0.40, alpha: 1)   // teal
    static let coolA = CGColor(srgbRed: 0.35, green: 0.93, blue: 1.00, alpha: 1)      // cyan
    static let coolB = CGColor(srgbRed: 0.55, green: 1.00, blue: 0.80, alpha: 1)      // mint
    static let heatA = CGColor(srgbRed: 1.00, green: 0.55, blue: 0.15, alpha: 1)      // orange
    static let heatB = CGColor(srgbRed: 1.00, green: 0.25, blue: 0.35, alpha: 1)      // red-pink
    static let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
}

// MARK: - Shapes

/// Shield outline centred at `c`, width w, height h (y up).
func shieldPath(center c: CGPoint, width w: CGFloat, height h: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let top = c.y + h * 0.5, bottom = c.y - h * 0.5
    let left = c.x - w * 0.5, right = c.x + w * 0.5
    p.move(to: CGPoint(x: c.x, y: top))
    // top edge dips slightly toward the shoulders
    p.addCurve(to: CGPoint(x: right, y: top - h * 0.10),
               control1: CGPoint(x: c.x + w * 0.22, y: top - h * 0.01),
               control2: CGPoint(x: right - w * 0.10, y: top - h * 0.04))
    // right side down to the point
    p.addCurve(to: CGPoint(x: c.x, y: bottom),
               control1: CGPoint(x: right + w * 0.02, y: c.y - h * 0.10),
               control2: CGPoint(x: c.x + w * 0.30, y: bottom + h * 0.12))
    p.addCurve(to: CGPoint(x: left, y: top - h * 0.10),
               control1: CGPoint(x: c.x - w * 0.30, y: bottom + h * 0.12),
               control2: CGPoint(x: left - w * 0.02, y: c.y - h * 0.10))
    p.addCurve(to: CGPoint(x: c.x, y: top),
               control1: CGPoint(x: left + w * 0.10, y: top - h * 0.04),
               control2: CGPoint(x: c.x - w * 0.22, y: top - h * 0.01))
    p.closeSubpath()
    return p
}

/// One swept (sickle-shaped) fan blade pointing up from the origin, radius r.
func bladePath(radius r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: -0.08 * r, y: 0.18 * r))
    // leading edge sweeps out and clockwise
    p.addCurve(to: CGPoint(x: 0.42 * r, y: 0.95 * r),
               control1: CGPoint(x: -0.30 * r, y: 0.55 * r),
               control2: CGPoint(x: 0.05 * r, y: 0.98 * r))
    // rounded tip
    p.addCurve(to: CGPoint(x: 0.72 * r, y: 0.66 * r),
               control1: CGPoint(x: 0.62 * r, y: 0.93 * r),
               control2: CGPoint(x: 0.78 * r, y: 0.80 * r))
    // trailing edge back to the hub
    p.addCurve(to: CGPoint(x: 0.16 * r, y: 0.10 * r),
               control1: CGPoint(x: 0.62 * r, y: 0.45 * r),
               control2: CGPoint(x: 0.36 * r, y: 0.18 * r))
    p.closeSubpath()
    return p
}

// MARK: - Drawing

/// Draws the fan + shield mark into a square of side `s` at origin.
func drawMark(_ ctx: CGContext, size s: CGFloat, center: CGPoint) {
    // Shield
    let shield = shieldPath(center: CGPoint(x: center.x, y: center.y - s * 0.01), width: s * 0.62, height: s * 0.72)
    ctx.saveGState()
    ctx.addPath(shield)
    ctx.clip()
    ctx.drawLinearGradient(gradient([CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16),
                                     CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.03)]),
                           start: CGPoint(x: center.x, y: center.y + s * 0.36),
                           end: CGPoint(x: center.x, y: center.y - s * 0.36), options: [])
    ctx.restoreGState()

    // Shield stroke with cool gradient
    ctx.saveGState()
    ctx.addPath(shield)
    ctx.setLineWidth(s * 0.028)
    ctx.setLineJoin(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([Palette.coolA, Palette.coolB]),
                           start: CGPoint(x: center.x - s * 0.3, y: center.y + s * 0.36),
                           end: CGPoint(x: center.x + s * 0.3, y: center.y - s * 0.36), options: [])
    ctx.restoreGState()

    // Fan blades
    let fanCenter = CGPoint(x: center.x, y: center.y + s * 0.035)
    let r = s * 0.20
    // Fan shroud ring
    ctx.saveGState()
    let ringR = r * 1.12
    ctx.addEllipse(in: CGRect(x: fanCenter.x - ringR, y: fanCenter.y - ringR, width: ringR * 2, height: ringR * 2))
    ctx.setLineWidth(r * 0.07)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([Palette.coolA, Palette.coolB]),
                           start: CGPoint(x: fanCenter.x - ringR, y: fanCenter.y + ringR),
                           end: CGPoint(x: fanCenter.x + ringR, y: fanCenter.y - ringR), options: [])
    ctx.restoreGState()
    let blades = 5
    for i in 0..<blades {
        ctx.saveGState()
        ctx.translateBy(x: fanCenter.x, y: fanCenter.y)
        ctx.rotate(by: -CGFloat(i) * 2 * .pi / CGFloat(blades))
        ctx.addPath(bladePath(radius: r))
        ctx.clip()
        ctx.drawLinearGradient(gradient([Palette.coolB, Palette.coolA]),
                               start: CGPoint(x: 0, y: r * 0.1), end: CGPoint(x: 0, y: r), options: [])
        ctx.restoreGState()
    }

    // Hub: hot core (orange→red) with a dark ring
    let hubR = r * 0.26
    ctx.saveGState()
    ctx.setFillColor(Palette.bgTop)
    ctx.fillEllipse(in: CGRect(x: fanCenter.x - hubR * 1.25, y: fanCenter.y - hubR * 1.25, width: hubR * 2.5, height: hubR * 2.5))
    ctx.addEllipse(in: CGRect(x: fanCenter.x - hubR, y: fanCenter.y - hubR, width: hubR * 2, height: hubR * 2))
    ctx.clip()
    ctx.drawRadialGradient(gradient([Palette.heatA, Palette.heatB]),
                           startCenter: CGPoint(x: fanCenter.x - hubR * 0.3, y: fanCenter.y + hubR * 0.3), startRadius: 0,
                           endCenter: fanCenter, endRadius: hubR, options: [.drawsAfterEndLocation])
    ctx.restoreGState()
}

/// macOS-style app icon: rounded "squircle" tile on a transparent 1024 canvas.
func renderIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high

    // Apple's macOS icon grid: 824pt tile inside 1024 canvas, ~185pt corner radius.
    let inset = s * 100 / 1024
    let tile = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: s * 185 / 1024, cornerHeight: s * 185 / 1024, transform: nil)

    // drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                  color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
    ctx.addPath(tilePath)
    ctx.setFillColor(Palette.bgTop)
    ctx.fillPath()
    ctx.restoreGState()

    // background gradient
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    ctx.drawLinearGradient(gradient([Palette.bgTop, Palette.bgBottom]),
                           start: CGPoint(x: tile.minX, y: tile.maxY), end: CGPoint(x: tile.maxX, y: tile.minY), options: [])
    // soft glow behind the mark
    ctx.drawRadialGradient(gradient([CGColor(srgbRed: 0.35, green: 0.93, blue: 1, alpha: 0.22),
                                     CGColor(srgbRed: 0.35, green: 0.93, blue: 1, alpha: 0)]),
                           startCenter: CGPoint(x: s / 2, y: s / 2), startRadius: 0,
                           endCenter: CGPoint(x: s / 2, y: s / 2), endRadius: s * 0.42, options: [])
    drawMark(ctx, size: tile.width, center: CGPoint(x: s / 2, y: s / 2))
    ctx.restoreGState()

    return ctx.makeImage()!
}

/// Horizontal marketing logo: icon + "FanGuard" wordmark on transparent background.
func renderLogo(height: Int, dark: Bool) -> CGImage {
    let h = CGFloat(height)
    let w = h * 3.6
    let ctx = CGContext(data: nil, width: Int(w), height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let icon = renderIcon(size: height)
    ctx.draw(icon, in: CGRect(x: 0, y: 0, width: h, height: h))

    let font = NSFont.systemFont(ofSize: h * 0.40, weight: .bold)
    let fan = NSAttributedString(string: "Fan", attributes: [
        .font: font, .foregroundColor: dark ? NSColor.white : NSColor(srgbRed: 0.07, green: 0.11, blue: 0.20, alpha: 1)])
    let guardText = NSAttributedString(string: "Guard", attributes: [
        .font: font, .foregroundColor: NSColor(srgbRed: 0.10, green: 0.75, blue: 0.85, alpha: 1)])
    let text = NSMutableAttributedString(attributedString: fan)
    text.append(guardText)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let size = text.size()
    text.draw(at: NSPoint(x: h * 1.02, y: (h - size.height) / 2 + h * 0.02))
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    let rep = NSBitmapImageRep(cgImage: image)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

// MARK: - Main

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "Design/out")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

// App icon set (macOS sizes)
let iconset = out.appendingPathComponent("AppIcon.appiconset")
try? FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
var images: [[String: String]] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        writePNG(renderIcon(size: px), to: iconset.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(base)x\(base)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: iconset.appendingPathComponent("Contents.json"))

// Marketing assets
writePNG(renderIcon(size: 1024), to: out.appendingPathComponent("FanGuard-icon-1024.png"))
writePNG(renderLogo(height: 256, dark: false), to: out.appendingPathComponent("FanGuard-logo-light.png"))
writePNG(renderLogo(height: 256, dark: true), to: out.appendingPathComponent("FanGuard-logo-dark.png"))
print("wrote assets to \(out.path)")
