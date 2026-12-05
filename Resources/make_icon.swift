// Draws the Murmur "Sine" app icon and writes Resources/AppIcon.icns.
// Run: swift Resources/make_icon.swift   (from the Murmur folder)
import AppKit

let coral = CGColor(srgbRed: 0xF0 / 255, green: 0x60 / 255, blue: 0x3C / 255, alpha: 1)
let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

/// Draws the icon into a square of `size` pixels. The art follows Apple's macOS grid:
/// an 824/1024 rounded square, centered, with a soft shadow below.
func draw(_ ctx: CGContext, size: CGFloat) {
    let u = size / 1024 * (824 / 92)              // one design unit (artwork is a 100-unit grid, tile spans 4…96)
    let o = size / 2 - 50 * u                     // offset so the 100-unit grid is centered
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: o + x * u, y: size - (o + y * u)) }

    let tile = CGRect(x: o + 4 * u, y: size - (o + 96 * u), width: 92 * u, height: 92 * u)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 20.5 * u, cornerHeight: 20.5 * u, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * size / 1024), blur: 20 * size / 1024,
                  color: CGColor(gray: 0, alpha: 0.28))
    ctx.addPath(tilePath); ctx.setFillColor(coral); ctx.fillPath()
    ctx.restoreGState()

    ctx.setLineCap(.round)
    ctx.setStrokeColor(white.copy(alpha: 0.35)!)
    ctx.setLineWidth(4 * u)
    ctx.strokeEllipse(in: CGRect(x: o + 20 * u, y: size - (o + 80 * u), width: 60 * u, height: 60 * u))

    let wave = CGMutablePath()
    wave.move(to: p(22, 50))
    wave.addCurve(to: p(36, 50), control1: p(27, 34), control2: p(33, 34))
    wave.addCurve(to: p(50, 50), control1: p(39, 66), control2: p(45, 66))
    wave.addCurve(to: p(64, 50), control1: p(55, 34), control2: p(59, 34))
    wave.addCurve(to: p(78, 50), control1: p(69, 66), control2: p(73, 66))
    ctx.addPath(wave)
    ctx.setStrokeColor(white)
    ctx.setLineWidth(6 * u)
    ctx.strokePath()
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(ctx, size: CGFloat(px))
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: iconset.appendingPathComponent(name))
        if px == 1024 { try rep.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent("Resources/AppIcon-1024.png")) }
    }
}

let task = Process()
task.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
task.arguments = ["-c", "icns", iconset.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try task.run(); task.waitUntilExit()
print(task.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
