import StiriCore
import SwiftUI

/// The "Astăzi" editorial page: masthead, 3-up hero row, 2-up split row, then sections.
struct TodayView: View {
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let metricsState = State<FeedMetrics>(initialValue: FeedMetrics(width: 1100))
    private var metrics: FeedMetrics {
        get { metricsState.wrappedValue }
        nonmutating set { metricsState.wrappedValue = newValue }
    }

    var body: some View {
        let layout = model.today
        ScrollView {
            LazyVStack(alignment: .leading, spacing: FeedMetrics.spacing) {
                Masthead(isRefreshing: model.isRefreshing)
                // Local analysis of the stories already on screen (no network, no animation).
                BreakingBanner()
                TopicsBar()
                SourceStatusBanner()
                QuickFilterBar()

                if let topic = model.selectedTopic {
                    TopicResults(topic: topic, metrics: metrics)
                } else if layout.isEmpty {
                    if model.quickFilters.isActive && !model.stories.isEmpty {
                        ContentUnavailableView("Nicio știre pentru filtrele alese", systemImage: "line.3.horizontal.decrease.circle",
                                               description: Text("Dezactivează un filtru rapid pentru a vedea mai multe știri."))
                            .frame(maxWidth: .infinity, minHeight: 260)
                    } else {
                        FeedPlaceholder(isLoading: model.isRefreshing)
                    }
                } else {
                    EditorialSections(layout: layout, metrics: metrics)
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.top, 8)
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
        .refreshable { await model.forceRefresh() }
    }
}

/// The editorial grid shared by Astăzi and "Ediție pe dată": 3-up hero row, 2-up split row,
/// multi-source coverage, the latest hours and the category sections.
struct EditorialSections: View {
    let layout: TodayLayout
    let metrics: FeedMetrics
    var latestTitle = "Ultimele ore"

    var body: some View {
        SectionHeader(title: "Cele mai importante")
        ForEach(layout.hero.chunked(into: metrics.heroColumns), id: \.first?.id) { row in
            CardRow(stories: row, columns: metrics.heroColumns, spacing: FeedMetrics.spacing) { story in
                HeroCard(story: story)
            }
        }
        ForEach(layout.split.chunked(into: metrics.splitColumns), id: \.first?.id) { row in
            CardRow(stories: row, columns: metrics.splitColumns, spacing: FeedMetrics.spacing) { story in
                SplitCard(story: story)
            }
        }

        if !layout.multiSource.isEmpty {
            SectionHeader(title: "Acoperit de mai multe surse", subtitle: "Aceeași știre, mai multe redacții")
            ForEach(layout.multiSource.chunked(into: metrics.heroColumns), id: \.first?.id) { row in
                CardRow(stories: row, columns: metrics.heroColumns, spacing: FeedMetrics.spacing) { story in
                    HeroCard(story: story, headlineSize: 17)
                }
            }
        }

        if !layout.latest.isEmpty {
            SectionHeader(title: latestTitle)
            ForEach(layout.latest.chunked(into: metrics.compactColumns), id: \.first?.id) { row in
                CardRow(stories: row, columns: metrics.compactColumns, spacing: FeedMetrics.spacing) { story in
                    CompactCard(story: story)
                }
            }
        }

        ForEach(layout.categories) { section in
            SectionHeader(title: section.category.displayName)
            ForEach(section.stories.chunked(into: metrics.gridColumns), id: \.first?.id) { row in
                CardRow(stories: row, columns: metrics.gridColumns, spacing: FeedMetrics.spacing) { story in
                    HeroCard(story: story, headlineSize: 16)
                }
            }
        }
    }
}
