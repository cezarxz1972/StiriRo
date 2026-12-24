import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import StiriCore

@Suite("Image download queue")
struct DownloadQueueTests {
    private func url(_ host: String, _ number: Int) -> URL { URL(string: "https://\(host)/\(number).jpg")! }

    @Test("A slow host never takes every place")
    func perHost() {
        var queue = DownloadQueue(limit: 8, perHost: 4, aheadLimit: 3)
        for number in 0..<20 { queue.addVisible(url("slow.test", number)) }
        queue.addVisible(url("fast.test", 1))
        var started: [URL] = []
        while let next = queue.next() { started.append(next) }
        #expect(started.count == 5)
        #expect(started.last == url("fast.test", 1))
        queue.finish(url("slow.test", 0))
        let following = queue.next()
        #expect(following == url("slow.test", 4))
    }

    @Test("Pictures on screen go before pictures ahead, which only fill free places")
    func ahead() {
        var queue = DownloadQueue(limit: 8, perHost: 4, aheadLimit: 2)
        queue.setAhead((0..<5).map { url("a.test", $0) })
        queue.addVisible(url("b.test", 1))
        // Asked for by a card before its turn came: now it is a picture on screen.
        queue.addVisible(url("a.test", 3))
        var started: [URL] = []
        while let next = queue.next() { started.append(next) }
        #expect(started == [url("b.test", 1), url("a.test", 3)])
        queue.finish(url("b.test", 1))
        let following = queue.next()
        #expect(following == url("a.test", 0))
    }

    @Test("A picture nobody waits for is not downloaded, and old pictures ahead are forgotten")
    func withdrawn() {
        var queue = DownloadQueue()
        queue.addVisible(url("a.test", 1))
        queue.withdraw(url("a.test", 1))
        queue.setAhead([url("a.test", 2)])
        queue.setAhead([url("a.test", 3)])
        let first = queue.next(), second = queue.next()
        #expect(first == url("a.test", 3))
        #expect(second == nil)
        queue.finish(url("a.test", 3))
        #expect(queue.isIdle)
    }
}

@Suite("Image loading")
struct ImageLoadingTests {
    /// Answers like an outlet's CDN; hosts named "silent" answer only when released.
    private actor StubCDN: ImageFetching {
        private(set) var requested: [URL] = []
        private var held: [CheckedContinuation<Void, Never>] = []
        private let picture: Data
        init(picture: Data) { self.picture = picture }

        func data(for request: URLRequest) async throws -> (Data, URLResponse) {
            let url = request.url!
            requested.append(url)
            if url.host() == "silent.test" { await withCheckedContinuation { held.append($0) } }
            let status = url.host() == "refusing.test" ? 403 : 200
            return (picture, HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "image/jpeg"])!)
        }

        func release() {
            for continuation in held { continuation.resume() }
            held = []
        }
        func count(_ host: String) -> Int { requested.count { $0.host() == host } }
    }

    private func picture() throws -> Data {
        let context = try #require(CGContext(data: nil, width: 400, height: 250, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func pipeline(_ cdn: StubCDN) -> ImagePipeline {
        let folder = TestFolder.root.appending(path: "stiri-loading-\(UUID().uuidString)")
        return ImagePipeline(memory: MemoryImageCache(), disk: DiskImageCache(directory: folder), session: cdn)
    }

    private func url(_ host: String, _ number: Int) -> URL { URL(string: "https://\(host)/\(number).jpg")! }

    @Test("Pictures of a host that does not answer leave the others' pictures alone", .timeLimit(.minutes(1)))
    func silentHost() async throws {
        let cdn = StubCDN(picture: try picture()), pipeline = pipeline(cdn)
        let stuck = (0..<12).map { number in Task { await pipeline.image(for: url("silent.test", number), maxPixelSize: 320) } }
        while await cdn.count("silent.test") < 4 { await Task.yield() }
        for number in 0..<6 {
            #expect(await pipeline.image(for: url("fast.test", number), maxPixelSize: 320) != nil)
        }
        #expect(await cdn.count("silent.test") == 4)
        // The cards scrolled away: what had not started never does.
        for task in stuck { task.cancel() }
        for task in stuck.dropFirst(4) { _ = await task.value }
        await cdn.release()
        for task in stuck { _ = await task.value }
        #expect(await cdn.count("silent.test") == 4)
    }

    @Test("A host that refuses is left alone after a few pictures, until ⌘R", .timeLimit(.minutes(1)))
    func refusingHost() async throws {
        let cdn = StubCDN(picture: try picture()), pipeline = pipeline(cdn)
        for number in 0..<20 { #expect(await pipeline.image(for: url("refusing.test", number), maxPixelSize: 320) == nil) }
        #expect(await cdn.count("refusing.test") == 4)
        await pipeline.retryFailedImages()
        _ = await pipeline.image(for: url("refusing.test", 0), maxPixelSize: 320)
        #expect(await cdn.count("refusing.test") == 5)
    }

    @Test("A picture fetched ahead is not decoded, and not downloaded again when its card appears", .timeLimit(.minutes(1)))
    func fetchedAhead() async throws {
        let cdn = StubCDN(picture: try picture()), pipeline = pipeline(cdn)
        await pipeline.prefetch([url("a.test", 1), url("a.test", 2)])
        while await pipeline.diskBytes() == 0 { await Task.yield() }
        #expect(pipeline.memory.count == 0)
        #expect(await pipeline.image(for: url("a.test", 1), maxPixelSize: 320) != nil)
        #expect(await pipeline.image(for: url("a.test", 2), maxPixelSize: 320) != nil)
        await pipeline.prefetch([url("a.test", 1), url("a.test", 2)])
        #expect(await cdn.count("a.test") == 2)
    }
}
