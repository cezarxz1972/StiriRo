import Foundation

/// The picture a view has loaded, together with the address it was loaded for.
///
/// A grid cell can be handed another article, and a card another picture of its own article, while
/// the old one is still on screen or still downloading. Read back only through the address wanted
/// now, a picture that belongs to another address is never drawn, not even for one frame, and one
/// that arrives late does not count.
public struct PictureSlot<Address: Equatable & Sendable, Picture: Sendable>: Sendable {
    private var address: Address?
    private var picture: Picture?

    public init() {}

    public mutating func fill(_ picture: Picture, for address: Address) {
        self.address = address
        self.picture = picture
    }

    public mutating func clear() { self = PictureSlot() }

    public func picture(for wanted: Address) -> Picture? { address == wanted ? picture : nil }
}

/// Names under which pictures are kept in memory and on disk. Always the whole address: outlets
/// reuse file names ("image.jpg"), and some tell two photos apart only in the query.
public enum ImageCacheKey {
    public static func memory(_ url: URL, pixels: Int) -> String { "\(url.absoluteString)#\(pixels)" }
}
