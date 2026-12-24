import Foundation
import SwiftSoup
import Testing
@testable import StiriCore

@Suite("Observator video")
struct ObservatorVideoTests {
    @Test("guid from guid.php, embed.js and embed_weegoo.js; others rejected")
    func guidParsing() {
        #expect(ObservatorVideo.guid(from: URL(string: "https://observatornews.ro/guid.php?guid=8D4u44grZXZ&width=660&height=369")!) == "8D4u44grZXZ")
        #expect(ObservatorVideo.guid(from: URL(string: "https://ivm.antenaplay.ro/js/embed.js?id=Mk5IrJdtzgk&width=1")!) == "Mk5IrJdtzgk")
        #expect(ObservatorVideo.guid(from: URL(string: "https://ivm.antenaplay.ro/js/embed_weegoo.js?id=CQJMt9Gmxxu")!) == "CQJMt9Gmxxu")
        #expect(ObservatorVideo.guid(from: URL(string: "https://www.youtube.com/embed/abc?guid=8D4u44grZXZ")!) == nil)
        #expect(ObservatorVideo.guid(from: URL(string: "https://observatornews.ro/guid.php?guid=%3Cscript%3E")!) == nil)
        #expect(ObservatorVideo.guid(from: URL(string: "https://observatornews.ro/guid.php")!) == nil)
    }

    @Test("Player script URL requests no ads; headers carry Observator's Referer and Origin")
    func scriptURLAndHeaders() throws {
        let url = try #require(ObservatorVideo.playerScriptURL(guid: "8D4u44grZXZ"))
        #expect(url.host() == "ivm.antenaplay.ro" && url.path() == "/js/embed.js")
        #expect(url.absoluteString.contains("id=8D4u44grZXZ") && url.absoluteString.contains("ads=0"))
        #expect(ObservatorVideo.requestHeaders["Referer"] == "https://observatornews.ro/")
        #expect(ObservatorVideo.requestHeaders["Origin"] == "https://observatornews.ro")
        #expect(ObservatorVideo.requestHeaders["User-Agent"]?.contains("Safari") == true)
        #expect(ObservatorVideo.playerScriptURL(guid: "a b") == nil)
    }

    static let stream = "https://sod3.antenaplay.ro/observatornews/2026/12/13/b6f83f4454ac23df3dd8df2c56791fddeb550275209b7f4607ae55a04ca6118f_360p-wide.mp4/index.m3u8?version=1&session=3d149a&starttime=1797160000&endtime=1797170000&source=web&guid=8D4u44grZXZ&token=kukhKb"

    @Test("Signed HLS stream extracted from the player script in its different encodings")
    func streamExtraction() throws {
        let plain = """
        (function(){ var c=document.getElementById('__ivm');
        document.write('<a href="\(Self.stream)">\(Self.stream)</a>');
        var s=document.createElement('script'); s.src='//imasdk.googleapis.com/js/sdkloader/ima3.js';
        a.addEventListener('error', function(ev){ player.src("https://videoassets.antenaplay.ro/temp/oh-no.mp4"); }, true);
        })();
        """
        #expect(ObservatorVideo.streamURL(fromPlayerScript: plain)?.absoluteString == Self.stream)

        let jsonEscaped = #"var cfg={"src":"\#(Self.stream.replacing("/", with: "\\/").replacing("&", with: "\\u0026"))","type":"application/x-mpegURL"};"#
        #expect(ObservatorVideo.streamURL(fromPlayerScript: jsonEscaped)?.absoluteString == Self.stream)

        let htmlEscaped = "<source src=\"\(Self.stream.replacing("&", with: "&amp;"))\">"
        #expect(ObservatorVideo.streamURL(fromPlayerScript: htmlEscaped)?.absoluteString == Self.stream)

        let protocolRelative = "player.src({src:'\(Self.stream.dropFirst("https:".count))'})"
        #expect(ObservatorVideo.streamURL(fromPlayerScript: protocolRelative)?.absoluteString == Self.stream)
    }

    @Test("The anti-adblock placeholder is never played; MP4 used only when there is no HLS")
    func neverTheAdblockClip() {
        let onlyPlaceholder = #"player.src("https://videoassets.antenaplay.ro/temp/oh-no.mp4");"#
        #expect(ObservatorVideo.streamURL(fromPlayerScript: onlyPlaceholder) == nil)
        let mp4 = #"player.src("https://videoassets.antenaplay.ro/temp/oh-no.mp4"); var f="https://sod3.antenaplay.ro/observatornews/2026/12/13/abc_720p.mp4?token=x";"#
        #expect(ObservatorVideo.streamURL(fromPlayerScript: mp4)?.absoluteString == "https://sod3.antenaplay.ro/observatornews/2026/12/13/abc_720p.mp4?token=x")
        #expect(ObservatorVideo.streamURL(fromPlayerScript: "no video here //vjs.zencdn.net/7.18.1/video.min.js") == nil)
    }

    @Test("Web-embed fallback host page loads only the ad-free player script")
    func hostPage() throws {
        let html = try #require(ObservatorVideo.hostPageHTML(guid: "Mk5IrJdtzgk"))
        #expect(html.contains("https://ivm.antenaplay.ro/js/embed.js?id=Mk5IrJdtzgk"))
        #expect(html.contains("ads=0") && html.contains("div_id=__ivm") && html.contains("<div id=\"__ivm\">"))
        #expect(ObservatorVideo.hostPageHTML(guid: "\"><script>") == nil)
    }

    @Test("Observator article fixture: video detected as embed with a resolvable guid")
    func fixtureDetection() throws {
        let html = try Fixture.string("article_obs.html")
        let base = URL(string: "https://observatornews.ro/extern/momentul-exploziilor-devastatoare-din-serbia-675385.html")!
        let document = try SwiftSoup.parse(html, base.absoluteString)
        let video = try #require(VideoDetector.detect(in: document, baseURL: base))
        #expect(video.kind == .embed)
        #expect(ObservatorVideo.guid(from: video.url) == "Mk5IrJdtzgk")

        // Without JSON-LD, the ivmWrapper slot still yields the player.
        let bare = try SwiftSoup.parse(#"<div id="videoHolder" class="ivmWrapper" data-guid="Mk5IrJdtzgk" data-autoplay="0"></div>"#, base.absoluteString)
        let slot = try #require(VideoDetector.detect(in: bare, baseURL: base))
        #expect(slot.url.absoluteString == "https://observatornews.ro/guid.php?guid=Mk5IrJdtzgk&width=660&height=369")
    }

    private static let videoOfTheDay = #"<div class="videoofday"><span class="title">Videoclipul zilei</span><div id="observator-live-player-wrapper"><div class="thumb ivmWrapper" id="videoofday-vid" data-guid="oppvNSpvW33" data-autoplay="0" data-muted="1"></div></div></div>"#

    @Test("„Videoclipul zilei” is never taken for the article's own video")
    func videoOfTheDayIsIgnored() throws {
        let base = URL(string: "https://observatornews.ro/social/o-stire-fara-video-676553.html")!
        let page = try SwiftSoup.parse(Self.videoOfTheDay, base.absoluteString)
        #expect(VideoDetector.detect(in: page, baseURL: base) == nil)
    }

    @Test("The article's own player wins even when „Videoclipul zilei” comes first in the page")
    func ownPlayerBesideVideoOfTheDay() throws {
        let base = URL(string: "https://observatornews.ro/politic/live-text-676532.html")!
        let own = #"<div class="thumb video"><div class="ivmWrapper" data-guid="Mk5IrJdtzgk" data-autoplay="0"></div></div>"#
        let page = try SwiftSoup.parse(Self.videoOfTheDay + own, base.absoluteString)
        let video = try #require(VideoDetector.detect(in: page, baseURL: base))
        #expect(ObservatorVideo.guid(from: video.url) == "Mk5IrJdtzgk")
    }
}
