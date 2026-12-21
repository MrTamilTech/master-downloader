// Renders the Master Downloader logo.
//   swift scripts/make-icon.swift iconset <out.iconset>     → macOS app icon set
//   swift scripts/make-icon.swift png <size> <out.png>     → one PNG (extension icons, previews)
//
// The mark: a small white download arrow over a tray line, on a black squircle (minimal, black and white).
import AppKit

func render(_ px: Int, glyphOnly: Bool = false) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ng = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ng
    let ctx = ng.cgContext
    // Design space: 1024 × 1024, y pointing down.
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: s / 1024, y: -s / 1024)
    func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }

    // Small sizes: bigger body and thicker lines.
    let small = px <= 64
    let inset: CGFloat = glyphOnly ? 40 : (small ? 64 : 100)
    let body = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let radius = body.width * 0.2237
    let squircle = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    if !small { ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 24, color: color(0x000000, 0.35)) }
    ctx.addPath(squircle)
    ctx.setFillColor(color(0x0A0A0A))
    ctx.fillPath()
    ctx.restoreGState()
    if !small {
        ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 2, dy: 2), cornerWidth: radius - 2, cornerHeight: radius - 2, transform: nil))
        ctx.setStrokeColor(color(0xFFFFFF, 0.10))
        ctx.setLineWidth(4)
        ctx.strokePath()
    }

    // Arrow (shaft + head) and the tray it lands on.
    let lw: CGFloat = small ? 84 : 64
    let mark = CGMutablePath()
    mark.move(to: CGPoint(x: 512, y: 318))
    mark.addLine(to: CGPoint(x: 512, y: 612))
    mark.move(to: CGPoint(x: 386, y: 488))
    mark.addLine(to: CGPoint(x: 512, y: 614))
    mark.addLine(to: CGPoint(x: 638, y: 488))
    mark.move(to: CGPoint(x: 360, y: 724))
    mark.addLine(to: CGPoint(x: 664, y: 724))
    ctx.addPath(mark)
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(lw)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "iconset"
if mode == "png", args.count > 3, let size = Int(args[2]) {
    try! render(size).write(to: URL(fileURLWithPath: args[3]))
} else {
    let out = args.count > 2 ? args[2] : "AppIcon.iconset"
    try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    for (size, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
        let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
        try! render(size * scale).write(to: URL(fileURLWithPath: out).appendingPathComponent(name))
    }
}
print("ok")
