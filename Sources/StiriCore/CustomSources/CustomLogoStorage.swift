import Foundation

/// The protected `CustomLogos/` folder (Application Support/StiriRO/CustomLogos). It is not
/// under Caches, so neither the image-cache cleanup nor the periodic storage cleanup touches
/// it; a logo is deleted only when its source is removed or its logo replaced.
public struct CustomLogoStorage: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    #if canImport(Darwin)
    public static let standard = CustomLogoStorage(
        directory: URL.applicationSupportDirectory.appending(path: "StiriRO/CustomLogos", directoryHint: .isDirectory))
    #endif

    /// Stable, filesystem-safe name: `g4media-ro-<hash>.png` (a new name per logo URL, so a
    /// refreshed logo never shows a stale in-memory copy).
    public static func filename(for id: String, logoURL: URL?) -> String {
        let slug = id.hasPrefix(CustomSource.idPrefix) ? String(id.dropFirst(CustomSource.idPrefix.count)) : id
        var hash: UInt32 = 2_166_136_261
        for byte in (logoURL?.absoluteString ?? "").utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return "\(slug)-\(String(hash, radix: 16)).png"
    }

    public func url(for filename: String) -> URL {
        directory.appending(path: filename, directoryHint: .notDirectory)
    }

    /// Writes the PNG atomically; returns the file name.
    @discardableResult
    public func write(_ png: Data, filename: String) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try png.write(to: url(for: filename), options: .atomic)
        return filename
    }

    public func read(_ filename: String) -> Data? {
        try? Data(contentsOf: url(for: filename))
    }

    public func remove(_ filename: String?) {
        guard let filename, !filename.isEmpty, !filename.contains("/") else { return }
        try? FileManager.default.removeItem(at: url(for: filename))
    }

    /// Deletes logo files no source refers to any more (after a crash mid-delete).
    public func removeOrphans(keeping filenames: Set<String>) {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)) else { return }
        for file in files where file.hasSuffix(".png") && !filenames.contains(file) {
            try? FileManager.default.removeItem(at: url(for: file))
        }
    }
}
