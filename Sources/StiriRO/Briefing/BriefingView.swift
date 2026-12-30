import AppKit
import StiriCore
import SwiftUI

/// "Briefing": the key stories of any day by domain, from all outlets or the chosen ones, built
/// locally (`DailyBriefingBuilder`). Scannable in a minute; one click opens the reader.
struct BriefingView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let briefing = model.briefing.briefing
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                BriefingHeader(briefing: briefing)
                if briefing.isEmpty {
                    BriefingEmptyState()
                } else {
                    ForEach(briefing.sections) { section in
                        BriefingSectionView(section: section, showsSources: briefing.scope.sources.count > 1)
                    }
                    Text("Generat local, fără servicii externe")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 860)
            .frame(maxWidth: .infinity)
        }
        .softTopEdge()
        .background(Theme.canvas)
    }
}

/// Day, window, outlets and count of the briefing shown, then the controls.
private struct BriefingHeader: View {
    let briefing: DailyBriefing

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.medium) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Briefing")
                    .displayFont(size: 34, weight: .heavy)
                Text(briefing.dateTitle())
                    .displayFont(size: 22, weight: .semibold)
                    .foregroundStyle(.secondary)
                Text(briefing.subtitle)
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(Theme.accent)
                    .padding(.top, 2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            BriefingDateBar()
            BriefingSourceStrip()
            BriefingArchiveNotice()
            BriefingActionBar()
        }
        .padding(.top, 22)
    }
}

/// Still loading, or nothing in this window: offers the two ways to widen it.
private struct BriefingEmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let briefing = model.briefing
        if briefing.isWorking || (briefing.isToday && model.isRefreshing) {
            VStack(spacing: 14) {
                Spinner(.large)
                Text(briefing.isToday ? "Se pregătește briefingul…" : "Se caută în arhivele surselor…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        } else {
            ContentUnavailableView {
                Label("Nicio știre în acest interval", systemImage: "list.bullet.rectangle.portrait")
            } description: {
                Text(briefing.briefing.subtitle)
            } actions: {
                if briefing.period != .allDay {
                    Button("Comută pe Toată ziua") { briefing.period = .allDay }
                }
                if !briefing.selection.subsites.isEmpty {
                    Button("Tot site-ul Știrile ProTV") { briefing.setSubsites([]) }
                }
                if !briefing.selection.isAll {
                    Button("Arată toate sursele") { briefing.selectAllSources() }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        }
    }
}

/// One domain: symbol + title, then the ranked lines in a single card.
struct BriefingSectionView: View {
    let section: BriefingSection
    /// False for a single outlet: its logo on every line would say nothing.
    let showsSources: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(section.domain.title, systemImage: section.domain.symbolName)
                .font(.title2.weight(.bold))
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(section.items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { Divider().padding(.leading, 16) }
                    BriefingRow(item: item, showsSources: showsSources)
                }
            }
            .cardSurface()
        }
    }
}

/// Headline, one-to-two-sentence summary, outlet logos, coverage count, exact time and journalist.
struct BriefingRow: View {
    let item: BriefingItem
    let showsSources: Bool
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let isHoveredState = State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { isHoveredState.wrappedValue }
        nonmutating set { isHoveredState.wrappedValue = newValue }
    }

    var body: some View {
        Button {
            // ⌘Click: a new reader tab, as on every card.
            if NSEvent.modifierFlags.contains(.command) {
                model.openInNewTab(item.article)
            } else {
                model.open(item.article)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(headline)
                    .displayFont(size: 16, weight: .semibold)
                    .readHeadline(model.isRead(item.article))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !item.summary.isEmpty {
                    Text(item.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                HStack(spacing: 6) {
                    if showsSources { coverage }
                    SubsiteTag(article: item.article)
                    if let clock = item.clock {
                        Text(clock)
                            .monospacedDigit()
                            .help(RomanianDate.full(item.publishedAt))
                    }
                    if let author = model.author(for: item.article) {
                        if item.clock != nil { Text("·") }
                        Text(author).lineLimit(1)
                    }
                    if model.hasVideo(item.article) {
                        Image(systemName: "play.rectangle.fill")
                            .accessibilityLabel("Video")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isHovered ? Color.primary.opacity(0.04) : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHoverAtRest { isHovered = $0 }
        .contextMenu { StoryMenuItems(article: item.article) }
        .accessibilityHint("Deschide articolul în cititor")
        .onAppear { model.lineAppeared(item.article) }
        .onDisappear { model.briefing.lineDisappeared(item.article) }
    }

    /// Until its page is read, the words of its address with their hyphens.
    private var headline: String {
        guard item.article.needsTitleHydration else { return item.headline }
        return HeadlineCleaner.clean(model.current(item.article).readableTitle)
    }

    @ViewBuilder
    private var coverage: some View {
        HStack(spacing: -3) {
            ForEach(item.sources) { source in
                SourceMark(source: source, size: 16)
                    .overlay { RoundedRectangle(cornerRadius: 4).stroke(Theme.card, lineWidth: 1.5) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.sources.map(\.displayName).formatted())
        if item.sourceCount > 1 {
            Text("\(item.sourceCount) surse")
                .fontWeight(.semibold)
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Theme.accent.opacity(0.12), in: .capsule)
        }
    }
}
