import Testing
@testable import StiriCore

/// The mark drawn in the sidebar comes from the installed app icon (`AppIconMark`).
@Suite("App icon mark")
struct AppIconMarkTests {
    private static let side = 64

    /// A tile with an 6 px transparent margin, and a square from 20 to 43 in the middle.
    private func icon(tile: [UInt8], square: [UInt8]) -> [UInt8] {
        var pixels: [UInt8] = []
        for y in 0..<Self.side {
            for x in 0..<Self.side {
                let inTile = (6..<58).contains(x) && (6..<58).contains(y)
                let inSquare = (20..<44).contains(x) && (20..<44).contains(y)
                pixels += inSquare ? square : inTile ? tile : [0, 0, 0, 0]
            }
        }
        return pixels
    }

    private let white: [UInt8] = [255, 255, 255, 255]
    private let pink: [UInt8] = [255, 60, 90, 255]

    @Test("A coloured mark on a white tile is cut out to its own edges")
    func cutsOut() throws {
        let mark = try #require(AppIconMark(rgba: icon(tile: white, square: pink), width: Self.side, height: Self.side))
        #expect(mark.width == 24 && mark.height == 24)
        #expect(mark.alpha.allSatisfy { $0 == 255 })
    }

    @Test("White gaps inside the mark stay empty and soft edges stay soft")
    func keepsGaps() throws {
        var pixels = icon(tile: white, square: pink)
        func set(_ x: Int, _ y: Int, _ colour: [UInt8]) { pixels.replaceSubrange((y * Self.side + x) * 4..<(y * Self.side + x) * 4 + 4, with: colour) }
        set(30, 30, white)
        set(31, 30, [255, 158, 173, 255])
        let mark = try #require(AppIconMark(rgba: pixels, width: Self.side, height: Self.side))
        #expect(mark.alpha[10 * 24 + 10] == 0)
        #expect((110...145).contains(mark.alpha[10 * 24 + 11]))
    }

    @Test("A white glyph on a coloured tile, a blank tile and broken data have no mark")
    func refuses() {
        #expect(AppIconMark(rgba: icon(tile: pink, square: white), width: Self.side, height: Self.side) == nil)
        #expect(AppIconMark(rgba: icon(tile: white, square: white), width: Self.side, height: Self.side) == nil)
        #expect(AppIconMark(rgba: [1, 2, 3], width: Self.side, height: Self.side) == nil)
    }
}
