// Draws Heartbeat's app icon. Run: swift Scripts/make-icon.swift Resources/AppIcon.iconset
import AppKit

let output = CommandLine.arguments.dropFirst().first ?? "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)

func draw(size: CGFloat) -> Data {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        let s = size / 1024
        // macOS icon grid: 824pt rounded square centred in 1024.
        let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
        let shape = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)
        NSGraphicsContext.current?.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = 24 * s
        shadow.shadowOffset = NSSize(width: 0, height: -10 * s)
        shadow.set()
        NSColor.black.setFill()
        shape.fill()
        NSGraphicsContext.current?.restoreGraphicsState()

        NSGradient(colors: [NSColor(red: 0.98, green: 0.36, blue: 0.42, alpha: 1),
                            NSColor(red: 0.55, green: 0.22, blue: 0.85, alpha: 1)])!
            .draw(in: shape, angle: -60)

        // A heartbeat trace across the middle.
        let points: [(CGFloat, CGFloat)] = [(190, 500), (380, 500), (440, 610), (520, 330), (600, 720), (660, 500), (834, 500)]
        let line = NSBezierPath()
        line.move(to: NSPoint(x: points[0].0 * s, y: points[0].1 * s))
        for point in points.dropFirst() { line.line(to: NSPoint(x: point.0 * s, y: point.1 * s)) }
        line.lineWidth = 64 * s
        line.lineCapStyle = .round
        line.lineJoinStyle = .round
        NSColor.white.setStroke()
        line.stroke()
        return true
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! draw(size: CGFloat(base * scale)).write(to: URL(fileURLWithPath: "\(output)/\(name)"))
    }
}
