import Foundation
import Testing
@testable import StiriCore

@Suite("Video detection")
struct VideoDetectionTests {
    private func extract(_ file: String, _ url: String) throws -> ExtractedArticle {
        ArticleExtractor.extract(html: try Fixture.string(file), url: try #require(URL(string: url)))
    }

    @Test("ProTV reference article: MP4 stream plus its /video/play/…/EMBED/ fallback")
    func protvReference() throws {
        let article = try extract(
            "article_protv_video.html",
            "https://stirileprotv.ro/divers/mos-craciun-a-ajuns-deja-in-piata-constitutiei-copiii-au-stat-la-coada-sa-i-transmita-dorintele.html"
        )
        let video = try #require(article.video)
        #expect(video.kind == .stream)
        #expect(video.url.absoluteString == "https://mn1.protv.ro/stirileprotvvideo/2026/12/12/172612/19_mos_craciun.mp4")
        #expect(video.embedURL?.path().contains("/video/play/") == true)
        #expect(video.embedURL?.path().hasSuffix("/EMBED/") == true)
        #expect(article.wordCount >= 40, "the text is still extracted")
    }

    @Test("Digi24 video page: escaped JSON-LD contentUrl becomes a playable MP4 URL")
    func digiVideo() throws {
        let article = try extract("article_digi_video.html", "https://www.digi24.ro/video/ducu-bertzi-a-murit-anuntul-facut-de-familia-artistului-4076645")
        let video = try #require(article.video)
        #expect(video.kind == .stream)
        #expect(video.url.host() == "v1.iw.ro")
        #expect(video.url.pathExtension == "mp4")
        #expect(!video.url.absoluteString.contains("\\"))
    }

    @Test("Kanal D: MP4 stream with /video-embed/ fallback")
    func kanaldVideo() throws {
        let article = try extract("article_kanald.html", "https://www.kanald.ro/anca-aparitie-de-senzatie-in-rochie-de-mireasa-chiar-in-fata-lui-valentin-daniela-in-lacrimi-doare-in-momentul-acesta-20552452")
        let video = try #require(article.video)
        #expect(video.kind == .stream)
        #expect(video.url.host() == "cdn.knd.ro")
        #expect(video.embedURL?.path().contains("video-embed") == true)
    }

    @Test("Observator: embed-only VideoObject")
    func observatorEmbed() throws {
        let article = try extract("article_obs.html", "https://observatornews.ro/extern/momentul-exploziilor-devastatoare-din-serbia-marturii-din-infern-nea-aruncat-ca-pe-niste-papusi-de-carpa-675385.html")
        let video = try #require(article.video)
        #expect(video.kind == .embed)
        #expect(video.url.absoluteString.contains("observatornews.ro/guid.php"))
    }

    @Test("Agerpres: Facebook video iframe in the body is an embed; the body text survives")
    func agerpresIframe() throws {
        let article = try extract("article_agerpres.html", "https://agerpres.ro/sport-extern/2026/12/12/video-handbal-feminin-norvegia-a-invins-clar-danemarca-la-euro-2026--1621851")
        let video = try #require(article.video)
        #expect(video.kind == .embed)
        #expect(video.url.host()?.hasSuffix("facebook.com") == true)
        #expect(video.url.path().contains("/plugins/video"))
    }

    @Test("Articles without video report none; the earlier ProTV weather capture does have one")
    func noVideo() throws {
        let digi = try extract("article_digi.html", "https://www.digi24.ro/stiri/actualitate/politica/ministra-mediului-nicusor-dan-a-sunat-o-pe-giorgia-meloni-azi-noapte-l-am-vazut-ca-omul-de-stat-care-se-lupta-pentru-romani-4077061")
        let hotnews = try extract("article_hotnews.html", "https://hotnews.ro/consilier-al-departamentului-de-stat-al-sua-arestat-pentru-furt-de-informatii-guvernamentale-pe-care-le-a-introdus-inclusiv-in-grok-chatbotul-lui-elon-musk-2430487")
        #expect(digi.video == nil)
        #expect(hotnews.video == nil)
        let protv = try extract("article_protv.html", "https://stirileprotv.ro/stiri/vremea/un-nou-episod-de-iarna-grea-in-romania-cod-galben-de-viscol-si-temperaturi-de-pana-la-13-grade.html")
        #expect(protv.video?.url.lastPathComponent == "19_vreme_rea.mp4")
        #expect(protv.video?.posterURL != nil)
    }

    @Test("Only real video players count as embeds")
    func embedHosts() throws {
        let yes = ["https://www.youtube.com/embed/abc", "https://player.vimeo.com/video/1",
                   "https://www.facebook.com/plugins/video.php?href=x", "https://stirileprotv.ro/video/play/a/EMBED/"]
        let no = ["https://www.youtube.com/watch?v=abc", "https://www.facebook.com/plugins/post.php?href=x",
                  "https://www.google.com/maps/embed?pb=1", "https://ads.example.com/frame"]
        for string in yes { #expect(VideoDetector.isVideoEmbed(try #require(URL(string: string))), "\(string)") }
        for string in no { #expect(!VideoDetector.isVideoEmbed(try #require(URL(string: string))), "\(string)") }
    }

    @Test("Card video badge comes from the title and URL only")
    func videoHint() {
        #expect(Fixture.article("VIDEO Explozie la Belgrad", source: .protv).hasVideoHint)
        #expect(Fixture.article("Explozie la Belgrad", source: .protv, slug: "explozie-belgrad-video").hasVideoHint)
        #expect(!Fixture.article("Videochat cu ministrul", source: .digi24).hasVideoHint)
        #expect(!Fixture.article("Bugetul pe 2027", source: .hotnews).hasVideoHint)
    }

    @Test("Extracted articles cached before video support still decode")
    func legacyCacheDecodes() throws {
        let legacy = #"{"title":"T","blocks":[],"gallery":[],"method":"sourceRules"}"#
        let decoded = try JSONDecoder().decode(ExtractedArticle.self, from: Data(legacy.utf8))
        #expect(decoded.video == nil)
    }

    @Test("A re-checked page counts as changed when the newsroom attached the video later")
    func videoAttachedLater() throws {
        let clip = try #require(URL(string: "https://mn1.protv.ro/stirileprotvvideo/2026/12/22/172612/19_reportaj.mp4"))
        let text = ExtractedArticle(title: "T", blocks: [.paragraph("Același text.")], method: .sourceRules)
        var withVideo = text
        withVideo.video = ArticleVideo(kind: .stream, url: clip)
        #expect(ArticleContentService.isWorthShowing(withVideo, over: text))
        #expect(!ArticleContentService.isWorthShowing(text, over: text))
        #expect(!ArticleContentService.isWorthShowing(withVideo, over: withVideo))
    }
}
