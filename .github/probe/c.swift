import AppKit
for w in [("regular", NSFont.Weight.regular), ("medium", .medium), ("semibold", .semibold), ("bold", .bold)] { for s in [13, 15] as [CGFloat] { print("Today", w.0, s, ("Today" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: s, weight: w.1)]).width) } }
for (n, c) in [("pink", NSColor.systemPink), ("red", .systemRed)] { for a in [NSAppearance.Name.darkAqua, .aqua, .vibrantDark, .vibrantLight] { NSAppearance(named: a)!.performAsCurrentDrawingAppearance {
  for sp in [NSColorSpace.sRGB, .displayP3, .extendedSRGB] { let k = c.usingColorSpace(sp)!; print(n, a.rawValue, sp.localizedName ?? "", Int(k.redComponent * 255 + 0.5), Int(k.greenComponent * 255 + 0.5), Int(k.blueComponent * 255 + 0.5)) } } } }
print("reduce motion", NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
