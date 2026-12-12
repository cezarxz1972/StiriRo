import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import StiriCore

@Suite("Image pipeline")
struct ImagePipelineTests {
    /// A 2000×1250 JPEG generated in memory.
    private func largeJPEG() throws -> Data {
        let width = 2000, height = 1250
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.98, green: 0.14, blue: 0.24, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    @Test("Downsampling produces a thumbnail at the requested pixel size, keeping aspect ratio")
    func downsamples() throws {
        let image = try #require(ImageDownsampler.downsample(try largeJPEG(), maxPixelSize: 640))
        #expect(max(image.pixelWidth, image.pixelHeight) == 640)
        #expect(image.pixelHeight == 400)
        // A full decode would be 2000*1250*4 ≈ 10 MB; the thumbnail is about 1 MB.
        #expect(image.cost < 1_200_000)
    }

    @Test("Memory cache respects its count limit")
    func memoryLimit() throws {
        let cache = MemoryImageCache(totalCostLimit: 100 * 1024 * 1024, countLimit: 3)
        let image = try #require(ImageDownsampler.downsample(try largeJPEG(), maxPixelSize: 100))
        for index in 0..<10 { cache.insert(image, forKey: "k\(index)") }
        let remaining = (0..<10).count { cache.image(forKey: "k\($0)") != nil }
        #expect(remaining <= 3)
        #expect(cache.count <= 3)
        // Most recent entries survive.
        #expect(cache.image(forKey: "k9") != nil)
    }

    @Test("Memory cache respects its byte limit")
    func costLimit() throws {
        let image = try #require(ImageDownsampler.downsample(try largeJPEG(), maxPixelSize: 320))
        let cache = MemoryImageCache(totalCostLimit: image.cost * 2 + 10, countLimit: 60)
        for index in 0..<6 { cache.insert(image, forKey: "c\(index)") }
        #expect(cache.totalCost <= image.cost * 2 + 10)
        #expect(cache.count == 2)
    }

    @Test("Disk cache evicts least-recently-used files beyond its byte limit")
    func diskLRU() async throws {
        let directory = URL.temporaryDirectory.appending(path: "stiri-img-\(UUID().uuidString)")
        let disk = DiskImageCache(directory: directory, byteLimit: 2500)
        let blob = Data(repeating: 7, count: 1000)
        for index in 0..<5 {
            await disk.store(blob, for: try #require(URL(string: "https://img.test/\(index).jpg")))
        }
        await disk.trim()
        #expect(await disk.totalBytes() <= 2500)
    }

    @Test("Pixel sizes are bucketed so nearby layout widths share a cache entry")
    func bucketing() {
        #expect(ImagePipeline.bucket(600) == ImagePipeline.bucket(620))
        #expect(ImagePipeline.bucket(1) == 160)
    }
}
