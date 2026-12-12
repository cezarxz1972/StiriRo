import Foundation

/// Stemmed token sets of an article, used for similarity.
struct TextFingerprint: Sendable {
    let title: Set<String>
    let full: Set<String>

    init(article: Article) {
        title = RomanianText.stems(article.title)
        let lead = article.summary.split(separator: " ").prefix(40).joined(separator: " ")
        full = title.union(RomanianText.stems(lead))
    }
}
