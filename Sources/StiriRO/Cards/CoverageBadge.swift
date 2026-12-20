import StiriCore
import SwiftUI

/// "3 surse" pill; opens the story with the outlet comparison expanded.
struct CoverageBadge: View {
    let story: RankedStory
    /// Without logos, for a footer that is short on room.
    var compact = false
    @Environment(AppModel.self) private var model

    var body: some View {
        if story.sourceCount > 1 {
            Button {
                model.openComparison(story.lead)
            } label: {
                label(logos: !compact, text: "\(story.sourceCount) surse")
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.accent.opacity(0.12), in: .capsule)
            }
            .buttonStyle(.plain)
            .help("Cine a dat primul: compară \(story.sourceCount) surse")
            .accessibilityLabel("Compară relatările celor \(story.sourceCount) surse")
        }
    }

    private func label(logos: Bool, text: String) -> some View {
        HStack(spacing: 4) {
            if logos {
                HStack(spacing: -3) {
                    ForEach(story.sources) { source in
                        SourceMark(source: source, size: 16)
                            .overlay {
                                RoundedRectangle(cornerRadius: 4).stroke(Theme.card, lineWidth: 1.5)
                            }
                    }
                }
            } else {
                Image(systemName: "square.stack.3d.up.fill").font(.caption2)
            }
            Text(text)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Theme.accent)
        .fixedSize()
    }
}
