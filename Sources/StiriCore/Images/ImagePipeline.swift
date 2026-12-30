import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Actor-based image loader: memory cache → disk cache → network, always downsampled
/// to the requested pixel size. Concurrent requests for the same image share one task, and a load
/// nobody waits for any more is dropped before its download starts or before its decode. A download
/// that has started always finishes into the disk cache, so losing focus or minimizing never leaves
/// a half-loaded, permanently blank card.
///
/// Downloads and decodes wait in separate queues: a picture already on disk appears at once, however
/// many slow downloads are running, and one slow outlet never holds up the others (`DownloadQueue`).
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
    private let session: any ImageFetching
    private var inFlight: [String: Task<DecodedImage?, Never>] = [:]
    /// Downloads by URL, independent of who still waits for them.
    private var downloads = DownloadQueue()
    private var downloadWaiters: [URL: [(id: UUID, continuation: CheckedContinuation<Data?, Never>)]] = [:]
    private var failures = NegativeCache<URL>()
    /// Leaves a host alone for a while after several refusals or timeouts in a row.
    private var breaker = ImagePipeline.makeBreaker()
    private static func makeBreaker() -> SourceCircuitBreaker {
        SourceCircuitBreaker(threshold: 4, baseCooldown: 2 * 60, maxCooldown: 30 * 60)
    }

    public init(
        memory: MemoryImageCache = MemoryImageCache(),
        disk: DiskImageCache = DiskImageCache(directory: DiskImageCache.defaultDirectory())
    ) {
        self.init(memory: memory, disk: disk, session: Self.makeSession())
    }

    init(memory: MemoryImageCache, disk: DiskImageCache, session: any ImageFetching) {
        self.memory = memory
        self.disk = disk
        self.session = session
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.httpAdditionalHeaders = ["User-Agent": HTTPClient.userAgent]
        return URLSession(configuration: configuration, delegate: HTTPClient.RedirectPolicy(), delegateQueue: nil)
    }

    /// Bucketing keeps one thumbnail per ~160 px step instead of one per exact layout width.
    public nonisolated static func bucket(_ pixels: Int) -> Int {
        let step = 160
        return min(maxDecodedPixelSize, max(step, ((pixels + step - 1) / step) * step))
    }

    public nonisolated static func key(_ url: URL, _ maxPixelSize: Int) -> String {
        ImageCacheKey.memory(url, pixels: bucket(maxPixelSize))
    }

    public nonisolated func cachedImage(for url: URL, maxPixelSize: Int) -> DecodedImage? {
        memory.image(forKey: Self.key(url, maxPixelSize))
    }

    /// At most this many decodes run at once, so scrolling a long list never spikes the CPU (and
    /// the battery) with dozens of parallel JPEG decodes. One takes a few milliseconds.
    public static let maxConcurrentDecodes = 2

    private var activeDecodes = 0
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
                guard let self, !Task.isCancelled else { return nil }
                let data: Data
                if let cached = await disk.data(for: url) {
                    data = cached
                } else {
                    guard let downloaded = await self.download(url) else { return nil }
                    data = downloaded
                }
                await self.acquireSlot()
                guard !Task.isCancelled else {
                    await self.releaseSlot()
                    return nil
                }
                let decoded = await Self.decode(data, maxPixelSize: size)
                await self.releaseSlot()
                guard let image = decoded else {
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
        // A newer load of the same picture keeps its own count.
        guard inFlight[key] == task else { return result }
        if !Task.isCancelled { interest[key, default: 1] -= 1 }
        if interest[key, default: 0] <= 0 {
            inFlight[key] = nil
            interest[key] = nil
        }
        return result
    }

    /// Downloads the pictures just ahead of the reader into the disk cache, so they are ready when
    /// their cards arrive. Nothing is decoded, so this costs no memory; a new call replaces the
    /// pictures still waiting from the one before, and none is ever fetched twice.
    public func prefetch(_ urls: [URL]) async {
        var wanted: [URL] = []
        for url in urls where !failures.contains(url) && !downloads.contains(url) {
            if await !disk.contains(url) { wanted.append(url) }
        }
        downloads.setAhead(wanted)
        startDownloads()
    }

    /// Waits for the picture's bytes. One network download per URL, in its own task: cancelling a
    /// caller (cell scrolled off, app idle) never aborts it, but takes it off the queue when it has
    /// not started. Bounded by the session's 15 s / 30 s timeouts.
    private func download(_ url: URL) async -> Data? {
        let id = UUID()
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return nil }
            return await withCheckedContinuation { continuation in
                downloadWaiters[url, default: []].append((id, continuation))
                downloads.addVisible(url)
                startDownloads()
            }
        } onCancel: {
            Task { await self.stopWaiting(for: url, id: id) }
        }
    }

    private func stopWaiting(for url: URL, id: UUID) {
        guard let index = downloadWaiters[url]?.firstIndex(where: { $0.id == id }) else { return }
        downloadWaiters[url]?.remove(at: index).continuation.resume(returning: nil)
        guard downloadWaiters[url]?.isEmpty == true else { return }
        downloadWaiters[url] = nil
        downloads.withdraw(url)
    }

    private func startDownloads() {
        while let url = downloads.next() {
            // Someone looking at the page waits for it, or it is only ahead of them.
            Task(priority: downloadWaiters[url] == nil ? .utility : .userInitiated) { await self.run(url) }
        }
    }

    private func run(_ url: URL) async {
        let host = SourceCircuitBreaker.key(url)
        do {
            if await SiteGate.shared.isBlocked(url) { throw HTTPClient.HTTPError.browserCheck }
            if let until = await breaker.blockedUntil(host) { throw CircuitOpenError(retryAt: until) }
            let (data, response) = try await session.data(for: ImageRequest.make(url))
            if let http = response as? HTTPURLResponse, SiteGate.isBrowserCheck(http) { throw HTTPClient.HTTPError.browserCheck }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw HTTPClient.HTTPError.status(status) }
            guard !data.isEmpty, response.mimeType?.hasPrefix("text/") != true else { throw HTTPClient.HTTPError.status(404) }
            await breaker.recordSuccess(host)
            // The card gets its picture before the bytes are written down for later.
            answerWaiters(url, with: data)
            await disk.store(data, for: url)
            finishDownload(url, failure: nil, data: data)
        } catch {
            let isRefusal = HTTPClient.isRefusal(error)
            if isRefusal { await breaker.recordFailure(host) }
            // A host that refuses today may answer on another network: its pictures are not gone.
            finishDownload(url, failure: isRefusal || error is CircuitOpenError ? .transient : FetchFailureKind(error), data: nil)
        }
    }

    private func answerWaiters(_ url: URL, with data: Data?) {
        for waiter in downloadWaiters.removeValue(forKey: url) ?? [] { waiter.continuation.resume(returning: data) }
    }

    private func finishDownload(_ url: URL, failure: FetchFailureKind?, data: Data?) {
        downloads.finish(url)
        switch failure {
        case nil: failures.remove(url)
        case .permanent?: failures.insert(url, permanent: true)
        case .transient?, .browserCheck?, .paused?: failures.insert(url, permanent: false)
        case .cancelled?, .offline?: break
        }
        answerWaiters(url, with: data)
        startDownloads()
    }

    private func recordFailure(_ url: URL, permanent: Bool) { failures.insert(url, permanent: permanent) }

    /// Forgets failed images (⌘R): they are tried again.
    public func retryFailedImages() {
        failures.removeAll()
        breaker = Self.makeBreaker()
    }

    /// Decodes off the actor so cache hits and other requests are never blocked by a decode.
    @concurrent
    private nonisolated static func decode(_ data: Data, maxPixelSize: Int) async -> DecodedImage? {
        ImageDownsampler.downsample(data, maxPixelSize: maxPixelSize)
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
        if activeDecodes < Self.maxConcurrentDecodes {
            activeDecodes += 1
            return
        }
        await withCheckedContinuation { slotWaiters.append($0) }
    }

    /// Hands the slot to the next waiter (the count stays), or frees it.
    private func releaseSlot() {
        if slotWaiters.isEmpty {
            activeDecodes = max(0, activeDecodes - 1)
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
        downloads.setAhead([])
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

/// The one request the pipeline makes, so tests can answer it.
protocol ImageFetching: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

extension URLSession: ImageFetching {}
