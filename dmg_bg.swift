import AppKit
import ImageIO
import UniformTypeIdentifiers

// Renders the Retina (144 DPI, 640x400 pt) DMG background PNG at the given path.
let output = CommandLine.arguments[1]
let width = 640
let height = 400
let scale = 2

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width * scale,
    pixelsHigh: height * scale,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
rep.size = NSSize(width: width, height: height)

func rgba(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Full-bleed rimlight border around the entire 640x400 window
let fullRect = NSRect(x: 0, y: 0, width: width, height: height)
let rimGradient = NSGradient(
    colors: [rgba(0xFF453A, 0.85), rgba(0xFFFFFF, 0.25), rgba(0x3B96FF, 0.85)],
    atLocations: [0.0, 0.5, 1.0],
    colorSpace: .sRGB
)!
rimGradient.draw(in: NSBezierPath(rect: fullRect), angle: 0)

// Full-size light surface so Finder's black icon labels stay crisp with no dark corners
let innerRect = fullRect.insetBy(dx: 3, dy: 3)
let innerPath = NSBezierPath(rect: innerRect)
NSGraphicsContext.saveGraphicsState()
innerPath.addClip()
rgba(0xF4F4F7).setFill()
innerRect.fill()

// Subtle left crimson glow & right cobalt glow
let leftGlow = NSGradient(starting: rgba(0xFF453A, 0.14), ending: rgba(0xFF453A, 0))!
leftGlow.draw(
    fromCenter: NSPoint(x: 190, y: 218), radius: 0,
    toCenter: NSPoint(x: 190, y: 218), radius: 170,
    options: []
)
let rightGlow = NSGradient(starting: rgba(0x3B96FF, 0.14), ending: rgba(0x3B96FF, 0))!
rightGlow.draw(
    fromCenter: NSPoint(x: 450, y: 218), radius: 0,
    toCenter: NSPoint(x: 450, y: 218), radius: 170,
    options: []
)
NSGraphicsContext.restoreGraphicsState()

// Center gradient arrow (left -> right at y = 218 in AppKit bottom-up coords, matching Finder y = 182)
let arrowY: CGFloat = 218
let arrowStartX: CGFloat = 282
let arrowEndX: CGFloat = 358
let ctx = NSGraphicsContext.current!.cgContext

ctx.saveGState()
let arrowLine = CGMutablePath()
arrowLine.move(to: CGPoint(x: arrowStartX, y: arrowY))
arrowLine.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
arrowLine.move(to: CGPoint(x: arrowEndX - 9, y: arrowY + 8))
arrowLine.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
arrowLine.addLine(to: CGPoint(x: arrowEndX - 9, y: arrowY - 8))
ctx.addPath(arrowLine)
ctx.setLineWidth(3.0)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.replacePathWithStrokedPath()
ctx.clip()

let arrowGrad = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
    colors: [rgba(0xFF453A).cgColor, rgba(0x3B96FF).cgColor] as CFArray,
    locations: [0, 1]
)!
ctx.drawLinearGradient(
    arrowGrad,
    start: CGPoint(x: arrowStartX, y: arrowY),
    end: CGPoint(x: arrowEndX, y: arrowY),
    options: []
)
ctx.restoreGState()

// Bottom caption inside rim
let caption = "Drag left to right to install" as NSString
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
    .foregroundColor: rgba(0x18181B, 0.55)
]
let textSize = caption.size(withAttributes: attrs)
caption.draw(
    at: NSPoint(x: (CGFloat(width) - textSize.width) / 2, y: 54),
    withAttributes: attrs
)

NSGraphicsContext.restoreGraphicsState()

// Write PNG with 144 DPI metadata so Finder maps 1280x800 px to 640x400 pt
let cgImage = rep.cgImage!
let dest = CGImageDestinationCreateWithURL(
    URL(fileURLWithPath: output) as CFURL,
    UTType.png.identifier as CFString,
    1,
    nil
)!
let props: [CFString: Any] = [
    kCGImagePropertyDPIWidth: 72 * scale,
    kCGImagePropertyDPIHeight: 72 * scale
]
CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
CGImageDestinationFinalize(dest)
