import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StiriCore

// sim <name> <period: 2021 | 2020-2023 | all> <sources: protv,digi24 | all> <seconds> [store dir] 
let args = CommandLine.arguments
let started = Date.now
func say(_ text: String) { FileHandle.standardOutput.write(Data((String(format: "%6.1f  ", Date.now.timeIntervalSince(started)) + text + "\n").utf8)) }

let wire: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { request in
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = request.url?.host()?.contains("archive.org") == true ? 25 : 20
    config.httpAdditionalHeaders = ["User-Agent": HTTPClient.userAgent, "Accept-Language": "ro-RO,ro;q=0.9,en;q=0.5",
                                    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.9,*/*;q=0.8"]
    let begin = Date.now
    do {
        let (data, response) = try await Wire.session.data(for: request)
        let http = response as? HTTPURLResponse
        await MainActor.run { say("  HTTP \(http?.statusCode ?? 0)\(http?.value(forHTTPHeaderField: "cf-mitigated").map { " cf-" + $0 } ?? "") \(data.count / 1024) KB \(String(format: "%.1f", Date.now.timeIntervalSince(begin)))s \(request.url!.absoluteString)") }
        return (data, response)
    } catch {
        let text = Task.isCancelled ? "cancelled" : "\((error as NSError).code)"
        await MainActor.run { say("  HTTP error \(text) \(request.url!.absoluteString)") }
        throw error
    }
}
/// The app's own name for web.archive.org, with every request logged.
struct Saved: HTTPFetching {
    let client: HTTPClient
    func get(_ url: URL, validators: HTTPValidators?, policy: HTTPClient.FetchPolicy) async throws -> HTTPClient.Response {
        .data(try await client.getData(url, headers: ["User-Agent": WaybackCatalog.userAgent]), HTTPValidators())
    }
}
func out(_ t: String) { FileHandle.standardOutput.write(Data((t + "\n").utf8)) }
enum Wire {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 45
        config.httpMaximumConnectionsPerHost = 4
        config.httpAdditionalHeaders = ["User-Agent": HTTPClient.userAgent, "Accept-Language": "ro-RO,ro;q=0.9,en;q=0.5",
                                        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.9,*/*;q=0.8"]
        return URLSession(configuration: config, delegate: HTTPClient.RedirectPolicy(), delegateQueue: nil)
    }()
}

func period(_ text: String) -> ArchiveDateFilter {
    let parts = text.split(separator: "-").compactMap { Int($0) }
    return parts.count == 2 ? .customRange(from: CalendarDay(year: parts[0], month: 1, day: 1)!, to: CalendarDay(year: parts[1], month: 12, day: 31)!)
        : parts.count == 1 ? .year(parts[0]) : .allTime
}

/// sim session x x <seconds per period> "Name;2020,2021;protv" ...
/// As a person does it: the name letter by letter, then "Autori", then one period after another.
@MainActor func session(_ model: SearchModel, limit: Double, steps: [String]) async throws {
    let day = DateFormatter(); day.dateFormat = "yyyy-MM-dd HH:mm"; day.timeZone = TimeZone(identifier: "Europe/Bucharest")
    var table: [String] = []
    for step in steps {
        let parts = step.split(separator: ";").map(String.init), name = parts[0]
        model.update(text: "")
        for count in 1...name.count {
            model.update(text: String(name.prefix(count)))
            try await Task.sleep(for: .milliseconds(count % 7 == 0 ? 600 : 180))
        }
        try await Task.sleep(for: .seconds(2))
        say(">>> \(name), Autori, \(parts[2])")
        model.setMode(.author)
        let one = NewsSource.builtIn.first { $0.rawValue == parts[2] }
        model.selectSource(one)
        for text in parts[1].split(separator: ",").map(String.init) {
            try await Task.sleep(for: .seconds(2))
            model.setPeriod(period(text))
            say(">>> \(name) \(text)")
            let from = Date.now
            var last = -1, first: Double?, asked = 0.0, quiet = 0
            while Date.now.timeIntervalSince(from) < limit, quiet < 3 {
                try await Task.sleep(for: .milliseconds(500))
                asked = Date.now.timeIntervalSince(from)
                if model.results.count > 0, first == nil { first = asked }
                if model.results.count != last { last = model.results.count; say("    \(name) \(text): \(last) results after \(String(format: "%.0f", asked)) s") }
                quiet = model.isSearchingRemote || asked < 2 ? 0 : quiet + 1
            }
            var years: [Int: Int] = [:]
            for a in model.results { years[CalendarDay(containing: a.publishedAt).year, default: 0] += 1 }
            let bad = model.results.filter { !AuthorQueryResolver.matches($0.author, query: name) }.count
            let md = model.results.filter { ProTVArchiveService.isForeign($0.url) }.count, slug = model.results.filter(\.isPlaceholderTitle).count, undated = model.results.filter { !$0.hasVerifiedDate }.count
            let state = model.sourceProgress[one ?? .protv]
            let line = "\(name) | \(text) | \(parts[2]) | \(model.results.count) (\(years.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "))) | first \(first.map { String(format: "%.0f s", $0) } ?? "never"), stop \(String(format: "%.0f s", asked))\(model.isSearchingRemote ? "+" : "") | no byline \(bad), protv.md \(md), slug \(slug), undated \(undated) | \(state.map { "\($0.state)" } ?? "-")\(state?.limitedUntil.map { " paused \(Int($0.timeIntervalSinceNow)) s" } ?? "")"
            say("<<< " + line)
            table.append(line)
            for a in model.results.prefix(2) { out("       \(day.string(from: a.publishedAt)) | \(a.author ?? "nil") | \(a.title.prefix(100)) | img \(a.imageURL != nil) | \(a.url.absoluteString)") }
        }
    }
    out("=== TABLE")
    table.forEach(out)
}

@MainActor func run() async throws {
    let name = args[1], when = args[2], which = args[3], limit = Double(args[4])!
    let folder = URL(filePath: args.count > 5 && name != "session" ? args[5] : NSTemporaryDirectory() + "sim-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let store = try ArticleStore(fileURL: folder.appending(path: "s.sqlite"))
    let plain = HTTPClient(timeout: 10, gate: .shared, transport: wire)
    let paced = PacedFetcher(client: plain)
    let pages = PageCache(client: paced, directory: folder.appending(path: "Pages"))
    let wayback = PageCache(client: Saved(client: HTTPClient(timeout: 40, gate: .shared, transport: wire)), directory: folder.appending(path: "Pages"))
    let recovery = ProTVRecovery(pages: paced) { try await wayback.data(from: $0) }
    let sitemaps = SitemapDiskCache(directory: folder.appending(path: "Sitemaps"), client: PacedFetcher(client: plain, interval: 0))
    let archive = DateArchiveService(sitemaps: sitemaps, store: store, protv: ProTVArchive(client: pages, store: store, sitemaps: sitemaps, recovery: recovery))
    let service = makeService(pages: pages, sitemaps: sitemaps, store: store, recovery: recovery, plain: plain)
    let model = SearchModel(store: store, service: service, dateService: archive,
                            hydrator: ArticleHydrator(client: plain, maxConcurrent: 6, perArticleTimeout: .seconds(12), pacer: paced, pacesEverySite: true,
                                                      savedCopy: { try await wayback.data(from: $0) }))
    if name == "saved" {
        // Saved author pages, read by the app's own code.
        for (source, address, year) in [(NewsSource.protv, "https://stirileprotv.ro/autor/adriana-stere-1-1-1/", 2021), (.protv, "https://stirileprotv.ro/autor/adriana-stere-1-1-1/", 2022),
                                        (.protv, "https://stirileprotv.ro/autor/adriana-stere-1-1-1/", 2023), (.digi24, "https://www.digi24.ro/autor/ioana-coman", 2021)] {
            let copies = await recovery.captures(of: URL(string: address)!, from: .literal(year, 1, 1), to: .literal(year, 12, 31).adding(days: 120), now: .now)
            out("<<< saved \(address) \(year): \(copies.count) copies")
            for copy in ArchiveSearchService.spread(copies, over: 4) {
                guard let html = await recovery.page(copy, now: .now) else { out("      \(copy.timestamp): not given"); continue }
                var route = ArchiveRoute(label: "x", kind: .sitemaps([], perStep: 1))
                route.author = source == .protv ? "Adriana Stere" : "Ioana Coman"
                let stories = ArchiveSearchService.savedStories(on: html, route: route, source: source)
                let days = stories.map { CalendarDay(containing: $0.publishedAt).iso }
                out("      \(copy.timestamp): \(stories.count) stories, \(days.min() ?? "-") to \(days.max() ?? "-"), \(stories.first?.author ?? "-"): \(stories.first?.title ?? "-")")
            }
        }
        exit(0)
    }
    if name == "session" {
        try await session(model, limit: limit, steps: Array(args.dropFirst(5)))
        exit(0)
    }
    model.setMode(.author)
    model.setPeriod(period(when))
    if which != "all", let one = NewsSource.builtIn.first(where: { $0.rawValue == which }) { model.selectSource(one) }
    model.update(text: name)
    var last = "", quiet = 0
    var firstAt: Double?
    while Date.now.timeIntervalSince(started) < limit {
        try await Task.sleep(for: .milliseconds(500))
        if !model.results.isEmpty, firstAt == nil { firstAt = Date.now.timeIntervalSince(started) }
        let chips = NewsSource.builtIn.map { s -> String in
            let st = model.sourceProgress[s]
            return "\(s.rawValue):\(st.map { "\($0.state)" }?.prefix(46) ?? "-")/\(st?.pagesFetched ?? 0)p/\(st?.resultCount ?? 0)r/\(model.countsBySource[s] ?? 0)"
        }.joined(separator: " ")
        let line = "results \(model.results.count) undecided \(model.undecidedCount)/\(model.outcome.undecided.count) \(chips)"
        if line != last { say(line); last = line }
        quiet = model.isSearchingRemote || !model.hydratingIDs.isEmpty || model.undecidedCount > 0 ? 0 : quiet + 1
        if quiet > 8 { break }
    }
    out("=== \(name) · \(when) · \(which): \(model.results.count) results, first after \(firstAt.map { String(format: "%.1f s", $0) } ?? "never"), total \(String(format: "%.0f", Date.now.timeIntervalSince(started))) s, line: \(model.progressLine)")
    var count: [String: Int] = [:]
    for a in model.results { count["\(a.source.rawValue) \(CalendarDay(containing: a.publishedAt).year)", default: 0] += 1 }
    out("by outlet and year: " + count.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
    let bad = model.results.filter { !AuthorQueryResolver.matches($0.author, query: name) || ProTVArchiveService.isForeign($0.url) || !$0.hasVerifiedDate || $0.isPlaceholderTitle }
    out("not matching author / foreign / undated / slug title: \(bad.count)")
    let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd HH:mm"; formatter.timeZone = TimeZone(identifier: "Europe/Bucharest")
    var shown: [String: Int] = [:]
    for a in model.results {
        let key = "\(a.source.rawValue) \(CalendarDay(containing: a.publishedAt).year)"
        shown[key, default: 0] += 1
        if shown[key]! > 3 { continue }
        out("  \(a.source.rawValue) | \(formatter.string(from: a.publishedAt)) | \(a.author ?? "nil") | \(a.title.prefix(90)) | \(a.url.absoluteString)")
    }
    exit(0)
}
try await run()
