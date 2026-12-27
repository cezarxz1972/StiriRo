import Foundation
import StiriCore

/// Health of one outlet after the last refresh.
enum SourceStatus: Equatable {
    case unknown
    case ok(articleCount: Int)
    /// Fetch failed; cached articles are shown instead.
    case offline(message: String, cachedCount: Int)

    var isOffline: Bool {
        if case .offline = self { true } else { false }
    }

    /// The site refuses automatic requests until a person passes a check in a browser.
    var needsBrowserCheck: Bool {
        if case .offline(let message, _) = self { message.contains(HTTPClient.HTTPError.browserCheckReason) } else { false }
    }
}
