import AppKit

let size = 1024.0
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// macOS icon plate: 824pt square centred on the 1024 canvas.
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.28).cgColor)
ctx.addPath(shape); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let colors = [NSColor(red: 0.36, green: 0.42, blue: 0.98, alpha: 1).cgColor,
              NSColor(red: 0.16, green: 0.20, blue: 0.62, alpha: 1).cgColor] as CFArray
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
ctx.restoreGState()

func pill(_ rect: CGRect, alpha: Double) {
    let radius = min(rect.width, rect.height) / 2
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(NSColor.white.withAlphaComponent(alpha).cgColor)
    ctx.fillPath()
}

// Left: a voice as waveform bars.
let heights = [150.0, 330, 470, 250, 390]
let barWidth = 46.0, gap = 30.0
var x = 210.0
for height in heights {
    pill(CGRect(x: x, y: 512 - height / 2, width: barWidth, height: height), alpha: 1)
    x += barWidth + gap
}
// Right: the same voice as lines of text.
let lines = [(y: 640.0, width: 200.0), (y: 548, width: 150), (y: 456, width: 200), (y: 364, width: 110)]
for line in lines {
    pill(CGRect(x: 624, y: line.y - 23, width: line.width, height: 46), alpha: 0.72)
}
image.unlockFocus()

let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
rep.size = NSSize(width: size, height: size)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "icon-1024.png"))
