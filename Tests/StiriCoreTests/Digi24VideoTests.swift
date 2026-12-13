import Foundation
import SwiftSoup
import Testing
@testable import StiriCore

@Suite("Digi24 video and stream playback rules")
struct Digi24VideoTests {
    static let articleURL = URL(string: "https://www.digi24.ro/video/ducu-bertzi-a-murit-anuntul-facut-de-familia-artistului-4076645")!

    private func extract(_ html: String, _ url: URL = articleURL) -> ExtractedArticle {
        ArticleExtractor.extract(html: html, url: url)
    }

    // MARK: Extraction (live page captured 12 Dec 2026)

    @Test("Real page: the player's 720p rendition is preferred over the JSON-LD original upload")
    func prefers720pRendition() throws {
        let html = try Fixture.string("article_digi_video.html")
        let video = try #require(extract(html).video)
        #expect(video.kind == .stream)
        #expect(video.url.host() == "v1.iw.ro")
        #expect(video.url.absoluteString.hasSuffix(".mp4.720p.mp4"), "\(video.url)")
        // The original upload (player `source` on v5 and JSON-LD `contentUrl` on v1) stays as a fallback.
        #expect(video.alternateURLs.count == 2)
        #expect(video.alternateURLs.allSatisfy { !$0.absoluteString.contains("720p") })
        #expect(video.alternateURLs.contains { $0.host() == "v5.iw.ro" })
        #expect(video.alternateURLs.last?.host() == "v1.iw.ro", "JSON-LD contentUrl is the last resort")
        #expect(video.streamCandidates.first == video.url)
        #expect(video.streamCandidates.count == 3)
    }

    @Test("Real page: embed player and JSON-LD poster and title are kept")
    func embedPosterTitle() throws {
        let html = try Fixture.string("article_digi_video.html")
        let video = try #require(extract(html).video)
        #expect(video.embedURL?.absoluteString == "https://www.digi24.ro/embed/video/ducu-bertzi-a-murit-anuntul-facut-de-familia-artistului-4076645")
        #expect(video.posterURL?.host() == "s.iw.ro")
        #expect(video.title?.contains("Ducu Bertzi") == true)
        #expect(!video.url.absoluteString.contains("\\"))
    }

    @Test("Multiple renditions rank HLS, 720p, 1080p, 480p, 360p, then the original")
    func ranking() throws {
        let html = """
        <html><head></head><body><div class="entry" data-embed-base-url-canonical="https://www.digi24.ro/embed/video/x-1">
        <script type="text/template" id="video-player-cfg">{"shortcode":"video","new-info":{"meta":{
          "source":"https:\\/\\/v5.iw.ro\\/video\\/v\\/orig.mp4",
          "versions":{"360p.mp4":"https:\\/\\/v1.iw.ro\\/video\\/v\\/a.mp4.360p.mp4","1080p.mp4":"https:\\/\\/v1.iw.ro\\/video\\/v\\/a.mp4.1080p.mp4",
                      "720p.mp4":"https:\\/\\/v1.iw.ro\\/video\\/v\\/a.mp4.720p.mp4","480p.mp4":"https:\\/\\/v1.iw.ro\\/video\\/v\\/a.mp4.480p.mp4"},
          "hls":"https:\\/\\/v1.iw.ro\\/hls\\/a\\/index.m3u8"}}}</script>
        <p>Text.</p></div></body></html>
        """
        let document = try SwiftSoup.parse(html, Self.articleURL.absoluteString)
        let config = try #require(Digi24Video.playerConfig(in: document, baseURL: Self.articleURL))
        #expect(config.streams.map(\.lastPathComponent) == [
            "index.m3u8", "a.mp4.720p.mp4", "a.mp4.1080p.mp4", "a.mp4.480p.mp4", "a.mp4.360p.mp4", "orig.mp4",
        ])
        #expect(config.embedURL?.path() == "/embed/video/x-1")
    }

    @Test("Older pages: the same meta JSON in an entity-escaped data-info attribute")
    func dataInfoAttribute() throws {
        let html = """
        <html><body><div class="video" data-info='{&quot;meta&quot;:{&quot;source&quot;:&quot;https://v5.iw.ro/video/v/o.mp4&quot;,
        &quot;versions&quot;:{&quot;720p.mp4&quot;:&quot;https://v1.iw.ro/video/v/o.mp4.720p.mp4&quot;}}}'></div><p>x</p></body></html>
        """
        let video = try #require(extract(html).video)
        #expect(video.url.absoluteString == "https://v1.iw.ro/video/v/o.mp4.720p.mp4")
        #expect(video.alternateURLs.map(\.absoluteString) == ["https://v5.iw.ro/video/v/o.mp4"])
    }

    @Test("Player config is only read on Digi24; other outlets keep their JSON-LD stream")
    func onlyDigi24() throws {
        let html = """
        <html><body><div data-info='{"source":"https://cdn.example.ro/clip.mp4"}'></div></body></html>
        """
        let other = try #require(URL(string: "https://stirileprotv.ro/stiri/x.html"))
        #expect(extract(html, other).video == nil)
        let protvURL = try #require(URL(string: "https://stirileprotv.ro/divers/x.html"))
        let protvHTML = try Fixture.string("article_protv_video.html")
        let protv = try #require(extract(protvHTML, protvURL).video)
        #expect(protv.url.host() == "mn1.protv.ro")
        #expect(protv.alternateURLs.isEmpty)
    }

    @Test("Garbage or URL-less configs fall back to JSON-LD without crashing", arguments: [
        #"<script id="video-player-cfg">{"new-info":{"meta":{"source":"javascript:alert(1)"}}}</script>"#,
        #"<script id="video-player-cfg">{not json</script>"#,
        #"<script id="video-player-cfg">{"new-info":{"meta":{"versions":{"720p.mp4":"//"}}}}</script>"#,
        #"<div data-info="[[[[[[[[[[[[1]]]]]]]]]]]]"></div>"#,
    ])
    func malformedConfig(snippet: String) throws {
        let jsonLD = #"<script type="application/ld+json">{"@type":"VideoObject","contentUrl":"https://v1.iw.ro/video/v/x.mp4"}</script>"#
        let video = try #require(extract("<html><head>\(jsonLD)</head><body>\(snippet)<p>x</p></body></html>").video)
        #expect(video.url.absoluteString == "https://v1.iw.ro/video/v/x.mp4")
    }

    // MARK: Cached articles

    @Test("Videos cached before alternates existed still decode; old extractions are re-extracted")
    func backwardCompatibleCache() throws {
        let old = #"{"kind":"stream","url":"https://v1.iw.ro/video/v/x.mp4","embedURL":"https://www.digi24.ro/embed/video/x-1"}"#
        let video = try JSONDecoder().decode(ArticleVideo.self, from: Data(old.utf8))
        #expect(video.alternateURLs.isEmpty)
        #expect(video.embedURL != nil)

        let article = #"{"title":"T","blocks":[],"gallery":[],"method":"sourceRules","video":\#(old)}"#
        let cached = try JSONDecoder().decode(ExtractedArticle.self, from: Data(article.utf8))
        #expect(cached.formatVersion == nil)
        #expect(!cached.isCurrentFormat, "pre-fix Digi24 extractions must be fetched again")
        #expect(ExtractedArticle(title: "T", blocks: [], method: .sourceRules).isCurrentFormat)

        let alternate = try #require(URL(string: "https://v5.iw.ro/o.mp4"))
        let encoded = try JSONEncoder().encode(ArticleVideo(kind: .stream, url: video.url, alternateURLs: [alternate]))
        let roundTrip = try JSONDecoder().decode(ArticleVideo.self, from: encoded)
        #expect(roundTrip.alternateURLs.count == 1)
    }

    @Test("Sanitizing promotes the first usable alternate when the main stream is unusable")
    func sanitizePromotesAlternate() throws {
        let broken = try #require(URL(string: "javascript:alert(1)"))
        let good = try #require(URL(string: "http://V1.iw.ro/video/v/o.mp4.720p.mp4"))
        let video = ArticleVideo(kind: .stream, url: broken, alternateURLs: [good, good])
        let safe = try #require(VideoURLNormalizer.sanitized(video, base: Self.articleURL))
        #expect(safe.url.absoluteString == "https://v1.iw.ro/video/v/o.mp4.720p.mp4")
        #expect(safe.alternateURLs.isEmpty, "duplicates removed")
    }

    // MARK: Request headers

    @Test("Digi24 streams get the site's origin as Referer and a Safari User-Agent")
    func digiHeaders() throws {
        let mp4 = try #require(URL(string: "https://v1.iw.ro/video/v/o.mp4.720p.mp4"))
        let headers = StreamPlayback.headers(forStream: mp4, articleURL: Self.articleURL)
        #expect(headers["Referer"] == "https://www.digi24.ro/")
        #expect(headers["User-Agent"]?.contains("Safari/") == true)
        #expect(headers["User-Agent"]?.contains("Macintosh") == true)
        #expect(headers["Origin"] == nil, "a <video> MP4 request carries no Origin")

        let hls = try #require(URL(string: "https://v1.iw.ro/hls/a/index.m3u8"))
        #expect(StreamPlayback.headers(forStream: hls, articleURL: Self.articleURL)["Origin"] == "https://www.digi24.ro")
    }

    @Test("Other outlets: their own origin; Observator keeps the Antena CDN headers")
    func otherHeaders() throws {
        let protv = StreamPlayback.headers(
            forStream: try #require(URL(string: "https://mn1.protv.ro/stirileprotvvideo/2026/12/12/1/x.mp4")),
            articleURL: try #require(URL(string: "http://STIRILEPROTV.ro/divers/x.html")))
        #expect(protv["Referer"] == "https://stirileprotv.ro/")
        let kanald = StreamPlayback.headers(
            forStream: try #require(URL(string: "https://cdn.knd.ro/media/1/x.mp4")),
            articleURL: try #require(URL(string: "https://www.kanald.ro/x-20552452")))
        #expect(kanald["Referer"] == "https://www.kanald.ro/")
        let observator = StreamPlayback.headers(
            forStream: try #require(URL(string: "https://sod3.antenaplay.ro/observatornews/a/index.m3u8")),
            articleURL: ObservatorVideo.referer)
        #expect(observator == ObservatorVideo.requestHeaders)
    }

    // MARK: Stall detection

    @Test("A stream stuck for more than 4 s after starting is reported once")
    func stallAfterStart() {
        var detector = StallDetector()
        detector.reset(at: 0, position: 0)
        #expect(detector.sample(at: 1, position: 0.9) == .healthy)
        #expect(detector.hasStarted)
        // Freezes at ~1 s: the reported Digi24 symptom.
        #expect(detector.sample(at: 2, position: 1.0) == .healthy)
        #expect(detector.sample(at: 4, position: 1.0) == .healthy)
        #expect(detector.sample(at: 6, position: 1.0) == .healthy, "exactly 4 s is still tolerated")
        #expect(detector.sample(at: 6.5, position: 1.0) == .stalled)
        #expect(detector.sample(at: 8, position: 1.0) == .healthy, "reported only once per stall")
        // Recovers: a later stall is reported again.
        #expect(detector.sample(at: 9, position: 2.0) == .healthy)
        #expect(detector.sample(at: 14, position: 2.0) == .stalled)
    }

    @Test("Before the first frame the startup budget (15 s) applies")
    func startupBudget() {
        var detector = StallDetector()
        detector.reset(at: 100, position: 0)
        #expect(detector.sample(at: 110, position: 0) == .healthy)
        #expect(!detector.hasStarted)
        #expect(detector.sample(at: 115.5, position: 0) == .stalled)
    }

    @Test("Pause/resume, seeks and the end of the video are never stalls")
    func notStalls() {
        var detector = StallDetector()
        detector.reset(at: 0, position: 0)
        #expect(detector.sample(at: 1, position: 1) == .healthy)
        // User paused at t=1 (no samples), resumed at t=60.
        detector.reset(at: 60, position: 1)
        #expect(detector.sample(at: 61, position: 2) == .healthy)
        // Seek backwards counts as movement.
        #expect(detector.sample(at: 62, position: 0.5) == .healthy)
        // Sitting at the end.
        #expect(detector.sample(at: 63, position: 30, atEnd: true) == .healthy)
        #expect(detector.sample(at: 70, position: 30, atEnd: true) == .healthy)
        // NaN positions (no item yet) are ignored.
        #expect(detector.sample(at: 71, position: .nan) == .healthy)
    }
}
