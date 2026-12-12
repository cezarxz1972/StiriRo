import StiriCore
import SwiftUI

/// Generic grid page used for "Cele mai importante", sources, categories, library and search.
struct StoryGridView: View {
    let title: String
    var subtitle: String?
    let stories: [RankedStory]
    var emptyMessage = "Nicio știre deocamdată."
    var showsRank = false

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let metricsState = State<FeedMetrics>(initialValue: FeedMetrics(width: 1100))
    private var metrics: FeedMetrics {
        get { metricsState.wrappedValue }
        nonmutating set { metricsState.wrappedValue = newValue }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: FeedMetrics.spacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 34, weight: .heavy))
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 22)

                if stories.isEmpty {
                    ContentUnavailableView(emptyMessage, systemImage: "newspaper")
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    ForEach(stories.chunked(into: metrics.gridColumns), id: \.first?.id) { row in
                        CardRow(stories: row, columns: metrics.gridColumns, spacing: FeedMetrics.spacing) { story in
                            HeroCard(story: story, headlineSize: 17)
                        }
                    }
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 1600)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: FeedMetrics.self) { proxy in
            FeedMetrics(width: proxy.size.width - FeedMetrics.horizontalPadding * 2)
        } action: { newMetrics in
            metrics = newMetrics
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Theme.canvas)
    }
}
