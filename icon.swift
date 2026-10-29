import AppKit

// Draws the app icon and packs it into an .icns file at the given path.
let output = CommandLine.arguments[1]
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

func color(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func draw(_ size: Int) -> Data {
    let side = CGFloat(size)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

    // Apple's macOS grid: an 824 tile inside 1024, with a soft drop shadow.
    let tile = NSRect(x: side * 0.0977, y: side * 0.0977, width: side * 0.8047, height: side * 0.8047)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    NSGraphicsContext.saveGraphicsState()
    let tileShadow = NSShadow()
    tileShadow.shadowColor = color(0x000000, 0.3)
    tileShadow.shadowBlurRadius = side * 0.02
    tileShadow.shadowOffset = NSSize(width: 0, height: -side * 0.01)
    tileShadow.set()
    color(0xD7001B).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [color(0xFF6A55), color(0xF0262E), color(0xB8001A)])!.draw(in: shape, angle: -90)
    // Light from the top edge gives the tile some depth.
    NSGraphicsContext.saveGraphicsState()
    shape.addClip()
    NSGradient(starting: color(0xFFFFFF, 0.14), ending: color(0xFFFFFF, 0))!
        .draw(in: NSRect(x: tile.minX, y: tile.midY, width: tile.width, height: tile.height / 2), angle: -90)
    NSGraphicsContext.restoreGraphicsState()

    // White play pill, the shape people know from YouTube.
    let pill = NSRect(x: tile.midX - tile.width * 0.31, y: tile.midY - tile.width * 0.215,
                      width: tile.width * 0.62, height: tile.width * 0.43)
    let pillShape = NSBezierPath(roundedRect: pill, xRadius: pill.height * 0.3, yRadius: pill.height * 0.3)
    NSGraphicsContext.saveGraphicsState()
    let pillShadow = NSShadow()
    pillShadow.shadowColor = color(0x5A0010, 0.45)
    pillShadow.shadowBlurRadius = side * 0.035
    pillShadow.shadowOffset = NSSize(width: 0, height: -side * 0.015)
    pillShadow.set()
    color(0xFFFFFF).setFill()
    pillShape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(0xFFFFFF), ending: color(0xF1ECEC))!.draw(in: pillShape, angle: -90)

    let unit = pill.height
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: pill.midX, y: pill.midY + unit * 0.24))
    arrow.line(to: NSPoint(x: pill.midX, y: pill.midY - unit * 0.22))
    arrow.move(to: NSPoint(x: pill.midX - unit * 0.2, y: pill.midY - unit * 0.02))
    arrow.line(to: NSPoint(x: pill.midX, y: pill.midY - unit * 0.22))
    arrow.line(to: NSPoint(x: pill.midX + unit * 0.2, y: pill.midY - unit * 0.02))
    arrow.lineWidth = unit * 0.11
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    color(0xE8102A).setStroke()
    arrow.stroke()

    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try draw(base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output]
try iconutil.run()
iconutil.waitUntilExit()
