import Foundation

/// Bounded memory of things that failed, so they are not retried over and over: permanent
/// failures (404, not an image, a page without a photo) are remembered for hours, transient ones for
/// a couple of minutes.
struct NegativeCache<Key: Hashable & Sendable>: Sendable {
    static var permanentTTL: TimeInterval { 6 * 3600 }
    static var transientTTL: TimeInterval { 2 * 60 }

    private let capacity: Int
    private var expiry: [Key: Date] = [:]

    init(capacity: Int = 400) { self.capacity = max(1, capacity) }

    func contains(_ key: Key, now: Date = .now) -> Bool { (expiry[key] ?? .distantPast) > now }

    mutating func insert(_ key: Key, permanent: Bool, now: Date = .now) {
        if expiry.count >= capacity, expiry[key] == nil {
            expiry = expiry.filter { $0.value > now }
            if expiry.count >= capacity, let oldest = expiry.min(by: { $0.value < $1.value })?.key { expiry[oldest] = nil }
        }
        expiry[key] = now.addingTimeInterval(permanent ? Self.permanentTTL : Self.transientTTL)
    }

    mutating func remove(_ key: Key) { expiry[key] = nil }
    mutating func removeAll() { expiry = [:] }
}
