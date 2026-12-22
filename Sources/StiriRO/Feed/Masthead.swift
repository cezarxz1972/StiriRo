import SwiftUI

/// "Știri 13 Decembrie" with the app glyph, like the Apple News masthead. The date edition
/// shows its chosen day ("Știri 15 Februarie 2023") in the same design.
struct Masthead: View {
    var isRefreshing: Bool
    var dateText: String = RomanianDate.masthead(.now)
    var activityText = "Se caută știri noi…"

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(isRefreshing ? activityText : " ")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .accessibilityHidden(!isRefreshing)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                AppGlyph(size: 30)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
                Text("Știri")
                    .displayFont(size: 34, weight: .heavy)
                Text(dateText)
                    .contentTransition(.numericText())
                    .displayFont(size: 34, weight: .heavy)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

/// The app's mark (assets/icon/mark.svg): the day's front page on a blue rounded square.
struct AppGlyph: View {
    var size: Double = 28

    var body: some View {
        Canvas { context, canvas in
            // Same coordinates as the 1024-unit artwork.
            context.scaleBy(x: canvas.width / 1024, y: canvas.height / 1024)
            func tile(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ radius: Double, _ color: Color) {
                context.fill(Path(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: radius),
                             with: .color(color))
            }
            tile(212, 232, 600, 268, 60, Color(hex: 0xFFC93C))
            tile(212, 556, 272, 236, 60, Color(hex: 0xFF5A4F))
            tile(540, 556, 272, 90, 45, .white)
            tile(540, 702, 176, 90, 45, .white)
        }
        .background(LinearGradient(colors: [Color(hex: 0x2A5BD7), Color(hex: 0x0E2A78)], startPoint: .top, endPoint: .bottom))
        .clipShape(.rect(cornerRadius: size * 0.24, style: .continuous))
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
