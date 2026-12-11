// Draws Mac Hub's app icon and writes Resources/AppIcon.icns.
// Run from the repo: swift scripts/make-icon.swift [--variant pulse|moon|bell] [--png out.png]
//
// Same style as the other hubs (Finance, Travel, Photo): the dark rounded square they
// share, and one flat shape in a single accent colour. Mac Hub's is an open laptop in
// violet. Drawn with paths only (SF Symbols aren't allowed in app icons).
import AppKit

let args = CommandLine.arguments
func option(_ name: String) -> String? { args.firstIndex(of: name).flatMap { args.dropFirst($0 + 1).first } }
let variant = option("--variant") ?? "pulse"
let pngOut = option("--png")

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let accent = rgb(0xA08CF7)

/// Draws in a 1024-point space, origin bottom left.
func drawIcon() {
    // The macOS icon grid, and the background every hub uses.
    let body = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: body, xRadius: 824 * 0.225, yRadius: 824 * 0.225)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = 20
    shadow.shadowOffset = NSSize(width: 0, height: -8)
    shadow.set()
    rgb(0x0E1013).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: rgb(0x0E1013), ending: rgb(0x1C2027))!.draw(in: shape, angle: 90)

    // The lid: a rounded screen with a faint fill.
    let screen = NSRect(x: 272, y: 392, width: 480, height: 320)
    let lid = NSBezierPath(roundedRect: screen, xRadius: 38, yRadius: 38)
    accent.withAlphaComponent(0.16).setFill()
    lid.fill()
    accent.setStroke()
    lid.lineWidth = 34
    lid.stroke()

    // The base: a wide bar with a small thumb notch, like a MacBook seen from the front.
    accent.setFill()
    NSBezierPath(roundedRect: NSRect(x: 196, y: 318, width: 632, height: 46), xRadius: 23, yRadius: 23).fill()
    rgb(0x15181D).setFill()
    NSBezierPath(roundedRect: NSRect(x: 462, y: 342, width: 100, height: 22), xRadius: 11, yRadius: 11).fill()

    // What's on the screen.
    let mid = NSPoint(x: screen.midX, y: screen.midY)
    accent.setFill()
    accent.setStroke()
    switch variant {
    case "moon":
        // Awake through the night: a crescent (a disc with a second disc cut out of it).
        let cg = NSGraphicsContext.current!.cgContext
        let r: CGFloat = 92
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        cg.setFillColor(accent.cgColor)
        cg.fillEllipse(in: CGRect(x: mid.x - r - 10, y: mid.y - r, width: r * 2, height: r * 2))
        cg.setBlendMode(.destinationOut)
        cg.fillEllipse(in: CGRect(x: mid.x - r + 38, y: mid.y - r + 32, width: r * 2, height: r * 2))
        cg.endTransparencyLayer()
    case "bell":
        // Alerts: a simple bell with its clapper.
        let bell = NSBezierPath()
        bell.move(to: NSPoint(x: mid.x - 92, y: mid.y - 56))
        bell.line(to: NSPoint(x: mid.x + 92, y: mid.y - 56))
        bell.curve(to: NSPoint(x: mid.x + 62, y: mid.y + 10), controlPoint1: NSPoint(x: mid.x + 66, y: mid.y - 36),
                   controlPoint2: NSPoint(x: mid.x + 62, y: mid.y - 16))
        bell.curve(to: NSPoint(x: mid.x, y: mid.y + 96), controlPoint1: NSPoint(x: mid.x + 62, y: mid.y + 62),
                   controlPoint2: NSPoint(x: mid.x + 38, y: mid.y + 96))
        bell.curve(to: NSPoint(x: mid.x - 62, y: mid.y + 10), controlPoint1: NSPoint(x: mid.x - 38, y: mid.y + 96),
                   controlPoint2: NSPoint(x: mid.x - 62, y: mid.y + 62))
        bell.curve(to: NSPoint(x: mid.x - 92, y: mid.y - 56), controlPoint1: NSPoint(x: mid.x - 62, y: mid.y - 16),
                   controlPoint2: NSPoint(x: mid.x - 66, y: mid.y - 36))
        bell.close()
        bell.fill()
        NSBezierPath(ovalIn: NSRect(x: mid.x - 24, y: mid.y - 98, width: 48, height: 48)).fill()
    default:
        // A heartbeat line: the Mac being watched.
        let pulse = NSBezierPath()
        pulse.move(to: NSPoint(x: screen.minX + 62, y: mid.y))
        pulse.line(to: NSPoint(x: mid.x - 78, y: mid.y))
        pulse.line(to: NSPoint(x: mid.x - 34, y: mid.y + 92))
        pulse.line(to: NSPoint(x: mid.x + 20, y: mid.y - 88))
        pulse.line(to: NSPoint(x: mid.x + 60, y: mid.y))
        pulse.line(to: NSPoint(x: screen.maxX - 62, y: mid.y))
        pulse.lineWidth = 30
        pulse.lineCapStyle = .round
        pulse.lineJoinStyle = .round
        pulse.stroke()
    }
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    drawIcon()
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

if let pngOut {
    try render(pixels: 1024).write(to: URL(fileURLWithPath: pngOut))
    print("wrote \(pngOut)")
    exit(0)
}

let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try render(pixels: size).write(to: iconset.appending(path: "icon_\(size)x\(size).png"))
    try render(pixels: size * 2).write(to: iconset.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", "Resources/AppIcon.icns"]
try task.run()
task.waitUntilExit()
guard task.terminationStatus == 0 else { print("iconutil failed"); exit(1) }
print("wrote Resources/AppIcon.icns (\(variant))")
