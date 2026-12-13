import Foundation

/// File-level cache housekeeping (Foundation only): size, TTL eviction, LRU size cap and stale
/// temporary files. Used by the image disk cache and by `CacheMaintenanceService`.
public enum CacheDirectoryJanitor {
    public struct Report: Sendable, Equatable {
        public var filesRemoved = 0
        public var bytesRemoved = 0
        public var bytesRemaining = 0
    }

    private static let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]

    /// Total size of the regular files directly inside `directory`.
    public static func totalBytes(_ directory: URL) -> Int {
        entries(directory).reduce(0) { $0 + $1.size }
    }

    /// Total size of everything below `directory` (recursive), e.g. WebKit's cache folders.
    public static func recursiveBytes(_ directory: URL) -> Int {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) else { return 0 }
        var total = 0
        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if values?.isDirectory != true { total += values?.fileSize ?? 0 }
        }
        return total
    }

    /// Deletes files not used (modified / touched) within `ttl`, then least-recently-used files
    /// until the directory is at most `maxBytes`.
    @discardableResult
    public static func evict(_ directory: URL, maxBytes: Int, ttl: TimeInterval?, now: Date = .now) -> Report {
        var report = Report()
        var files = entries(directory)
        if let ttl {
            let cutoff = now.addingTimeInterval(-ttl)
            files.removeAll { entry in
                guard entry.modified < cutoff else { return false }
                if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                    report.filesRemoved += 1
                    report.bytesRemoved += entry.size
                }
                return true
            }
        }
        var total = files.reduce(0) { $0 + $1.size }
        if total > maxBytes {
            files.sort { $0.modified < $1.modified }
            for entry in files where total > maxBytes {
                if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                    total -= entry.size
                    report.filesRemoved += 1
                    report.bytesRemoved += entry.size
                }
            }
        }
        report.bytesRemaining = max(0, total)
        return report
    }

    /// Removes files and folders below `root` older than `age`, except the names in `keeping`
    /// (e.g. the image cache folder, which has its own policy). Never touches anything outside
    /// `root`, so other apps' temporary files are safe.
    @discardableResult
    public static func removeStale(in root: URL, keeping: Set<String>, olderThan age: TimeInterval, now: Date = .now) -> Report {
        var report = Report()
        let cutoff = now.addingTimeInterval(-age)
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? []
        for item in items where !keeping.contains(item.lastPathComponent) {
            let values = try? item.resourceValues(forKeys: Set(keys))
            let modified = values?.contentModificationDate ?? .distantPast
            guard modified < cutoff else { continue }
            let size = values?.isDirectory == true ? recursiveBytes(item) : (values?.fileSize ?? 0)
            if (try? FileManager.default.removeItem(at: item)) != nil {
                report.filesRemoved += 1
                report.bytesRemoved += size
            }
        }
        return report
    }

    private struct Entry {
        var url: URL
        var size: Int
        var modified: Date
    }

    private static func entries(_ directory: URL) -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? []
        return files.compactMap { file in
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isDirectory != true else { return nil }
            return Entry(url: file, size: values.fileSize ?? 0, modified: values.contentModificationDate ?? .distantPast)
        }
    }
}
