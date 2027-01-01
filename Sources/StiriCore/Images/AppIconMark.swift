import Foundation

/// The coloured mark of an app icon that sits on a white tile, as a mask that can be drawn in any
/// colour: NewsRo's sidebar and masthead show the same mark as the icon installed on the Mac, so the
/// artwork itself never has to be in the repository.
public struct AppIconMark: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Coverage of each pixel, 0–255, row by row from the top.
    public let alpha: [UInt8]

    /// Nil when the icon is not a coloured mark on a white tile (`make-icon.swift` draws the opposite:
    /// a white page on a red tile).
    /// - Parameter rgba: premultiplied sRGB, four bytes a pixel, without padding.
    public init?(rgba: [UInt8], width: Int, height: Int) {
        guard width > 0, height > 0, rgba.count == width * height * 4 else { return nil }

        // Colourfulness of each pixel: zero on the white tile and in its grey shadow.
        var chroma = [Int](repeating: 0, count: width * height)
        var opaque = 0, white = 0
        var tile = Bounds(), mark = Bounds()
        for index in chroma.indices {
            let (r, g, b, a) = (Int(rgba[index * 4]), Int(rgba[index * 4 + 1]), Int(rgba[index * 4 + 2]), rgba[index * 4 + 3])
            guard a > 250 else { continue }
            opaque += 1
            tile.add(index % width, index / width)
            chroma[index] = max(r, g, b) - min(r, g, b)
            if min(r, g, b) > 235 { white += 1 }
        }
        // The mark's own shading is ignored: anything as colourful as most of it is fully covered.
        let colourful = chroma.filter { $0 > 90 }.sorted()
        guard opaque > 0, white * 100 > opaque * 35, colourful.count * 100 > opaque * 5 else { return nil }
        let full = Double(colourful[colourful.count / 10])
        for index in chroma.indices where chroma[index] > 90 { mark.add(index % width, index / width) }

        // A mark stands clear of the tile's edges.
        let margin = (tile.maxX - tile.minX) / 12
        guard mark.minX - tile.minX > margin, tile.maxX - mark.maxX > margin,
              mark.minY - tile.minY > margin, tile.maxY - mark.maxY > margin else { return nil }

        self.width = mark.maxX - mark.minX + 1
        self.height = mark.maxY - mark.minY + 1
        var alpha: [UInt8] = []
        alpha.reserveCapacity(self.width * self.height)
        for y in mark.minY...mark.maxY {
            for x in mark.minX...mark.maxX {
                alpha.append(UInt8(min(1, Double(chroma[y * width + x]) / full) * 255))
            }
        }
        self.alpha = alpha
    }

    private struct Bounds {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        mutating func add(_ x: Int, _ y: Int) {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
}
