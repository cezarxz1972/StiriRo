// Rasterizes the official provider logos (SVG/PNG downloaded from each outlet's own site, see
// scripts/logo-sources) into trimmed PNGs at a fixed pixel height for crisp Retina rendering.
// Usage: swift scripts/rasterize-logos.swift <sourceDir> <outputDir>
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: rasterize-logos <src> <out>"); exit(1) }
let src = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

let targetHeight = 160.0
let files: [(input: String, output: String)] = [
    ("digi24.svg", "digi24"), ("protv.svg", "protv"), ("observator.svg", "observator"),
    ("agerpres.png", "agerpres"), ("agerpres-dark.png", "agerpres-dark"), ("kanald.svg", "kanald"), ("hotnews.svg", "hotnews"),
    ("observator-mark.svg", "observator-mark"), ("hotnews-mark.png", "hotnews-mark"), ("agerpres-mark.png", "agerpres-mark"),
]

func trimmedBounds(_ rep: NSBitmapImageRep) -> NSRect {
    var minX = rep.pixelsWide, minY = rep.pixelsHigh, maxX = -1, maxY = -1
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.02 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX else { return NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh) }
    return NSRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
}

for file in files {
    guard let image = NSImage(contentsOf: src.appendingPathComponent(file.input)) else {
        print("✗ cannot decode \(file.input)"); continue
    }
    // Render oversized, trim transparent margins, then scale to the target height.
    let scale = (targetHeight * 3) / max(image.size.height, 1)
    let w = Int((image.size.width * scale).rounded()), h = Int((image.size.height * scale).rounded())
    guard let big = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: big)
    image.draw(in: NSRect(x: 0, y: 0, width: w, height: h))
    NSGraphicsContext.restoreGraphicsState()

    let crop = trimmedBounds(big)
    guard let cg = big.cgImage?.cropping(to: CGRect(x: crop.minX, y: CGFloat(h) - crop.maxY,
                                                     width: crop.width, height: crop.height)) else { continue }
    let outH = Int(targetHeight), outW = Int((Double(cg.width) * targetHeight / Double(cg.height)).rounded())
    guard let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
    ctx.interpolationQuality = .high
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: outW, height: outH))
    guard let result = ctx.makeImage() else { continue }
    let data = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:])
    try data?.write(to: out.appendingPathComponent("\(file.output).png"))
    print("✓ \(file.output).png \(outW)x\(outH)")
}
