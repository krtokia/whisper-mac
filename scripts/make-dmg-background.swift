// Draws the picture behind the icons in the install window: scripts/dmg-background.tiff
// Run: swift scripts/make-dmg-background.swift
import AppKit

let width = 600.0, height = 400.0

func picture(scale: Double) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Soft paper going to a faint tint of the icon's indigo at the bottom.
    let colors = [NSColor(red: 0.98, green: 0.98, blue: 1.00, alpha: 1).cgColor,
                  NSColor(red: 0.90, green: 0.92, blue: 0.99, alpha: 1).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])

    func line(_ text: String, size: Double, weight: NSFont.Weight, alpha: Double, fromTop: Double) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(red: 0.16, green: 0.20, blue: 0.45, alpha: alpha),
            .paragraphStyle: style
        ]
        NSString(string: text).draw(in: NSRect(x: 0, y: height - fromTop - size * 1.4, width: width, height: size * 1.4),
                                    withAttributes: attributes)
    }
    line("응용 프로그램 폴더로 끌어다 놓으세요", size: 19, weight: .semibold, alpha: 0.92, fromTop: 44)
    line("Drag WhisperMac to the Applications folder", size: 12.5, weight: .regular, alpha: 0.60, fromTop: 76)

    // Arrow from the app (centre x 160) to the folder (centre x 440), on the icons' centre line.
    let y = height - 200
    ctx.setStrokeColor(NSColor(red: 0.36, green: 0.42, blue: 0.98, alpha: 0.75).cgColor)
    ctx.setLineWidth(5)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: 252, y: y)); ctx.addLine(to: CGPoint(x: 346, y: y))
    ctx.move(to: CGPoint(x: 328, y: y + 17)); ctx.addLine(to: CGPoint(x: 348, y: y)); ctx.addLine(to: CGPoint(x: 328, y: y - 17))
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let temp = FileManager.default.temporaryDirectory
var parts: [String] = []
for (scale, name) in [(1.0, "dmg-bg.png"), (2.0, "dmg-bg@2x.png")] {
    let url = temp.appendingPathComponent(name)
    try picture(scale: scale).representation(using: .png, properties: [:])!.write(to: url)
    parts.append(url.path)
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tool.arguments = ["-cathidpicheck"] + parts + ["-out", folder.appendingPathComponent("dmg-background.tiff").path]
try tool.run()
tool.waitUntilExit()
