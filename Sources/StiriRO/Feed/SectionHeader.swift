import SwiftUI

/// Crimson section title, e.g. "Cele mai importante".
struct SectionHeader: View {
    let title: String
    var subtitle: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .displayFont(size: 26, weight: .heavy)
                .foregroundStyle(Theme.accent)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 8)
    }
}
