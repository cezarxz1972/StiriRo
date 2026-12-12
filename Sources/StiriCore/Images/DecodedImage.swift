import CoreGraphics

/// An immutable, already-decoded thumbnail. `CGImage` is immutable and thread-safe.
public final class DecodedImage: @unchecked Sendable {
    public let cgImage: CGImage
    /// Decoded size in bytes, used as the memory-cache cost.
    public let cost: Int

    public init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.cost = cgImage.bytesPerRow * cgImage.height
    }

    public var pixelWidth: Int { cgImage.width }
    public var pixelHeight: Int { cgImage.height }
}
