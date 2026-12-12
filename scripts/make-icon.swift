// Renders the ȘtiriRO app icon (original artwork): a crimson continuous-corner square
// with a white folded-newspaper glyph. Usage: swift make-icon.swift <output.iconset>
import AppKit
import CoreGraphics

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "AppIcon.iconset")
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ size: Int) -> Data? {
    let s = CGFloat(size)
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }

    // macOS icon grid: artwork inset ~10% with a soft drop shadow.
    let inset = s * 0.098
    let rect = CGRect(x: inset, y: inset * 1.15, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let body = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                  color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(body)
    ctx.setFillColor(CGColor(red: 0.98, green: 0.14, blue: 0.24, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // Vertical gradient for depth.
    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    let colors = [CGColor(red: 1.0, green: 0.36, blue: 0.43, alpha: 1),
                  CGColor(red: 0.98, green: 0.14, blue: 0.24, alpha: 1),
                  CGColor(red: 0.80, green: 0.05, blue: 0.16, alpha: 1)] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.55, 1]) {
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
    }
    ctx.restoreGState()

    // Folded newspaper: a white page with a folded top-right corner and text lines.
    let pw = rect.width * 0.50, ph = rect.width * 0.58
    let page = CGRect(x: rect.midX - pw / 2, y: rect.midY - ph / 2, width: pw, height: ph)
    let fold = pw * 0.26
    let corner = pw * 0.06
    let paper = CGMutablePath()
    paper.move(to: CGPoint(x: page.minX + corner, y: page.minY))
    paper.addLine(to: CGPoint(x: page.maxX - corner, y: page.minY))
    paper.addQuadCurve(to: CGPoint(x: page.maxX, y: page.minY + corner), control: CGPoint(x: page.maxX, y: page.minY))
    paper.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
    paper.addLine(to: CGPoint(x: page.maxX - fold, y: page.maxY))
    paper.addLine(to: CGPoint(x: page.minX + corner, y: page.maxY))
    paper.addQuadCurve(to: CGPoint(x: page.minX, y: page.maxY - corner), control: CGPoint(x: page.minX, y: page.maxY))
    paper.addLine(to: CGPoint(x: page.minX, y: page.minY + corner))
    paper.addQuadCurve(to: CGPoint(x: page.minX + corner, y: page.minY), control: CGPoint(x: page.minX, y: page.minY))
    paper.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.02, color: CGColor(gray: 0, alpha: 0.25))
    ctx.addPath(paper)
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()

    // The fold flap.
    let flap = CGMutablePath()
    flap.move(to: CGPoint(x: page.maxX - fold, y: page.maxY))
    flap.addLine(to: CGPoint(x: page.maxX - fold, y: page.maxY - fold + corner))
    flap.addQuadCurve(to: CGPoint(x: page.maxX - fold + corner, y: page.maxY - fold), control: CGPoint(x: page.maxX - fold, y: page.maxY - fold))
    flap.addLine(to: CGPoint(x: page.maxX, y: page.maxY - fold))
    flap.closeSubpath()
    ctx.addPath(flap)
    ctx.setFillColor(CGColor(red: 1, green: 0.80, blue: 0.83, alpha: 1))
    ctx.fillPath()

    // Headline block + text lines in crimson.
    let crimson = CGColor(red: 0.90, green: 0.09, blue: 0.20, alpha: 1)
    let margin = pw * 0.15
    let lineH = ph * 0.055
    ctx.setFillColor(crimson)
    let headline = CGRect(x: page.minX + margin, y: page.maxY - fold - lineH * 0.2 - ph * 0.16,
                          width: pw - margin * 2 - fold * 0.35, height: ph * 0.13)
    ctx.addPath(CGPath(roundedRect: headline, cornerWidth: lineH * 0.4, cornerHeight: lineH * 0.4, transform: nil))
    ctx.fillPath()
    ctx.setFillColor(CGColor(red: 0.90, green: 0.09, blue: 0.20, alpha: 0.45))
    let widths: [CGFloat] = [1, 1, 0.82, 1, 0.6]
    for (index, fraction) in widths.enumerated() {
        let y = headline.minY - ph * 0.08 - CGFloat(index) * ph * 0.105
        let line = CGRect(x: page.minX + margin, y: y, width: (pw - margin * 2) * fraction, height: lineH)
        ctx.addPath(CGPath(roundedRect: line, cornerWidth: lineH / 2, cornerHeight: lineH / 2, transform: nil))
        ctx.fillPath()
    }

    guard let image = ctx.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
}

for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        if let data = render(base * scale) {
            try data.write(to: output.appending(path: name))
        }
    }
}
print("Wrote \(output.path)")
