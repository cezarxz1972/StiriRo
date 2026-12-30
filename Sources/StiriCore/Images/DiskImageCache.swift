import CryptoKit
import Foundation

/// Compressed image bytes on disk with an LRU size cap (25 MB by default) and a 3-day TTL:
/// a thumbnail not shown for three days is deleted at the next trim.
public actor DiskImageCache {
    public static let defaultByteLimit = 25 * 1024 * 1024
    public static let defaultTTL: TimeInterval = 3 * 24 * 3600

    private let directory: URL
    private var byteLimit: Int
    private let ttl: TimeInterval
    private var writesSinceTrim = 0

    public init(directory: URL, byteLimit: Int = DiskImageCache.defaultByteLimit, ttl: TimeInterval = DiskImageCache.defaultTTL) {
        self.ttl = ttl
        self.directory = directory
        self.byteLimit = byteLimit
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public static func defaultDirectory() -> URL {
        URL.cachesDirectory.appending(path: "StiriRO/Images", directoryHint: .isDirectory)
    }

    public func data(for url: URL) -> Data? {
        let file = fileURL(for: url)
        guard let data = try? Data(contentsOf: file) else { return nil }
        // Touch for LRU ordering.
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path(percentEncoded: false))
        return data
    }

    public func contains(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: url).path(percentEncoded: false))
    }

    public func store(_ data: Data, for url: URL) {
        try? data.write(to: fileURL(for: url), options: .atomic)
        writesSinceTrim += 1
        if writesSinceTrim >= 25 {
            writesSinceTrim = 0
            trim()
        }
    }

    /// Deletes thumbnails unused for longer than the TTL, then least-recently-used files until
    /// the directory is under the byte limit. Returns files removed.
    @discardableResult
    public func trim(now: Date = .now) -> Int {
        CacheDirectoryJanitor.evict(directory, maxBytes: byteLimit, ttl: ttl, now: now).filesRemoved
    }

    /// Applies a new ceiling (Settings › Stocare) and trims to it.
    @discardableResult
    public func trim(maxBytes: Int, now: Date = .now) -> Int {
        byteLimit = min(maxBytes, Self.defaultByteLimit)
        return trim(now: now)
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func totalBytes() -> Int {
        CacheDirectoryJanitor.totalBytes(directory)
    }

    private func fileURL(for url: URL) -> URL { directory.appending(path: Self.fileName(for: url)) }

    /// SHA-256 of the whole address, never of the file name alone.
    static func fileName(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String($0, radix: 16).leftPadded() }.joined()
    }
}

private extension String {
    func leftPadded() -> String { count == 1 ? "0" + self : self }
}
