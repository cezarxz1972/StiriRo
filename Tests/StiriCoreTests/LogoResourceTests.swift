import Foundation
import ImageIO
import Testing
@testable import StiriCore

/// The app bundles each outlet's official logo (Sources/StiriRO/Resources/Logos). These tests
/// check every source resolves to decodable, Retina-sized artwork, so no letter fallback is needed.
@Suite("Provider logos")
struct LogoResourceTests {
    private static let logoDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Sources/StiriRO/Resources/Logos")

    private func pixelSize(_ name: String) throws -> (width: Int, height: Int) {
        let url = Self.logoDirectory.appending(path: "\(name).png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "missing \(name).png")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil), "\(name).png does not decode")
        #expect(image.alphaInfo != .none, "\(name).png should be transparent")
        return (image.width, image.height)
    }

    @Test("Every source has a decodable full logo at least 3× its largest on-screen height", arguments: NewsSource.allCases)
    func fullLogo(source: NewsSource) throws {
        let size = try pixelSize(source.logoResource)
        // Largest use is the reader header (~26 pt for square logos) at 2×–3×.
        #expect(size.height >= 78)
        if source.logoIsSquare {
            #expect(Double(size.width) / Double(size.height) < 1.3)
        } else {
            #expect(Double(size.width) / Double(size.height) > 2)
        }
        if let dark = source.darkLogoResource {
            _ = try pixelSize(dark)
        }
    }

    @Test("Wordmark logos also ship a compact mark for the sidebar", arguments: NewsSource.allCases.filter { !$0.logoIsSquare })
    func compactMark(source: NewsSource) throws {
        let size = try pixelSize("\(source.logoResource)-mark")
        #expect(size.height >= 60)
        #expect(Double(size.width) / Double(size.height) < 1.6)
    }

    @Test("Logo source files from the outlets are kept for regeneration")
    func sourcesKept() {
        let scripts = Self.logoDirectory
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "scripts/logo-sources")
        for source in NewsSource.allCases {
            let candidates = ["svg", "png"].map { scripts.appending(path: "\(source.logoResource).\($0)") }
            #expect(candidates.contains { FileManager.default.fileExists(atPath: $0.path()) }, "\(source)")
        }
    }

    @Test("og:image is read in either attribute order for imageless feed items")
    func openGraph() throws {
        let base = try #require(URL(string: "https://hotnews.ro/a-1"))
        let html = try Fixture.string("article_hotnews.html")
        #expect(ArticleImageResolver.openGraphImage(in: html, baseURL: base)?.absoluteString
                == "https://hotnews.ro/wp-content/uploads/2025/12/profimedia-1060473760.jpg")
        let reversed = #"<meta content="/img/x.jpg" property="og:image">"#
        #expect(ArticleImageResolver.openGraphImage(in: reversed, baseURL: base)?.absoluteString == "https://hotnews.ro/img/x.jpg")
    }
}
