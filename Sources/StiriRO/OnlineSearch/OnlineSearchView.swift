import StiriCore
import SwiftUI

/// "Căutare online": one search bar, an outlet filter, then what NewsRo already has and what Google
/// News finds, as two sections. Searches only when the person types, presses Enter or changes the outlet.
struct OnlineSearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let search = model.onlineSearch
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("Căutare online")
                            .font(.system(size: 34, weight: .heavy))
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 12)
                        PressArchiveToggle()
                    }
                    if !model.pressArchive.isOn { OnlineSearchBar(search: search) }
                }
                .padding(.top, 22)
                .padding(.bottom, 6)

                if model.pressArchive.isOn {
                    PressArchiveView()
                } else if search.isEmptyAnswer {
                    nothingFound(search)
                    allYearsRow(search)
                } else if search.shown != nil || search.isWorking {
                    localSection(search)
                    onlineSection(search)
                } else {
                    EmptyState(title: "Caută orice știre", symbol: "magnifyingglass",
                               message: "Rezultatele vin din arhiva locală și din Google News, doar când cauți.")
                }
            }
            .padding(.horizontal, FeedMetrics.horizontalPadding)
            .padding(.bottom, 40)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
            .animation(Motion.standard(reduceMotion: reduceMotion), value: search.shown)
            .animation(Motion.standard(reduceMotion: reduceMotion), value: search.isWorking)
        }
        .softTopEdge()
        .background(Theme.canvas)
        .onAppear { search.keepSource(in: model.allSources) }
        // Another page of the sidebar: nothing is asked for a page nobody looks at.
        .onDisappear {
            search.stop()
            model.pressArchive.stop()
        }
    }

    // MARK: Sections

    @ViewBuilder
    private func localSection(_ search: OnlineSearchModel) -> some View {
        if !search.local.isEmpty {
            OnlineSectionHeader(title: "Arhiva locală", symbol: "internaldrive", count: search.local.count)
            ForEach(search.local.prefix(search.localShown)) { article in
                let date = RomanianDate.exact(model.publishedDate(for: article))
                ArticleRow(article: article, showsDate: date != nil) {
                    Text(date ?? "").monospacedDigit()
                }
            }
            if search.local.count > search.localShown { moreButton(action: search.showMoreLocal) }
        }
    }

    /// "Caută în toți anii": the button, then how far the search got, with what can be done about it.
    @ViewBuilder
    private func allYearsRow(_ search: OnlineSearchModel) -> some View {
        if let progress = search.allYears {
            HStack(spacing: 8) {
                if progress.isRunning { Spinner(.small) }
                Text(progress.isRunning ? "Căutare online · \(progress.summary)" : progress.summary)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if progress.texts.canRetry {
                    Button("Reîncearcă GDELT", action: search.retryTexts)
                        .help("Întreabă din nou GDELT, care caută nume și în textul știrilor din ultimele trei luni")
                }
                Spacer(minLength: 8)
                continueButton(search)
                if progress.isRunning { Button("Oprește", action: search.stop) }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        } else if search.shown != nil, search.failure == nil {
            Button("Caută în toți anii, din 2008", systemImage: "clock.arrow.circlepath") { search.searchAllYears() }
                .buttonStyle(.bordered)
                .help("Întreabă Google News pe perioade și GDELT, care caută nume și în textul știrilor din ultimele trei luni")
        }
    }

    /// Reads only the stretches of time not read yet.
    @ViewBuilder
    private func continueButton(_ search: OnlineSearchModel) -> some View {
        if let title = search.allYears?.continueTitle {
            Button(title, systemImage: "clock.arrow.circlepath", action: search.continueAllYears)
                .help("Întreabă Google News doar pentru perioadele care lipsesc")
        }
    }

    @ViewBuilder
    private func onlineSection(_ search: OnlineSearchModel) -> some View {
        OnlineSectionHeader(title: "Rezultate online", symbol: "globe", count: search.online.isEmpty ? nil : search.online.count)
        allYearsRow(search)
        if let failure = search.failure {
            OnlineNotice(symbol: "wifi.exclamationmark", text: failure.message) {
                browserButton(search)
                Button("Reîncearcă", action: search.retry)
            }
        } else if search.shown == nil {
            HStack(spacing: 8) {
                Spinner(.small)
                Text("Căutare online · Google News…").foregroundStyle(.secondary)
                Button("Oprește", action: search.stop)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
            }
            .frame(maxWidth: .infinity, minHeight: 80)
            .transition(.opacity)
        } else if search.online.isEmpty {
            OnlineNotice(symbol: "magnifyingglass", text: "Nimic în plus online pentru această căutare.") {
                if search.source != nil { unfilteredButton(search) }
                browserButton(search)
            }
        } else {
            ForEach(search.online.prefix(search.onlineShown)) { OnlineResultRow(result: $0) }
            if search.online.count > search.onlineShown {
                moreButton(action: search.showMoreOnline)
            } else {
                continueButton(search)
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
        }
    }

    private func nothingFound(_ search: OnlineSearchModel) -> some View {
        ContentUnavailableView {
            Label("Niciun rezultat", systemImage: "magnifyingglass")
        } description: {
            Text(search.source.map { "\($0.displayName) nu are nimic pentru această căutare." } ?? "Încearcă mai puține cuvinte sau altă formă a lor.")
        } actions: {
            if search.source != nil { unfilteredButton(search) }
            browserButton(search)
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, minHeight: 300)
    }

    // MARK: Buttons

    private func unfilteredButton(_ search: OnlineSearchModel) -> some View {
        Button("Caută fără filtru de sursă") { search.select(nil) }
    }

    private func browserButton(_ search: OnlineSearchModel) -> some View {
        Button("Deschide căutarea în browser") {
            if let url = search.browserURL { model.openInDefaultBrowser(url) }
        }
    }

    private func moreButton(action: @escaping () -> Void) -> some View {
        Button("Arată mai multe", systemImage: "arrow.down.circle", action: action)
            .buttonStyle(.bordered)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
    }
}

/// Text, clear button, progress and the outlet filter in one capsule.
private struct OnlineSearchBar: View {
    let search: OnlineSearchModel
    @Environment(AppModel.self) private var model
    private let focus = FocusState<Bool>()

    init(search: OnlineSearchModel) {
        self.search = search
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Caută articole și subiecte", text: Binding(get: { search.text }, set: { search.update(text: $0) }))
                .textFieldStyle(.plain)
                .font(.title3)
                .focused(focus.projectedValue)
                .onSubmit(search.submit)
                .accessibilityLabel("Caută articole și subiecte")
            // Always there, so the field does not change width while typing.
            Spinner(.small).opacity(search.isWorking ? 1 : 0).accessibilityHidden(!search.isWorking)
            if !search.text.isEmpty {
                Button("Golește", systemImage: "xmark.circle.fill") {
                    search.update(text: "")
                    focus.wrappedValue = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Golește căutarea")
            }
            Divider().frame(height: 20)
            Picker("Sursa", selection: Binding(get: { search.source }, set: { search.select($0) })) {
                Text("Toate sursele").tag(NewsSource?.none)
                Divider()
                ForEach(model.allSources) { Text($0.displayName).tag(NewsSource?.some($0)) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .buttonStyle(.borderless)
            .fixedSize()
            .help("Caută doar pe site-ul unei surse")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.card, in: .capsule)
        .overlay {
            Capsule().strokeBorder(focus.wrappedValue ? Theme.accent.opacity(0.6) : Theme.cardBorder, lineWidth: focus.wrappedValue ? 1.5 : 1)
        }
        .onAppear { focus.wrappedValue = true }
    }
}

private struct OnlineSectionHeader: View {
    let title: String
    let symbol: String
    let count: Int?

    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: symbol).font(.title3.weight(.bold))
            if let count {
                Text("\(count)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.top, 12)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One line of explanation with its buttons, inside a section.
private struct OnlineNotice<Actions: View>: View {
    let symbol: String
    let text: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(text, systemImage: symbol)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { actions() }.buttonStyle(.bordered)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .transition(.opacity)
    }
}

/// A result of the online search: outlet, headline and date. Nothing is loaded until it is opened.
private struct OnlineResultRow: View {
    let result: NewsSearchResult
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.openOnlineResult(result) } label: {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    if result.source.isExternal {
                        Text(result.sourceName).font(.system(size: 11, weight: .heavy)).lineLimit(1)
                    } else {
                        SourceWordmark(source: result.source, size: 11)
                    }
                    Text(result.title)
                        .displayFont(size: 16, weight: .semibold)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let summary = result.summary {
                        Text(summary).font(.callout).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    if let date = RomanianDate.exact(result.published) {
                        Text(date).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let image = result.imageURL {
                    RemoteImage(url: image, source: result.source)
                        .frame(width: 112, height: 74)
                        .clipShape(.rect(cornerRadius: Theme.controlRadius))
                }
            }
            .padding(12)
            .cardSurface()
            .contentShape(.rect(cornerRadius: Theme.cornerRadius))
        }
        .buttonStyle(OnlineRowStyle())
        .contextMenu {
            Button("Deschide în browser", systemImage: "safari") { model.openInDefaultBrowser(link) }
            Button("Copiază link", systemImage: "link") { model.writeToPasteboard(link.absoluteString) }
        }
        .accessibilityElement(children: .combine)
    }

    private var link: URL { model.onlineSearch.resolved[result.id] ?? result.link }
}

/// The press feedback of the other cards.
private struct OnlineRowStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .animation(Motion.press(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}
