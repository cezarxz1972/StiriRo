import Foundation

/// What an article page says about itself (head meta tags, JSON-LD, byline).
public struct PageMetadata: Sendable, Equatable {
    public var title: String?
    public var summary: String?
    public var publishedAt: Date?
    /// How exact the page's own date is (nil when it printed none).
    public var publishedPrecision: DatePrecision?
    /// When the page says it was last edited.
    public var modifiedAt: Date?
    public var imageURL: URL?
    public var author: String?
    /// The page's own video; nil when the page could not be judged.
    public var video: VideoFacts?
}

/// Regex-only reader of an article page's metadata: the headline (`headline(head:tags:url:)`), `og:description`,
/// `article:published_time` / JSON-LD `datePublished` / `itemprop=datePublished`, `og:image`,
/// and the byline layers of `AuthorExtractor`. No DOM unless the byline needs one.
public enum PageMetadataParser {
    public static func parse(html: String, url: URL) -> PageMetadata {
        // Everything but the byline sits in the first part of the page.
        let head = String(html.prefix(250_000))
        let tags = MetaTags(head)
        var metadata = PageMetadata()
        metadata.title = headline(head: head, tags: tags, url: url)
        // Clip pages all carry the same slogan as description.
        metadata.summary = ProTVArchiveService.isVideoPage(url) ? nil : tags.value("og:description") ?? tags.value("description")
        let published = tags.value("article:published_time") ?? jsonLDDate(head) ?? itemprop(head, "datePublished")
            ?? printedLabel(head) ?? jsonLDDate(head, "\"uploadDate\"")
        if let published, let date = parseDate(published),
           let verified = ProTVArchiveService.settled(VerifiedDate(date: date, precision: precision(of: published)), of: url) {
            metadata.publishedAt = verified.date
            metadata.publishedPrecision = verified.precision
        }
        metadata.modifiedAt = (tags.value("article:modified_time") ?? tags.value("og:updated_time") ?? jsonLDDate(head, "\"dateModified\""))
            .flatMap(parseDate)
        // Never a store badge, logo or placeholder as the thumbnail.
        metadata.imageURL = ThumbnailExtractor.pageImage(head: head, tags: tags, baseURL: url)
        metadata.author = AuthorExtractor.author(html: html, url: url)
        metadata.video = VideoProbe.facts(html: html, url: url)
        return metadata
    }

    /// "2026-12-13T21:37:05+02:00" → .second, "…T21:37" → .minute, "2026-12-13" → .day.
    static func precision(of stamp: String) -> DatePrecision {
        if stamp.contains(/[T ]\d{1,2}:\d{2}:\d{2}/) { return .second }
        if stamp.contains(/[T ]\d{1,2}:\d{2}/) { return .minute }
        return RomanianDateParser.parse(stamp).map { DatePrecision($0.precision) } ?? .day
    }

    /// Folded text of what the article itself says: headline, description, byline, JSON-LD
    /// `articleBody` / `keywords`, meta keywords and the visible text of the page with its
    /// sidebars, menus and footer removed (so a "latest news" widget never counts as a mention).
    public static func ownText(html: String, metadata: PageMetadata) -> String {
        var parts = [metadata.title ?? "", metadata.summary ?? "", metadata.author ?? ""]
        let head = String(html.prefix(400_000))
        for match in head.matches(of: /"(?:articleBody|keywords|description|headline)"\s*:\s*"((?:[^"\\]|\\.)*)"/) {
            parts.append(String(match.output.1))
        }
        parts.append(meta(head, "keywords") ?? "")
        parts.append(meta(head, "news_keywords") ?? "")
        let main = ListingRegion.mainContent(head)
        parts.append(HTMLText.plainText(main))
        return RomanianText.normalize(parts.joined(separator: " "))
    }

    static func meta(_ html: String, _ name: String) -> String? {
        MetaTags(html).value(name)
    }

    /// The story's headline: of its JSON-LD `NewsArticle`, else its `<h1>`, else `og:title`,
    /// `twitter:title` or `<title>` without the outlet's name. When one of them is cut short, or lost
    /// its diacritics on the way, the same headline is taken from where it is whole.
    static func headline(head: String, tags: MetaTags, url: URL) -> String? {
        func clean(_ title: String) -> String { ProTVArchiveService.headline(cleanTitle(title), of: url) }
        let shared = (tags.value("og:title") ?? tags.value("twitter:title") ?? titleTag(head)).map(clean)
        let structured = structuredHeadline(head).map(clean)
        // Some pages keep the name of the site or of the section in the <h1>.
        let words = Set((RomanianText.normalize([shared, structured].compactMap { $0 }.joined(separator: " ")) + " " + ArticleStore.urlSlug(url)).split(separator: " ").filter { $0.count > 3 })
        let heading = ProTVRecovery.heading(head).map(clean).flatMap { heading -> String? in
            let own = RomanianText.normalize(heading).split(separator: " ").filter { $0.count > 3 }
            return !own.isEmpty && own.count(where: words.contains) * 2 >= own.count ? heading : nil
        }
        let known = [structured, heading, shared].compactMap { $0 }.filter { !$0.isEmpty }
        guard var best = known.first else { return nil }
        func folded(_ title: String) -> [Substring] { RomanianText.normalize(title).split(separator: " ") }
        func accents(_ title: String) -> Int { title.count { $0.isLetter && !$0.isASCII } }
        for other in known.dropFirst() {
            let mine = folded(best), its = folded(other)
            if mine == its {
                if accents(other) > accents(best) { best = other }
            } else if best.count >= 60 || best.hasSuffix("…") || best.hasSuffix("..."), let cut = mine.last, its.count >= mine.count,
                      its.starts(with: mine.dropLast()), its[mine.count - 1].hasPrefix(cut) {
                best = other
            }
        }
        return best
    }

    /// `headline` of the page's own `NewsArticle` (never of the stories it lists).
    static func structuredHeadline(_ html: String) -> String? {
        for script in MarkupScan.matches(of: /<script\b[^>]*application\/ld\+json[^>]*>(.*?)<\/script>/.dotMatchesNewlines().ignoresCase(),
                                         startingWith: "<script", in: html, limit: 40) {
            let text = String(script.output.1)
            guard text.utf8.firstRange(of: "\"headline\"".utf8) != nil,
                  text.contains(/"@type"\s*:\s*\[?\s*"(?:[A-Za-z]*Article|LiveBlogPosting)"/) else { continue }
            var headline: String?
            if let json = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) {
                headline = StructuredData.findArticle(in: json)?["headline"] as? String
            } else if let match = text.firstMatch(of: /"headline"\s*:\s*("(?:[^"\\]|\\.)*")/) {
                // A line break in a text further on makes the whole of it invalid, not the headline.
                headline = try? JSONDecoder().decode(String.self, from: Data(match.output.1.utf8))
            }
            if let title = headline.map(HTMLText.plainText), !title.isEmpty { return title }
        }
        return nil
    }

    static func titleTag(_ html: String) -> String? {
        guard let match = MarkupScan.matches(of: /<title[^>]*>(.*?)<\/title>/.dotMatchesNewlines().ignoresCase(), startingWith: "<title", in: html, limit: 1).first else { return nil }
        let title = HTMLText.plainText(String(match.output.1))
        return title.isEmpty ? nil : title
    }

    static func jsonLDDate(_ html: String, _ key: StaticString = "\"datePublished\"") -> String? {
        // `uploadDate`: Digi24's /video/ pages say when they were published only there.
        MarkupScan.matches(of: /"[A-Za-z]+"\s*:\s*"([^"]+)"/, startingWith: key, in: html, ignoringCase: false, limit: 1)
            .first.map { String($0.output.1) }
    }

    /// Agerpres prints its date only as text: "Data: 24-12-2026 14:32", and on the English and
    /// Hungarian pages "Date: 2026-12-24 15:15:16" / "Dátum: …".
    static func printedLabel(_ html: String) -> String? {
        guard ["Data:", "Date:", "Dátum:"].contains(where: { html.utf8.firstRange(of: $0.utf8) != nil }),
              let match = html.firstMatch(of: />\s*(?:Data|Date|Dátum):\s*(\d[\d\-. :]{9,18}\d)\s*</) else { return nil }
        return String(match.output.1)
    }

    static func itemprop(_ html: String, _ name: String) -> String? {
        guard MarkupScan.contains("itemprop=\"datePublished\"", in: html),
              let match = html.firstMatch(of: /<[^>]*itemprop="datePublished"[^>]*>/.ignoresCase()) else { return nil }
        let tag = String(match.output)
        return (tag.firstMatch(of: /content="([^"]+)"/) ?? tag.firstMatch(of: /datetime="([^"]+)"/)).map { String($0.output.1) }
    }

    /// Removes " - Știrile ProTV" style outlet suffixes.
    static func cleanTitle(_ title: String) -> String {
        for mark in [" | ", " - ", " – ", " — ", " • "] {
            guard let last = title.range(of: mark, options: .backwards), last.lowerBound > title.startIndex else { continue }
            let name = RomanianText.normalize(String(title[last.upperBound...])).replacing(" ", with: "")
            if outletNames.contains(name) { return String(title[..<last.lowerBound]).trimmingCharacters(in: .whitespaces) }
        }
        return title
    }

    private static let outletNames: Set<String> = [
        "stirileprotv", "stirileprotvro", "protv", "protvro", "digi24", "digi24ro", "digi24hd", "observator", "observatornews", "observatornewsro",
        "hotnews", "hotnewsro", "agerpres", "agerpresro", "kanald", "kanaldro", "stirilekanald", "stirilekanaldro",
    ]

    static func parseDate(_ string: String) -> Date? {
        // "24-12-2026 14:32" (day first) is never ISO.
        if string.prefixMatch(of: /\d{2}-\d{2}-\d{4}/) != nil { return RomanianDateParser.date(from: string) }
        if let date = try? Date(string, strategy: .iso8601) { return date }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) { return date }
        // "+0200" without a colon (Observator).
        let fixed = string.replacing(/([+-]\d{2})(\d{2})$/) { "\($0.output.1):\($0.output.2)" }
        return formatter.date(from: fixed) ?? RomanianDateParser.date(from: string)
    }
}

/// What reading one article page produced.
public struct HydrationResult: Sendable {
    /// The row with the page's facts applied (real headline, exact date, byline, thumbnail).
    public var article: Article
    /// With a relevance query: whether the article itself (headline, description, byline, body;
    /// never its sidebars) mentions every query word. nil when no query was given.
    public var mentionsQuery: Bool?
    /// The page's own byline ("none" = nil), for the negative byline cache.
    public var pageAuthor: String?
}

/// What became of one card's page (`ArticleHydrator.card`).
public enum CardReading: Sendable {
    case read(HydrationResult)
    /// Its site rests for a moment: to be asked again after that.
    case paused(until: Date)
    /// Neither the page nor a saved copy gave a headline.
    /// - `isGone`: the site no longer has it, so asking again helps little.
    case failed(isGone: Bool)
    /// Nobody waits for it any more.
    case cancelled
}

/// Rows whose page was not read.
public struct UnreadPages: Sendable, Equatable {
    /// The page did not load.
    public var failed: Set<String> = []
    /// Never asked for, or held back by a pause of its site: may be asked for again.
    public var postponed: Set<String> = []
    public var all: Set<String> { failed.union(postponed) }
}

/// Fills in what listings lack, for the rows on screen: the real headline of a sitemap entry
/// (whose title came from its URL slug), its exact publication date (a listing card that printed
/// none is `.unknown` and is never shown as "chiar acum"), summary, a real thumbnail (store
/// badges and logos replaced) and the journalist's name. At most 4 pages at once, 6 s each;
/// cancelling the calling task (new date, new query, leaving search) stops it. Each URL is
/// fetched once per session (once per query when relevance is checked).
public actor ArticleHydrator {
    private let client: any HTTPFetching
    private let maxConcurrent: Int
    private let perArticleTimeout: Duration
    /// Keeps the pace: of sites that ask for patience (stirileprotv.ro), or of every site.
    private let pacer: PacedFetcher?
    private let pacesEverySite: Bool
    private var attempted: Set<String> = []
    /// Longest wait of a row for a page of a site that rations them.
    static let patience: TimeInterval = 5
    /// Reads web.archive.org, for stories their site no longer has.
    private let savedCopy: (@Sendable (URL) async throws -> Data)?
    private var copiesPausedUntil = Date.distantPast
    /// Stories the archive never saved, or not with what their card lacks.
    private var uncopied: Set<URL> = []
    /// A story this old has had time to be saved, and its page does not change any more.
    static let copyAge: TimeInterval = 60 * 86_400
    /// Two cards, or two searches, never ask for the same page twice at once.
    private let cardPages = SingleFlight<URL, CardPage>()
    /// After the archive did not answer it is left alone this long.
    static let copiesPause: TimeInterval = 600

    public init(client: any HTTPFetching = HTTPClient(timeout: 6), maxConcurrent: Int = 4, perArticleTimeout: Duration = .seconds(6),
                pacer: PacedFetcher? = nil, pacesEverySite: Bool = false, savedCopy: (@Sendable (URL) async throws -> Data)? = nil) {
        self.client = client
        self.maxConcurrent = max(1, maxConcurrent)
        self.perArticleTimeout = perArticleTimeout
        self.pacer = pacer
        self.pacesEverySite = pacesEverySite
        self.savedCopy = savedCopy
    }

    /// Whether a row still needs its page read: slug headline, no verified date, no byline
    /// (when wanted), or no / a non-editorial thumbnail (when wanted).
    public static func needsHydration(_ article: Article, authors: Bool, images: Bool = false) -> Bool {
        article.isPlaceholderTitle || !article.hasVerifiedDate || (authors && article.author == nil && !ProTVArchiveService.isUnsigned(article))
            || (article.imageURL.map(PromoImageFilter.isPromo) ?? images)
    }

    /// Whether a row of a list is worth a page read. A site that rations its pages
    /// (stirileprotv.ro) is not asked for a byline alone: it comes when the story is opened, and
    /// the pages are left for searching.
    public static func listNeedsPage(_ article: Article, images: Bool = false) -> Bool {
        needsHydration(article, authors: !PacedFetcher.isSlow(article.url), images: images)
    }

    /// Whether its page may say at what time a story appeared, when only the day is known.
    public static func wantsExactTime(_ article: Article) -> Bool {
        article.effectiveDatePrecision <= .day && !(article.source == .protv && article.hasVerifiedDate && article.publishedAt < ProTVArchiveService.firstExactDay.start)
    }

    /// Reads the pages of `articles` (in order), delivering each improved copy as soon as it is known.
    public func hydrate(_ articles: [Article], authors: Bool = true, images: Bool = false,
                        onHydrated: @escaping @Sendable (Article) async -> Void) async {
        await hydrate(articles, authors: authors, images: images, relevance: nil) { result in
            await onHydrated(result.article)
        }
    }

    /// Reads the pages of `articles` in order (4 at once, 6 s each). Without `relevance`, only rows
    /// that `needsHydration`; with it, every given row is read once for that query and the result
    /// says whether the article really mentions it (search false-positive eviction).
    /// - Parameter isPatient: also reads the pages a site that rations them (stirileprotv.ro) only gives
    ///   after a wait. Otherwise they are left out: rows wait for no one, and opening the article reads
    ///   its page anyway.
    /// Returns the rows whose page was not read; the postponed ones may be asked for again.
    @discardableResult
    public func hydrate(_ articles: [Article], authors: Bool = true, images: Bool = false, relevance: SearchQuery?, isPatient: Bool = false,
                        onResult: @escaping @Sendable (HydrationResult) async -> Void) async -> UnreadPages {
        let key = relevance.map { "|" + SearchMatcher.terms($0.text).joined(separator: " ") + "|\($0.mode)" } ?? ""
        var seen = Set<String>()
        let queue = articles.filter { article in
            (relevance != nil || Self.needsHydration(article, authors: authors, images: images))
                && !attempted.contains(article.id + key) && seen.insert(article.id).inserted
        }
        guard !queue.isEmpty else { return UnreadPages() }
        for article in queue { attempted.insert(article.id + key) }
        let client = client, timeout = perArticleTimeout, pacer = pacer, pacesEverySite = pacesEverySite
        // Pages of a slow site come last: they must not hold up the others.
        let slow = pacer == nil ? [] : queue.filter { PacedFetcher.isSlow($0.url) }
        let ordered = slow.isEmpty ? queue : queue.filter { !PacedFetcher.isSlow($0.url) } + slow
        var unread = Set(queue.map(\.id)), postponed = Set<String>()
        enum Page: Sendable {
            case read(HydrationResult)
            case failed
            case postponed
        }
        await withTaskGroup(of: (String, Page).self) { group in
            var iterator = ordered.makeIterator()
            func addNext() {
                guard let article = iterator.next() else { return }
                group.addTask {
                    guard !Task.isCancelled else { return (article.id, .failed) }
                    var data: Data?
                    do {
                        if let pacer, pacesEverySite || PacedFetcher.isSlow(article.url) {
                            // What fills a row in comes after what finds stories.
                            @Sendable func page() async throws -> Data {
                                try await pacer.inTurn(article.url, as: isPatient ? .further : .visible, patience: isPatient ? .infinity : Self.patience) {
                                    try await client.data(from: article.url, within: timeout)
                                }
                            }
                            do {
                                data = try await page()
                            } catch HTTPClient.HTTPError.paused(let until) where isPatient {
                                // Whoever can wait goes on when the site's short pause is over.
                                try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow) + 1), tolerance: .seconds(2))
                                data = try await page()
                            }
                        } else {
                            data = try await client.data(from: article.url, within: timeout)
                        }
                    } catch is ProTVRequestPacer.Impatient {
                        return (article.id, .postponed)
                    } catch HTTPClient.HTTPError.paused {
                        return (article.id, .postponed)
                    } catch {}
                    guard let data, !data.isEmpty else { return (article.id, .failed) }
                    let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    return (article.id, .read(Self.result(html: html, for: article, relevance: relevance)))
                }
            }
            for _ in 0..<maxConcurrent { addNext() }
            while let (id, page) = await group.next() {
                switch page {
                case .read(let result):
                    unread.remove(id)
                    await onResult(result)
                case .postponed: postponed.insert(id)
                case .failed: break
                }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
        }
        // Pages never asked for, or not read by a cancelled pass, are read next time.
        attempted.subtract((Task.isCancelled ? unread : postponed).map { $0 + key })
        return UnreadPages(failed: unread.subtracting(postponed), postponed: postponed)
    }

    // MARK: One card

    private struct CardPage: Sendable {
        var html: String
        /// The saved copy it was read from, when the site no longer has the page.
        var copyURL: URL?
    }

    /// Reads the page of one card on screen (`SearchCardHydrationQueue`): from its site, and when that
    /// no longer has it (404, 410, or the homepage in its place), from the copy the Wayback Machine
    /// saved nearest to its date. The wait for a turn is not part of the time a page may take. An older
    /// story whose site has no page left for now is read from its copy as well, rather than shown
    /// without its headline and its author for a minute.
    /// - Parameter isAsked: the person pressed "Reîncearcă": the archive is asked again as well.
    public func card(_ article: Article, relevance: SearchQuery? = nil, isAsked: Bool = false) async -> CardReading {
        if isAsked {
            copiesPausedUntil = .distantPast
            uncopied.remove(article.url)
        }
        var isGone = article.archivedCopyURL != nil
        do {
            let page = try await cardPages.run(article.url) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.cardPage(of: article)
            }
            isGone = page.copyURL != nil
            guard var result = await Self.reading(page.html, of: article, relevance: relevance) else { return .failed(isGone: isGone) }
            if let copy = page.copyURL { result.article.archivedCopyURL = copy }
            return .read(result)
        } catch HTTPClient.HTTPError.paused(let until) {
            return .paused(until: until)
        } catch {
            if Task.isCancelled || FetchFailureKind(error) == .cancelled { return .cancelled }
            return .failed(isGone: isGone || HTTPClient.isGone(error))
        }
    }

    /// nil when the page has no headline to put in the place of the one made from the address.
    @concurrent private nonisolated static func reading(_ html: String, of article: Article, relevance: SearchQuery?) async -> HydrationResult? {
        let result = result(html: html, for: article, relevance: relevance)
        return result.article.isPlaceholderTitle ? nil : result
    }

    private func cardPage(of article: Article) async throws -> CardPage {
        if article.archivedCopyURL == nil {
            do {
                let html = try await livePage(article.url)
                if !Self.isElsewhere(html, for: article.url) { return CardPage(html: html) }
            } catch let error where HTTPClient.isGone(error) {
                // Gone from the site.
            } catch HTTPClient.HTTPError.paused(let until) {
                guard let html = await copy(insteadOf: article) else { throw HTTPClient.HTTPError.paused(until: until) }
                return CardPage(html: html)
            }
        }
        try Task.checkCancellation()
        guard let savedCopy, copiesPausedUntil <= .now else { throw HTTPClient.HTTPError.status(404) }
        let copy = article.archivedCopyURL ?? WaybackService.rawSnapshotURL(timestamp: WaybackCatalog.timestamp(article.publishedAt), original: article.url)
        do {
            let html = String(decoding: try await savedCopy(copy), as: UTF8.self)
            guard !Self.isElsewhere(html, for: article.url) else { throw HTTPClient.HTTPError.status(404) }
            return CardPage(html: html, copyURL: copy)
        } catch {
            // Never saved is an answer; anything else means the archive is not to be pressed.
            if !HTTPClient.isGone(error), !Task.isCancelled { copiesPausedUntil = .now.addingTimeInterval(Self.copiesPause) }
            throw Task.isCancelled ? CancellationError() : HTTPClient.HTTPError.status(404)
        }
    }

    /// The saved copy of a story whose site rests, when it says what the card lacks: the site signed its
    /// stories in more than one way over the years, and one that seems unsigned is better read there.
    private func copy(insteadOf article: Article) async -> String? {
        guard let savedCopy, copiesPausedUntil <= .now, !uncopied.contains(article.url), !Task.isCancelled,
              article.publishedAt.timeIntervalSinceNow < -Self.copyAge else { return nil }
        let copy = WaybackService.rawSnapshotURL(timestamp: WaybackCatalog.timestamp(article.publishedAt), original: article.url)
        do {
            let html = String(decoding: try await savedCopy(copy), as: UTF8.self)
            if !Self.isElsewhere(html, for: article.url), let read = await Self.reading(html, of: article, relevance: nil)?.article,
               read.author != nil || ProTVArchiveService.isUnsigned(read) { return html }
            uncopied.insert(article.url)
        } catch {
            guard !Task.isCancelled else { return nil }
            if HTTPClient.isGone(error) { uncopied.insert(article.url) } else { copiesPausedUntil = .now.addingTimeInterval(Self.copiesPause) }
        }
        return nil
    }

    private func livePage(_ url: URL) async throws -> String {
        let client = client, timeout = perArticleTimeout, pacer = pacer
        @Sendable func page() async throws -> Data {
            guard let pacer else { return try await client.data(from: url, within: timeout) }
            do {
                return try await pacer.inTurn(url, as: .visible, patience: Self.patience) { try await client.data(from: url, within: timeout) }
            } catch is ProTVRequestPacer.Impatient {
                // Its card waits, not its page: by then another one may be on screen.
                let wait = await ProTVRequestPacer.$urgency.withValue(.visible) { await pacer.expectedWait(for: url) }
                throw HTTPClient.HTTPError.paused(until: .now.addingTimeInterval(wait))
            }
        }
        let data: Data
        do {
            data = try await page()
        } catch let error where FetchFailureKind(error) == .transient {
            // A dropped connection or a slow answer says nothing about the story: once more.
            try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(500))
            data = try await page()
        }
        guard !data.isEmpty else { throw URLError(.zeroByteResource) }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// The answer is the homepage, or a section, the site sent the request to instead of the story.
    static func isElsewhere(_ html: String, for url: URL) -> Bool {
        if ProTVEcosystemRegistry.isAllowed(host: url.host()) { return ProTVRecovery.isElsewhere(html) }
        let head = String(html.prefix(100_000))
        guard let address = ListingPager(html: head, parameter: .page, path: "").canonical, let host = address.host() else { return false }
        guard SiteGate.site(of: address) == SiteGate.site(of: url), !host.isEmpty, !["", "/"].contains(url.path()) else { return false }
        if ["", "/"].contains(address.path()) { return true }
        // A story with a number whose page now names a section, without any: Digi24 sends old shows to
        // "Arhivă Bonton", which is no headline.
        return hasStoryNumber(url) && !hasStoryNumber(address)
    }

    /// Digi24, Observator and Kanal D end the address of every story with its number.
    private static func hasStoryNumber(_ url: URL) -> Bool {
        url.deletingPathExtension().lastPathComponent.utf8.reversed().prefix { (0x30...0x39).contains($0) }.count >= 5
    }

    /// Applies one fetched page to its row (and checks relevance when asked). Pure; tests use it.
    public static func result(html: String, for article: Article, relevance: SearchQuery?) -> HydrationResult {
        let metadata = PageMetadataParser.parse(html: html, url: article.url)
        var updated = apply(metadata, to: article)
        // An author archive lists the story under this journalist: a page signed by someone else
        // (co-authors, the editor on duty) does not undo that.
        if let relevance, relevance.mode == .author, let known = article.author,
           AuthorQueryResolver.matches(known, query: relevance.text), !AuthorQueryResolver.matches(updated.author, query: relevance.text) {
            updated.author = [known, updated.author.flatMap { AuthorNormalizer.isDesk($0) ? nil : $0 }].compactMap { $0 }.joined(separator: ", ")
        }
        // Its page was read: what it says from here on stands.
        updated.pendingAuthorVerification = nil
        // Signed by the desk, with the reporter credited in the text.
        if let relevance, relevance.mode == .author, updated.author.map(AuthorNormalizer.isDesk) ?? true, SignOff.credits(relevance.text, html: html, url: article.url) {
            updated.author = AuthorQueryResolver.typedName(relevance.text)
        }
        var mentions: Bool?
        if let relevance {
            mentions = RelevanceCheck.mentions(updated, pageText: PageMetadataParser.ownText(html: html, metadata: metadata), query: relevance)
        }
        return HydrationResult(article: updated, mentionsQuery: mentions, pageAuthor: AuthorNormalizer.normalize(metadata.author))
    }

    /// Forget failed attempts (Reîncearcă).
    public func reset() { attempted = [] }

    /// The article with the page's metadata applied.
    ///
    /// Dates: a row whose date is unknown takes the page's date outright (now verified). A row
    /// that only knows its day (sitemap estimate) or its minute takes the page's exact time when
    /// it is on the same Bucharest day or earlier (the listing carried an edit time), so a page's
    /// "updated" stamp never moves an article to a later day. A row made from an address alone has no
    /// date worth keeping either.
    public static func apply(_ metadata: PageMetadata, to article: Article) -> Article {
        // Everything a row made from an address says gives way to its page.
        let isStub = article.isPlaceholderTitle
        let headline = isStub ? metadata.title.flatMap { $0.count >= 8 || TitleQuality.resembles($0, article.url) ? $0 : nil } : nil
        let title = headline ?? article.title
        let summary = article.summary.isEmpty || (isStub && metadata.summary != nil) ? (metadata.summary ?? "") : article.summary
        var published = article.publishedAt
        var precision = article.datePrecision
        if let exact = metadata.publishedAt {
            let pagePrecision = metadata.publishedPrecision ?? .second
            if !article.hasVerifiedDate || (isStub && article.effectiveDatePrecision == .day && pagePrecision > .day) {
                published = exact
                precision = pagePrecision
            } else if CalendarDay(containing: exact) <= CalendarDay(containing: article.publishedAt),
                      pagePrecision >= article.effectiveDatePrecision || article.effectiveDatePrecision == .day {
                published = exact
                precision = pagePrecision
            }
        }
        let currentImage = article.imageURL.flatMap { PromoImageFilter.isPromo($0) ? nil : $0 }
        var updated = Article(
            id: article.id, source: article.source, title: title, summary: summary, url: article.url,
            imageURL: currentImage ?? metadata.imageURL, publishedAt: published,
            category: title == article.title ? article.category
                : CategoryClassifier.classify(source: article.source, rawCategory: article.rawCategory, url: article.url, title: title, summary: summary),
            rawCategory: article.rawCategory, isNoise: NoiseFilter.isNoise(title: title, rawCategory: article.rawCategory, url: article.url),
            author: article.author, previousTitle: article.previousTitle, previousSummary: article.previousSummary,
            contentUpdatedAt: article.contentUpdatedAt, datePrecision: precision, bodyUpdatedAt: article.bodyUpdatedAt,
            outletUpdatedAt: article.outletUpdatedAt, hasVideo: article.hasVideo, videoDuration: article.videoDuration,
            videoURL: article.videoURL, archivedCopyURL: article.archivedCopyURL,
            isSlugStub: headline == nil ? article.isSlugStub : false).withOutletUpdate(metadata.modifiedAt).withVideo(metadata.video)
        updated.taggedPerson = article.taggedPerson
        updated.hasPageImage = currentImage == nil ? nil : article.hasPageImage
        updated = updated.withAuthor(metadata.author)
        return updated
    }
}

/// Whether a search hit really is about the query, once its page is known.
///
/// Outlet search and topic pages can list unrelated stories (site-wide widgets); a hydrated hit
/// is kept only when its byline, headline, summary or own body mentions every query word
/// (diacritics and case ignored, word prefixes like the search itself).
public enum RelevanceCheck {
    public static func mentions(_ article: Article, pageText: String, query: SearchQuery) -> Bool {
        let unfiltered = query.wordsOnly
        // "Autori" / "După titlu": only that field counts; "Toate": any field or the body.
        if query.mode != .all { return SearchMatcher.matches(article, query: unfiltered) }
        if SearchMatcher.matches(article, query: SearchQuery(text: query.text, mode: .all, sort: query.sort, sources: [])) {
            return true
        }
        let terms = SearchMatcher.terms(query.text)
        guard !terms.isEmpty else { return true }
        return SearchMatcher.containsAll(terms, in: pageText)
    }
}
