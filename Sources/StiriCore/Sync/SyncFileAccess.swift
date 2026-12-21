import Foundation

/// The sync file as found on disk.
public struct SyncFileContents: Sendable {
    /// nil when there is no file yet.
    public var current: Data?
    /// Other versions iCloud kept because two Macs wrote at once.
    public var conflicts: [(url: URL, data: Data)] = []
    /// Size and modification date at the time of reading.
    public var stamp: String?

    public init(current: Data?, conflicts: [(url: URL, data: Data)] = [], stamp: String? = nil) {
        self.current = current
        self.conflicts = conflicts
        self.stamp = stamp
    }
}

/// Reads and replaces one file, blocking the calling thread. Touches disk only when called:
/// no presenter, watcher or timer exists in between.
public protocol SyncFileAccess: Sendable {
    func read(_ file: URL) throws -> SyncFileContents
    /// Atomically replaces the file, unless it changed since `stamp` was taken. The conflict
    /// versions in `merged` are then settled.
    func write(_ data: Data, to file: URL, stamp: String?, merged: [URL]) throws
}

extension SyncFileAccess {
    static var maximumBytes: Int { 64 * 1024 * 1024 }

    static func stamp(_ file: URL) -> String? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false)) else { return nil }
        let date = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\((attributes[.size] as? NSNumber)?.intValue ?? 0)@\(date)"
    }

    static func checkedData(_ file: URL) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        guard ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= maximumBytes else { throw SyncError.fileTooLarge }
        return try Data(contentsOf: file)
    }
}

/// Plain file access (tests, folders no other process coordinates).
public struct PlainSyncFileAccess: SyncFileAccess {
    public init() {}

    public func read(_ file: URL) throws -> SyncFileContents {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else { return SyncFileContents(current: nil) }
        let stamp = Self.stamp(file)
        return SyncFileContents(current: try Self.checkedData(file), stamp: stamp)
    }

    public func write(_ data: Data, to file: URL, stamp: String?, merged: [URL]) throws {
        guard Self.stamp(file) == stamp else { throw SyncError.changedMeanwhile }
        do {
            try data.write(to: file, options: .atomic)
        } catch {
            throw SyncError.writeFailed(error.localizedDescription)
        }
    }
}

#if os(macOS)
/// Coordinated access, so iCloud Drive and other sync clients never see (or upload) half a file.
/// A file that is still in the cloud is downloaded by the coordinated read, for 30 s at most.
public struct CoordinatedSyncFileAccess: SyncFileAccess {
    public init() {}

    private static let timeout: TimeInterval = 30

    /// `NSFileCoordinator.cancel()` may be called from any thread.
    private final class Canceller: @unchecked Sendable {
        private let coordinator: NSFileCoordinator
        init(_ coordinator: NSFileCoordinator) { self.coordinator = coordinator }
        func cancel() { coordinator.cancel() }
    }

    private func coordinated(_ body: (NSFileCoordinator, inout NSError?) -> Void) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        let canceller = Canceller(coordinator)
        let deadline = DispatchWorkItem { canceller.cancel() }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.timeout, execute: deadline)
        defer { deadline.cancel() }
        var failure: NSError?
        body(coordinator, &failure)
        if failure != nil { throw SyncError.unavailable }
    }

    public func read(_ file: URL) throws -> SyncFileContents {
        let manager = FileManager.default
        let placeholder = file.deletingLastPathComponent().appending(path: ".\(file.lastPathComponent).icloud")
        guard manager.fileExists(atPath: file.path(percentEncoded: false)) || manager.fileExists(atPath: placeholder.path(percentEncoded: false)) else {
            return SyncFileContents(current: nil)
        }
        if manager.isUbiquitousItem(at: file) { try? manager.startDownloadingUbiquitousItem(at: file) }
        var result: Result<SyncFileContents, any Error>?
        try coordinated { coordinator, failure in
            coordinator.coordinate(readingItemAt: file, options: [], error: &failure) { url in
                result = Result {
                    let stamp = Self.stamp(url)
                    let current = try Self.checkedData(url)
                    let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
                    let conflicts = versions.compactMap { version in (try? Self.checkedData(version.url)).map { (url: version.url, data: $0) } }
                    return SyncFileContents(current: current, conflicts: conflicts, stamp: stamp)
                }
            }
        }
        switch result {
        case .success(let contents): return contents
        case .failure(let error as SyncError): throw error
        case .failure, nil: throw SyncError.unavailable
        }
    }

    public func write(_ data: Data, to file: URL, stamp: String?, merged: [URL]) throws {
        var result: Result<Void, any Error>?
        try coordinated { coordinator, failure in
            coordinator.coordinate(writingItemAt: file, options: .forReplacing, error: &failure) { url in
                result = Result {
                    guard Self.stamp(url) == stamp else { throw SyncError.changedMeanwhile }
                    try data.write(to: url, options: .atomic)
                    // Only the versions merged into `data`; one that arrived since stays for next time.
                    for version in NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [] where merged.contains(version.url) {
                        version.isResolved = true
                        try? version.remove()
                    }
                }
            }
        }
        switch result {
        case .success: return
        case .failure(let error as SyncError): throw error
        case .failure(let error): throw SyncError.writeFailed(error.localizedDescription)
        case nil: throw SyncError.unavailable
        }
    }
}
#endif
