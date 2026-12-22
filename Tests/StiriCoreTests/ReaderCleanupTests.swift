import Foundation
import Testing
@testable import StiriCore

@Suite("Reader cleanup")
struct ReaderCleanupTests {
    static let lead = "Guvernul a aprobat sâmbătă noul pachet de măsuri fiscale, după o ședință care a durat aproape opt ore, au declarat surse oficiale."
    static let body = "Ministrul Finanțelor a explicat că măsurile vor intra în vigoare de la 1 ianuarie și vor afecta în special companiile mari din energie."
    static let last = "Proiectul ajunge luni în Parlament, unde opoziția a anunțat deja că va depune amendamente la fiecare articol important."

    static let html = """
    <html><head><meta property="og:title" content="Guvernul a aprobat pachetul fiscal | Digi24">
    <meta property="og:image" content="https://s.digi24.ro/media/lead-foto.jpg"></head><body>
    <div class="entry data-app-meta-article">
      <p>\(lead)</p>
      <p>FOTO</p>
      <p>\(body) Citește și: Ce se schimbă la pensii din ianuarie</p>
      <p>Citește și: Ce se schimbă la pensii din ianuarie, explicat pas cu pas pentru toți cei care au depus dosarul în ultimele luni și așteaptă recalcularea promisă de guvern în această toamnă</p>
      <p>Vezi și: Cine sunt noii secretari de stat</p>
      <p>Reporter: Ce ați decis?</p>
      <p>Ministru: „Nu renunțăm la reformă.”</p>
      <p>Mesajele au fost trimise pe WhatsApp, potrivit anchetatorilor.</p>
      <p>Urmărește-ne pe Google News și află primul cele mai importante știri.</p>
      <p>Abonează-te la newsletterul Digi24 pentru un rezumat zilnic.</p>
      <p>Intră pe canalul nostru de WhatsApp pentru știri de ultimă oră</p>
      <p>Distribuie</p>
      <p>Sursa:</p>
      <p>Sursa: Reuters</p>
      <div class="poll-widget"><p>Sondaj: Sunteți de acord cu noile taxe? Da / Nu / Nu știu</p></div>
      <figure><img src="https://s.digi24.ro/media/avatars/autor-ion.jpg"><figcaption>Ion Popescu</figcaption></figure>
      <p><img src="https://s.digi24.ro/pixel.gif" width="1" height="1"></p>
      <p><img src="https://s.digi24.ro/static/share-facebook.png"></p>
      <figure><img src="https://s.digi24.ro/media/2026/12/sedinta-guvern.jpg" width="900"><figcaption>Ședința de guvern de sâmbătă [Sursa: Inquam Photos]</figcaption></figure>
      <h2>Ce urmează</h2>
      <ul><li>Dezbatere în comisii</li><li>Vot final în plen</li></ul>
      <p>Tag-uri: guvern, taxe, buget</p>
      <p>\(last)</p>
      <p>© 2026 Digi24. Toate drepturile rezervate. Preluarea fără acordul scris este interzisă.</p>
    </div></body></html>
    """

    @Test("Strips Romanian cross-promo, audience prompts, polls, filler and footers; keeps journalism")
    func boilerplate() throws {
        let url = try #require(URL(string: "https://www.digi24.ro/stiri/actualitate/politica/guvernul-a-aprobat-pachetul-4077999"))
        let article = ArticleExtractor.extract(html: Self.html, url: url)
        let texts = article.blocks.compactMap { block -> String? in
            switch block {
            case .paragraph(let text), .heading(let text), .listItem(let text), .quote(let text): text
            default: nil
            }
        }
        let joined = texts.joined(separator: "\n")

        // Lead and final paragraph always survive.
        #expect(texts.first == Self.lead)
        #expect(texts.last == Self.last)
        // Promo tail trimmed off a real paragraph.
        #expect(texts.contains(Self.body))
        // Journalism kept: Q&A, quote, attribution, WhatsApp mentioned in a story, subheading, list.
        for kept in ["Reporter: Ce ați decis?", "Ministru: „Nu renunțăm la reformă.”", "Sursa: Reuters",
                     "Mesajele au fost trimise pe WhatsApp, potrivit anchetatorilor.", "Ce urmează",
                     "Dezbatere în comisii", "Vot final în plen"] {
            #expect(texts.contains(kept), "dropped: \(kept)")
        }
        // Clutter gone.
        for junk in ["Citește și", "Vezi și", "Google News", "newsletter", "canalul nostru", "Sondaj", "Tag-uri",
                     "Toate drepturile", "Distribuie"] {
            #expect(!joined.contains(junk), "kept: \(junk)")
        }
        #expect(!texts.contains("FOTO"))
        #expect(!texts.contains("Sursa:"))

        // Only the editorial photo remains, with a clean caption.
        let images = article.blocks.compactMap { block -> (URL, String?)? in
            if case .image(let url, let caption) = block { (url, caption) } else { nil }
        }
        #expect(images.count == 1)
        #expect(images.first?.0.lastPathComponent == "sedinta-guvern.jpg")
        #expect(images.first?.1 == "Ședința de guvern de sâmbătă")
        #expect(article.gallery.map(\.lastPathComponent) == ["sedinta-guvern.jpg"])
    }

    @Test("Line rules: related links, prompts and filler vs. short editorial lines")
    func lineRules() {
        // Dropped.
        for line in ["Citește și: Cine câștigă", "CITEȘTE ȘI despre: alegeri", "Nu rata: interviul complet",
                     "Mai mult despre: buget", "Recomandări", "Articole similare", "Alte știri",
                     "Descarcă aplicația Observator", "Publicitate", "Conținut sponsorizat", "VIDEO", "Foto",
                     "Distribuie", "Sursa:", "Sursa foto: Shutterstock", "Sondaj", "Etichete: buget, taxe",
                     "Lasă un comentariu", "Urmărește Știrile ProTV pe Google News"] {
            #expect(ReaderCleanup.cleanText(line) == nil, "kept: \(line)")
        }
        // Kept.
        for line in ["Da.", "Reporter: De ce?", "„Nu.”", "Sondaj INSCOP: 41% dintre români vor alegeri anticipate.",
                     "Comentariile ministrului au stârnit reacții dure în coaliție.", "Sursa: Agerpres",
                     "Video-ul a fost publicat aseară pe rețelele sociale de primărie, iar imaginile au devenit virale.",
                     "Poliția a deschis un dosar penal pentru ultraj."] {
            #expect(ReaderCleanup.cleanText(line) == line, "dropped: \(line)")
        }
        // Promo tail trimmed, sentence kept.
        #expect(ReaderCleanup.cleanText("Poliția a deschis un dosar penal pentru ultraj și distrugere. Urmărește-ne pe Google News!")
            == "Poliția a deschis un dosar penal pentru ultraj și distrugere.")
    }

    @Test("Image filter rejects avatars, pixels, share icons, banners; keeps editorial photos")
    func images() throws {
        func url(_ string: String) throws -> URL { try #require(URL(string: string)) }
        #expect(ReaderImageFilter.isEditorial(try url("https://cdn.knd.ro/media/521/2862/1792/20552452/1/casa-iubirii-4.jpg?width=780&height=377")))
        #expect(ReaderImageFilter.isEditorial(try url("https://agerpres.ro/data/202612/20261212232804_685416.jpg")))
        #expect(!ReaderImageFilter.isEditorial(try url("https://hotnews.ro/wp-content/uploads/avatars/ana.jpg")))
        #expect(!ReaderImageFilter.isEditorial(try url("https://secure.gravatar.com/avatar/abc?s=96")))
        #expect(!ReaderImageFilter.isEditorial(try url("https://x.ro/img/whatsapp-share.png")))
        #expect(!ReaderImageFilter.isEditorial(try url("https://x.ro/banners/promo-app.jpg")))
        #expect(!ReaderImageFilter.isEditorial(try url("https://x.ro/photo.jpg?w=40")))
        #expect(!ReaderImageFilter.isEditorial(try url("https://x.ro/photo.jpg"), width: 1, height: 1))
        #expect(!ReaderImageFilter.isEditorial(try url("https://x.ro/photo.jpg"), attributes: ["author-avatar"]))
    }

    @Test("Every fixture keeps a full body with its lead and final paragraphs", arguments: [
        ("article_digi.html", "https://www.digi24.ro/stiri/actualitate/x-4077061", "Ministra Mediului, Natalia Intotero", "„Poporul român"),
        ("article_protv.html", "https://stirileprotv.ro/stiri/vremea/a.html", "Meteorologii anunță", "Deși tronsonul"),
        ("article_protv_video.html", "https://stirileprotv.ro/stiri/actualitate/b.html", "Capitala intră", "În total, în Capitală"),
        ("article_obs.html", "https://observatornews.ro/extern/c-675385.html", "Catastrofă", "Întreaga lume"),
        ("article_agerpres.html", "https://agerpres.ro/politica/2026/12/12/d--1.html", "Selecționata Norvegiei", "Primele două clasate"),
        ("article_kanald.html", "https://www.kanald.ro/e", "Momente emoționante", "La final, Anca"),
        ("article_hotnews.html", "https://hotnews.ro/f-2000000", "Un fost funcţionar", "Răspunzând la o postare"),
    ])
    func fixtures(file: String, link: String, first: String, last: String) throws {
        let article = ArticleExtractor.extract(html: try Fixture.string(file), url: try #require(URL(string: link)))
        let paragraphs = article.blocks.compactMap { block -> String? in
            if case .paragraph(let text) = block { text } else { nil }
        }
        #expect(paragraphs.count >= 4, "\(file)")
        #expect(paragraphs.first?.hasPrefix(first) == true, "\(file) lead: \(paragraphs.first ?? "-")")
        #expect(paragraphs.last?.hasPrefix(last) == true, "\(file) last: \(paragraphs.last ?? "-")")
        for paragraph in paragraphs {
            let folded = RomanianText.normalize(paragraph)
            #expect(!folded.hasPrefix("citeste si"), "\(file): \(paragraph)")
            #expect(!folded.contains("google news"), "\(file): \(paragraph)")
        }
        for case .image(_, let caption?) in article.blocks {
            #expect(!caption.contains("[Sursa"), "\(file): \(caption)")
        }
    }
}
