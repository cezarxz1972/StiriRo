import Foundation
import Testing
@testable import StiriCore

/// Real pages of stirileprotv.ro from every year 2009–2019, saved in December 2026 (scripts and
/// styles removed): two of 14 May per year, and a third where a page is built differently.
@Suite("Old pages of Știrile ProTV")
struct ProTVLegacyPageTests {
    struct Page: Sendable, CustomTestStringConvertible {
        var file: String
        var url: String
        /// "2012-05-14 16:53", or only the day when the site kept nothing more.
        var published: String
        var title: String
        /// Characters of text the Reader shows, at least.
        var text: Int
        var picture: String?
        /// Path of the file or embed that plays.
        var video: String?
        var duration: Double?
        var subsite: String?
        var testDescription: String { file }
    }

    private static let base = "https://stirileprotv.ro/", files = "https://mn1.protv.ro/stirileprotvvideo/"

    static let pages: [Page] = [
        .init(file: "2009_1", url: "stiri/economie/mai-aveti-o-zi-la-dispozitie-ca-sa-va-declarati-venitul-de-luni-amenzi.html", published: "2009-05-14",
              title: "Mai aveti o zi la dispozitie", text: 900, picture: "2009/05/13/210000/60291085.jpg", video: "2009/05/14/170203/60291277.mp4", duration: 92, subsite: "economie"),
        .init(file: "2009_2", url: "stiri/politic/nastase-boala-romaniei-se-numeste-traian-basescu.html", published: "2009-05-14",
              title: "Nastase: Boala Romaniei", text: 500, picture: "2009/03/01/220000/60250193.jpg", subsite: "politic"),
        .init(file: "2010_1", url: "campanii/exista-viata-dupa-cutremur/exista-viata-dupa-cutremur-lipsa-comunicarii-blocheaza-consolidarea.html", published: "2010-05-14",
              title: "Exista viata dupa cutremur", text: 6000, picture: "2008/11/27/220000/60204039.jpg", video: "2010/05/14/164401/60423168.mp4", duration: 566, subsite: "campanii"),
        .init(file: "2010_2", url: "stiri/international/razboi-in-capitala-thailandei-cel-putin-sapte-oameni-au-murit.html", published: "2010-05-14",
              title: "Razboi in capitala Thailandei", text: 500, picture: "2010/04/06/210000/60415918.jpg", subsite: "international"),
        // One sentence beside a clip of five minutes; the page shares the newsroom's own card.
        .init(file: "2011_1", url: "stiri/sanatate/pizza-unul-dintre-cele-mai-populare-si-complete-alimente.html", published: "2011-05-14 16:58",
              title: "Pizza, unul dintre cele mai", text: 100, picture: "2011/05/14/092202/60490941.webp", video: "2011/05/14/092202/60490941.mp4", duration: 328, subsite: "sanatate"),
        .init(file: "2011_2", url: "show-buzz/61/taurii-merg-astazi-la-opera.html", published: "2011-05-14 16:51",
              title: "", text: 1900, picture: "2011/05/14/095002/60490951.webp", video: "2011/05/14/095002/60490951.mp4", duration: 109, subsite: "show-buzz"),
        .init(file: "2011_3", url: "stiri/international/un-muncitor-de-la-centrala-nucleara-fukushima-a-murit-vezi-de-ce.html", published: "2011-05-14 14:26",
              title: "Un muncitor de la centrala nucleara", text: 600, picture: "2011/05/08/210000/60489868.jpg", subsite: "international"),
        .init(file: "2012_1", url: "stiri/international/cazul-claudiu-crulic-are-o-trista-continuare-un-roman-aflat-in-greva-foamei-a-murit-in-italia.html",
              published: "2012-05-14 16:53", title: "Un detinut roman aflat in greva foamei", text: 2900, picture: "2012/01/22/220000/60543852.jpg",
              video: "2012/05/15/063109/60575248.mp4", duration: 144, subsite: "international"),
        .init(file: "2012_2", url: "fashion/vezi-cum-arata-apartamentul-de-80-de-milioane-de-euro-galerie-foto.html", published: "2012-05-14 17:28",
              title: "VEZI cum arata apartamentul", text: 950, picture: "2012/05/13/210000/60575099.jpg", subsite: "fashion"),
        .init(file: "2012_3", url: "stiri/arad/captura-de-20-de-tone-de-detergent-si-aproape-2-tone-de-cafea-recuperate-in-arad.html", published: "2012-05-14 16:43",
              title: "Captura de 20 de tone", text: 650, picture: "2012/05/14/140018/60575087.webp", video: "2012/05/14/140018/60575087.mp4", duration: 72, subsite: "arad"),
        .init(file: "2013_1", url: "stiri/ardeal/antrenament-pentru-cutremur.html", published: "2013-05-14 15:14",
              title: "Antrenament pentru cutremur", text: 800, picture: "2013/04/27/210000/61314398.jpg", video: "2013/05/14/120037/61322767.mp4", duration: 87, subsite: "ardeal"),
        // No picture of its own: the newsroom's card is not one.
        .init(file: "2013_2", url: "stiri/social/bacalaureat-2013-doar-16-elevi-din-arad-au-luat-peste-5-la-simularea-de-la-matematica.html", published: "2013-05-14 15:09",
              title: "BACALAUREAT 2013", text: 2100, picture: nil, subsite: "social"),
        .init(file: "2014_1", url: "show-buzz/fun/video-un-claun-ucigas-a-inspaimantat-trecatorii-dintr-o-parcare-reactiile-victimelor-farsei-sunt-unice.html",
              published: "2014-05-14 18:48", title: "", text: 650, picture: "2014/05/13/210000/61514191.jpg", video: "https://www.youtube.com/embed/8xSNiPx791A", subsite: "fun"),
        .init(file: "2014_2", url: "ilikeit/smart-things/stii-cum-sa-iti-protejezi-mesajele-spionul-edward-snowden-te-invata-cum-sa-iti-protejezi-emailurile-de-ochii-indiscreti-video.html",
              published: "2014-05-14 18:26", title: "", text: 1500, picture: "2011/10/20/210000/60523200.jpg", subsite: "ilikeit"),
        .init(file: "2015_1", url: "stiri/international/bataie-la-primaria-din-chisinau-socialistul-ion-ceban-l-a-tras-de-urechi-pe-primarul-dorin-chirtoaca-video.html",
              published: "2015-05-14 15:05", title: "", text: 500, picture: "2015/05/13/210000/61669066.jpg", video: "2015/05/14/121820/61669069.mp4", duration: 90, subsite: "international"),
        .init(file: "2015_2", url: "stiri/sport/simona-halep-venus-williams-in-optimile-turneului-de-la-roma-halep-ar-putea-sa-o-intalneasca-pe-dulgheru-in-sferturi.html",
              published: "2015-05-14 14:00", title: "", text: 2800, picture: "2015/05/13/210000/61669049.jpg", subsite: "sport"),
        .init(file: "2016_1", url: "stiri/international/presa-rusa-despre-scutul-de-la-deveselu-si-baza-din-polonia-ineficiente-in-fata-rachetelor-balistice-si-o-risipa-de-bani.html",
              published: "2016-05-14 15:22", title: "", text: 3400, picture: "2016/05/13/210000/61804889.jpg", video: "2016/05/14/165406/61804963.mp4", duration: 65, subsite: "international"),
        .init(file: "2016_2", url: "divertisment/news/a-ajuns-sa-manance-de-35-de-ori-pe-zi-dintr-un-motiv-incredibil-cum-arata-dupa-ce-a-facut-asta.html",
              published: "2016-05-14 12:13", title: "", text: 700, picture: "2016/05/13/210000/61804872.jpg", subsite: "divertisment"),
        .init(file: "2017_1", url: "stiri/international/presedintele-cehiei-catre-vladimir-putin-sunt-prea-multi-jurnalisti-ar-trebui-eliminati-reactia-liderului-de-la-kremlin.html",
              published: "2017-05-14 13:20", title: "", text: 1100, picture: "2017/05/13/210000/61885315.jpg", video: "https://www.youtube.com/embed/LhDW0WtFwAM", subsite: "international"),
        .init(file: "2017_2", url: "stiri/csid/de-ce-trebuie-sa-folositi-creme-cu-protectie-solara-indiferent-de-vreme-ce-procent-din-radiatiile-solare-este-absorbit.html",
              published: "2017-05-14 11:44", title: "", text: 4300, picture: "2017/05/11/210000/61885000.jpg", video: "2017/05/12/150006/61885060.mp4", duration: 317, subsite: "csid"),
        .init(file: "2018_1", url: "show-buzz/horoscop/horoscop-15-mai-2018-zodia-care-va-primi-o-suma-de-bani.html", published: "2018-05-14 23:06",
              title: "", text: 3900, picture: "2018/01/17/220000/61935045.jpg", video: "2018/05/15/062215/61959915.mp4", duration: 128, subsite: "horoscop"),
        .init(file: "2018_2", url: "cultura/unul-dintre-cele-mai-scumpe-tablouri-din-istorie-deteriorat-in-timp-ce-era-pregatit-pentru-licitatie.html",
              published: "2018-05-14 23:07", title: "", text: 1900, picture: "2018/05/13/210000/61959890.jpg", subsite: "cultura"),
        .init(file: "2019_1", url: "stiri/actualitate/ultimele-detalii-despre-mihai-constantinescu-anuntul-medicilor-de-la-floreasca.html", published: "2019-05-14 12:32",
              title: "", text: 850, picture: "2019/05/13/210000/62045428.jpg", video: "2019/05/14/101614/62045442.mp4", duration: 80, subsite: "actualitate"),
        .init(file: "2019_2", url: "stiri/politic/pnl-cere-ccr-sa-invalideze-mandatul-de-deputat-al-lui-liviu-dragnea-din-cauza-condamnarii.html", published: "2019-05-14 12:27",
              title: "", text: 9900, picture: "2017/11/12/220000/61921607.jpg", subsite: "politic"),
    ]

    @Test("Every year 2009–2019 has at least two pages here")
    func coverage() {
        for year in 2009...2019 { #expect(Self.pages.filter { $0.file.hasPrefix("\(year)_") }.count >= 2, "\(year)") }
    }

    @Test("Headline, real date, text, picture and video, and no invented hour or byline", arguments: pages)
    func page(_ page: Page) throws {
        let html = try Fixture.string("protv_archive_\(page.file).html"), url = try #require(URL(string: Self.base + page.url))
        let story = ArticleExtractor.extract(html: html, url: url)
        let facts = PageMetadataParser.parse(html: html, url: url)

        let parts = page.published.split(separator: " ")
        let printed = Self.bucharest.string(from: try #require(story.publishedAt))
        #expect(printed.hasPrefix(page.published))
        #expect(story.publishedPrecision == (parts.count == 1 ? .day : .second))
        #expect(facts.publishedAt == story.publishedAt)
        #expect(facts.publishedPrecision == story.publishedPrecision)

        #expect(!story.title.isEmpty && story.title.hasPrefix(page.title))
        #expect(!story.title.contains("&") || story.title.contains("& "))
        let text = story.blocks.compactMap { if case .paragraph(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        #expect(text.count >= page.text)
        #expect(story.method != .feedSummary)
        // Text of other stories, of the share buttons or of the page's tools is not the story's.
        for stray in ["Articol recomandat", "Recomandările noastre", "Generează rezumat", "canalul de social media", "protv.md", "adevarul.ro", "Osama bin Laden"] {
            #expect(!text.contains(stray), "\(stray)")
        }

        for picture in [story.leadImageURL, facts.imageURL] {
            #expect(picture?.path() == page.picture.map { "/img/" + $0 })
        }
        if let video = page.video {
            let expected = video.hasPrefix("https") ? video : Self.files + video
            #expect(VideoProbe.facts(html: html, url: url).hasVideo)
            #expect(story.video?.streamCandidates.contains { $0.absoluteString == expected } == true || story.video?.url.absoluteString == expected)
            if let duration = page.duration { #expect(VideoProbe.facts(html: html, url: url).duration == duration) }
        } else {
            #expect(!VideoProbe.facts(html: html, url: url).hasVideo)
            #expect(story.video == nil)
        }
        // Until November 2020 the site signed everything as the newsroom.
        #expect(AuthorNormalizer.normalize(story.author).map(AuthorNormalizer.isDesk) ?? true)
        #expect(ProTVEcosystemRegistry.subsite(for: url)?.id == page.subsite)
    }

    static let bucharest: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Europe/Bucharest")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    @Test("A page of \"Ultimele știri\": 48 stories with real headlines, times, pictures and video marks", arguments: [
        ("2012", 10118, 9, "2012-05-14 17:28", "2012-05-14 11:35", 42), ("2009", 11846, 34, "2009-05-14 12:00", "2009-05-13 12:00", 45),
    ])
    func listing(_ year: String, _ number: Int, _ videos: Int, _ newest: String, _ oldest: String, _ pictures: Int) async throws {
        let page = try #require(await ProTVTimeline.parse(try Fixture.data("protv_ultimele_\(year).html"), number: number))
        #expect(page.stories.count == 48)
        #expect(page.last == 12_384)
        #expect(page.stories.count { $0.hasVideo == true } == videos)
        #expect(page.stories.count { $0.hasVideo == false } == 48 - videos)
        #expect(Self.bucharest.string(from: try #require(page.newest)).hasPrefix(newest))
        #expect(Self.bucharest.string(from: try #require(page.oldest)).hasPrefix(oldest))
        // Until 2011 the site kept only the day.
        #expect(page.stories.allSatisfy { $0.effectiveDatePrecision == (year == "2009" ? .day : .second) })
        #expect(page.stories.allSatisfy { ProTVEcosystemRegistry.isAllowed($0.url) && !$0.title.contains("&quot;") && $0.source == .protv })
        // The newsroom's placeholder is no picture.
        #expect(page.stories.count { $0.imageURL != nil } == pictures)
    }
}
