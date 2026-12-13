import Foundation
import Synchronization

/// Decoded-thumbnail cache, strictly capped (20 MB / 40 images by default).
///
/// Storage is an `NSCache` (so the system can still discard it under pressure), but
/// `NSCache` treats its limits as hints, so an LRU ledger enforces them exactly.
public final class MemoryImageCache: Sendable {
    private let cache = NSCacheBox()
    private let ledger: Mutex<CostLRU>
    public let totalCostLimit: Int
    public let countLimit: Int

    public init(totalCostLimit: Int = 20 * 1024 * 1024, countLimit: Int = 40) {
        self.totalCostLimit = totalCostLimit
        self.countLimit = countLimit
        ledger = Mutex(CostLRU(totalCostLimit: totalCostLimit, countLimit: countLimit))
        cache.configure(totalCostLimit: totalCostLimit, countLimit: countLimit)
    }

    public func image(forKey key: String) -> DecodedImage? {
        guard let image = cache.object(forKey: key) else {
            // The system discarded it (NSCache under pressure): forget it too.
            ledger.withLock { $0.remove(key) }
            return nil
        }
        ledger.withLock { $0.touch(key) }
        return image
    }

    public func insert(_ image: DecodedImage, forKey key: String) {
        let evicted = ledger.withLock { $0.insert(key, cost: image.cost) }
        cache.setObject(image, forKey: key, cost: image.cost)
        evicted.forEach(cache.removeObject)
    }

    public func removeAll() {
        ledger.withLock { $0.removeAll() }
        cache.removeAll()
    }

    public var count: Int { ledger.withLock { $0.count } }
    public var totalCost: Int { ledger.withLock { $0.totalCost } }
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
