import AppKit
import Observation
import StiriCore
import UniformTypeIdentifiers

/// "Surse RSS personalizate": add / edit / remove custom RSS & Atom sources, their logos, and
/// OPML import / export. Definitions live in SQLite (`custom_sources`), logos in the protected
/// Application Support/StiriRO/CustomLogos folder, and `CustomSourceRegistry` mirrors the
/// definitions so every `NewsSource` value knows its name, feed and homepage.
@Observable
@MainActor
final class CustomSourcesModel {
    private(set) var sources: [CustomSource] = []
    /// Articles known per source (feed cache + search index).
    private(set) var articleCounts: [String: Int] = [:]
    private(set) var isAdding = false
    /// Romanian error of the last add, shown under the field.
    private(set) var addError: String?
    /// Short confirmation ("Am adăugat G4Media.ro", import summary).
    private(set) var statusMessage: String?
    private(set) var isImporting = false
    /// Sources whose logo is being refreshed.
    private(set) var refreshingLogos: Set<String> = []
    /// Bumped whenever a logo file changes, so logo views reload.
    private(set) var logoRevision = 0

    /// Called after sources change: the sources added (with their first articles) and whether
    /// the set of active sources changed.
    @ObservationIgnored var onChange: (([CustomSource], [Article]) -> Void)?

    private let store: ArticleStore?
    private let discovery = CustomSourceDiscoveryService()
    private let logos = CustomLogoStorage.standard
    @ObservationIgnored private var messageTask: Task<Void, Never>?

    init(store: ArticleStore?) {
        self.store = store
    }

    /// Loads the definitions (before the first refresh) and tidies orphaned logo files.
    func load() async {
        guard let store else { return }
        sources = await store.customSources()
        CustomSourceRegistry.shared.replaceAll(sources)
        let keep = Set(sources.compactMap(\.logoFilename))
        let logos = logos
        Task.detached(priority: .utility) { logos.removeOrphans(keeping: keep) }
        await reloadCounts()
    }

    /// A sync added, changed or removed definitions. Logos are per Mac: a new source fetches its own.
    func reloadAfterSync() async {
        guard let store else { return }
        let known = Set(sources.map(\.id))
        // Without the orphan pass of `load()`, which could race the logos fetched below.
        sources = await store.customSources()
        CustomSourceRegistry.shared.replaceAll(sources)
        await reloadCounts()
        logoRevision += 1
        LogoStore.invalidateCustomLogos()
        let added = sources.filter { !known.contains($0.id) }
        onChange?([], [])
        Task { [weak self] in
            for source in added where source.logoFilename == nil {
                guard let self, let logo = source.logoURL else { continue }
                await self.restoreLogo(of: source, from: logo)
            }
        }
    }

    /// Keeps the definition's date: a logo file is not an edit worth syncing back.
    private func restoreLogo(of source: CustomSource, from logo: URL) async {
        let updated = await attachLogo(to: source, candidates: [LogoCandidate(url: logo, kind: .touchIcon)])
        guard updated.logoFilename != nil, let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        sources[index].logoFilename = updated.logoFilename
        CustomSourceRegistry.shared.upsert(sources[index])
        await store?.storeLogoFilename(updated.logoFilename, forSource: source.id)
    }

    func reloadCounts() async {
        articleCounts = await store?.customSourceArticleCounts() ?? [:]
    }

    var presets: [CustomSourcePreset] {
        CustomSourcePreset.suggestions.filter { !$0.isAdded(in: sources) }
    }

    // MARK: Add

    /// Discovers the feed behind any pasted address, stores the source with its logo and first
    /// articles. Errors are shown in Romanian under the field.
    func add(_ input: String) async {
        guard !isAdding else { return }
        isAdding = true
        addError = nil
        defer { isAdding = false }
        do {
            let (source, articles) = try await create(from: input)
            sources.append(source)
            onChange?([source], articles)
            await reloadCounts()
            show("Am adăugat sursa „\(source.name)”.")
        } catch let error as CustomSourceError {
            addError = error.errorDescription
        } catch {
            addError = error.localizedDescription
        }
    }

    /// Shared by "Adaugă sursa", presets and OPML import: discover, de-duplicate, fetch logo,
    /// persist, register.
    private func create(from input: String, preferredName: String? = nil) async throws -> (CustomSource, [Article]) {
        let found = try await discovery.discover(input)
        let key = FeedDiscovery.canonicalKey(found.feedURL)
        if let existing = sources.first(where: { FeedDiscovery.canonicalKey($0.feedURL) == key }) {
            throw CustomSourceError.alreadyAdded(existing.name)
        }
        for builtIn in NewsSource.builtIn {
            if case .rss(let url) = builtIn.feedKind, FeedDiscovery.canonicalKey(url) == key {
                throw CustomSourceError.alreadyAdded(builtIn.displayName)
            }
        }
        var source = found.makeSource(existingIDs: Set(sources.map(\.id)))
        if let preferredName, !preferredName.trimmingCharacters(in: .whitespaces).isEmpty,
           found.name == FeedDiscovery.cleanName(nil, fallbackHost: found.siteURL.host()) {
            source.name = FeedDiscovery.cleanName(preferredName, fallbackHost: found.siteURL.host())
        }
        source = await attachLogo(to: source, candidates: found.logoCandidates)
        CustomSourceRegistry.shared.upsert(source)
        await store?.upsertCustomSource(source)
        let articles = found.articles(for: source)
        return (source, articles)
    }

    /// Downloads the best logo, downsamples it (≤ 256 px), stores it in CustomLogos/ and takes
    /// its accent colour. Off the main actor; a failure leaves the monogram badge.
    private func attachLogo(to source: CustomSource, candidates: [LogoCandidate]) async -> CustomSource {
        guard let (url, data) = await discovery.downloadLogo(candidates) else { return source }
        let logos = logos
        let filename = CustomLogoStorage.filename(for: source.id, logoURL: url)
        let processed: (String, String?)? = await Task.detached(priority: .utility) {
            guard let logo = LogoProcessor.process(data), (try? logos.write(logo.pngData, filename: filename)) != nil else { return nil }
            return (filename, logo.accentHex)
        }.value
        guard let (stored, accent) = processed else { return source }
        var updated = source
        if let old = updated.logoFilename, old != stored { logos.remove(old) }
        updated.logoURL = url
        updated.logoFilename = stored
        if let accent { updated.accentHex = accent }
        logoRevision += 1
        LogoStore.invalidateCustomLogos()
        return updated
    }

    // MARK: Edit

    func rename(_ source: CustomSource, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != source.name else { return }
        var updated = source
        updated.name = String(trimmed.prefix(60))
        save(updated, activeSetChanged: false)
    }

    func setEnabled(_ source: CustomSource, _ enabled: Bool) {
        guard source.isEnabled != enabled else { return }
        var updated = source
        updated.isEnabled = enabled
        save(updated, activeSetChanged: true)
    }

    private func save(_ source: CustomSource, activeSetChanged: Bool) {
        if let index = sources.firstIndex(where: { $0.id == source.id }) { sources[index] = source }
        CustomSourceRegistry.shared.upsert(source)
        Task { [store] in await store?.upsertCustomSource(source) }
        onChange?([], [])
    }

    /// Keeps a downloaded logo. The source is read again first: during the download it may have
    /// been renamed or switched off, and one that was deleted must not come back.
    private func saveLogo(of updated: CustomSource) {
        guard var current = sources.first(where: { $0.id == updated.id }) else {
            logos.remove(updated.logoFilename)
            return
        }
        current.logoURL = updated.logoURL
        current.logoFilename = updated.logoFilename
        current.accentHex = updated.accentHex
        save(current, activeSetChanged: false)
    }

    /// "Actualizează logo": rediscovers candidates from the homepage and feed.
    func refreshLogo(_ source: CustomSource) async {
        guard !refreshingLogos.contains(source.id) else { return }
        refreshingLogos.insert(source.id)
        defer { refreshingLogos.remove(source.id) }
        let candidates = await discovery.logoCandidates(for: source)
        let updated = await attachLogo(to: source, candidates: candidates)
        guard updated.logoFilename != nil, updated != source else {
            show("Nu am găsit un logo mai bun pentru „\(source.name)”.")
            return
        }
        saveLogo(of: updated)
        show("Logo actualizat pentru „\(source.name)”.")
    }

    /// Logos of restored sources: a backup carries their address, not the picture.
    func fetchMissingLogos() async {
        let missing = sources.filter { $0.logoFilename == nil }
        guard !missing.isEmpty else { return }
        let discovery = discovery
        let updated = await AsyncLimiter.map(missing, limit: FeedService.customConcurrency) { [weak self] source in
            let candidates = await discovery.logoCandidates(for: source)
            return await self?.attachLogo(to: source, candidates: candidates) ?? source
        }
        for source in updated where source.logoFilename != nil { saveLogo(of: source) }
    }

    // MARK: Delete

    /// Removes the definition and its logo file; with `removeArticles`, also its unsaved cached
    /// articles (saved stories and history always stay).
    func delete(_ source: CustomSource, removeArticles: Bool) async {
        sources.removeAll { $0.id == source.id }
        CustomSourceRegistry.shared.remove(id: source.id)
        logos.remove(source.logoFilename)
        logoRevision += 1
        LogoStore.invalidateCustomLogos()
        await store?.deleteCustomSource(id: source.id, removeCachedArticles: removeArticles)
        onChange?([], [])
        await reloadCounts()
        show("Am șters sursa „\(source.name)”.")
    }

    // MARK: OPML

    /// `NSOpenPanel` for .opml / .xml, then imports every new feed (4 at a time).
    func importOPML() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "opml") ?? .xml, .xml]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Alege un fișier OPML cu surse RSS"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), let feeds = try? OPMLCodec.parse(data) else {
            show("Fișierul nu este un document OPML valid.")
            return
        }
        await importFeeds(feeds)
    }

    func importFeeds(_ feeds: [OPMLFeed]) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        let existing = Set(sources.map { FeedDiscovery.canonicalKey($0.feedURL) })
        let plan = OPMLCodec.plan(feeds, existingKeys: existing)
        var summary = OPMLImportSummary(duplicates: plan.duplicates)
        show("Se importă \(RomanianCount.format(plan.new.count, one: "sursă", many: "surse"))…", sticky: true)
        let discovery = discovery
        // Discovery (feed + homepage + logo candidates) runs at most 4 at a time.
        let found = await AsyncLimiter.map(plan.new, limit: FeedService.customConcurrency) { feed in
            (feed, try? await discovery.discover(feed.feedURL.absoluteString))
        }
        var added: [CustomSource] = []
        var articles: [Article] = []
        for (feed, discovered) in found {
            guard let discovered else {
                summary.failed += 1
                continue
            }
            let key = FeedDiscovery.canonicalKey(discovered.feedURL)
            if (sources + added).contains(where: { FeedDiscovery.canonicalKey($0.feedURL) == key }) {
                summary.duplicates += 1
                continue
            }
            var source = discovered.makeSource(existingIDs: Set((sources + added).map(\.id)))
            if !feed.title.isEmpty { source.name = FeedDiscovery.cleanName(feed.title, fallbackHost: discovered.siteURL.host()) }
            if let site = feed.siteURL { source.siteURL = FeedDiscovery.siteRoot(of: site) }
            CustomSourceRegistry.shared.upsert(source)
            await store?.upsertCustomSource(source)
            added.append(source)
            articles += discovered.articles(for: source)
            summary.added += 1
        }
        sources += added
        onChange?(added, articles)
        show(summary.message)
        // Logos after the sources are usable, 4 at a time.
        let candidates = Dictionary(found.compactMap { pair in pair.1.map { ($0.feedURL, $0.logoCandidates) } },
                                    uniquingKeysWith: { a, _ in a })
        let withLogos = await AsyncLimiter.map(added, limit: FeedService.customConcurrency) { [weak self] source in
            await self?.attachLogo(to: source, candidates: candidates[source.feedURL] ?? []) ?? source
        }
        for (original, updated) in zip(added, withLogos) where updated != original {
            saveLogo(of: updated)
        }
        await reloadCounts()
    }

    /// `NSSavePanel` defaulting to NewsRO-Surse.opml; optionally with the built-in outlets.
    func exportOPML(includeBuiltIn: Bool, enabled: Set<NewsSource>) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "opml") ?? .xml]
        panel.nameFieldStringValue = "NewsRO-Surse.opml"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let feeds = OPMLCodec.feeds(custom: sources, includeBuiltIn: includeBuiltIn, enabled: enabled)
        do {
            try OPMLCodec.export(feeds).write(to: url, options: .atomic)
            show("Am exportat \(feeds.count) \(feeds.count == 1 ? "sursă" : "surse") în \(url.lastPathComponent).")
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    // MARK: Messages

    func clearError() { addError = nil }

    private func show(_ message: String, sticky: Bool = false) {
        statusMessage = message
        messageTask?.cancel()
        guard !sticky else { return }
        messageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }
}
