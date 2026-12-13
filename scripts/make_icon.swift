// 画 App 图标：swift scripts/make_icon.swift <输出的 .iconset 目录>
// 图标是一根分成几段的柱子，就是“把整机功耗拆成几块”。
import AppKit

let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), inset = s * 0.1
    let box = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bg = NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(starting: NSColor(red: 0.13, green: 0.15, blue: 0.20, alpha: 1), ending: NSColor(red: 0.07, green: 0.08, blue: 0.11, alpha: 1))!.draw(in: bg, angle: -90)
    let colors: [(NSColor, CGFloat)] = [
        (NSColor(red: 0.86, green: 0.33, blue: 0.27, alpha: 1), 0.16), (NSColor(red: 0.95, green: 0.62, blue: 0.24, alpha: 1), 0.10),
        (NSColor(red: 0.36, green: 0.66, blue: 0.42, alpha: 1), 0.20), (NSColor(red: 0.62, green: 0.66, blue: 0.72, alpha: 1), 0.22),
        (NSColor(red: 0.27, green: 0.52, blue: 0.85, alpha: 1), 0.32),
    ]
    let bar = NSRect(x: s * 0.36, y: s * 0.22, width: s * 0.28, height: s * 0.56)
    NSBezierPath(roundedRect: bar, xRadius: s * 0.05, yRadius: s * 0.05).addClip()
    var y = bar.minY
    for (c, f) in colors {
        c.setFill()
        NSRect(x: bar.minX, y: y, width: bar.width, height: bar.height * f - s * 0.008).fill()
        y += bar.height * f
    }
    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try draw(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
