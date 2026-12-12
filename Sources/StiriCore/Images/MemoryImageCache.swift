import Foundation
import Synchronization

/// Decoded-thumbnail cache, strictly capped (20 MB / 40 images by default).
///
/// Storage is an `NSCache` (so the system can still discard it under pressure), but
/// `NSCache` treats its limits as hints, so an LRU ledger enforces them exactly.
public final class MemoryImageCache: Sendable {
    private struct Ledger {
        var order: [String] = []
        var costs: [String: Int] = [:]
        var totalCost = 0
    }

    private let cache = NSCacheBox()
    private let ledger = Mutex(Ledger())
    public let totalCostLimit: Int
    public let countLimit: Int

    public init(totalCostLimit: Int = 20 * 1024 * 1024, countLimit: Int = 40) {
        self.totalCostLimit = totalCostLimit
        self.countLimit = countLimit
        cache.configure(totalCostLimit: totalCostLimit, countLimit: countLimit)
    }

    public func image(forKey key: String) -> DecodedImage? {
        guard let image = cache.object(forKey: key) else {
            ledger.withLock { forget(key, in: &$0) }
            return nil
        }
        ledger.withLock { ledger in
            if let index = ledger.order.firstIndex(of: key) {
                ledger.order.remove(at: index)
                ledger.order.append(key)
            }
        }
        return image
    }

    public func insert(_ image: DecodedImage, forKey key: String) {
        let evicted: [String] = ledger.withLock { ledger in
            forget(key, in: &ledger)
            ledger.order.append(key)
            ledger.costs[key] = image.cost
            ledger.totalCost += image.cost
            var evicted: [String] = []
            while ledger.order.count > countLimit || (ledger.totalCost > totalCostLimit && ledger.order.count > 1) {
                let oldest = ledger.order.removeFirst()
                ledger.totalCost -= ledger.costs.removeValue(forKey: oldest) ?? 0
                evicted.append(oldest)
            }
            return evicted
        }
        cache.setObject(image, forKey: key, cost: image.cost)
        evicted.forEach(cache.removeObject)
    }

    public func removeAll() {
        ledger.withLock { $0 = Ledger() }
        cache.removeAll()
    }

    public var count: Int { ledger.withLock { $0.order.count } }
    public var totalCost: Int { ledger.withLock { $0.totalCost } }

    private func forget(_ key: String, in ledger: inout Ledger) {
        guard let cost = ledger.costs.removeValue(forKey: key) else { return }
        ledger.totalCost -= cost
        ledger.order.removeAll { $0 == key }
    }
}

/// `NSCache` is documented as thread-safe.
private final class NSCacheBox: @unchecked Sendable {
    private let cache = NSCache<NSString, DecodedImage>()

    func configure(totalCostLimit: Int, countLimit: Int) {
        cache.totalCostLimit = totalCostLimit
        cache.countLimit = countLimit
    }

    func object(forKey key: String) -> DecodedImage? { cache.object(forKey: key as NSString) }
    func setObject(_ image: DecodedImage, forKey key: String, cost: Int) { cache.setObject(image, forKey: key as NSString, cost: cost) }
    func removeObject(_ key: String) { cache.removeObject(forKey: key as NSString) }
    func removeAll() { cache.removeAllObjects() }
}
