import CryptoKit
import Foundation

/// Compressed image bytes on disk with an LRU size cap (100 MB by default).
public actor DiskImageCache {
    private let directory: URL
    private let byteLimit: Int
    private var writesSinceTrim = 0

    public init(directory: URL, byteLimit: Int = 100 * 1024 * 1024) {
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

    public func store(_ data: Data, for url: URL) {
        try? data.write(to: fileURL(for: url), options: .atomic)
        writesSinceTrim += 1
        if writesSinceTrim >= 25 {
            writesSinceTrim = 0
            trim()
        }
    }

    /// Deletes least-recently-used files until the directory is under the byte limit.
    public func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: .skipsHiddenFiles
        ) else { return }

        var entries = files.compactMap { file -> (URL, Int, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > byteLimit else { return }
        entries.sort { $0.2 < $1.2 }
        for (file, size, _) in entries where total > byteLimit {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func totalBytes() -> Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    private func fileURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let name = digest.map { String($0, radix: 16).leftPadded() }.joined()
        return directory.appending(path: name)
    }
}

private extension String {
    func leftPadded() -> String { count == 1 ? "0" + self : self }
}
