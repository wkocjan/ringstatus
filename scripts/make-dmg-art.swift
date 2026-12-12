// Draws the DMG art into the given folder: Volume.iconset (the mounted disk), DmgFile.iconset (the .dmg in Finder)
// and dmg-background.png / dmg-background@2x.png for the 640x420 install window.
// Usage: swift scripts/make-dmg-art.swift <output-dir>
import AppKit
import UniformTypeIdentifiers

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let accent = NSColor(srgbRed: 1, green: 0.588, blue: 0.275, alpha: 1)
let violet = NSColor(srgbRed: 0.42, green: 0.30, blue: 0.78, alpha: 1)

func png(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    // y grows downward from here on.
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    draw(context)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func gradient(_ colors: [NSColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: locations)!
}

/// The app's ring: a faint track, a white arc and the orange segment, as in the app icon.
func drawRing(_ context: CGContext, center: CGPoint, radius: CGFloat) {
    let width = radius * 0.34
    context.setLineCap(.round)
    context.setLineWidth(width)
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
        context.setStrokeColor(color.cgColor)
        context.addArc(center: center, radius: radius, startAngle: from * .pi / 180, endAngle: to * .pi / 180, clockwise: false)
        context.strokePath()
    }
    arc(-62, 158, NSColor(white: 0.98, alpha: 1))
    arc(188, 238, accent)
}

/// A rounded tile in the app icon's violet-to-ink gradient.
func drawTile(_ context: CGContext, _ rect: CGRect, radius: CGFloat, shadow s: CGFloat) {
    let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: 10 * s), blur: 24 * s, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    context.addPath(shape)
    context.setFillColor(NSColor(srgbRed: 0.16, green: 0.12, blue: 0.30, alpha: 1).cgColor)
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(shape)
    context.clip()
    context.drawLinearGradient(gradient([NSColor(srgbRed: 0.24, green: 0.17, blue: 0.48, alpha: 1), NSColor(srgbRed: 0.10, green: 0.08, blue: 0.20, alpha: 1)], [0, 1]),
                               start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])
    context.drawRadialGradient(gradient([accent.withAlphaComponent(0.55), accent.withAlphaComponent(0)], [0, 1]),
                               startCenter: CGPoint(x: rect.minX + rect.width * 0.15, y: rect.maxY - rect.height * 0.12), startRadius: 0,
                               endCenter: CGPoint(x: rect.minX + rect.width * 0.15, y: rect.maxY - rect.height * 0.12), endRadius: rect.width * 0.55, options: [])
    context.restoreGState()
    context.addPath(shape)
    context.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
    context.setLineWidth(max(1, 3 * s))
    context.strokePath()
}

/// An external drive: the tile as its body with the ring, on a light base.
func drawDrive(_ context: CGContext, in frame: CGRect, scale s: CGFloat) {
    let baseHeight = frame.height * 0.16
    let body = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - baseHeight * 0.55)
    let base = CGRect(x: frame.minX, y: frame.maxY - baseHeight, width: frame.width, height: baseHeight)
    let baseShape = CGPath(roundedRect: base, cornerWidth: baseHeight / 2, cornerHeight: baseHeight / 2, transform: nil)
    context.saveGState()
    context.addPath(baseShape)
    context.clip()
    context.drawLinearGradient(gradient([NSColor(white: 0.95, alpha: 1), NSColor(white: 0.78, alpha: 1)], [0, 1]),
                               start: CGPoint(x: 0, y: base.minY), end: CGPoint(x: 0, y: base.maxY), options: [])
    context.restoreGState()
    let led = base.height * 0.22
    context.setFillColor(accent.cgColor)
    context.fillEllipse(in: CGRect(x: base.maxX - base.height * 0.62 - led, y: base.midY - led / 2, width: led * 2, height: led))
    drawTile(context, body, radius: frame.width * 0.11, shadow: s)
    let ringArea = body.height - baseHeight * 0.45
    drawRing(context, center: CGPoint(x: body.midX, y: body.minY + ringArea / 2), radius: body.width * 0.24)
}

func volumeIcon(_ size: Int) -> Data {
    png(size, size) { context in
        let s = CGFloat(size) / 1024
        drawDrive(context, in: CGRect(x: 172 * s, y: 120 * s, width: 680 * s, height: 800 * s), scale: s)
    }
}

/// The system disk-image page with the drive in place of its grey one.
let diskImagePage = NSWorkspace.shared.icon(for: UTType("com.apple.disk-image-udif")!)
func dmgFileIcon(_ size: Int) -> Data {
    png(size, size) { context in
        let s = CGFloat(size) / 1024
        var pageRect = CGRect(x: 0, y: 0, width: size, height: size)
        let page = diskImagePage.cgImage(forProposedRect: &pageRect, context: nil, hints: nil)!
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(size))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(page, in: CGRect(x: 0, y: 0, width: size, height: size))
        context.restoreGState()
        drawDrive(context, in: CGRect(x: 312 * s, y: 270 * s, width: 400 * s, height: 478 * s), scale: s * 0.6)
    }
}

for (name, draw) in [("Volume", volumeIcon), ("DmgFile", dmgFileIcon)] {
    let set = out.appendingPathComponent("\(name).iconset")
    try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try! draw(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
        try! draw(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
}

/// Light, so Finder's dark icon labels stay readable: warm paper with the icon's violet and orange glows,
/// and a hand-drawn arrow from the app (170, 190) to Applications (470, 190).
func background(_ scale: CGFloat) -> Data {
    let size = CGSize(width: 640 * scale, height: 420 * scale)
    return png(Int(size.width), Int(size.height)) { context in
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(NSColor(srgbRed: 0.985, green: 0.975, blue: 0.965, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 640, height: 420))
        for (color, center, radius) in [(violet.withAlphaComponent(0.16), CGPoint(x: 90, y: 40), 360.0),
                                        (accent.withAlphaComponent(0.16), CGPoint(x: 600, y: 420), 340.0),
                                        (violet.withAlphaComponent(0.08), CGPoint(x: 560, y: 30), 220.0)] {
            context.drawRadialGradient(gradient([color, color.withAlphaComponent(0)], [0, 1]),
                                       startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
        }
        drawArrow(context, from: CGPoint(x: 258, y: 186), via: CGPoint(x: 320, y: 140), to: CGPoint(x: 384, y: 182))
    }
}

func drawArrow(_ context: CGContext, from start: CGPoint, via control: CGPoint, to end: CGPoint) {
    let ink = NSColor(srgbRed: 0.30, green: 0.24, blue: 0.42, alpha: 0.75)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(ink.cgColor)
    context.setLineWidth(3.2)
    context.move(to: start)
    context.addQuadCurve(to: end, control: control)
    context.strokePath()

    let tangent = CGPoint(x: end.x - control.x, y: end.y - control.y)
    let length = (tangent.x * tangent.x + tangent.y * tangent.y).squareRoot()
    let back = CGPoint(x: -tangent.x / length, y: -tangent.y / length)
    func barb(_ degrees: CGFloat) -> CGPoint {
        let angle = degrees * .pi / 180
        return CGPoint(x: end.x + 15 * (back.x * cos(angle) - back.y * sin(angle)),
                       y: end.y + 15 * (back.x * sin(angle) + back.y * cos(angle)))
    }
    context.setLineWidth(3.2)
    context.move(to: barb(34))
    context.addLine(to: end)
    context.addLine(to: barb(-34))
    context.strokePath()
}

try! background(1).write(to: out.appendingPathComponent("dmg-background.png"))
try! background(2).write(to: out.appendingPathComponent("dmg-background@2x.png"))
