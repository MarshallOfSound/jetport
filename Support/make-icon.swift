import AppKit

// Draws the Jetport app icon at every size macOS wants and writes an .iconset folder.
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
    shadow.shadowBlurRadius = s * 0.03
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [NSColor(red: 0.09, green: 0.11, blue: 0.19, alpha: 1), NSColor(red: 0.03, green: 0.04, blue: 0.07, alpha: 1)])!
        .draw(in: shape, angle: -90)

    // Glow
    shape.addClip()
    NSGradient(colors: [NSColor(red: 0.30, green: 0.62, blue: 1, alpha: 0.55), NSColor(red: 0.30, green: 0.62, blue: 1, alpha: 0)])!
        .draw(fromCenter: NSPoint(x: s * 0.32, y: s * 0.74), radius: 0, toCenter: NSPoint(x: s * 0.32, y: s * 0.74), radius: s * 0.6, options: [])
    NSGradient(colors: [NSColor(red: 0.55, green: 0.38, blue: 1, alpha: 0.4), NSColor(red: 0.55, green: 0.38, blue: 1, alpha: 0)])!
        .draw(fromCenter: NSPoint(x: s * 0.8, y: s * 0.22), radius: 0, toCenter: NSPoint(x: s * 0.8, y: s * 0.22), radius: s * 0.5, options: [])

    // Screen
    let screen = NSRect(x: s * 0.24, y: s * 0.36, width: s * 0.52, height: s * 0.34)
    let screenPath = NSBezierPath(roundedRect: screen, xRadius: s * 0.045, yRadius: s * 0.045)
    NSGradient(colors: [NSColor(red: 0.42, green: 0.90, blue: 0.95, alpha: 1), NSColor(red: 0.30, green: 0.62, blue: 1, alpha: 1)])!
        .draw(in: screenPath, angle: -55)
    NSColor.white.withAlphaComponent(0.5).setStroke()
    screenPath.lineWidth = max(1, s * 0.006)
    screenPath.stroke()
    // Stand
    NSColor.white.withAlphaComponent(0.85).setFill()
    NSBezierPath(roundedRect: NSRect(x: s * 0.42, y: s * 0.26, width: s * 0.16, height: s * 0.035), xRadius: s * 0.017, yRadius: s * 0.017).fill()
    // Bolt
    let bolt = NSBezierPath()
    let cx = screen.midX, cy = screen.midY, u = s * 0.085
    bolt.move(to: NSPoint(x: cx + u * 0.35, y: cy + u * 1.35))
    bolt.line(to: NSPoint(x: cx - u * 0.95, y: cy - u * 0.15))
    bolt.line(to: NSPoint(x: cx - u * 0.05, y: cy - u * 0.15))
    bolt.line(to: NSPoint(x: cx - u * 0.35, y: cy - u * 1.35))
    bolt.line(to: NSPoint(x: cx + u * 0.95, y: cy + u * 0.15))
    bolt.line(to: NSPoint(x: cx + u * 0.05, y: cy + u * 0.15))
    bolt.close()
    NSColor.white.setFill()
    bolt.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
