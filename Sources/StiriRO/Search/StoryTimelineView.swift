import StiriCore
import SwiftUI

/// What a timeline is built from.
enum TimelineSource: Hashable {
    /// The core topic of an open article ("Evoluția subiectului").
    case article(Article)
    /// A typed search with its filters ("Cronologie" in the results).
    case search(SearchQuery)
}

/// Multi-day vertical timeline from the local SQLite FTS5 index: one block per Bucharest day,
/// with each story's outlets, exact HH:mm, journalist, headline and summary. One bounded query
/// (200 matches) when shown, nothing afterwards; the order toggle reuses the same results.
struct StoryTimelineView: View {
    let source: TimelineSource
    /// Embedded in Search (no own scroll view / header).
    var embedded = false

    @Environment(AppModel.self) private var model
    private let timelineState = State<StoryTimeline?>(initialValue: nil)
    private var timeline: StoryTimeline? {
        get { timelineState.wrappedValue }
        nonmutating set { timelineState.wrappedValue = newValue }
    }
    private let orderState = State<StoryTimeline.Order>(initialValue: .newestFirst)

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                ScrollView { content.padding(24) }
            }
        }
        .task(id: question) { await load() }
        .onChange(of: orderState.wrappedValue) { _, order in
            if let timeline { self.timeline = StoryTimelineBuilder.reordered(timeline, to: order) }
        }
    }

    /// What the database is asked. A search with more stories than fit starts at its oldest or
    /// newest one, so its order is part of the question.
    private var question: [AnyHashable] {
        if case .search = source { return [source, orderState.wrappedValue] }
        return [source]
    }

    private var content: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            controls
            if let timeline {
                if timeline.days.isEmpty {
                    ContentUnavailableView("Niciun articol în arhiva locală", systemImage: "calendar.day.timeline.left",
                                           description: Text("Subiectul nu apare încă în alte zile salvate local."))
                        .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    ForEach(timeline.days) { day in
                        TimelineDaySection(day: day, isLast: day.id == timeline.days.last?.id)
                    }
                    if timeline.isTruncated {
                        Text(truncationNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Spinner(.small)
                    Text("Se construiește cronologia…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if !embedded {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Evoluția subiectului")
                        .font(.system(size: 26, weight: .heavy))
                        .accessibilityAddTraits(.isHeader)
                    if case .article(let article) = source {
                        Text(article.title)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
            if let timeline, !timeline.days.isEmpty {
                Text(timeline.summary)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Ordine", selection: orderState.projectedValue) {
                ForEach(StoryTimeline.Order.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    private var truncationNote: String {
        let count = RomanianCount.format(StoryTimelineBuilder.defaultLimit, one: "articol", many: "articole")
        guard case .search = source else { return "Se afișează cele \(count) cele mai apropiate în timp de acesta." }
        return "Se afișează cele mai \(orderState.wrappedValue == .oldestFirst ? "vechi" : "recente") \(count)."
    }

    private func load() async {
        guard let store = model.store else {
            timeline = StoryTimeline(query: "", days: [], order: orderState.wrappedValue)
            return
        }
        // Typing in the search field: wait for a pause before querying.
        if embedded {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }
        let order = orderState.wrappedValue
        let built: StoryTimeline
        switch source {
        case .article(let article): built = await store.timeline(for: article, order: order)
        case .search(let query): built = await store.timeline(search: query, order: order)
        }
        guard !Task.isCancelled else { return }
        timeline = built
    }
}

/// One day: date rail on the left, the day's stories on the right.
private struct TimelineDaySection: View {
    let day: StoryTimeline.Day
    let isLast: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 6) {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 10, height: 10)
                    .padding(.top, 6)
                if !isLast {
                    Rectangle()
                        .fill(Theme.cardBorder)
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(width: 12)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(EditorialDate.longDay(day.day))
                        .font(.headline)
                    Text(RomanianCount.format(day.articleCount, one: "articol", many: "articole"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(day.clusters) { cluster in
                    TimelineClusterCard(cluster: cluster)
                }
            }
            .padding(.bottom, 10)
        }
    }
}

private struct TimelineClusterCard: View {
    let cluster: StoryTimeline.Cluster
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(cluster.articles) { article in
                HStack(alignment: .top, spacing: 10) {
                    // Some archives only know the day: an estimate is never printed as a time.
                    Text(article.effectiveDatePrecision > .day ? EditorialDate.clock(article.publishedAt) : "–")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(article.id == cluster.lead.id ? Theme.accent : Color.secondary)
                        .frame(width: 44, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            SourceMark(source: article.source, size: 14)
                            Text(article.outletLabel).font(.caption.weight(.semibold))
                            if let author = model.author(for: article), !AuthorNormalizer.isDesk(author) {
                                Text("·").font(.caption).foregroundStyle(.secondary)
                                AuthorLink(name: author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if article.id == cluster.lead.id, cluster.sources.count > 1 {
                                Text("PRIMUL")
                                    .font(.system(size: 9, weight: .bold))
                                    .tracking(0.4)
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Theme.accent.opacity(0.12), in: .capsule)
                            }
                            if model.hasVideo(article) { VideoTag(duration: article.videoDuration) }
                        }
                        Button {
                            model.editorialSheet = nil
                            model.open(article)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(article.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                let summary = HeadlineCleaner.collapse(article.summary)
                                if !summary.isEmpty, article.id == cluster.lead.id {
                                    Text(summary)
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Deschide articolul")
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }
}
