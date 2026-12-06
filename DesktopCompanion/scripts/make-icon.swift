// Draws the Mac-DC app icon (gradient squircle with a sparkle) into an .iconset folder.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func star(_ c: CGPoint, _ r: CGFloat, _ inner: CGFloat) -> NSBezierPath {
    let p = NSBezierPath()
    for i in 0..<8 {
        let a = CGFloat(i) * .pi / 4 + .pi / 2
        let rr = i % 2 == 0 ? r : inner
        let pt = CGPoint(x: c.x + cos(a) * rr, y: c.y + sin(a) * rr)
        i == 0 ? p.move(to: pt) : p.line(to: pt)
    }
    p.close()
    return p
}

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.09
    let body = NSBezierPath(roundedRect: NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2),
                            xRadius: s * 0.2, yRadius: s * 0.2)
    NSGradient(colors: [NSColor(calibratedRed: 0.36, green: 0.27, blue: 0.78, alpha: 1),
                        NSColor(calibratedRed: 0.93, green: 0.45, blue: 0.70, alpha: 1)])!.draw(in: body, angle: -60)
    NSColor.white.withAlphaComponent(0.97).setFill()
    star(CGPoint(x: s * 0.47, y: s * 0.47), s * 0.27, s * 0.075).fill()
    NSColor.white.withAlphaComponent(0.85).setFill()
    star(CGPoint(x: s * 0.72, y: s * 0.72), s * 0.09, s * 0.028).fill()
    star(CGPoint(x: s * 0.28, y: s * 0.74), s * 0.05, s * 0.016).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
