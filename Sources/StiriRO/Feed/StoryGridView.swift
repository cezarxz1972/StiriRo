import StiriCore
import SwiftUI

/// Generic grid page used for "Cele mai importante", sources, categories, library and search.
struct StoryGridView: View {
    let title: String
    var subtitle: String?
    /// Set on an outlet's own page.
    var source: NewsSource?
    let stories: [RankedStory]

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

                if let source, model.sourceStatus[source]?.needsBrowserCheck == true {
                    SiteCheckNotice(source: source)
                }

                if stories.isEmpty {
                    if model.isRefreshing {
                        FeedPlaceholder(isLoading: true)
                    } else {
                        EmptyState(title: "Nicio știre recentă", symbol: "newspaper",
                                   message: "Nu a apărut nimic la „\(title)” în ultimele 36 de ore sau sursa nu a răspuns.",
                                   actionTitle: "Reîncearcă") { Task { await model.forceRefresh() } }
                    }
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
        .softTopEdge()
        .background(Theme.canvas)
        .fetchesImagesAhead(stories.map(\.lead))
    }
}
