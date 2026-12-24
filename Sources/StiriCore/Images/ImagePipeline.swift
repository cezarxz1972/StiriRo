import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Actor-based image loader: memory cache → disk cache → network, always downsampled
/// to the requested pixel size. Concurrent requests for the same image share one task, at most
/// `maxConcurrentLoads` loads run at once, and a load nobody waits for any more is dropped before it
/// starts or before its decode. A download that has started always finishes into the disk cache, so
/// losing focus or minimizing never leaves a half-loaded, permanently blank card.
public actor ImagePipeline {
    /// App-wide pipeline with a tight decoded-bitmap budget (12 MB / 48 thumbnails). Pictures
    /// on screen are held by their views, so this only has to cover short scrolls back.
    public static let shared = ImagePipeline(memory: MemoryImageCache(totalCostLimit: 12 * 1024 * 1024, countLimit: 48))

    /// Largest thumbnail ever decoded (long edge, pixels). A full-width hero at 2× would
    /// otherwise decode 2400+ px bitmaps of ~14 MB each.
    public static let maxDecodedPixelSize = 1440

    /// Readable synchronously from the main actor so cached images appear without a flash.
    public nonisolated let memory: MemoryImageCache
    private let disk: DiskImageCache
    private let session: URLSession
    private var inFlight: [String: Task<DecodedImage?, Never>] = [:]
    /// Downloads by URL, independent of who still waits for them.
    private var downloads: [URL: Task<Data?, Never>] = [:]
    private var failures = NegativeCache<URL>()

    public init(
        memory: MemoryImageCache = MemoryImageCache(),
        disk: DiskImageCache = DiskImageCache(directory: DiskImageCache.defaultDirectory())
    ) {
        self.memory = memory
        self.disk = disk
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpAdditionalHeaders = ["User-Agent": HTTPClient.userAgent]
        session = URLSession(configuration: configuration, delegate: HTTPClient.RedirectPolicy(), delegateQueue: nil)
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

    /// At most this many downloads/decodes run at once, so scrolling a long list never spikes
    /// the CPU (and the battery) with dozens of parallel JPEG decodes.
    public static let maxConcurrentLoads = 4

    private var activeLoads = 0
    private var slotWaiters: [CheckedContinuation<Void, Never>] = []
    /// Callers still interested in each in-flight load; at zero the load is cancelled.
    private var interest: [String: Int] = [:]

    public func image(for url: URL, maxPixelSize: Int) async -> DecodedImage? {
        let size = Self.bucket(maxPixelSize)
        let key = Self.key(url, size)
        if let cached = memory.image(forKey: key) { return cached }

        let task: Task<DecodedImage?, Never>
        if let existing = inFlight[key] {
            task = existing
        } else {
            if failures.contains(url) { return nil }
            let disk = disk, memory = memory
            task = Task<DecodedImage?, Never> { [weak self] in
                guard let self else { return nil }
                await self.acquireSlot()
                defer { Task { await self.releaseSlot() } }
                guard !Task.isCancelled else { return nil }
                let data: Data
                if let cached = await disk.data(for: url) {
                    data = cached
                } else {
                    guard let downloaded = await self.download(url) else { return nil }
                    data = downloaded
                }
                guard !Task.isCancelled else { return nil }
                guard let image = await Self.decode(data, maxPixelSize: size) else {
                    await self.recordFailure(url, permanent: true)
                    return nil
                }
                memory.insert(image, forKey: key)
                return image
            }
            inFlight[key] = task
        }
        interest[key, default: 0] += 1
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.loseInterest(in: key) }
        }
        if !Task.isCancelled { finishInterest(in: key) }
        if inFlight[key] == task, interest[key, default: 0] <= 0 {
            inFlight[key] = nil
            interest[key] = nil
        }
        return result
    }

    /// One network download per URL, in its own task: cancelling a caller (cell scrolled off, app
    /// idle) never aborts it. Bounded by the session's 15 s / 30 s timeouts.
    private func download(_ url: URL) async -> Data? {
        if let running = downloads[url] { return await running.value }
        let session = session, disk = disk
        let task = Task<Data?, Never> { [weak self] in
            do {
                if await SiteGate.shared.isBlocked(url) { throw HTTPClient.HTTPError.browserCheck }
                let (data, response) = try await session.data(for: ImageRequest.make(url))
                if let http = response as? HTTPURLResponse, SiteGate.isBrowserCheck(http) { throw HTTPClient.HTTPError.browserCheck }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else { throw HTTPClient.HTTPError.status(status) }
                guard !data.isEmpty, response.mimeType?.hasPrefix("text/") != true else { throw HTTPClient.HTTPError.status(404) }
                await disk.store(data, for: url)
                await self?.finishDownload(url, failure: nil)
                return data
            } catch {
                await self?.finishDownload(url, failure: FetchFailureKind(error))
                return nil
            }
        }
        downloads[url] = task
        return await task.value
    }

    private func finishDownload(_ url: URL, failure: FetchFailureKind?) {
        downloads[url] = nil
        switch failure {
        case nil: failures.remove(url)
        case .permanent?: failures.insert(url, permanent: true)
        case .transient?, .browserCheck?: failures.insert(url, permanent: false)
        case .cancelled?, .offline?: break
        }
    }

    private func recordFailure(_ url: URL, permanent: Bool) { failures.insert(url, permanent: permanent) }

    /// Forgets failed images (⌘R): they are tried again.
    public func retryFailedImages() { failures.removeAll() }

    /// Decodes off the actor so cache hits and other requests are never blocked by a decode.
    @concurrent
    private nonisolated static func decode(_ data: Data, maxPixelSize: Int) async -> DecodedImage? {
        ImageDownsampler.downsample(data, maxPixelSize: maxPixelSize)
    }

    private func finishInterest(in key: String) {
        interest[key, default: 1] -= 1
    }

    /// The last interested caller went away (cell scrolled off): no decode; a queued load never
    /// starts, a started download still reaches the disk cache.
    private func loseInterest(in key: String) {
        guard inFlight[key] != nil else {
            interest[key] = nil
            return
        }
        interest[key, default: 1] -= 1
        guard interest[key, default: 0] <= 0, let task = inFlight[key] else { return }
        task.cancel()
        inFlight[key] = nil
        interest[key] = nil
    }

    private func acquireSlot() async {
        if activeLoads < Self.maxConcurrentLoads {
            activeLoads += 1
            return
        }
        await withCheckedContinuation { slotWaiters.append($0) }
    }

    /// Hands the slot to the next waiter (the count stays), or frees it.
    private func releaseSlot() {
        if slotWaiters.isEmpty {
            activeLoads = max(0, activeLoads - 1)
        } else {
            slotWaiters.removeFirst().resume()
        }
    }

    /// Drops all decoded bitmaps (low memory, app hidden, window minimized).
    public func purgeMemory() {
        memory.removeAll()
    }

    /// RAM trim when NewsRo goes idle: decoded `CGImage` bitmaps are dropped, the bounded disk
    /// cache is kept, so images come back from disk (no network) on restore.
    public func clearMemoryCache() {
        memory.removeAll()
    }

    /// The app went idle: queued loads never start and nothing more is decoded. Downloads already
    /// running finish into the disk cache, so the pictures are there on restore.
    public func cancelInFlightLoads() {
        for task in inFlight.values { task.cancel() }
        inFlight = [:]
        interest = [:]
    }

    public func clearAll() async {
        memory.removeAll()
        await disk.removeAll()
    }

    public func diskBytes() async -> Int {
        await disk.totalBytes()
    }

    /// Periodic maintenance: TTL + size cap on the thumbnail cache. Returns files removed.
    public func trimDisk(maxBytes: Int, now: Date = .now) async -> Int {
        await disk.trim(maxBytes: maxBytes, now: now)
    }

    public func clearDisk() async {
        await disk.removeAll()
    }
}
