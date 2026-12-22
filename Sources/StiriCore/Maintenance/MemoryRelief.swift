import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Hands freed heap pages back to macOS.
///
/// Refreshing parses megabytes of RSS and HTML in a burst. The memory is freed right after, but
/// the allocator keeps the emptied pages, and they stay in the app's footprint.
public enum MemoryRelief {
    /// Returns the number of bytes given back. Live data is never touched.
    @discardableResult
    public static func releaseFreedPages() -> Int {
        #if canImport(Darwin)
        malloc_zone_pressure_relief(nil, 0)
        #else
        0
        #endif
    }
}
