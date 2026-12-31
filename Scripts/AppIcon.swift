import AppKit

// Generate the bundle icon in every resolution directly from the four-by-two mark.
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    defer { NSGraphicsContext.restoreGraphicsState() }
    let scale = CGFloat(pixels) / 1024
    NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
    let body = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832), xRadius: 190, yRadius: 190)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowOffset = NSSize(width: 0, height: -18 * scale)
    shadow.shadowBlurRadius = 26 * scale
    shadow.set()
    NSColor.black.setFill()
    body.fill()
    NSGraphicsContext.restoreGraphicsState()
    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.12, green: 0.71, blue: 0.99, alpha: 1),
        NSColor(srgbRed: 0.01, green: 0.40, blue: 0.94, alpha: 1),
        NSColor(srgbRed: 0.11, green: 0.19, blue: 0.69, alpha: 1)
    ])!
    gradient.draw(in: body, angle: -65)
    NSColor.white.withAlphaComponent(0.26).setStroke()
    body.lineWidth = 5
    body.stroke()
    for i in 0..<8 {
        let x = 272 + (i % 4) * 160
        let y = 592 - (i / 4) * 160
        let dot = NSBezierPath(ovalIn: NSRect(x: x - 57, y: y - 57, width: 114, height: 114))
        (i == 3 ? NSColor(srgbRed: 0.39, green: 1, blue: 0.76, alpha: 1) : .white).setFill()
        dot.fill()
    }
    NSGraphicsContext.current?.flushGraphics()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 2 ? "@2x" : ""
        try render(size * factor).write(to: folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
