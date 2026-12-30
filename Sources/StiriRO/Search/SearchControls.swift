import StiriCore
import SwiftUI

/// The filters above the search results: what is searched, when, only videos, how deep, in what order.
struct SearchFilterBar<Trailing: View>: View {
    let search: SearchModel
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Picker("Caută în", selection: Binding(get: { search.query.mode }, set: { search.setMode($0) })) {
                    Text("Toate").tag(SearchQuery.MatchMode.all)
                    Text("Autori").tag(SearchQuery.MatchMode.author)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Toate: titlu, rezumat, autor și text · Autori: doar știrile semnate de jurnalistul scris")
                TogglePill(title: "Doar video", symbol: "play.rectangle.fill", isOn: search.query.videoOnly) {
                    search.setVideoOnly(!search.query.videoOnly)
                }
                .help("Arată doar știrile care au un videoclip al lor")
                if search.dateQuery == nil {
                    TogglePill(title: "Cercetare profundă", symbol: "square.stack.3d.down.right", isOn: search.isResearchOn) {
                        search.setResearch(!search.isResearchOn)
                    }
                    .help("Citește mai adânc arhivele surselor: mai multe pagini și anii trecuți. Pornește singură pentru autori și pentru perioade trecute și se încheie singură; ce e mai vechi vine cu „Încarcă articole mai vechi”.")
                }
                Spacer(minLength: 0)
                sortMenu
            }
            // A typed day is a period of its own.
            if search.dateQuery == nil {
                // Every period stays in sight: a narrow window gets a second row, not a hidden end.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        PeriodBar(search: search)
                        Spacer(minLength: 12)
                        trailing()
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        PeriodBar(search: search)
                        HStack(spacing: 8) { trailing() }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        ScrollView(.horizontal, showsIndicators: false) { PeriodBar(search: search) }
                        HStack(spacing: 8) { trailing() }
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    trailing()
                }
            }
        }
    }

    private var sortMenu: some View {
        Picker("Sortare", selection: Binding(get: { search.query.sort }, set: { search.setSort($0) })) {
            ForEach(sortOptions) { Text($0.label).tag($0) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .help("Ordinea rezultatelor")
    }

    /// A day has no relevance order unless keywords were typed.
    private var sortOptions: [SearchQuery.Sort] {
        guard let date = search.dateQuery, !date.hasKeywords, search.query.sort != .relevance else { return [.newest, .oldest, .relevance] }
        return [.newest, .oldest]
    }
}

/// A filter that is on or off.
struct TogglePill: View {
    let title: String
    var symbol: String?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.callout.weight(isOn ? .semibold : .regular))
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .pillSurface(isOn: isOn)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// "Oricând", the last years, "Alt an…" and "Interval de date…".
struct PeriodBar: View {
    let search: SearchModel
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let popoverState = State<Bool>(initialValue: false)

    init(search: SearchModel) {
        self.search = search
    }

    var body: some View {
        let period = search.query.period
        let recent = ArchiveDateFilter.recentYears()
        HStack(spacing: 6) {
            TogglePill(title: ArchiveDateFilter.allTime.label, isOn: period == .allTime) { search.setPeriod(.allTime) }
            ForEach(recent, id: \.self) { year in
                TogglePill(title: String(year), isOn: period == .year(year)) { search.setPeriod(.year(year)) }
            }
            Menu {
                ForEach(ArchiveDateFilter.olderYears(), id: \.self) { year in
                    Button(String(year)) { search.setPeriod(.year(year)) }
                }
            } label: {
                Text(olderYear(period, recent: recent).map(String.init) ?? "Alt an…").monospacedDigit()
            }
            .menuStyle(.button)
            .fixedSize()
            .tint(olderYear(period, recent: recent) == nil ? nil : Optional(Theme.accent))
            TogglePill(title: rangeTitle(period), symbol: "calendar", isOn: isRange(period)) { popoverState.wrappedValue = true }
                .help("Alege o zi sau un interval, din calendar sau scris: „mai 2022”, „14.08.2023”")
                .popover(isPresented: popoverState.projectedValue, arrowEdge: .bottom) {
                    PeriodPopover(current: period) { chosen in
                        popoverState.wrappedValue = false
                        search.setPeriod(chosen)
                    }
                }
        }
        .padding(.vertical, 1)
    }

    private func olderYear(_ period: ArchiveDateFilter, recent: [Int]) -> Int? {
        guard case .year(let year) = period, !recent.contains(year) else { return nil }
        return year
    }

    private func isRange(_ period: ArchiveDateFilter) -> Bool {
        if case .customRange = period { return true }
        return false
    }

    private func rangeTitle(_ period: ArchiveDateFilter) -> String { isRange(period) ? period.title : "Interval de date…" }
}

/// "De la" and "Până la" calendars, one calendar for a single day, and a field that reads
/// "mai 2022", "14.08.2023" or "1.03.2021 - 15.03.2021".
struct PeriodPopover: View {
    let current: ArchiveDateFilter
    let onApply: (ArchiveDateFilter) -> Void

    private let textState = State<String>(initialValue: "")
    private let hasErrorState = State<Bool>(initialValue: false)
    private let isSingleDayState: State<Bool>
    private let fromState: State<CalendarDay>
    private let toState: State<CalendarDay>

    init(current: ArchiveDateFilter, onApply: @escaping (ArchiveDateFilter) -> Void) {
        self.current = current
        self.onApply = onApply
        let today = CalendarDay(containing: .now)
        let first = current.firstDay ?? today.adding(days: -30), last = min(current.lastDay ?? today, today)
        isSingleDayState = State<Bool>(initialValue: current.isSingleDay)
        fromState = State<CalendarDay>(initialValue: min(first, last))
        toState = State<CalendarDay>(initialValue: last)
    }

    var body: some View {
        let isSingleDay = isSingleDayState.wrappedValue
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "calendar").foregroundStyle(.secondary)
                    TextField("Scrie o perioadă: mai 2022 sau 14.08.2023", text: textState.projectedValue)
                        .textFieldStyle(.plain)
                        .onSubmit(applyText)
                        .accessibilityLabel("Perioada")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Theme.card, in: .capsule)
                .overlay { Capsule().strokeBorder(hasErrorState.wrappedValue ? Color.orange : Theme.cardBorder, lineWidth: 1) }
                if hasErrorState.wrappedValue {
                    Text("Nu am recunoscut perioada. Încearcă „mai 2022”, „14.08.2023” sau „1.03.2021 - 15.03.2021”.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle("O singură zi", isOn: isSingleDayState.projectedValue)
            HStack(alignment: .top, spacing: 18) {
                calendar(isSingleDay ? "Ziua" : "De la", day: fromState)
                if !isSingleDay { calendar("Până la", day: toState) }
            }
            HStack {
                Text(chosen.label).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Aplică") { onApply(chosen) }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
            }
        }
        .padding(16)
        .frame(width: isSingleDay ? 320 : 600)
    }

    private var chosen: ArchiveDateFilter {
        let from = fromState.wrappedValue, to = isSingleDayState.wrappedValue ? from : toState.wrappedValue
        return .customRange(from: min(from, to), to: max(from, to))
    }

    private func calendar(_ title: String, day: State<CalendarDay>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.semibold))
            EditionCalendar(day: day.wrappedValue) { day.wrappedValue = $0 }
        }
    }

    private func applyText() {
        let text = textState.wrappedValue
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let period = ArchiveDateFilter.parse(text) else {
            hasErrorState.wrappedValue = true
            return
        }
        hasErrorState.wrappedValue = false
        onApply(period)
    }
}

/// One line under the filters: what is being read, with "Oprește", then what was found and from when.
struct SearchProgressBanner: View {
    let search: SearchModel
    private let breakdownState = State<Bool>(initialValue: false)

    init(search: SearchModel) {
        self.search = search
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if search.isSearchingRemote {
                HStack(spacing: 10) {
                    Spinner(.small)
                    Text(search.progressLine)
                        .font(.callout)
                        .monospacedDigit()
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Button("Oprește", systemImage: "stop.circle", action: search.stopReading)
                        .controlSize(.small)
                        .help("Rezultatele găsite până acum rămân")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .cardSurface(radius: Theme.innerRadius)
            }
            LivePagesNotice(search: search)
            HStack(spacing: 10) {
                Text(search.outcome.summary)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                if search.undecidedCount > 0 {
                    Text(search.undecidedCount == 1 ? "încă una se verifică" : "încă \(search.undecidedCount) se verifică")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .help("Știri fără dată, autor sau videoclip în listele surselor: apar aici după ce pagina lor le confirmă")
                }
                let failed = search.sourceProgress.values.count { $0.state.isFailed }
                Button { breakdownState.wrappedValue.toggle() } label: {
                    if failed > 0 {
                        Label(failed == 1 ? "O sursă nu a răspuns" : "\(failed) surse nu au răspuns", systemImage: "exclamationmark.triangle.fill")
                    } else {
                        Label("Pe surse", systemImage: "list.bullet")
                    }
                }
                .buttonStyle(.borderless)
                .tint(failed > 0 ? Color.orange : nil)
                .popover(isPresented: breakdownState.projectedValue, arrowEdge: .bottom) {
                    OutletBreakdown(search: search)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// "Rezultate din arhiva locală & sitemap-uri Pro TV · paginarea live revine în ~45s", with
/// "Reîncearcă live". The rest of the list comes by itself when the site's pause is over. The line is
/// written again only at the few moments its words change; nothing counts down.
struct LivePagesNotice: View {
    let search: SearchModel

    var body: some View {
        if let until = search.livePagesPausedUntil {
            HStack(spacing: 8) {
                TimelineView(.explicit(Self.moments(until: until))) { _ in
                    Label(ArchiveProgress.withoutLivePages(until: until), systemImage: "clock.arrow.circlepath")
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Button("Reîncearcă live", action: search.retryLive)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .help("Întreabă acum site-ul, fără să mai aștepte")
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Every fifteen seconds until the end, and the end itself.
    private static func moments(until end: Date) -> [Date] {
        let left = end.timeIntervalSinceNow
        guard left > 0, left < 120 else { return [.now, end] }
        return [.now] + stride(from: (left / 15).rounded(.down) * 15, through: 0, by: -15).map { end.addingTimeInterval(-$0) }
    }
}

/// Every outlet: how much it gave, how far it was read, and "Reîncearcă" where it did not answer.
private struct OutletBreakdown: View {
    let search: SearchModel
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Rezultate pe surse").font(.headline)
            ForEach(model.allSources) { source in
                let status = search.sourceProgress[source] ?? SourceHarvestStatus()
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    SourceMark(source: source, size: 14)
                    Text(source.displayName).lineLimit(1).frame(width: 120, alignment: .leading)
                    Text("\(search.countsBySource[source] ?? 0)")
                        .fontWeight(.semibold)
                        .frame(width: 44, alignment: .trailing)
                    Text([detail(status), emptyYears(status)].compactMap { $0 }.joined(separator: "; "))
                        .font(.callout)
                        .foregroundStyle(status.state.isFailed ? AnyShapeStyle(Color.orange) : AnyShapeStyle(HierarchicalShapeStyle.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if status.state.isFailed || (status.limitedUntil != nil && status.state != .loading) {
                        Button("Reîncearcă acum") { search.retry(source) }.controlSize(.small)
                    }
                }
                .monospacedDigit()
            }
        }
        .padding(16)
        .frame(width: 460, alignment: .leading)
    }

    /// "nimic semnat în 2022"
    private func emptyYears(_ status: SourceHarvestStatus) -> String? {
        guard search.query.mode == .author, !status.gaps.isEmpty else { return nil }
        return "nimic semnat în " + status.gaps.map(\.label).joined(separator: ", ")
    }

    private func detail(_ status: SourceHarvestStatus) -> String {
        if status.limitedUntil != nil, status.state != .loading { return "listele live sunt în pauză; arhiva locală și sitemap-urile, citite" }
        return switch status.state {
        case .idle: "încă necitită"
        case .loading: ["se citește", status.note].compactMap { $0 }.joined(separator: ": ")
        case .hasMore: [status.note, "mai are arhivă"].compactMap { $0 }.joined(separator: ", ")
        case .complete: "citită până la capăt"
        case .limited(let reason), .failed(let reason): reason
        }
    }
}
