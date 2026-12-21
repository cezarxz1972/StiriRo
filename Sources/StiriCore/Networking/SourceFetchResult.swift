import Foundation

/// Outcome of refreshing one outlet's feed.
public enum SourceFetchResult: Sendable {
    case fresh([Article])
    /// The server confirmed nothing changed since the last fetch (HTTP 304).
    case notModified
    case failed(String)
    /// The request was stopped before the outlet answered: its previous state stands.
    case cancelled
}

/// Everything one refresh produced.
public struct FeedSnapshot: Sendable {
    public var results: [NewsSource: SourceFetchResult]
    public var homepageSlugs: [NewsSource: [String]]
    public var validators: [NewsSource: HTTPValidators]
    /// How each outlet was served this time (primary / fallback / generic, status, count).
    public var health: [NewsSource: SourceHealthSnapshot] = [:]

    public init(
        results: [NewsSource: SourceFetchResult] = [:],
        homepageSlugs: [NewsSource: [String]] = [:],
        validators: [NewsSource: HTTPValidators] = [:]
    ) {
        self.results = results
        self.homepageSlugs = homepageSlugs
        self.validators = validators
    }
}
