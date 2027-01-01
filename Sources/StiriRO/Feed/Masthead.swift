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

/// The app's mark: the one on its icon, else a white folded-paper glyph on a crimson rounded square.
struct AppGlyph: View {
    var size: Double = 28

    var body: some View {
        if let mark = AppMark.image {
            // As tall as the title's capitals, like the apple of the Apple News masthead.
            Image(nsImage: mark)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .foregroundStyle(SidebarColors.pink)
                .frame(width: size * 0.86, height: size * 0.86)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
        } else {
            paper
        }
    }

    private var paper: some View {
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
