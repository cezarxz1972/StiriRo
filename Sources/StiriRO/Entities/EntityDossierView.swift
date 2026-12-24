import StiriCore
import SwiftUI

/// „Dosar: [Nume]": everything the local archive holds about a person, an institution or a place.
/// One set of indexed queries when it opens, nothing afterwards; no network.
struct EntityDossierView: View {
    let entity: NamedEntity

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let dossierState = State<EntityDossier?>(initialValue: nil)
    private var dossier: EntityDossier? {
        get { dossierState.wrappedValue }
        nonmutating set { dossierState.wrappedValue = newValue }
    }
    private let loadedState = State<Bool>(initialValue: false)
    private let showsAllQuotesState = State<Bool>(initialValue: false)

    private static let collapsedQuotes = 5

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.Spacing.large) {
                header
                if let dossier {
                    if !dossier.quotes.isEmpty { quotes(dossier) }
                    outlets(dossier)
                    timeline(dossier)
                } else if loadedState.wrappedValue {
                    ContentUnavailableView("Dosarul este gol", systemImage: "folder",
                                           description: Text("Numele nu mai apare în arhiva locală."))
                        .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    HStack(spacing: 8) {
                        Spinner(.small)
                        Text("Se deschide dosarul…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 200)
                }
            }
            .padding(24)
        }
        .frame(minWidth: 620, idealWidth: 760, maxWidth: 980, minHeight: 480, idealHeight: 720)
        .background(Theme.canvas)
        .task(id: entity.norm) {
            let loaded = await model.store?.dossier(for: entity.norm)
            guard !Task.isCancelled else { return }
            dossier = loaded
            loadedState.wrappedValue = true
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Dosar: \(entity.display)")
                    .displayFont(size: 28, weight: .heavy)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Label(entity.type.label, systemImage: entity.type.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.accent.opacity(0.12), in: .capsule)
                    if let dossier {
                        Text("\(RomanianCount.format(dossier.totalCount, one: "articol", many: "articole")) · \(dossier.dateSpan)")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
            // Many of the people in the archive are the journalists themselves.
            if entity.type == .person {
                Button("Articole semnate", systemImage: "signature") { model.filterByAuthor(entity.display) }
                    .buttonStyle(.bordered)
                    .help("Caută în toate arhivele știrile semnate de \(entity.display)")
            }
            Button("Exportă dosarul (MD)", systemImage: "square.and.arrow.up") {
                if let dossier { model.exportDossier(dossier) }
            }
            .buttonStyle(.bordered)
            .disabled(dossier == nil)
            Button("Gata") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Quotes

    private func quotes(_ dossier: EntityDossier) -> some View {
        let showsAll = showsAllQuotesState.wrappedValue
        return VStack(alignment: .leading, spacing: 10) {
            title("Declarații & Citate atribuite", count: dossier.quotes.count)
            ForEach(showsAll ? dossier.quotes : Array(dossier.quotes.prefix(Self.collapsedQuotes))) { item in
                Button { open(item.article) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("„\(item.quote.text)”")
                            .font(.system(size: 15, weight: .medium, design: .serif))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            SourceMark(source: item.article.source, size: 14)
                            Text("\(item.article.source.displayName) · \(RomanianDate.exact(model.publishedDate(for: item.article)) ?? "")")
                                .monospacedDigit()
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .cardSurface()
                }
                .buttonStyle(.plain)
                .help("Deschide articolul: \(item.article.title)")
                .contextMenu {
                    Button("Copiază citatul", systemImage: "doc.on.doc") { model.copyQuote(item.quote, from: item.article, content: nil) }
                }
            }
            if dossier.quotes.count > Self.collapsedQuotes {
                Button(showsAll ? "Arată mai puține" : "Arată toate cele \(dossier.quotes.count) citate") { showsAllQuotesState.wrappedValue.toggle() }
                    .buttonStyle(.link)
            }
        }
    }

    // MARK: Outlets

    private func outlets(_ dossier: EntityDossier) -> some View {
        let maximum = max(1, dossier.outlets.map(\.count).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            title("Acoperire pe redacții", count: dossier.outlets.count)
            VStack(spacing: 8) {
                ForEach(dossier.outlets) { outlet in
                    HStack(spacing: 10) {
                        SourceMark(source: outlet.source, size: 16)
                        Text(outlet.source.displayName)
                            .font(.callout)
                            .lineLimit(1)
                            .frame(width: 130, alignment: .leading)
                        // Length alone carries the value; the number is printed next to it.
                        CoverageBar(fraction: Double(outlet.count) / Double(maximum))
                            .fill(Theme.brand(outlet.source).opacity(0.85))
                            .frame(height: 8)
                        Text("\(outlet.count)")
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(outlet.source.displayName): \(RomanianCount.format(outlet.count, one: "articol", many: "articole"))")
                }
            }
            .padding(12)
            .cardSurface()
        }
    }

    // MARK: Timeline

    private func timeline(_ dossier: EntityDossier) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            title("Cronologie articole", count: dossier.totalCount)
            ForEach(dossier.articles) { article in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Button { open(article) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(RomanianDate.exact(model.publishedDate(for: article)) ?? "dată necunoscută")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: 130, alignment: .leading)
                            SourceMark(source: article.source, size: 14)
                            Text(article.title)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 5)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Deschide articolul")
                    if let author = model.author(for: article), !AuthorNormalizer.isDesk(author) {
                        AuthorLink(name: author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if dossier.totalCount > dossier.articles.count {
                Text("Sunt afișate cele mai noi \(dossier.articles.count) din \(dossier.totalCount).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func title(_ text: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text).font(.headline).accessibilityAddTraits(.isHeader)
            Text("\(count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
    }

    private func open(_ article: Article) {
        model.editorialSheet = nil
        model.open(article)
    }
}

/// A horizontal bar filling `fraction` of its width.
private struct CoverageBar: Shape {
    let fraction: Double

    nonisolated func path(in rect: CGRect) -> Path {
        let width = max(rect.height, rect.width * min(1, max(0, fraction)))
        return Capsule().path(in: CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height))
    }
}

/// „Persoane & Instituții" under an article: one pill per name with a dossier.
struct EntityStrip: View {
    let article: Article
    let content: ExtractedArticle?

    @Environment(AppModel.self) private var model
    private let entitiesState = State<[NamedEntity]>(initialValue: [])

    private struct Key: Equatable {
        let id: String
        let method: ExtractionMethod?
    }

    var body: some View {
        let entities = entitiesState.wrappedValue
        VStack(alignment: .leading, spacing: 8) {
            if !entities.isEmpty {
                Text("Persoane & Instituții")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(entities) { entity in
                            Button { model.showDossier(entity) } label: {
                                Label(entity.display, systemImage: entity.type.systemImage)
                                    .font(.callout)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .pillSurface()
                                    .contentShape(.capsule)
                            }
                            .buttonStyle(.plain)
                            .help("Deschide dosarul: \(entity.display)")
                        }
                    }
                }
            }
        }
        .task(id: Key(id: article.id, method: content?.method)) {
            let found = await model.dossierEntities(for: article, content: content)
            guard !Task.isCancelled else { return }
            entitiesState.wrappedValue = found
        }
    }
}

/// „Deschide dosarul" for a typed search or a topic: appears only when the archive has one.
struct DossierButton: View {
    let text: String

    @Environment(AppModel.self) private var model
    private let entityState = State<NamedEntity?>(initialValue: nil)

    var body: some View {
        // A container that always exists, so the lookup also runs while there is nothing to show.
        HStack(spacing: 0) {
            if let entity = entityState.wrappedValue {
                Button("Dosar: \(entity.display)", systemImage: "person.text.rectangle") { model.showDossier(entity) }
                    .buttonStyle(.bordered)
                    .help("Tot ce există în arhiva locală despre \(entity.display)")
            }
        }
        .task(id: text) {
            // Typing: wait for a pause.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let found = await model.dossierEntity(matching: text)
            guard !Task.isCancelled else { return }
            entityState.wrappedValue = found
        }
    }
}
