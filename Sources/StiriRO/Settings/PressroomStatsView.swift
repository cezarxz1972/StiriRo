import StiriCore
import SwiftUI

/// „Statistici redacții": speed score, category breakdown and top reporters, computed on demand
/// from local SQLite when the sheet opens or the period changes. No timers and no charts library:
/// flat native bar meters only, so it costs nothing while closed.
struct PressroomStatsView: View {
    /// Search an author in the main window (nil when shown where that is not possible).
    var onSearchAuthor: ((String) -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    private let periodState = State<PressroomStats.Period>(initialValue: .last7Days)
    private let statsState = State<PressroomStats?>(initialValue: nil)
    private var stats: PressroomStats? {
        get { statsState.wrappedValue }
        nonmutating set { statsState.wrappedValue = newValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let stats, stats.period == periodState.wrappedValue {
                        speedSection(stats)
                        categorySection(stats)
                        reporterSection(stats)
                        Text("Calculat local din \(stats.articleCount) articole indexate · \(EditorialDate.numeric(stats.computedAt))")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    } else {
                        HStack(spacing: 8) {
                            Spinner(.small)
                            Text("Se calculează statisticile…").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 260)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 600, idealWidth: 700, minHeight: 520, idealHeight: 720)
        .background(Theme.canvas)
        .task(id: periodState.wrappedValue) {
            guard let store = model.store else { return }
            let period = periodState.wrappedValue
            let computed = await PressroomStatsService(store: store).compute(period: period)
            guard !Task.isCancelled else { return }
            stats = computed
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Statistici redacții")
                    .font(.system(size: 22, weight: .heavy))
                    .accessibilityAddTraits(.isHeader)
                Text("Din arhiva locală NewsRo · nimic nu rulează în fundal")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("Perioada", selection: periodState.projectedValue) {
                ForEach(PressroomStats.Period.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button("Gata") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    // MARK: Speed

    private func speedSection(_ stats: PressroomStats) -> some View {
        StatsCard(title: "Scorul de viteză al redacțiilor",
                  subtitle: stats.storiesCompared == 0 ? "Nicio știre preluată de mai multe surse, cu oră verificată, în această perioadă."
                      : "Din \(stats.storiesCompared) subiecte comune cu ora publicării verificată: de câte ori a publicat fiecare redacție prima.") {
            let maxFirsts = max(1, stats.speed.map(\.firsts).max() ?? 1)
            ForEach(Array(stats.speed.enumerated()), id: \.element.id) { rank, score in
                HStack(spacing: 10) {
                    Text("\(rank + 1).")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .trailing)
                    SourceMark(source: score.source, size: 16)
                    Text(score.source.displayName)
                        .font(.callout.weight(.semibold))
                        .frame(width: 130, alignment: .leading)
                        .lineLimit(1)
                    BarMeter(fraction: Double(score.firsts) / Double(maxFirsts), tint: Theme.brand(score.source))
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Primul de \(score.firsts)× · \(Int((score.winRate * 100).rounded()))%")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                        Text(lagText(score))
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 170, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func lagText(_ score: PressroomStats.SpeedScore) -> String {
        guard let median = score.medianMinutesBehind, let average = score.averageMinutesBehind else {
            return "din \(score.stories) subiecte"
        }
        return "în urmă: median \(minutes(median)) · medie \(minutes(average))"
    }

    private func minutes(_ value: Double) -> String {
        value >= 90 ? String(format: "%.1f h", value / 60) : "\(Int(value.rounded())) min"
    }

    // MARK: Categories

    private func categorySection(_ stats: PressroomStats) -> some View {
        StatsCard(title: "Distribuție pe categorii", subtitle: nil) {
            let maxCount = max(1, stats.categories.map(\.count).max() ?? 1)
            let total = max(1, stats.categories.reduce(0) { $0 + $1.count })
            ForEach(stats.categories) { row in
                HStack(spacing: 10) {
                    Label(row.category.displayName, systemImage: row.category.symbolName)
                        .font(.callout)
                        .frame(width: 160, alignment: .leading)
                    BarMeter(fraction: Double(row.count) / Double(maxCount), tint: Theme.accent)
                    Text("\(row.count) · \(Int((Double(row.count) / Double(total) * 100).rounded()))%")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .frame(width: 90, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Reporters

    private func reporterSection(_ stats: PressroomStats) -> some View {
        StatsCard(title: "Top jurnaliști indexați",
                  subtitle: stats.reporters.isEmpty ? "Niciun jurnalist cu semnătură în această perioadă." : "Clic pe un nume pentru toate articolele sale.") {
            let maxCount = max(1, stats.reporters.map(\.count).max() ?? 1)
            ForEach(Array(stats.reporters.enumerated()), id: \.element.id) { rank, reporter in
                HStack(spacing: 10) {
                    Text("\(rank + 1).")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .trailing)
                    Button {
                        searchAuthor(reporter.name)
                    } label: {
                        HStack(spacing: 6) {
                            if let source = reporter.source { SourceMark(source: source, size: 14) }
                            Text(reporter.name).font(.callout.weight(.semibold)).lineLimit(1)
                        }
                        .frame(width: 200, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help("Toate articolele de \(reporter.name)")
                    BarMeter(fraction: Double(reporter.count) / Double(maxCount), tint: Color.secondary)
                    Text(reporter.count == 1 ? "1 articol" : "\(reporter.count) articole")
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .frame(width: 80, alignment: .trailing)
                }
            }
        }
    }

    private func searchAuthor(_ name: String) {
        dismiss()
        if let onSearchAuthor {
            onSearchAuthor(name)
        } else {
            model.editorialSheet = nil
            model.filterByAuthor(name)
        }
    }
}

/// Flat native bar meter: one rounded track and fill, no animation, no offscreen effects.
struct BarMeter: View {
    let fraction: Double
    let tint: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.14))
                Capsule()
                    .fill(tint)
                    .frame(width: max(fraction > 0 ? 4 : 0, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

private struct StatsCard<Content: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cornerRadius))
        .overlay { RoundedRectangle(cornerRadius: Theme.cornerRadius).strokeBorder(Theme.cardBorder, lineWidth: 1) }
    }
}
