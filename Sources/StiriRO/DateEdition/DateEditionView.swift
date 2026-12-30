import AppKit
import StiriCore
import SwiftUI

/// "Ediție pe dată": the Astăzi page for any chosen day. Same masthead (with that day's date),
/// quick filters, "Cele mai importante" grid, coverage badges, logos, thumbnails and bylines.
/// Opening a card pushes the Reader; Back returns to the same edition and scroll position (the
/// edition lives in `AppModel`, so nothing is fetched again).
struct DateEditionView: View {
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let metricsState = State<FeedMetrics>(initialValue: FeedMetrics(width: 1100))
    private var metrics: FeedMetrics {
        get { metricsState.wrappedValue }
        nonmutating set { metricsState.wrappedValue = newValue }
    }

    var body: some View {
        let edition = model.dateEdition
        let layout = model.dateEditionLayout
        ScrollView {
            LazyVStack(alignment: .leading, spacing: FeedMetrics.spacing) {
                if let day = edition.day {
                    Masthead(isRefreshing: edition.isLoading, dateText: day.title, activityText: "Se încarcă arhivele surselor…")
                    DateEditionBar()
                    EditionCoverageStrip()
                    if let line = edition.progressLine {
                        ArchiveProgressStrip(line: line, onStop: edition.stopReading)
                    }
                    QuickFilterBar()
                    content(edition, layout: layout)
                        // Exact date and time on every card ("13 Dec 2026 · 21:37"), never an age.
                        .environment(\.exactCardDates, true)
                } else {
                    Masthead(isRefreshing: false, dateText: "pe dată")
                    DatePromptCard()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 24)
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
        .softTopEdge()
        .background(Theme.canvas)
        .pressReviewSelection(model.articleSelection, articles: layout.shownLeads)
        .fetchesImagesAhead(layout.shownLeads)
        .onAppear { edition.pageShown(true) }
        .onDisappear { edition.pageShown(false) }
        .onChange(of: edition.day) { model.articleSelection.end() }
    }

    @ViewBuilder
    private func content(_ edition: DateEditionModel, layout: TodayLayout) -> some View {
        if layout.isEmpty {
            if edition.isLoading || edition.isRanking {
                FeedPlaceholder(isLoading: true)
            } else if let parts = ProTVEcosystemRegistry.title(of: edition.subsites), edition.shownStories.isEmpty, !edition.stories.isEmpty {
                EmptyState(title: "Nicio știre din \(parts)", symbol: "square.grid.2x2",
                           message: "În această zi, Știrile ProTV a publicat doar în alte secțiuni.", actionTitle: "Arată toate știrile zilei") {
                    edition.setSubsites([])
                }
            } else if model.quickFilters.isActive && !edition.stories.isEmpty {
                FilteredOutState()
            } else {
                EmptyState(title: "Nicio știre găsită pentru această zi", symbol: "calendar.badge.exclamationmark",
                           message: "Arhivele publice ale surselor nu au răspuns sau nu acoperă această dată.", actionTitle: "Ziua anterioară") {
                    edition.step(by: -1)
                }
            }
        } else {
            EditorialSections(layout: layout, metrics: metrics, latestTitle: "Ultimele ore ale zilei")
        }
    }
}

/// Date pill (type a date + Enter), calendar popover and previous / next day.
struct DateEditionBar: View {
    @Environment(AppModel.self) private var model
    private let calendarShownState = State<Bool>(initialValue: false)
    private var calendarShown: Bool {
        get { calendarShownState.wrappedValue }
        nonmutating set { calendarShownState.wrappedValue = newValue }
    }

    var body: some View {
        @Bindable var edition = model.dateEdition
        HStack(spacing: 8) {
            // The same bar as in Briefing: words where they say something, so nothing is cut in a narrow window.
            Button("Ziua anterioară", systemImage: "chevron.left") { edition.step(by: -1) }
                .labelStyle(.iconOnly)
                .help("Ziua anterioară")

            DateField(text: $edition.inputText, error: edition.inputError) { edition.submit() }
                .frame(minWidth: 170, maxWidth: 240)

            Button("Calendar", systemImage: "calendar") { calendarShown.toggle() }
                .labelStyle(.iconOnly)
                .help("Alege o zi din calendar")
                .popover(isPresented: calendarShownState.projectedValue, arrowEdge: .bottom) {
                    EditionCalendar(day: edition.day ?? edition.today, onPick: { day in
                        calendarShown = false
                        edition.select(day)
                    }, onYear: { edition.select($0) })
                    .padding(12)
                }

            YearMenu(day: edition.day ?? edition.today) { edition.select(year: $0) }

            Button("Ziua următoare", systemImage: "chevron.right") { edition.step(by: 1) }
                .labelStyle(.iconOnly)
                .disabled(!edition.canGoForward)
                .help("Ziua următoare")

            Spacer(minLength: 0)

            ExportMenu(isEmpty: model.dateEditionLayout.isEmpty, help: "Exportă toată ediția zilei: CSV (Excel), HTML / PDF sau Markdown") { format in
                guard let day = edition.day else { return }
                model.exportPressReview(format, articles: model.dateEditionLayout.shownLeads, title: "Ediția din \(day.title)",
                                        name: "NewsRO-Editia-\(day.iso)")
            }
            SelectToggleButton()
                .disabled(model.dateEditionLayout.isEmpty)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }
}

/// Capsule text field: "15 februarie 2023", "15.02.2023", "ieri"… and Enter.
struct DateField: View {
    let text: Binding<String>
    var error: String?
    var focusOnAppear = false
    let onSubmit: () -> Void
    private let focus = FocusState<Bool>()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "calendar").foregroundStyle(.secondary)
                TextField("Scrie o dată: 15 februarie 2023", text: text)
                    .textFieldStyle(.plain)
                    .focused(focus.projectedValue)
                    .onSubmit(onSubmit)
                    .accessibilityLabel("Data ediției")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.card, in: .capsule)
            .overlay { Capsule().strokeBorder(error == nil ? Theme.cardBorder : Color.orange, lineWidth: 1) }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            if focusOnAppear { focus.wrappedValue = true }
        }
        .onChange(of: focus.wrappedValue) { _, isFocused in
            guard isFocused, !text.wrappedValue.isEmpty else { return }
            // The day shown is there to be replaced: typing starts a new date, as after a Tab.
            // The click that gave the focus places its cursor first.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
            }
        }
    }
}

/// Native graphical date picker in Bucharest time, limited to today, with a direct way to any year:
/// month by month, 2012 is a hundred and seventy clicks away.
struct EditionCalendar: View {
    let day: CalendarDay
    let onPick: (CalendarDay) -> Void
    /// Another year was chosen, for the same day; by default as if that day had been clicked.
    var onYear: ((CalendarDay) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            YearMenu(day: day) { year in
                guard let target = day.inYear(year) else { return }
                (onYear ?? onPick)(min(target, CalendarDay(containing: .now)))
            }
            picker
        }
    }

    private var picker: some View {
        DatePicker(
            "Data ediției",
            selection: Binding(
                // Noon: never shifts a day across a time-zone boundary.
                get: { day.start.addingTimeInterval(12 * 3600) },
                set: { onPick(CalendarDay(containing: $0)) }
            ),
            in: ...Date.now,
            displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .labelsHidden()
        .environment(\.locale, RomanianDate.locale)
        .environment(\.timeZone, CalendarDay.timeZone)
        .frame(minWidth: 260)
    }
}

/// First visit: a welcoming card that asks for the day straight away.
struct DatePromptCard: View {
    @Environment(AppModel.self) private var model
    private let shownDayState = State<CalendarDay>(initialValue: CalendarDay(containing: .now))

    var body: some View {
        @Bindable var edition = model.dateEdition
        let today = edition.today
        VStack(spacing: 16) {
            Image(systemName: "calendar")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(Theme.accent.gradient, in: .rect(cornerRadius: Theme.panelRadius, style: .continuous))
            VStack(spacing: 4) {
                Text("Ce zi vrei să citești?")
                    .displayFont(size: 24, weight: .bold)
                Text("Știrile oricărei zile, de la toate sursele tale, așezate exact ca în Astăzi.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            DateField(text: $edition.inputText, error: edition.inputError, focusOnAppear: true) { edition.submit() }
                .frame(maxWidth: 340)
            HStack(spacing: 8) {
                ShortcutChip(title: "Ieri") { edition.select(today.adding(days: -1)) }
                ShortcutChip(title: "Acum o săptămână") { edition.select(today.adding(days: -7)) }
                ShortcutChip(title: "Acum un an") { edition.select(today.inYear(today.year - 1) ?? today) }
                ShortcutChip(title: "Acum 10 ani") { edition.select(today.inYear(today.year - 10) ?? today) }
            }
            EditionCalendar(day: shownDayState.wrappedValue, onPick: { edition.select($0) }, onYear: { shownDayState.wrappedValue = $0 })
        }
        .padding(28)
        .frame(maxWidth: 480)
        .cardSurface()
    }
}

struct ShortcutChip: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Theme.accent.opacity(0.12), in: .capsule)
                .foregroundStyle(Theme.accent)
        }
        .buttonStyle(.plain)
    }
}

/// Compact per-outlet strip: logo, count of the day's articles and status, with
/// "Reîncearcă" for an outlet that timed out or did not answer.
struct EditionCoverageStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let edition = model.dateEdition
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                Text(edition.isLoading ? "Se încarcă…" : RomanianCount.format(edition.totalCount, one: "știre", many: "știri"))
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
                ForEach(model.allSources) { source in
                    EditionSourceChip(source: source, count: edition.counts[source] ?? 0, status: edition.statuses[source]) {
                        edition.retry(source)
                    }
                    if source == .protv {
                        SubsiteMenu(selection: edition.subsites, counts: edition.subsiteCounts) { edition.setSubsites($0) }
                    }
                }
            }
            .padding(.vertical, 1)
        }
        .scrollIndicators(.never)
    }
}

struct EditionSourceChip: View {
    let source: NewsSource
    let count: Int
    let status: SourceArchiveStatus?
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            SourceMark(source: source, size: 14)
            Text(source.displayName)
            Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
            switch status {
            case .loading:
                Spinner(.mini)
            case .failed, .partial, .refused:
                Button("Reîncearcă", action: retry)
                    .buttonStyle(.link)
                    .font(.caption.weight(.semibold))
            case .unavailable:
                Image(systemName: "info.circle").font(.caption2).foregroundStyle(.secondary)
            case .found, .empty, nil:
                EmptyView()
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Theme.card, in: .capsule)
        .overlay { Capsule().strokeBorder(status?.isFailure == true ? Color.orange.opacity(0.7) : Theme.cardBorder, lineWidth: 1) }
        .help(help)
    }

    private var help: String {
        switch status {
        case .loading: "Se încarcă arhiva \(source.displayName)…"
        case .found(let n): "\(source.displayName): \(n) știri în arhivă"
        case .partial(let n): "\(source.displayName): doar \(n) știri încărcate (timp depășit)"
        case .failed: "\(source.displayName): arhiva nu a răspuns acum"
        case .refused(let reason, _): "\(source.displayName): \(reason)"
        case .empty: "\(source.displayName): nicio știre în arhiva publică pentru această zi"
        case .unavailable(let reason): "\(source.displayName): \(reason)"
        case nil: source.displayName
        }
    }
}
