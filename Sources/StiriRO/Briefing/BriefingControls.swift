import AppKit
import StiriCore
import SwiftUI

/// Time window, then ◀ date ▶ with the calendar; on two lines when the window is narrow.
struct BriefingDateBar: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Theme.Spacing.medium) {
                BriefingPeriodPicker()
                Spacer(minLength: 0)
                BriefingDayNavigator()
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                BriefingPeriodPicker()
                BriefingDayNavigator()
            }
        }
        .controlSize(.regular)
    }
}

private struct BriefingPeriodPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var briefing = model.briefing
        Picker("Interval", selection: $briefing.period) {
            ForEach(BriefingPeriod.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

private struct BriefingDayNavigator: View {
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let calendarShownState = State<Bool>(initialValue: false)

    var body: some View {
        @Bindable var briefing = model.briefing
        HStack(alignment: .top, spacing: 6) {
            Button("Ziua anterioară", systemImage: "chevron.left") { briefing.step(by: -1) }
                .labelStyle(.iconOnly)
                .help("Ziua anterioară")

            DateField(text: $briefing.inputText, error: briefing.inputError) { briefing.submit() }
                .frame(width: 200)

            Button("Calendar", systemImage: "calendar") { calendarShownState.wrappedValue.toggle() }
                .labelStyle(.iconOnly)
                .help("Alege o zi din calendar")
                .popover(isPresented: calendarShownState.projectedValue, arrowEdge: .bottom) {
                    EditionCalendar(day: briefing.day, onPick: { day in
                        calendarShownState.wrappedValue = false
                        briefing.select(day)
                    }, onYear: { briefing.select($0) })
                    .padding(12)
                }

            YearMenu(day: briefing.day) { briefing.select(year: $0) }

            Button("Ziua următoare", systemImage: "chevron.right") { briefing.step(by: 1) }
                .labelStyle(.iconOnly)
                .disabled(briefing.isToday)
                .help("Ziua următoare")

            if !briefing.isToday {
                Button("Azi") { briefing.select(briefing.today) }
                if briefing.day != briefing.today.adding(days: -1) {
                    Button("Ieri") { briefing.select(briefing.today.adding(days: -1)) }
                }
            }
        }
        .buttonStyle(.bordered)
    }
}

/// „Toate", then one chip per outlet with its logo and number of articles. Click picks one
/// outlet, ⌘Click adds or removes one.
struct BriefingSourceStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let briefing = model.briefing
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                Button {
                    briefing.selectAllSources()
                } label: {
                    Text("Toate")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(height: BriefingSourceChip.height)
                        .foregroundStyle(briefing.selection.isAll ? Color.white : Color.primary)
                        .pillSurface(isOn: briefing.selection.isAll)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help("Toate sursele")
                .accessibilityAddTraits(briefing.selection.isAll ? .isSelected : [])

                ForEach(model.briefingSources) { source in
                    BriefingSourceChip(source: source)
                    if source == .protv, briefing.selection.isPicked(.protv) {
                        SubsiteMenu(selection: briefing.selection.subsites, counts: briefing.subsiteCounts) { briefing.setSubsites($0) }
                    }
                }

                if !briefing.selection.isAll {
                    Button("Resetează la toate", systemImage: "arrow.counterclockwise") { briefing.selectAllSources() }
                        .buttonStyle(.link)
                        .font(.callout)
                        .padding(.leading, 6)
                }
            }
            .padding(.vertical, 1)
        }
        .scrollIndicators(.never)
        // Chips scroll to the edge of the page instead of being cut at the text margin.
        .contentMargins(.horizontal, FeedMetrics.horizontalPadding, for: .scrollContent)
        .padding(.horizontal, CGFloat(-FeedMetrics.horizontalPadding))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Surse")
    }
}

private struct BriefingSourceChip: View {
    let source: NewsSource
    @Environment(AppModel.self) private var model

    static let height: CGFloat = 28

    var body: some View {
        let briefing = model.briefing
        let isPicked = briefing.selection.isPicked(source)
        Button {
            if NSEvent.modifierFlags.contains(.command) {
                briefing.toggle(source)
            } else {
                briefing.click(source)
            }
        } label: {
            HStack(spacing: 6) {
                SourceMark(source: source, size: 16)
                Text(source.displayName).lineLimit(1)
                badge(isPicked: isPicked)
            }
            .font(.callout.weight(isPicked ? .semibold : .regular))
            .padding(.leading, 8)
            .padding(.trailing, 11)
            .frame(height: Self.height)
            .foregroundStyle(isPicked ? Color.white : Color.primary)
            .pillSurface(isOn: isPicked)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(help)
        .contextMenu {
            Button("Doar această sursă", systemImage: "scope") { briefing.selectOnly(source) }
            Button(isPicked ? "Scoate din selecție" : "Adaugă la selecție",
                   systemImage: isPicked ? "minus.circle" : "plus.circle") { briefing.toggle(source) }
            Divider()
            Button("Toate sursele", systemImage: "square.grid.2x2") { briefing.selectAllSources() }
        }
        .accessibilityAddTraits(isPicked ? [.isSelected, .isToggle] : .isToggle)
    }

    @ViewBuilder
    private func badge(isPicked: Bool) -> some View {
        let briefing = model.briefing
        let secondary = isPicked ? Color.white.opacity(0.85) : Color.secondary
        switch briefing.statuses[source] {
        case .loading:
            Spinner(.mini)
        case .failed, .partial:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(isPicked ? Color.white : Color.orange)
        case .unavailable:
            Image(systemName: "info.circle").font(.caption).foregroundStyle(secondary)
        case .found, .empty, nil:
            // An outlet not asked for this past day has no number, rather than a misleading 0.
            if briefing.isToday || briefing.statuses[source] != nil {
                Text("\(briefing.briefing.articleCounts[source] ?? 0)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(secondary)
            }
        }
    }

    private var help: String {
        let name = source.displayName
        let state = switch model.briefing.statuses[source] {
        case .loading: "\(name): se încarcă arhiva"
        case .partial(let count): "\(name): doar \(count) știri încărcate, timpul a expirat"
        case .failed: "\(name): arhiva nu a răspuns"
        case .unavailable(let reason): "\(name): \(reason)"
        case .found, .empty, nil: name
        }
        return state + "\nClic: doar această sursă. ⌘Clic: adaugă sau scoate."
    }
}

/// Quiet line under the chips while archives load, or when some did not answer.
struct BriefingArchiveNotice: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let briefing = model.briefing
        let failed = briefing.failedSources
        if !failed.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text("Fără răspuns complet: \(failed.map(\.displayName).joined(separator: ", "))")
                    .foregroundStyle(.secondary)
                Button("Reîncearcă") { briefing.retryFailed() }
                    .buttonStyle(.link)
                    .fontWeight(.semibold)
            }
            .font(.callout)
        } else if let line = briefing.progressLine {
            ArchiveProgressStrip(line: line, onStop: briefing.stopReading)
        } else if briefing.isLoadingArchives, !briefing.briefing.isEmpty {
            HStack(spacing: 8) {
                Spinner(.mini)
                Text("Se completează din arhivele surselor…").foregroundStyle(.secondary)
            }
            .font(.callout)
        }
    }
}

/// „Fără clickbait", copy and export.
struct BriefingActionBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.Spacing.small) {
                clickbaitToggle($model.quickFilters.hideClickbait)
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                clickbaitToggle($model.quickFilters.hideClickbait)
                HStack(spacing: Theme.Spacing.small) { actions }
            }
        }
        .controlSize(.regular)
    }

    private func clickbaitToggle(_ isOn: Binding<Bool>) -> some View {
        QuickToggleChip(title: "Fără clickbait", symbol: "hand.raised", isOn: isOn,
                        help: "Ascunde titlurile senzaționaliste, și în Latest și Astăzi; setarea se păstrează")
    }

    @ViewBuilder
    private var actions: some View {
        let isEmpty = model.briefing.briefing.isEmpty
        Button("Copiază briefing (MD)", systemImage: "doc.on.doc") { model.copyBriefing() }
            .disabled(isEmpty)
            .help("Copiază briefingul afișat ca Markdown")
        Button("Exportă Markdown (.md)", systemImage: "square.and.arrow.down") { model.exportBriefing() }
            .disabled(isEmpty)
            .help("Salvează briefingul afișat ca fișier .md")
    }
}
