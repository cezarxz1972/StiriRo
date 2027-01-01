import AppKit
func w(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight) -> String {
    String(format: "%.1f", (s as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
}
for s in [13, 14, 15, 16, 17] as [CGFloat] { print("text", s, "Search", w("Search", s, .regular), "Saved Stories", w("Saved Stories", s, .regular), "Champions League", w("Champions League", s, .regular), "Shared with You", w("Shared with You", s, .regular)) }
for s in [10, 11, 12, 13] as [CGFloat] { for (n, wt) in [("semi", NSFont.Weight.semibold), ("bold", .bold)] { print("header", s, n, "Library", w("Library", s, wt), "Favorites", w("Favorites", s, wt)) } }
// Ink size of symbols, drawn large-scale.
func ink(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight) -> String {
    guard let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight)) else { return "-" }
    let k: CGFloat = 4, W = Int(i.size.width * k) + 16, H = Int(i.size.height * k) + 16
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: W, pixelsHigh: H, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    i.draw(in: NSRect(x: 8, y: 8, width: i.size.width * k, height: i.size.height * k))
    var x0 = W, x1 = 0, y0 = H, y1 = 0
    for y in 0..<H { for x in 0..<W where (r.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
    return String(format: "%.1fx%.1f", CGFloat(x1 - x0 + 1) / k, CGFloat(y1 - y0 + 1) / k)
}
for s in [14, 15, 16, 17, 18] as [CGFloat] { for (n, wt) in [("reg", NSFont.Weight.regular), ("med", .medium)] { print("symbol", s, n, ["magnifyingglass", "bookmark.fill", "clock.fill", "headphones"].map { $0 + " " + ink($0, s, wt) }) } }
