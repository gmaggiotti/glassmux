// Draws the placeholder app icon and writes every size macOS needs into
// App/Assets.xcassets/AppIcon.appiconset. Run: swift Scripts/make-icon.swift
import AppKit

let out = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset")

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // macOS icon grid: the shape sits inside a ~10% margin.
    let rect = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let shape = NSBezierPath(roundedRect: rect, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(starting: NSColor(srgbRed: 0.16, green: 0.19, blue: 0.26, alpha: 1),
               ending: NSColor(srgbRed: 0.06, green: 0.07, blue: 0.10, alpha: 1))!.draw(in: shape, angle: -90)
    NSColor(white: 1, alpha: 0.08).setStroke()
    shape.lineWidth = max(1, s * 0.006)
    shape.stroke()

    // A prompt: "›_"
    let font = NSFont.monospacedSystemFont(ofSize: s * 0.30, weight: .bold)
    let prompt = NSAttributedString(string: "›_", attributes: [.font: font, .foregroundColor: NSColor.white])
    prompt.draw(at: NSPoint(x: rect.minX + s * 0.11, y: rect.midY - s * 0.10))

    // Three agents: working, waiting, idle.
    let colors: [NSColor] = [.systemBlue, .systemOrange, .systemGreen]
    let d = s * 0.075
    for (i, color) in colors.enumerated() {
        let x = rect.minX + s * 0.13 + CGFloat(i) * d * 1.6
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: rect.minY + s * 0.12, width: d, height: d)).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! render(points * scale).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: out.appendingPathComponent("Contents.json"))
print("wrote \(images.count) icon sizes to \(out.path)")
