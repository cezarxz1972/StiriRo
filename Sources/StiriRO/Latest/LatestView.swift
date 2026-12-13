import StiriCore
import SwiftUI

/// Pure chronological wire: every outlet's newest items sorted to the second, no ranking.
struct LatestView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let items = model.visibleWire
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                header(autoRefresh: $model.latestAutoRefresh)
                sourcePills

                if items.isEmpty {
                    if model.isRefreshingWire {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Se încarcă ultimele știri…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        ContentUnavailableView("Nicio știre deocamdată", systemImage: "bolt.horizontal",
                                               description: Text("Apasă „Actualizează acum”."))
                            .frame(maxWidth: .infinity, minHeight: 260)
                    }
                } else {
                    // One clock for the whole list: relative ages tick every second.
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        LazyVStack(spacing: 8) {
                            ForEach(items) { item in
                                ArticleRow(article: item.article, isNew: item.isNew) {
                                    Text("\(RomanianDate.clock(item.timestamp)) · \(RomanianDate.live(item.timestamp, now: context.date))")
                                        .monospacedDigit()
                                        .help(RomanianDate.full(item.timestamp))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(Theme.canvas)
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
                Toggle("Auto-refresh 60s", isOn: autoRefresh)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("Doar cât timp Latest este deschis, fereastra e vizibilă și Low Power Mode e oprit")
            }
            HStack(spacing: 10) {
                Button {
                    Task { await model.forceRefresh() }
                } label: {
                    Label("Actualizează acum", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: model.isRefreshingWire)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(model.isRefreshingWire)

                if model.isRefreshingWire {
                    ProgressView(value: Double(model.wireCompleted.count), total: Double(NewsSource.allCases.count))
                        .frame(width: 80)
                    Text("\(model.wireCompleted.count)/\(NewsSource.allCases.count) surse")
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
                ForEach(NewsSource.allCases) { source in
                    FilterChip(title: source.displayName, source: source, isOn: model.latestSourceFilter == source) {
                        model.latestSourceFilter = source
                    }
                }
            }
        }
        .padding(.bottom, 6)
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
            .glassEffect(.regular, in: .capsule)
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
    }
}
