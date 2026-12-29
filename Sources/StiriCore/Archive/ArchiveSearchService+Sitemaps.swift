import Foundation

/// Sitemap files as a way through an outlet's archive: the ones already on this Mac first, at no
/// cost, then a few of the others at every step. Which file was read is remembered one by one, so a
/// file that did not answer is neither lost nor asked for over and over: it gets one more chance
/// after all the others.
extension ArchiveSearchService {
    /// Files looked through at once when they are on this Mac.
    private static let storedAtOnce = 24

    private typealias File = (volume: SitemapVolume, url: URL)

    private enum FileAnswer: Sendable {
        case stories([Article])
        /// The outlet has no such file, or it is still empty.
        case nothing
        /// Not on this Mac.
        case notStored
        case paused(until: Date)
        case failed
    }

    /// What the plan's files on this Mac hold, a couple of years at a time; nil when they have nothing
    /// (more) to say.
    func readStored(_ plan: ArchivePlan, cursor: inout ArchiveCursor, source: NewsSource, period: ArchiveDateFilter, deep: Bool, now: Date) async -> Reading? {
        for index in plan.routes.indices {
            let route = plan.routes[index]
            guard case .sitemaps(let volumes, _) = route.kind, deep || !route.isDeep, route.standsInFor == nil else { continue }
            var position = cursor.positions[index]
            guard !position.isDone, !position.needsDownloads else { continue }
            var left = Self.files(of: volumes, except: position.files)[...]
            while !left.isEmpty, !Task.isCancelled {
                let batch = Array(left.prefix(Self.storedAtOnce))
                left = left.dropFirst(Self.storedAtOnce)
                let answers = await read(batch, words: route.words, source: source, now: now, isStoredOnly: true)
                guard !Task.isCancelled else { return nil }
                var read: [SitemapVolume] = [], articles: [Article] = []
                for file in batch {
                    guard case .stories(let found) = answers[file.url] else { continue }
                    position.files.insert(file.url)
                    read.append(file.volume)
                    articles += found.filter { Self.isWithin(period, $0) }
                }
                if Self.files(of: volumes, except: position.files).isEmpty { position.isDone = true }
                cursor.positions[index] = position
                guard articles.isEmpty else {
                    cursor.positions[index].found += articles.count
                    return Reading(articles: articles, note: Self.note(read, of: volumes, done: position.files))
                }
            }
            cursor.positions[index].needsDownloads = true
        }
        return nil
    }

    func readSitemaps(_ volumes: [SitemapVolume], perStep: Int, words: [String], source: NewsSource, period: ArchiveDateFilter,
                      position: inout ArchiveCursor.Position, now: Date) async -> ReadingResult {
        let left = volumes.filter { !$0.urls.allSatisfy(position.files.contains) }
        guard !left.isEmpty else {
            position.isDone = true
            return .success(Reading(articles: [], hasNothing: true))
        }
        let late = position.lateFiles
        func isLate(_ volume: SitemapVolume) -> Bool { volume.urls.contains(where: late.contains) }
        let batch = Array((left.filter { !isLate($0) } + left.filter(isLate)).prefix(perStep))
        var files = Self.files(of: batch, except: position.files)
        var answers: [URL: FileAnswer] = [:]
        if source == .protv {
            // As many as the site's pace lets leave now: what the first ones hold is shown before the
            // others are waited for.
            var asked = 0
            while asked < files.count, !Task.isCancelled {
                let start = asked, all = files
                // The stories found this way show only their address until their page was read: those on
                // screen get theirs before the next month is asked for.
                let (next, found) = await ProTVRequestPacer.$urgency.withValue(max(.months, ProTVRequestPacer.urgency)) {
                    let isBusy = await client.expectedWait(for: all[start].url) > 0
                    guard !isBusy || start == 0 else { return ([File](), [URL: FileAnswer]()) }
                    let next = Array(all[start...].prefix(isBusy ? 1 : 2))
                    return (next, await self.read(next, words: words, source: source, now: now, isStoredOnly: false))
                }
                guard !next.isEmpty else { break }
                asked += next.count
                answers.merge(found) { $1 }
            }
            files = Array(files.prefix(asked))
            position.asked += asked
        } else {
            answers = await read(files, words: words, source: source, now: now, isStoredOnly: false)
        }
        guard !Task.isCancelled else { return .failure(FetchOutcome.cancelledReason) }

        var read: [SitemapVolume] = [], failed: [URL] = [], articles: [Article] = [], pause: Date?
        for file in files {
            switch answers[file.url] {
            case .stories(let found):
                read.append(file.volume)
                articles += found.filter { Self.isWithin(period, $0) }
                position.files.insert(file.url)
            case .nothing: position.files.insert(file.url)
            case .paused(let until): pause = max(pause ?? until, until)
            case .failed, .notStored, nil: failed.append(file.url)
            }
        }
        // Held back as a whole: nothing counts against any file.
        if read.isEmpty, let pause { return .paused(until: pause) }
        for url in failed where position.lateFiles.insert(url).inserted == false { position.files.insert(url) }
        if volumes.allSatisfy({ $0.urls.allSatisfy(position.files.contains) }) { position.isDone = true }
        if read.isEmpty, !failed.isEmpty { return .failure(await refusal(for: failed.first) ?? Self.noAnswer) }
        return .success(Reading(articles: articles, note: Self.note(read, of: volumes, done: position.files)))
    }

    /// Four files at a time; each is matched as it is read, and only its matches are kept.
    private func read(_ files: [File], words: [String], source: NewsSource, now: Date, isStoredOnly: Bool) async -> [URL: FileAnswer] {
        let sitemaps = sitemaps
        return await withTaskGroup(of: (URL, FileAnswer).self) { group in
            var queue = files.makeIterator()
            func addNext() {
                guard let (volume, url) = queue.next() else { return }
                group.addTask {
                    let closedSince = volume.closedSince(now: now)
                    let wanted: @Sendable (SitemapEntry) -> Bool = { SitemapMatcher.matches($0, words: words) }
                    do {
                        let entries: [SitemapEntry]
                        if isStoredOnly {
                            guard let stored = await sitemaps.storedEntries(url, closedSince: closedSince, now: now, where: wanted) else { return (url, .notStored) }
                            entries = stored
                        } else {
                            entries = try await sitemaps.read(url, closedSince: closedSince, now: now, where: wanted)
                        }
                        return (url, .stories(SitemapMatcher.articles(from: entries, volume: volume, source: source)))
                    } catch HTTPClient.HTTPError.paused(let until) {
                        return (url, .paused(until: until))
                    } catch {
                        // On its first day a month's file may still be missing or empty.
                        let isNew = volume.first == CalendarDay(containing: now) && (error as? URLError)?.code == .cannotParseResponse
                        return (url, HTTPClient.isGone(error) || isNew ? .nothing : .failed)
                    }
                }
            }
            for _ in 0..<4 { addNext() }
            var answers: [URL: FileAnswer] = [:]
            while let (url, answer) = await group.next() {
                answers[url] = answer
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
            return answers
        }
    }

    private static func files(of volumes: [SitemapVolume], except read: Set<URL>) -> [File] {
        volumes.flatMap { volume in volume.urls.filter { !read.contains($0) }.map { (volume, $0) } }
    }

    static func isWithin(_ period: ArchiveDateFilter, _ article: Article) -> Bool {
        period == .allTime || !article.hasVerifiedDate || period.contains(article.publishedAt)
    }

    /// "arhiva sep – dec 2021, 4 din 12 luni": what was just read, and how much of the period is done.
    private static func note(_ read: [SitemapVolume], of all: [SitemapVolume], done: Set<URL>) -> String? {
        guard let first = read.map(\.first).min(), let last = read.map(\.last).max() else { return nil }
        let note = "arhiva \(span(first, last))"
        guard all.count > 1, all.allSatisfy({ $0.first.year == $0.last.year && $0.first.month == $0.last.month }) else { return note }
        return "\(note), \(all.count { $0.urls.allSatisfy(done.contains) }) din \(all.count) luni"
    }

    /// "sep – dec 2021", "2023".
    static func span(_ first: CalendarDay, _ last: CalendarDay) -> String {
        let names = CalendarDay.shortMonthNames
        if first.year != last.year { return "\(first.year)–\(last.year)" }
        if first.month == 1, last.month == 12 { return String(first.year) }
        return first.month == last.month ? "\(names[first.month - 1]) \(first.year)" : "\(names[first.month - 1]) – \(names[last.month - 1]) \(first.year)"
    }

    /// Observator's 25 files hold 10,000 stories each in the order of their ids. What each covers
    /// is read from its first few entries (16 KB), once per launch.
    func observatorArchive(now: Date) async -> [SitemapVolume]? {
        if let observatorVolumes { return observatorVolumes }
        guard let index = try? await client.data(from: DateArchiveProvider.observatorIndex) else { return nil }
        let files = DateArchiveProvider.observatorArticleSitemaps(fromIndex: index)
        guard !files.isEmpty else { return nil }
        let client = client
        let starts = await withTaskGroup(of: (Int, Date?).self) { group in
            var queue = files.makeIterator()
            func addNext() {
                guard let file = queue.next() else { return }
                group.addTask {
                    let head = try? await client.prefix(file.url, maxBytes: 16_384)
                    return (file.number, head.flatMap { DateArchiveProvider.representativeStart(of: SitemapParser.entries($0)) })
                }
            }
            for _ in 0..<3 { addNext() }
            var found: [Int: Date] = [:]
            while let (number, start) = await group.next() {
                if let start { found[number] = start }
                if Task.isCancelled { group.cancelAll(); break }
                addNext()
            }
            return found
        }
        guard !Task.isCancelled, !starts.isEmpty else { return nil }
        // The first file gathers everything from before 2020 under later edit dates.
        var volumes: [SitemapVolume] = []
        var last = CalendarDay(containing: now)
        for file in files.reversed() {
            let start = file.number == files.first?.number ? CalendarDay(year: ArchiveDateFilter.earliestYear, month: 1, day: 1)
                : starts[file.number].map(CalendarDay.init(containing:))
            guard let first = start, first <= last else { continue }
            volumes.append(SitemapVolume(urls: [file.url], first: first, last: last))
            last = first
        }
        observatorVolumes = volumes
        return volumes
    }
}
