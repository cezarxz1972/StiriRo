import Foundation

/// One section, show, project or older corner of stirileprotv.ro: what its stories' addresses look
/// like and where its own archive is.
public struct ProTVSubsite: Identifiable, Hashable, Sendable {
    /// How the filter groups them.
    public enum Category: String, Sendable, CaseIterable, Identifiable {
        case news, magazine, show, project, local, bulletin, legacy
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .news: "Știri"
            case .magazine: "Magazin"
            case .show: "Emisiuni"
            case .project: "Proiecte"
            case .local: "Știri locale"
            case .bulletin: "Jurnale"
            case .legacy: "Secțiuni vechi"
            }
        }
    }

    /// Stable: stored with every indexed story (`catalog.subsite_id`). Never reuse one.
    public let id: String
    public let displayName: String
    /// Its front page.
    public let baseURL: URL
    /// Its listing, newest first, with "{page}" for the page number; nil when it has none.
    public let archivePathPattern: String?
    /// The sitemap that names its stories, when there is one.
    public let sitemapHint: String?
    public let category: Category
    /// No longer written to; its stories are all in the archive.
    public let isLegacy: Bool
    /// Its archive is a list of clips, not of stories.
    public let isVideoVertical: Bool
    /// Beginnings of its stories' paths ("/show-buzz/film-tv"), without the closing slash.
    public let pathPrefixes: [String]
    /// Hosts that belong to it alone ("vremea.stirileprotv.ro").
    public let hosts: [String]

    public init(id: String, displayName: String, baseURL: URL, archivePathPattern: String?, sitemapHint: String? = nil, category: Category,
                isLegacy: Bool = false, isVideoVertical: Bool = false, pathPrefixes: [String], hosts: [String] = []) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.archivePathPattern = archivePathPattern
        self.sitemapHint = sitemapHint
        self.category = category
        self.isLegacy = isLegacy
        self.isVideoVertical = isVideoVertical
        self.pathPrefixes = pathPrefixes
        self.hosts = hosts
    }

    /// Page `page` of its archive.
    public func archiveURL(page: Int) -> URL? {
        guard let archivePathPattern else { return nil }
        let path = page > 1 ? archivePathPattern.replacing("{page}", with: String(page))
            : String(archivePathPattern.prefix { $0 != "?" })
        return URL(string: ProTVArchiveService.base + path)
    }
}

/// Every part of the Știrile ProTV site, checked address by address in December 2026 against its
/// menus, `/sitemap.html`, `/sitemap-categories.xml` and 12,384 pages of "Ultimele știri" (July 2008
/// to today). A story belongs to the part with the longest matching address; stories published at
/// the root of the site (`/titlul-stirii.html`, some in every year) belong to none.
///
/// Only the newsroom's own hosts count. protv.md is another newsroom, and the partner sites linked
/// from its pages (adevarul.ro, sport.ro, voyo.ro…) are not part of it either.
public enum ProTVEcosystemRegistry {
    // MARK: Hosts

    /// The newsroom's own hosts. The last four only redirect to a section today; old links use them.
    public static let hosts: Set<String> = [
        "stirileprotv.ro", "www.stirileprotv.ro", "m.stirileprotv.ro", "amp.stirileprotv.ro", "vremea.stirileprotv.ro", "ibani.stirileprotv.ro",
        "ilikeit.stirileprotv.ro", "rss.stirileprotv.ro", "incont.stirileprotv.ro", "video.stirileprotv.ro", "sport.stirileprotv.ro", "romaniateiubesc.stirileprotv.ro",
    ]

    public static func isAllowed(host: String?) -> Bool {
        guard var host = host?.lowercased() else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        return hosts.contains(host)
    }

    /// An address on the newsroom's own hosts that does not lead elsewhere (`/redirect?url=…`).
    public static func isAllowed(_ url: URL) -> Bool {
        guard isAllowed(host: url.host()), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        guard url.query() != nil, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return true }
        return !items.contains { item in
            guard let value = item.value, value.contains("//"), let target = URL(string: value)?.host() else { return false }
            return !isAllowed(host: target)
        }
    }

    // MARK: The registry

    public static let all: [ProTVSubsite] = {
        func part(_ id: String, _ name: String, _ path: String, _ category: ProTVSubsite.Category, also: [String] = [], archive: String? = nil,
                  listed: Bool = true, hosts: [String] = [], sitemap: String? = "/sitemap/{yyyy}.{MM}.xml", legacy: Bool = false, video: Bool = false) -> ProTVSubsite {
            ProTVSubsite(id: id, displayName: name, baseURL: URL(string: "\(ProTVArchiveService.base)\(path)/") ?? NewsSource.protv.homepageURL,
                         archivePathPattern: listed ? "\(archive ?? path)/?page={page}" : nil, sitemapHint: sitemap, category: category,
                         isLegacy: legacy, isVideoVertical: video, pathPrefixes: [path] + also, hosts: hosts)
        }
        let show = "/emisiuni-integrale"
        return [
            // Știri
            part("actualitate", "Actualitate", "/stiri/actualitate", .news),
            part("politic", "Politică", "/stiri/politic", .news, also: ["/alegeri-europarlamentare", "/alegeri-prezidentiale", "/alegeri-parlamentare", "/alegeri-locale"]),
            part("international", "Internațional", "/stiri/international", .news),
            part("financiar", "Financiar", "/stiri/financiar", .news),
            part("social", "Social", "/stiri/social", .news),
            part("sanatate", "Sănătate", "/stiri/sanatate", .news),
            part("stiinta", "Știință", "/stiri/stiinta", .news),
            part("sport", "Sport", "/stiri/sport", .news),
            part("justitie", "Justiție", "/justitie", .news, also: ["/stiri/justitie"]),
            part("educatie", "Educație", "/educatie", .news, also: ["/stiri/educatie", "/stiri/bacalaureat", "/stiri/evaluare-nationala"]),
            part("vremea", "Vremea", "/stiri/vremea", .news, hosts: ["vremea.stirileprotv.ro"]),
            part("auto", "Auto", "/stiri/auto", .news),
            part("travel", "Travel", "/stiri/travel", .news, also: ["/stiri/romania-pitoreasca", "/stiri/10-locuri-de-vazut"]),
            part("cultura", "Cultură", "/cultura", .news),
            part("divers", "Diverse", "/divers", .news, also: ["/stiri/diverse"]),
            part("punct-si-de-la-capat", "Punct. Și de la capăt", "/stiri/punct-si-de-la-capat", .news),
            part("special", "Știrile ProTV Special", "/stiri/stirileprotv-special", .news, also: ["/stiri/special"]),

            // Magazin
            part("show-buzz", "Show Buzz", "/show-buzz", .magazine),
            part("entertainment", "Mondene", "/show-buzz/entertainment", .magazine),
            part("film-tv", "Film și TV", "/show-buzz/film-tv", .magazine),
            part("muzica", "Muzică", "/show-buzz/muzica", .magazine),
            part("horoscop", "Horoscop", "/show-buzz/horoscop", .magazine),
            part("romanii-au-talent", "Românii au talent", "/show-buzz/romanii-au-talent", .magazine),
            part("socant", "Șocant", "/socant", .magazine),
            part("bizar", "Bizar", "/bizar", .magazine, also: ["/stiri/bizar"]),
            part("fun", "Fun", "/show-buzz/fun", .magazine, legacy: true),
            part("divertisment", "Divertisment", "/divertisment", .magazine, listed: false, legacy: true),
            part("fashion", "Fashion", "/fashion", .magazine, listed: false, legacy: true),
            part("femei", "Femei", "/femei", .magazine, listed: false, legacy: true),
            part("masini", "Mașini", "/masini", .magazine, listed: false, legacy: true),
            part("food-travel", "Food & Travel", "/food-travel", .magazine, listed: false, legacy: true),
            part("top10", "Top 10", "/top10", .magazine, listed: false, legacy: true),

            // Emisiuni
            part("romania-te-iubesc", "România, te iubesc!", "/romania-te-iubesc", .show,
                 also: ["\(show)/romania-te-iubesc", "/emisiuni/romania-te-iubesc", "/video/romania-te-iubesc"], archive: "\(show)/romania-te-iubesc"),
            part("inspectorul-pro", "Inspectorul PRO", "/stiri/inspectorul-pro", .show, also: ["\(show)/inspectorul-pro", "/video/inspectorul-pro", "/emisiuni/inspectorul-pro"]),
            part("ilikeit", "iLikeIT", "/stiri/ilikeit", .show, also: ["\(show)/ilikeit", "/ilikeit", "/video/ilikeit", "/emisiuni/ilikeit"], hosts: ["ilikeit.stirileprotv.ro"]),
            part("i-like-ai", "I like AI", "/stiri/i-like-ai", .show, also: ["\(show)/i-like-ai", "/ilikeit/chatgpt"]),
            part("ibani", "iBani", "/stiri/ibani", .show, also: ["\(show)/ibani", "/video/ibani"], hosts: ["ibani.stirileprotv.ro"]),
            part("doctor-de-bine", "Doctor de bine", "/stiri/doctor-de-bine", .show, also: ["\(show)/doctor-de-bine", "/video/doctor-de-bine"]),
            part("medicina-extraordinara", "Sănătos Acasă", "/medicina-extraordinara", .show, also: ["\(show)/medicina-extraordinara"]),
            part("interviurile", "Interviurile Știrile ProTV", "/stiri/interviurile-stirileprotv", .show, also: ["\(show)/interviurile-stirileprotv"]),
            part("biz-power", "BIZ POWER", "\(show)/biz-power", .show, also: ["/stiri/biz-power"]),
            part("deep-dive", "Dive Deep", "\(show)/deep-dive", .show, also: ["/stiri/deep-dive", "/stiri/dive-deep"]),
            part("conectat-la-romania", "Conectat la România", "/stiri/conectat-la-romania", .show, also: ["\(show)/conectat-la-romania"]),
            part("cafea-cu-visuri", "Cafea cu visuri", "\(show)/cafea-cu-visuri", .show, also: ["/stiri/cafea-cu-visuri"]),
            part("emisiuni", "Emisiuni integrale", show, .show, also: ["/emisiuni"]),

            // Proiecte
            part("economisire-investitii", "Economisire și investiții", "/economisire-investitii", .project),
            part("eu-romania", "EURomânia", "/stiri/eu-romania", .project, also: ["\(show)/eu-romania", "/stiri/fonduri-ue", "\(show)/eu-yes-la-vot"]),
            part("pro-verde", "Pro Verde", "/stiri/pro-verde", .project, also: ["\(show)/pro-verde"]),
            part("viitor-cu-clasa", "Viitor cu clasă", "\(show)/viitor-cu-clasa", .project, also: ["/stiri/viitor-cu-clasa"]),
            part("protvnews", "PRO TV NEWS", "/protvnews", .project, also: ["/stiri/protvnews"]),
            part("my-impact", "myImpact", "/my-impact", .project, also: ["/stiri/my-impact"]),
            part("campanii", "Campanii", "/campanii", .project),
            part("csid", "Ce se întâmplă, doctore?", "/csid", .project, also: ["/stiri/csid"]),
            part("desteapta-te-romania", "Deșteaptă-te, România!", "/stiri/desteapta-te-romania", .project),
            part("incendiu-in-colectiv", "Incendiul din Colectiv", "/stiri/incendiu-in-colectiv", .project),
            part("cartea", "Omul care aduce cartea", "/stiri/omul-care-aduce-cartea", .project),

            // Știri locale
            part("arad", "Arad", "/stiri/arad", .local, legacy: true),
            part("ardeal", "Ardeal", "/stiri/ardeal", .local, legacy: true),
            part("bihor", "Bihor", "/stiri/bihor", .local, legacy: true),
            part("caras-severin", "Caraș-Severin", "/stiri/caras-severin", .local, legacy: true),
            part("hunedoara", "Hunedoara", "/stiri/hunedoara", .local, legacy: true),
            part("timis", "Timiș", "/stiri/timis", .local, legacy: true),
            part("locale", "Alte știri locale", "/locale", .local, legacy: true),

            // Jurnale
            part("ora-7", "Știrile dimineții", "/video/stirile-diminetii", .bulletin, also: ["/video/stirile-ora-7-00"], sitemap: "/sitemap-video.xml", video: true),
            part("ora-13", "Știrile de la 13:00", "/video/stirile-ora-13-00", .bulletin, sitemap: "/sitemap-video.xml", video: true),
            part("ora-17", "Știrile de la 17:00", "/video/stirile-ora-17-00", .bulletin, sitemap: "/sitemap-video.xml", video: true),
            part("ora-19", "Știrile de la 19:00", "/video/stirile-ora-19-00", .bulletin, sitemap: "/sitemap-video.xml", video: true),
            part("video", "Arhiva video", "/video", .bulletin, archive: "/video/arhiva", sitemap: "/sitemap-video.xml", video: true),
            part("programe-inregistrate", "Programe înregistrate", "/programe-inregistrate", .bulletin, legacy: true),

            // Secțiuni vechi: their lists are gone, their stories are on "Ultimele știri".
            part("special-vechi", "Special (2009–2019)", "/special", .legacy, legacy: true),
            part("exclusiv", "Exclusiv", "/exclusiv", .legacy, also: ["/exclusiv-online"], listed: false, legacy: true),
            part("eveniment", "Eveniment", "/stiri/eveniment", .legacy, listed: false, legacy: true),
            part("economie", "Economie", "/stiri/economie", .legacy, also: ["/stiri/economic"], listed: false, legacy: true),
            part("meteo", "Meteo", "/stiri/meteo", .legacy, listed: false, legacy: true),
            part("incont", "InCont", "/incont", .legacy, listed: false, hosts: ["incont.stirileprotv.ro"], legacy: true),
            part("lbin", "Galerii foto vechi", "/lbin", .legacy, listed: false, legacy: true),
        ]
    }()

    private static let byID: [String: ProTVSubsite] = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    private static let byPrefix: [String: ProTVSubsite] = Dictionary(all.flatMap { part in part.pathPrefixes.map { ($0, part) } }, uniquingKeysWith: { first, _ in first })
    private static let byHost: [String: ProTVSubsite] = Dictionary(all.flatMap { part in part.hosts.map { ($0, part) } }, uniquingKeysWith: { first, _ in first })

    public static func subsite(id: String) -> ProTVSubsite? { byID[id] }

    /// The part of the site a story belongs to; nil for stories at the root and for other sites.
    public static func subsite(for url: URL) -> ProTVSubsite? {
        guard isAllowed(host: url.host()) else { return nil }
        var parts = url.path().split(separator: "/", omittingEmptySubsequences: true)
        // The headline itself is no section.
        if parts.last?.hasSuffix(".html") == true { parts.removeLast() }
        while !parts.isEmpty {
            if let found = byPrefix["/" + parts.joined(separator: "/").lowercased()] { return found }
            parts.removeLast()
        }
        return url.host().flatMap { byHost[$0.lowercased()] }
    }

    /// The parts for the filter, by group.
    public static var groups: [(category: ProTVSubsite.Category, subsites: [ProTVSubsite])] {
        ProTVSubsite.Category.allCases.map { category in (category, all.filter { $0.category == category }) }
    }

    /// How many of these stories each part has; a part counts what is filed under it too.
    public static func counts(in articles: some Sequence<Article>) -> [String: Int] {
        var counts: [String: Int] = [:]
        for article in articles where article.source == .protv {
            guard let id = subsite(for: article.url)?.id else { continue }
            counts[id, default: 0] += 1
            for other in enclosing[id] ?? [] { counts[other, default: 0] += 1 }
        }
        return counts
    }

    /// "Inspectorul PRO", "iLikeIT, iBani" or "3 microsite-uri"; nil when none is chosen.
    public static func title(of ids: Set<String>) -> String? {
        let chosen = all.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return nil }
        return chosen.count > 2 ? "\(chosen.count) microsite-uri" : chosen.map(\.displayName).joined(separator: ", ")
    }

    /// The parts a part is filed under: "Horoscop" is in "Show Buzz".
    private static let enclosing: [String: Set<String>] = Dictionary(uniqueKeysWithValues: all.map { part in
        (part.id, Set(all.filter { other in
            other.id != part.id && part.pathPrefixes.contains { path in other.pathPrefixes.contains { path.hasPrefix($0 + "/") } }
        }.map(\.id)))
    })

    /// The chosen parts with everything filed under them: "Show Buzz" also means its horoscope.
    public static func including(_ ids: Set<String>) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        return ids.union(all.filter { !(enclosing[$0.id] ?? []).isDisjoint(with: ids) }.map(\.id))
    }

    /// Whether a story belongs to one of the chosen parts (none chosen: to any).
    public static func contains(_ url: URL, in ids: Set<String>) -> Bool {
        guard !ids.isEmpty else { return true }
        guard let id = subsite(for: url)?.id else { return false }
        return ids.contains(id) || !(enclosing[id] ?? []).isDisjoint(with: ids)
    }
}

extension Article {
    /// The part of the Știrile ProTV site this story was published in.
    public var subsite: ProTVSubsite? { source == .protv ? ProTVEcosystemRegistry.subsite(for: url) : nil }

    /// "Știrile ProTV · Inspectorul PRO"; just the outlet's name for everyday news and other outlets.
    public var outletLabel: String {
        guard let subsite, subsite.category != .news else { return source.displayName }
        return "\(source.displayName) · \(subsite.displayName)"
    }
}
