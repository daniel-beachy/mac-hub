// Draws Mac Hub's app icon and writes Resources/AppIcon.icns.
// Run from the repo: swift scripts/make-icon.swift [--png out.png]
// A mug of coffee, steaming, under a night sky: the Mac stays awake while you're away.
// Drawn with Core Graphics paths only (SF Symbols aren't allowed in app icons).
import AppKit

let args = CommandLine.arguments
let pngOut = args.firstIndex(of: "--png").flatMap { args.dropFirst($0 + 1).first }

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(UInt32, CGFloat)], alpha: CGFloat = 1) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
               colors: stops.map { color($0.0, alpha) } as CFArray,
               locations: stops.map(\.1))!
}

/// Draws the icon in a 1024-point space (origin bottom left).
func draw(_ cg: CGContext) {
    // Apple's macOS grid: an 824-point rounded square centred in 1024, with a soft shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)

    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45))
    cg.addPath(shape)
    cg.setFillColor(color(0x161C40))
    cg.fillPath()
    cg.restoreGState()

    cg.saveGState()
    cg.addPath(shape)
    cg.clip()

    // Night sky, deep blue at the top to violet at the bottom.
    cg.drawLinearGradient(gradient([(0x0E1433, 0), (0x232B66, 0.55), (0x4A3283, 1)]),
                          start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // The mug's warm glow.
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(0xFFA24C, 0.55), color(0xFF7A3D, 0.18), color(0xFF7A3D, 0)] as CFArray,
                          locations: [0, 0.45, 1])!
    cg.drawRadialGradient(glow, startCenter: CGPoint(x: 500, y: 330), startRadius: 0,
                          endCenter: CGPoint(x: 500, y: 330), endRadius: 420, options: [])

    // Stars.
    let stars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (230, 800, 9, 0.95), (330, 860, 5, 0.7), (420, 760, 6, 0.8), (190, 690, 5, 0.6),
        (560, 870, 7, 0.85), (300, 640, 4, 0.5), (860, 820, 4, 0.55), (850, 640, 5, 0.6),
    ]
    for (x, y, r, a) in stars {
        cg.setFillColor(color(0xFFFFFF, a))
        cg.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    // A sparkle on the brightest star.
    cg.setStrokeColor(color(0xFFFFFF, 0.6))
    cg.setLineWidth(3)
    cg.setLineCap(.round)
    cg.strokeLineSegments(between: [CGPoint(x: 230, y: 776), CGPoint(x: 230, y: 824),
                                    CGPoint(x: 206, y: 800), CGPoint(x: 254, y: 800)])

    // Crescent moon, top right: a disc with a second disc cut out of it.
    cg.saveGState()
    let moon = CGRect(x: 650, y: 690, width: 150, height: 150)
    cg.setShadow(offset: .zero, blur: 40, color: color(0xFFE6A0, 0.7))
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    cg.setFillColor(color(0xFFE9A8))
    cg.fillEllipse(in: moon)
    cg.setBlendMode(.destinationOut)
    cg.fillEllipse(in: moon.offsetBy(dx: 48, dy: 30))
    cg.endTransparencyLayer()
    cg.restoreGState()

    // Saucer.
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.35))
    cg.setFillColor(color(0xE9D3B6))
    cg.fillEllipse(in: CGRect(x: 250, y: 180, width: 500, height: 110))
    cg.restoreGState()
    cg.setFillColor(color(0xF8EBDA))
    cg.fillEllipse(in: CGRect(x: 262, y: 196, width: 476, height: 90))

    // Handle: a thick ring on the right, drawn before the mug so the mug covers its inner end.
    cg.setStrokeColor(color(0xF1DDC2))
    cg.setLineWidth(46)
    cg.strokeEllipse(in: CGRect(x: 560, y: 300, width: 190, height: 190))

    // Mug body: slightly narrower at the bottom, with a round base.
    let mug = CGMutablePath()
    mug.move(to: CGPoint(x: 300, y: 520))
    mug.addLine(to: CGPoint(x: 700, y: 520))
    mug.addCurve(to: CGPoint(x: 600, y: 238), control1: CGPoint(x: 700, y: 360), control2: CGPoint(x: 680, y: 262))
    mug.addLine(to: CGPoint(x: 400, y: 238))
    mug.addCurve(to: CGPoint(x: 300, y: 520), control1: CGPoint(x: 320, y: 262), control2: CGPoint(x: 300, y: 360))
    mug.closeSubpath()
    cg.saveGState()
    cg.addPath(mug)
    cg.clip()
    cg.drawLinearGradient(gradient([(0xFFF8EE, 0), (0xFBE9D2, 0.6), (0xE8CBA6, 1)]),
                          start: CGPoint(x: 330, y: 500), end: CGPoint(x: 690, y: 260),
                          options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    // A soft highlight down the left side.
    cg.setFillColor(color(0xFFFFFF, 0.55))
    cg.fill(CGRect(x: 345, y: 290, width: 26, height: 190))
    cg.restoreGState()

    // Rim and coffee, seen from slightly above.
    cg.setFillColor(color(0xFFF8EE))
    cg.fillEllipse(in: CGRect(x: 300, y: 488, width: 400, height: 64))
    cg.saveGState()
    let coffee = CGRect(x: 322, y: 496, width: 356, height: 46)
    cg.addEllipse(in: coffee)
    cg.clip()
    cg.drawLinearGradient(gradient([(0x8A5530, 0), (0x4A2814, 1)]), start: CGPoint(x: 512, y: coffee.maxY),
                          end: CGPoint(x: 512, y: coffee.minY), options: [])
    cg.restoreGState()

    // Steam: three soft S-curves rising from the coffee.
    cg.saveGState()
    cg.setLineCap(.round)
    cg.setShadow(offset: .zero, blur: 18, color: color(0xFFFFFF, 0.5))
    for (x, top, alpha) in [(420.0, 760.0, 0.75), (505.0, 820.0, 0.95), (590.0, 740.0, 0.7)] as [(CGFloat, CGFloat, CGFloat)] {
        let steam = CGMutablePath()
        let bottom: CGFloat = 575
        let h = top - bottom
        steam.move(to: CGPoint(x: x, y: bottom))
        steam.addCurve(to: CGPoint(x: x, y: bottom + h / 2),
                       control1: CGPoint(x: x - 42, y: bottom + h * 0.18), control2: CGPoint(x: x - 42, y: bottom + h * 0.34))
        steam.addCurve(to: CGPoint(x: x, y: top),
                       control1: CGPoint(x: x + 42, y: bottom + h * 0.66), control2: CGPoint(x: x + 42, y: bottom + h * 0.82))
        cg.addPath(steam)
        cg.setStrokeColor(color(0xFFFFFF, alpha))
        cg.setLineWidth(30)
        cg.strokePath()
    }
    cg.restoreGState()

    // A faint top edge light, as on Apple's own icons.
    cg.addPath(shape)
    cg.setStrokeColor(color(0xFFFFFF, 0.12))
    cg.setLineWidth(4)
    cg.strokePath()
    cg.restoreGState()
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    let cg = context.cgContext
    cg.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    cg.interpolationQuality = .high
    draw(cg)
    context.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

if let pngOut {
    try render(pixels: 1024).write(to: URL(fileURLWithPath: pngOut))
    print("wrote \(pngOut)")
    exit(0)
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "AppIcon-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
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
print("wrote Resources/AppIcon.icns")
