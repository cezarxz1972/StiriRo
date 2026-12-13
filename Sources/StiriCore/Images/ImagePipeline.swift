import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Actor-based image loader: memory cache → disk cache → network, always downsampled
/// to the requested pixel size. Concurrent requests for the same image share one task.
public actor ImagePipeline {
    /// App-wide pipeline with a tight decoded-bitmap budget (12 MB / 32 thumbnails) so the
    /// whole app stays well under 100 MB while browsing.
    public static let shared = ImagePipeline(memory: MemoryImageCache(totalCostLimit: 12 * 1024 * 1024, countLimit: 32))

    /// Largest thumbnail ever decoded (long edge, pixels). A full-width hero at 2× would
    /// otherwise decode 2400+ px bitmaps of ~14 MB each.
    public static let maxDecodedPixelSize = 1440

    /// Readable synchronously from the main actor so cached images appear without a flash.
    public nonisolated let memory: MemoryImageCache
    private let disk: DiskImageCache
    private let session: URLSession
    private var inFlight: [String: Task<DecodedImage?, Never>] = [:]

    public init(
        memory: MemoryImageCache = MemoryImageCache(),
        disk: DiskImageCache = DiskImageCache(directory: DiskImageCache.defaultDirectory())
    ) {
        self.memory = memory
        self.disk = disk
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpAdditionalHeaders = ["User-Agent": HTTPClient.userAgent]
        session = URLSession(configuration: configuration)
    }

    /// Bucketing keeps one thumbnail per ~160 px step instead of one per exact layout width.
    public nonisolated static func bucket(_ pixels: Int) -> Int {
        let step = 160
        return min(maxDecodedPixelSize, max(step, ((pixels + step - 1) / step) * step))
    }

    public nonisolated static func key(_ url: URL, _ maxPixelSize: Int) -> String {
        "\(url.absoluteString)#\(bucket(maxPixelSize))"
    }

    public nonisolated func cachedImage(for url: URL, maxPixelSize: Int) -> DecodedImage? {
        memory.image(forKey: Self.key(url, maxPixelSize))
    }

    public func image(for url: URL, maxPixelSize: Int) async -> DecodedImage? {
        let size = Self.bucket(maxPixelSize)
        let key = Self.key(url, size)
        if let cached = memory.image(forKey: key) { return cached }
        if let task = inFlight[key] { return await task.value }

        let disk = disk, session = session, memory = memory
        let task = Task<DecodedImage?, Never> {
            let data: Data
            if let cached = await disk.data(for: url) {
                data = cached
            } else {
                guard let (downloaded, response) = try? await session.data(from: url),
                      let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      !downloaded.isEmpty else { return nil }
                await disk.store(downloaded, for: url)
                data = downloaded
            }
            guard !Task.isCancelled, let image = ImageDownsampler.downsample(data, maxPixelSize: size) else { return nil }
            memory.insert(image, forKey: key)
            return image
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    /// Drops all decoded bitmaps (low memory, app hidden, window minimized).
    public func purgeMemory() {
        memory.removeAll()
    }

    public func clearAll() async {
        memory.removeAll()
        await disk.removeAll()
    }

    public func diskBytes() async -> Int {
        await disk.totalBytes()
    }
}
