import Foundation

/// Conditional-request values per URL: a small in-memory copy in front of the `http_validators`
/// table, so a page is asked for with `If-None-Match` / `If-Modified-Since` and an unchanged one
/// costs a 304 instead of a download and a parse.
public actor HTTPValidatorCache {
    private let store: ArticleStore?
    private var values: [String: HTTPValidators] = [:]

    public init(store: ArticleStore? = nil) { self.store = store }

    public func validators(for url: URL) async -> HTTPValidators? {
        let key = url.absoluteString
        if let known = values[key] { return known.isEmpty ? nil : known }
        let stored = await store?.httpValidators(for: [url])[url]
        values[key] = stored ?? HTTPValidators()
        return stored
    }

    public func record(_ validators: HTTPValidators, for url: URL) async {
        let key = url.absoluteString
        guard values[key] != validators else { return }
        values[key] = validators
        await store?.storeHTTPValidators([url: validators])
    }
}
