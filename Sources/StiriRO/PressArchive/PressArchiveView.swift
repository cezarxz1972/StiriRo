import StiriCore
import SwiftUI

/// "Arhivă 2008–2017" on the page "Căutare online": six newspapers' own archives, searched together.
/// Shown in place of the Google News search while it is turned on.
struct PressArchiveView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let archive = model.pressArchive
        PressArchiveControls(archive: archive)
        PressArchiveIndexButton(archive: archive)
        if let shown = archive.shown {
            PressArchiveStatusRow(archive: archive)
            header(archive, shown)
            ForEach(archive.listed) { PressArchiveRow(story: $0, query: shown) }
            footer(archive, shown)
        } else if !archive.isWorking {
            EmptyState(title: "Arhiva presei 2008–2017", symbol: "archivebox",
                       message: "Caută cuvinte sau fraze exacte, ca „Legea 1/2011”, în Mediafax, HotNews, Gândul, Economica.net, Ziua Veche și ProSport.")
        }
    }

    private func header(_ archive: PressArchiveModel, _ shown: PressArchiveQuery) -> some View {
        HStack(spacing: 8) {
            Label("Arhivă \(shown.yearsLabel)", systemImage: "archivebox").font(.title3.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            if !archive.listed.isEmpty {
                Text("\(archive.listed.count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            if archive.isWorking { Spinner(.small) }
            Spacer(minLength: 8)
            if archive.isWorking { Button("Oprește", action: archive.stop) }
            if !archive.listed.isEmpty {
                Menu("Exportă") {
                    Button("JSON…") { model.exportPressArchiveJSON(archive.listed, query: shown) }
                    Button("CSV (Excel)…") {
                        model.exportPressReview(.csv, articles: archive.listed.map(\.article), title: "Arhivă \(shown.yearsLabel)", name: PressArchiveExport.name(shown))
                    }
                    Divider()
                    Button("Copiază lista") { model.copyPressArchive(archive.listed) }
                }
                .fixedSize()
            }
        }
        .controlSize(.small)
        .padding(.top, 12)
    }

    @ViewBuilder
    private func footer(_ archive: PressArchiveModel, _ shown: PressArchiveQuery) -> some View {
        if archive.listed.isEmpty, !archive.isWorking {
            Text(emptyText(archive, shown))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 80)
        }
        if archive.hasMore {
            Button(archive.isRetry ? "Reîncearcă sursele care nu au răspuns" : "Mai multe rezultate din arhivă", systemImage: "clock.arrow.circlepath", action: archive.more)
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
    }

    private func emptyText(_ archive: PressArchiveModel, _ shown: PressArchiveQuery) -> String {
        if archive.total > 0 { return "Niciun rezultat pentru filtrele alese." }
        if archive.isRetry { return "Nu toate sursele au răspuns și nu am găsit nimic încă." }
        return "Niciun rezultat în arhiva \(shown.yearsLabel). Încearcă un interval mai larg sau mai puține cuvinte."
    }
}

/// Turns the archive on and off, beside the page's title.
struct PressArchiveToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let archive = model.pressArchive, search = model.onlineSearch
        Toggle("Arhivă 2008–2017", systemImage: "archivebox", isOn: Binding(get: { archive.isOn }, set: { isOn in
            if isOn {
                search.stop()
                archive.turnOn(typed: search.text)
            } else {
                archive.turnOff()
                search.update(text: archive.text)
            }
        }))
        .toggleStyle(.button)
        .buttonBorderShape(.capsule)
        .help("Caută în arhivele publice 2008–2017 ale altor ziare: Mediafax, HotNews, Gândul, Economica.net, Ziua Veche și ProSport")
    }
}

/// The search bar, the years and the filters.
private struct PressArchiveControls: View {
    let archive: PressArchiveModel
    private let focus = FocusState<Bool>()

    init(archive: PressArchiveModel) {
        self.archive = archive
    }

    var body: some View {
        @Bindable var archive = archive
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Caută în presa 2008–2017", text: Binding(get: { archive.text }, set: { archive.update(text: $0) }))
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused(focus.projectedValue)
                    .onSubmit(archive.submit)
                if !archive.text.isEmpty {
                    Button("Golește", systemImage: "xmark.circle.fill") {
                        archive.update(text: "")
                        focus.wrappedValue = true
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Golește căutarea")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.card, in: .capsule)
            .overlay {
                Capsule().strokeBorder(focus.wrappedValue ? Theme.accent.opacity(0.6) : Theme.cardBorder, lineWidth: focus.wrappedValue ? 1.5 : 1)
            }

            HStack(spacing: 8) {
                ForEach(PressArchiveModel.presets, id: \.self) { years in
                    Toggle("\(String(years.lowerBound))–\(String(years.upperBound))", isOn: Binding(
                        get: { archive.from == first(of: years) && archive.to == last(of: years) },
                        set: { _ in archive.setYears(years) }
                    ))
                    .toggleStyle(.button)
                    .buttonBorderShape(.capsule)
                }
                Spacer(minLength: 8)
                dayPicker("De la", day: archive.from) { archive.setDays(from: $0, to: archive.to) }
                dayPicker("Până la", day: archive.to) { archive.setDays(from: archive.from, to: $0) }
            }
            .controlSize(.small)

            if archive.shown != nil {
                HStack(spacing: 12) {
                    Picker("Sursa", selection: $archive.outlet) {
                        Text("Toate sursele").tag(PressArchiveOutlet?.none)
                        Divider()
                        ForEach(archive.outlets, id: \.outlet) { Text("\($0.outlet.name) (\($0.count))").tag(PressArchiveOutlet?.some($0.outlet)) }
                    }
                    Picker("Caută", selection: $archive.scope) { ForEach(PressArchiveModel.Scope.allCases) { Text($0.rawValue).tag($0) } }
                    Picker("Ordine", selection: $archive.sort) { ForEach(PressArchiveModel.Sort.allCases) { Text($0.rawValue).tag($0) } }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
            }
        }
        .onAppear { focus.wrappedValue = true }
    }

    private func first(of years: ClosedRange<Int>) -> CalendarDay? { CalendarDay(year: years.lowerBound, month: 1, day: 1) }
    private func last(of years: ClosedRange<Int>) -> CalendarDay? { CalendarDay(year: years.upperBound, month: 12, day: 31) }

    private func dayPicker(_ title: String, day: CalendarDay, onPick: @escaping (CalendarDay) -> Void) -> some View {
        DatePicker(title, selection: Binding(
            // Noon: never shifts a day across a time-zone boundary.
            get: { day.start.addingTimeInterval(12 * 3600) },
            set: { onPick(CalendarDay(containing: $0)) }
        ), in: PressArchiveQuery.firstDay.start...PressArchiveQuery.lastDay.start.addingTimeInterval(23 * 3600), displayedComponents: .date)
            .datePickerStyle(.compact)
            .environment(\.locale, RomanianDate.locale)
            .environment(\.timeZone, CalendarDay.timeZone)
            .fixedSize()
    }
}

/// Connects the person's Turso index: the address and the key are typed here once.
private struct PressArchiveIndexButton: View {
    let archive: PressArchiveModel
    private let isOpenState = State<Bool>(initialValue: false)

    var body: some View {
        Button(archive.hasIndex ? "Indexul mare e conectat" : "Conectează indexul mare…",
               systemImage: archive.hasIndex ? "checkmark.circle" : "externaldrive.badge.plus") { isOpenState.wrappedValue = true }
            .controlSize(.small)
            .popover(isPresented: isOpenState.projectedValue, arrowEdge: .bottom) {
                PressArchiveIndexForm(archive: archive) { isOpenState.wrappedValue = false }
            }
    }
}

private struct PressArchiveIndexForm: View {
    let archive: PressArchiveModel
    let close: () -> Void
    private let addressState = State<String>(initialValue: "")
    private let tokenState = State<String>(initialValue: "")
    private let isCheckingState = State<Bool>(initialValue: false)
    private let problemState = State<String?>(initialValue: nil)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Indexul mare").font(.headline)
            if archive.hasIndex {
                Text("Căutarea citește și știrile adunate în baza ta de date Turso.").foregroundStyle(.secondary)
                Button("Deconectează", role: .destructive, action: disconnect)
            } else {
                Text("Lipește adresa și cheia bazei tale de date Turso. Ajunge o cheie doar pentru citire. Rămân numai pe acest Mac.")
                    .foregroundStyle(.secondary)
                TextField("Adresa (libsql://…)", text: addressState.projectedValue)
                SecureField("Cheia", text: tokenState.projectedValue).onSubmit(connect)
                HStack(spacing: 8) {
                    Button("Conectează", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(isCheckingState.wrappedValue || addressState.wrappedValue.isEmpty || tokenState.wrappedValue.isEmpty)
                    if isCheckingState.wrappedValue { Spinner(.small) }
                }
            }
            if let problem = problemState.wrappedValue {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .textFieldStyle(.roundedBorder)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 340, alignment: .leading)
        .padding(16)
    }

    private func connect() {
        guard !isCheckingState.wrappedValue else { return }
        guard let key = PressArchiveKey(address: addressState.wrappedValue, token: tokenState.wrappedValue) else {
            problemState.wrappedValue = "Adresa trebuie să înceapă cu libsql://, iar cheia să fie fără spații."
            return
        }
        problemState.wrappedValue = nil
        isCheckingState.wrappedValue = true
        Task {
            do {
                try await archive.connect(key)
                close()
            } catch {
                problemState.wrappedValue = error.localizedDescription
            }
            isCheckingState.wrappedValue = false
        }
    }

    private func disconnect() {
        do {
            try archive.disconnect()
            close()
        } catch {
            problemState.wrappedValue = error.localizedDescription
        }
    }
}

/// What each outlet answered.
private struct PressArchiveStatusRow: View {
    let archive: PressArchiveModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(archive.asked) { outlet in
                let status = archive.status[outlet.id]
                HStack(spacing: 5) {
                    Circle().fill(color(status)).frame(width: 6, height: 6)
                    Text(outlet.name).fontWeight(.semibold)
                    Text(text(status)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.caption)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Theme.card, in: .capsule)
                .overlay { Capsule().strokeBorder(Theme.cardBorder) }
                .accessibilityElement(children: .combine)
            }
        }
        .minimumScaleFactor(0.75)
    }

    private func text(_ status: PressArchiveModel.Status?) -> String {
        switch status {
        case .waiting: "…"
        case .found(let count): "\(count)"
        case .startsLater(let year): "din \(String(year))"
        case .refused: "refuză"
        case .timedOut: "nu răspunde"
        case .failed: "indisponibil"
        case nil: "oprit"
        }
    }

    private func color(_ status: PressArchiveModel.Status?) -> Color {
        switch status {
        case .found(let count) where count > 0: .green
        case .refused, .timedOut, .failed: .orange
        default: .secondary
        }
    }
}

private struct PressArchiveRow: View {
    let story: PressArchiveStory
    let query: PressArchiveQuery
    @Environment(AppModel.self) private var model

    var body: some View {
        let archive = model.pressArchive, article = story.article
        VStack(alignment: .leading, spacing: 10) {
            Button { model.openPressArchiveStory(story) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(story.outlet.name).font(.system(size: 11, weight: .heavy))
                        if archive.opening == story.id { Spinner(.small) }
                    }
                    Text(marked(article.title))
                        .displayFont(size: 16, weight: .semibold)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if !article.summary.isEmpty {
                        Text(marked(article.summary)).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                    }
                    Text([RomanianDate.exact(VerifiedDate(date: article.publishedAt, precision: article.datePrecision ?? .second)), article.author].compactMap(\.self).joined(separator: " · "))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            if let failure = archive.failure, failure.id == story.id {
                HStack(spacing: 10) {
                    Label("Articolul nu mai poate fi citit, nici din Wayback Machine. \(failure.message)", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Deschide în browser") { model.openInDefaultBrowser(article.url) }.buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
        .padding(12)
        .cardSurface()
        .contextMenu {
            Button("Deschide în browser", systemImage: "safari") { model.openInDefaultBrowser(article.url) }
            Button("Copiază link", systemImage: "link") { model.writeToPasteboard(article.url.absoluteString) }
        }
    }

    /// The words searched for, marked as in the app's other lists.
    private func marked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for term in query.terms {
            var rest = result.startIndex..<result.endIndex
            while let match = result[rest].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
                result[match].backgroundColor = Color.yellow.opacity(0.38)
                rest = match.upperBound..<result.endIndex
            }
        }
        return result
    }
}
