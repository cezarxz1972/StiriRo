import Foundation

/// Exact LRU bookkeeping by count and byte cost (no storage). `MemoryImageCache` stores bitmaps
/// in an `NSCache`, whose limits are only hints; this ledger decides what must be evicted.
/// Platform-independent so its eviction rules are unit-tested on Linux too.
public struct CostLRU: Sendable, Equatable {
    public let totalCostLimit: Int
    public let countLimit: Int
    public private(set) var order: [String] = []
    private var costs: [String: Int] = [:]
    public private(set) var totalCost = 0

    public init(totalCostLimit: Int, countLimit: Int) {
        self.totalCostLimit = max(0, totalCostLimit)
        self.countLimit = max(1, countLimit)
    }

    public var count: Int { order.count }

    public func contains(_ key: String) -> Bool { costs[key] != nil }

    /// Records an insert (or replacement) and returns the keys to evict, oldest first. A single
    /// entry larger than the byte limit is kept alone rather than thrashing.
    public mutating func insert(_ key: String, cost: Int) -> [String] {
        remove(key)
        order.append(key)
        costs[key] = max(0, cost)
        totalCost += max(0, cost)
        var evicted: [String] = []
        while order.count > countLimit || (totalCost > totalCostLimit && order.count > 1) {
            let oldest = order.removeFirst()
            totalCost -= costs.removeValue(forKey: oldest) ?? 0
            evicted.append(oldest)
        }
        return evicted
    }

    /// Marks `key` as most recently used.
    public mutating func touch(_ key: String) {
        guard costs[key] != nil, let index = order.lastIndex(of: key), index != order.count - 1 else { return }
        order.remove(at: index)
        order.append(key)
    }

    public mutating func remove(_ key: String) {
        guard let cost = costs.removeValue(forKey: key) else { return }
        totalCost -= cost
        order.removeAll { $0 == key }
    }

    public mutating func removeAll() {
        order = []
        costs = [:]
        totalCost = 0
    }
}
