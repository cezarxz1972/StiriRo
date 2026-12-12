import SwiftUI

/// "Știri 13 Decembrie" with the app glyph, like the Apple News masthead.
struct Masthead: View {
    var isRefreshing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(isRefreshing ? "Se caută știri noi…" : " ")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .accessibilityHidden(!isRefreshing)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                AppGlyph(size: 30)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
                Text("Știri")
                    .displayFont(size: 34, weight: .heavy)
                Text(RomanianDate.masthead(.now))
                    .displayFont(size: 34, weight: .heavy)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }
}

/// The app's mark: white folded-paper glyph on a crimson rounded square.
struct AppGlyph: View {
    var size: Double = 28

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(
                LinearGradient(colors: [Color(hex: 0xFF4D5E), Theme.accent, Color(hex: 0xD3112B)],
                               startPoint: .top, endPoint: .bottom)
            )
            .overlay {
                Image(systemName: "newspaper.fill")
                    .font(.system(size: size * 0.52, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
