import Foundation

/// Health of one outlet after the last refresh.
enum SourceStatus: Equatable {
    case unknown
    case ok(articleCount: Int)
    /// Fetch failed; cached articles are shown instead.
    case offline(message: String, cachedCount: Int)
}
