import Foundation

/// Small wrapper around `URLSession` with conditional GET support.
public struct HTTPClient: Sendable {
    public enum Response: Sendable {
        case notModified
        case data(Data, HTTPValidators)
    }

    public enum HTTPError: Error, Sendable, LocalizedError {
        case status(Int)
        case notHTTP

        public var errorDescription: String? {
            switch self {
            case .status(let code): "Serverul a răspuns cu codul \(code)."
            case .notHTTP: "Răspuns invalid de la server."
            }
        }
    }

    public static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15"

    private let session: URLSession

    public init(timeout: TimeInterval = 15) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.httpAdditionalHeaders = [
            "User-Agent": Self.userAgent,
            "Accept-Language": "ro-RO,ro;q=0.9,en;q=0.5",
        ]
        session = URLSession(configuration: configuration)
    }

    public func get(_ url: URL, validators: HTTPValidators? = nil) async throws -> Response {
        var request = URLRequest(url: url)
        if let etag = validators?.etag {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        if let lastModified = validators?.lastModified {
            request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HTTPError.notHTTP }
        if http.statusCode == 304 { return .notModified }
        guard (200..<300).contains(http.statusCode) else { throw HTTPError.status(http.statusCode) }
        let newValidators = HTTPValidators(
            etag: http.value(forHTTPHeaderField: "ETag"),
            lastModified: http.value(forHTTPHeaderField: "Last-Modified")
        )
        return .data(data, newValidators)
    }

    public func getData(_ url: URL) async throws -> Data {
        switch try await get(url) {
        case .data(let data, _): data
        case .notModified: Data()
        }
    }
}
