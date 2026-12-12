import StiriCore
import SwiftUI

/// A row of equal-height cards.
struct CardRow<Card: View>: View {
    let stories: [RankedStory]
    let columns: Int
    let spacing: Double
    @ViewBuilder let card: (RankedStory) -> Card

    var body: some View {
        HStack(alignment: .top, spacing: spacing) {
            ForEach(stories) { story in
                card(story)
            }
            // Keep column widths stable on a short last row.
            ForEach(0..<max(0, columns - stories.count), id: \.self) { _ in
                Color.clear.frame(maxWidth: .infinity)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
