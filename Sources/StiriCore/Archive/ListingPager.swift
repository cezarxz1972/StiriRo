import Foundation

/// What a listing page says about its own paging, read from its links ("1 2 3 … 105 ›").
///
/// This is how the end of an archive is known: counting the cards on a page guesses wrong whenever
/// a card is of a kind the parser skips.
public struct ListingPager: Sendable, Equatable {
    /// Highest page number linked.
    public var last: Int?
    /// The page's canonical address, when it has one.
    public var canonical: URL?

    /// - Parameters:
    ///   - parameter: the page parameter of the outlet's listing ("page" or "p").
    ///   - path: last component of the listing's own path; links to other listings do not count.
    public init(html: String, parameter: Parameter, path: String) {
        let matches = switch parameter {
        case .page: MarkupScan.matches(of: /page=(\d{1,5})/, startingWith: "page=", in: html)
        case .p: MarkupScan.matches(of: /p=(\d{1,5})/, startingWith: "p=", in: html)
        }
        var highest: Int?
        let wanted = path.lowercased().removingPercentEncoding ?? path.lowercased()
        for match in matches {
            let start = match.range.lowerBound
            guard start > html.startIndex, "?&;".contains(html[html.index(before: start)]), let number = Int(match.output.1) else { continue }
            let before = html[(html.index(start, offsetBy: -300, limitedBy: html.startIndex) ?? html.startIndex)..<start]
            guard let quote = before.lastIndex(where: { $0 == "\"" || $0 == "'" }) else { continue }
            let link = before[quote...].lowercased()
            guard wanted.isEmpty || (link.removingPercentEncoding ?? link).contains(wanted) else { continue }
            highest = max(highest ?? 0, number)
        }
        // Observator links only the pages nearby and says the total in its title ("Pagina 1 din 47").
        if let total = MarkupScan.matches(of: /agina \d+ din (\d{1,5})/, startingWith: "agina ", in: html, limit: 3).first.flatMap({ Int($0.output.1) }) {
            highest = max(highest ?? 0, total)
        }
        last = highest
        canonical = MarkupScan.matches(of: /<link\b[^>]*>/.ignoresCase(), startingWith: "<link", in: html, limit: 60).lazy
            .map(\.output).first { $0.contains("canonical") }
            .flatMap { $0.firstMatch(of: /href="([^"]+)"/) }.flatMap { URL(string: String($0.output.1)) }
    }

    public enum Parameter: Sendable, Equatable { case page, p }
}
