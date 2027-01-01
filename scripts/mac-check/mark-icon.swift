// A test icon with a coloured mark on a white tile (a ring and a bar), for the check that the sidebar
// shows the mark of the installed icon. Usage: swift mark-icon.swift <output.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for (name, side) in [("icon_128x128", 128), ("icon_128x128@2x", 256)] {
    let s = CGFloat(side)
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    NSColor.white.setFill()
    NSBezierPath(roundedRect: NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8), xRadius: s * 0.18, yRadius: s * 0.18).fill()
    NSColor(srgbRed: 1, green: 0.2, blue: 0.35, alpha: 1).set()
    let ring = NSBezierPath(ovalIn: NSRect(x: s * 0.32, y: s * 0.32, width: s * 0.36, height: s * 0.36))
    ring.lineWidth = s * 0.08
    ring.stroke()
    NSRect(x: s * 0.46, y: s * 0.28, width: s * 0.08, height: s * 0.44).fill()
    try image.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name + ".png"))
}
