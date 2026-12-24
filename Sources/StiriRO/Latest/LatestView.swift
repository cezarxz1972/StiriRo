import StiriCore
import SwiftUI

/// Pure chronological wire: every outlet's newest items sorted to the second, no ranking.
struct LatestView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let items = model.visibleWire
        // Ages tick only while this list is on screen (no reader pushed over it) and the app is active.
        let clocksRunning = model.clocksRunning && model.isFeedOnScreen
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                header(autoRefresh: $model.latestAutoRefresh)
                sourcePills
                QuickFilterBar()
                    .padding(.bottom, 6)

                if items.isEmpty {
                    if model.quickFilters.isActive && !model.wire.isEmpty {
                        FilteredOutState()
                    } else if model.isRefreshingWire {
                        HStack(spacing: 8) {
                            Spinner(.small)
                            Text("Se încarcă ultimele știri…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        let source = model.latestSourceFilter
                        EmptyState(title: source.map { "Nicio știre recentă de la \($0.displayName)" } ?? "Nicio știre deocamdată", symbol: "bolt.horizontal",
                                   message: "Cele mai noi știri apar aici imediat ce redacțiile le publică.",
                                   actionTitle: source == nil ? "Actualizează acum" : "Arată toate sursele") {
                            if source == nil { Task { await model.forceRefresh() } } else { model.latestSourceFilter = nil }
                        }
                    }
                } else {
                    // Each row's age ticks in its own tiny leaf view (`LiveAgeLabel`), so the list
                    // itself is never diffed or redrawn by the clock.
                    ForEach(items) { item in
                        ArticleRow(article: item.article, isNew: item.isNew) {
                            WireDates(item: item, isRunning: clocksRunning)
                        }
                        .id(item.article.id)
                        .onAppear { model.checkEdits([item.article]) }
                    }
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .softTopEdge()
        .background(Theme.canvas)
        // ↑ / ↓ or J / K select a row, Space previews it (never while typing).
        .quickLook(items.map(\.article))
        .fetchesImagesAhead(items.map(\.article))
    }

    private func header(autoRefresh: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label {
                    Text("Latest")
                        .font(.system(size: 34, weight: .heavy))
                } icon: {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(Theme.accent)
                }
                .accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle("Actualizare la 60 s", isOn: autoRefresh)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Doar cât timp Latest este deschis, NewsRo este în față")
            }
            HStack(spacing: 10) {
                Button {
                    Task { await model.forceRefresh() }
                } label: {
                    Label("Actualizează acum", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: model.isRefreshingWire && model.allowsContinuousAnimation)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(model.isRefreshingWire)

                if model.isRefreshingWire {
                    ProgressView(value: Double(model.wireCompleted.count), total: Double(model.allSources.count))
                        .frame(width: 80)
                    Text("\(model.wireCompleted.count)/\(model.allSources.count) surse")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else if let refreshed = model.wireRefreshedAt {
                    Text("Actualizat la \(RomanianDate.clock(refreshed))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let pill = model.refreshPill {
                    RefreshPill(text: pill)
                }
                Spacer()
            }
            if !model.wireFailed.isEmpty, !model.isRefreshingWire {
                Text("Nu au răspuns la timp: \(model.wireFailed.map(\.displayName).sorted().formatted())")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 22)
    }

    private var sourcePills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                FilterChip(title: "Toate", isOn: model.latestSourceFilter == nil) { model.latestSourceFilter = nil }
                ForEach(model.allSources) { source in
                    FilterChip(title: source.displayName, source: source, isOn: model.latestSourceFilter == source) {
                        model.latestSourceFilter = source
                    }
                }
            }
        }
        .padding(.bottom, 6)
    }
}

/// When a Latest story was published and, if it was revised since, when: "Publicat 13:07 · acum o
/// oră · Actualizat 14:09". The list is ordered by publication, so an edit never moves an old
/// story to the top.
struct WireDates: View {
    let item: WireItem
    let isRunning: Bool

    @Environment(AppModel.self) private var model

    var body: some View {
        if item.hasTime {
            if let edited = item.article.lastRevisedAt {
                HStack(spacing: 4) {
                    Text("Publicat")
                    LiveAgeLabel(timestamp: item.timestamp, isRunning: isRunning)
                }
                .lineLimit(1)
                .layoutPriority(1)
                Text("·")
                Text("Actualizat \(RomanianDate.stamp(edited))")
                    .fontWeight(.semibold)
                    .foregroundStyle(UpdateTint.foreground)
                    .monospacedDigit()
                    .lineLimit(1)
                    .layoutPriority(1)
                    .help("Publicat: \(RomanianDate.full(item.timestamp))\nActualizat: \(RomanianDate.full(edited))")
            } else {
                LiveAgeLabel(timestamp: item.timestamp, isRunning: isRunning)
            }
        } else {
            Text(RomanianDate.exact(model.publishedDate(for: item.article)) ?? (model.isVerifyingDate(item.article) ? RomanianDate.verifying : "Ora publicării nu este afișată de sursă"))
        }
    }
}

/// "01:44:42 · acum 24 sec". Ticks every second only while the item is under a minute old,
/// then every 15 s up to an hour, then every minute; stops entirely (static text) while the
/// window is hidden, minimized, occluded or unfocused.
struct LiveAgeLabel: View {
    let timestamp: Date
    let isRunning: Bool

    var body: some View {
        Group {
            if isRunning {
                TimelineView(AgeTickSchedule(timestamp: timestamp)) { context in
                    label(now: context.date)
                }
            } else {
                label(now: .now)
            }
        }
        .help(RomanianDate.full(timestamp))
    }

    private func label(now: Date) -> some View {
        Text("\(RomanianDate.wireTime(timestamp, now: now)) · \(RomanianDate.live(timestamp, now: now))")
            .monospacedDigit()
    }
}

/// Ticks aligned to when the label text can actually change.
struct AgeTickSchedule: TimelineSchedule {
    let timestamp: Date

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> UnfoldFirstSequence<Date> {
        let lowFrequency = mode == .lowFrequency
        return sequence(first: startDate) { previous in
            let age = previous.timeIntervalSince(timestamp)
            let step: TimeInterval
            if lowFrequency { step = 60 } else if age < 60 { step = 1 } else if age < 3600 { step = 15 } else { step = 60 }
            return previous.addingTimeInterval(step)
        }
    }
}

/// Brief capsule confirming a manual refresh ("+4 știri noi" / "Ești la zi · 01:45:12").
struct RefreshPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .glassSurface(in: .capsule)
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }
}
