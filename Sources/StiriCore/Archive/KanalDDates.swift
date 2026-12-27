import Foundation

/// Which dates in Kanal D's sitemaps are publication dates.
///
/// The files (`sitemap_2022.xml.gz`, `sitemap_actualitate.xml.gz`) list a story under its **last
/// edit**: measured in December 2026, half of the 17,936 stories in the file of 2022 had been
/// published on another day, many of them years before. The number at the end of an address tells
/// them apart without opening a page. Numbers are given in order, so a story existed before every
/// story with a higher number, and cannot be newer than the oldest date among those.
///
/// When that day is the day of the entry, the date stands. When it is an earlier one, the story was
/// either edited later or written earlier and published later (both are common), and only its page
/// knows: the entry keeps no date, and is never shown as if it had one.
enum KanalDDates {
    static func isListed(_ url: URL) -> Bool { url.host() == "cdn.knd.ro" }

    static func settled(_ entries: [SitemapEntry]) -> [SitemapEntry] {
        var numbered: [(index: Int, id: Int, date: Date)] = []
        for (index, entry) in entries.enumerated() {
            if let date = entry.date, let id = DateArchiveProvider.articleID(entry.url) { numbered.append((index, id, date)) }
        }
        guard let earliest = numbered.map(\.date).min() else { return entries }
        numbered.sort { ($0.id, $0.date) > ($1.id, $1.date) }
        var result = entries, oldest = Date.distantFuture
        // The file starts with the edits of its first day, among them stories of earlier years:
        // nothing older is there to compare with, only the numbers of the day itself.
        let opening = CalendarDay(containing: earliest)
        var first: [(index: Int, id: Int)] = []
        for (index, id, date) in numbered {
            oldest = min(oldest, date)
            if date != oldest, CalendarDay(containing: date) != CalendarDay(containing: oldest) { result[index].date = nil }
            if date < opening.nextStart { first.append((index, id)) }
        }
        if let band = DateArchiveProvider.idBand(first.map(\.id)) {
            for (index, id) in first where !band.contains(id) { result[index].date = nil }
        }
        return result
    }
}
