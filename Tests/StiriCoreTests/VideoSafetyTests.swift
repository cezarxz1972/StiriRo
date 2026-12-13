import Foundation
import Testing
@testable import StiriCore

@Suite("Safe video URLs")
struct VideoSafetyTests {
    let base = URL(string: "https://stirileprotv.ro/stiri/actualitate/articol.html")

    @Test("Protocol-relative embeds become HTTPS")
    func protocolRelative() {
        let url = VideoURLNormalizer.normalize("//www.youtube.com/embed/abc123?rel=0", relativeTo: base)
        #expect(url?.absoluteString == "https://www.youtube.com/embed/abc123?rel=0")
    }

    @Test("Site-relative ProTV /video/play/…/EMBED/ resolves against the article")
    func siteRelative() {
        let url = VideoURLNormalizer.normalize("/video/play/12345/EMBED/", relativeTo: base)
        #expect(url?.absoluteString == "https://stirileprotv.ro/video/play/12345/EMBED/")
    }

    @Test("Double-escaped entities, JSON slashes, spaces and quotes are cleaned")
    func escaping() {
        let url = VideoURLNormalizer.normalize(
            "  \"https:\\/\\/observatornews.ro\\/guid.php?guid=ab cd&amp;amp;autoplay=0&#038;x=1\" ", relativeTo: nil)
        #expect(url?.absoluteString == "https://observatornews.ro/guid.php?guid=ab%20cd&autoplay=0&x=1")
    }

    @Test("HTTP is upgraded, host lowercased")
    func upgrade() {
        #expect(VideoURLNormalizer.normalize("http://Media.Digi24.ro/video.mp4", relativeTo: nil)?.absoluteString
            == "https://media.digi24.ro/video.mp4")
    }

    @Test("Malformed and dangerous inputs return nil instead of crashing",
          arguments: ["", "   ", "javascript:alert(1)", "data:video/mp4;base64,AAAA", "about:blank", "mailto:x@y.ro",
                      "%%%%", "http://", "//", "https:///nohost", "ftp://x.ro/v.mp4", String(repeating: "a", count: 5000)])
    func malformed(_ input: String) {
        #expect(VideoURLNormalizer.normalize(input, relativeTo: nil) == nil)
    }

    @Test("A bad stream URL falls back to its embed; a video with no usable URL is dropped")
    func sanitized() throws {
        let bad = try #require(URL(string: "javascript:void(0)"))
        let embed = try #require(URL(string: "//stirileprotv.ro/video/play/1/EMBED/"))
        let video = ArticleVideo(kind: .stream, url: bad, embedURL: embed)
        let safe = VideoURLNormalizer.sanitized(video, base: base)
        #expect(safe?.kind == .embed)
        #expect(safe?.url.absoluteString == "https://stirileprotv.ro/video/play/1/EMBED/")
        #expect(VideoURLNormalizer.sanitized(ArticleVideo(kind: .embed, url: bad), base: base) == nil)
    }

    @Test("Detector output on real pages is already normalized HTTPS")
    func detectorUsesNormalizer() throws {
        for (file, url) in [("article_protv_video.html", "https://stirileprotv.ro/stiri/x.html"),
                            ("article_digi_video.html", "https://www.digi24.ro/stiri/x-1")] {
            let html = try Fixture.string(file)
            let article = ArticleExtractor.extract(html: html, url: try #require(URL(string: url)))
            let video = try #require(article.video)
            #expect(video.url.scheme == "https")
            #expect(!video.url.absoluteString.contains("&amp;"))
            #expect(video.embedURL.map { $0.scheme == "https" } ?? true)
        }
    }
}
