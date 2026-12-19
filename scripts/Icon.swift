// Original scalable artwork for 电脑瘦身. Rebuild from geometry using AppKit.
import AppKit

let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat((hex >> 8) & 255)/255, blue: CGFloat(hex & 255)/255, alpha: alpha)
}
func shade(_ blur: CGFloat, _ drop: CGFloat, _ a: CGFloat) {
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: drop)
    shadow.shadowBlurRadius = blur
    shadow.shadowColor = rgb(0x15153F, a)
    shadow.set()
}
func gradient(_ path: NSBezierPath, _ top: UInt32, _ bottom: UInt32) {
    NSGradient(starting: rgb(top), ending: rgb(bottom))!.draw(in: path, angle: -78)
}
func stroke(_ path: NSBezierPath, _ width: CGFloat, _ color: NSColor) {
    color.setStroke()
    path.lineWidth = width
    path.lineCapStyle = .round
    path.stroke()
}
func layer(_ f: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    f()
    NSGraphicsContext.restoreGraphicsState()
}

func paint(_ n: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    layer {
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
        let s = CGFloat(n)/1024
        NSGraphicsContext.current!.cgContext.scaleBy(x: s, y: s)
        let inset: CGFloat = n <= 32 ? 78 : 102
        let shell = NSBezierPath(roundedRect: NSRect(x: inset, y: inset, width: 1024-2*inset, height: 1024-2*inset), xRadius: 192, yRadius: 192)
        layer { shade(26, -13, 0.25); rgb(0x333A81).setFill(); shell.fill() }
        gradient(shell, 0x696CFA, 0x212782)
        layer {
            shell.addClip()
            let grad = NSGradient(starting: rgb(0x30D6EC, 0.69), ending: rgb(0x1349EC, 0.01))!
            grad.draw(fromCenter: NSPoint(x: 155,y: 880), radius: 0, toCenter: NSPoint(x: 155,y: 880), radius: 675, options: [])
            let glow = NSGradient(starting: rgb(0x6477FF, 0.74), ending: rgb(0x4A48CA, 0.01))!
            glow.draw(fromCenter: NSPoint(x: 882,y: 270), radius: 0, toCenter: NSPoint(x: 882,y: 270), radius: 550, options: [])
            stroke(shell, 11, rgb(0xFFFFFF,0.28))
        }
        let center = NSPoint(x: 462, y: 566)
        let lens = NSBezierPath(ovalIn: NSRect(x: 207, y: 311, width: 510, height: 510))
        let grip = NSBezierPath()
        grip.move(to: NSPoint(x: 634, y: 394))
        grip.line(to: NSPoint(x: 770, y: 258))
        layer {
            shade(24, -17, 0.35)
            stroke(grip, 101, rgb(0xE9F9FF))
            rgb(0xCCEFF7).setFill()
            lens.fill()
        }
        stroke(grip, 86, rgb(0xFAFFFF))
        gradient(lens, 0xFFFFFF, 0xC8DEFF)
        let inside = NSBezierPath(ovalIn: NSRect(x: 258, y: 362, width: 408, height: 408))
        gradient(inside, 0x202A80, 0x5357EC)
        stroke(inside, 6, rgb(0x15337B,0.35))
        func arc(_ start: CGFloat, _ end: CGFloat, _ color: UInt32) {
            let path = NSBezierPath()
            path.appendArc(withCenter: center, radius: 128, startAngle: start, endAngle: end)
            layer { shade(12, -10, 0.15); stroke(path, 64, rgb(color)) }
        }
        arc(104, 254, 0x6EF4DF)
        arc(294, 358, 0x98B8FF)
        arc(38, 65, 0xFFFFFF)
    }
    return bitmap.representation(using: .png, properties: [:])!
}
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let suffix = scale == 1 ? "" : "@2x"
        try paint(size*scale).write(to: base.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
    }
}
