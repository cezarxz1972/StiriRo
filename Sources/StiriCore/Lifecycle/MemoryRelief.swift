import Darwin

/// Hands free heap pages back to macOS. Reading pages and feeds leaves the allocator holding tens
/// of megabytes of empty pages that still count as the app's memory.
public enum MemoryRelief {
    /// Runs once, off the main thread, after a burst of parsing. Never on a timer.
    public static func returnFreePages() async {
        await Task.detached(priority: .utility) { _ = malloc_zone_pressure_relief(nil, 0) }.value
    }
}
