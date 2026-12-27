import Foundation

/// Text-level cleanup of reader blocks after the DOM walk: removes Romanian cross-promo,
/// audience prompts, polls, tag lines, copyright footers and orphan navigation leftovers that
/// survive the selector-based junk removal, and trims promo tails glued onto real paragraphs.
///
/// Every rule is deliberately narrow: a paragraph is dropped only when it *starts* with a
/// related-link marker, is a short call to action that names a channel (Google News, WhatsApp,
/// newsletter, app), or is one of a small set of filler words on its own. Short editorial
/// lines (Q&A, quotes, list items, subheadings, "Sursa: Reuters") are kept.
public enum ReaderCleanup {
    /// Cleans the extracted blocks in order. Never reorders; only drops or trims.
    public static func clean(_ blocks: [ArticleBlock]) -> [ArticleBlock] {
        let blocks = attachingCaptions(blocks)
        // A table of contents repeats the headings of the article as a list.
        let headings = Set(blocks.compactMap { if case .heading(let text) = $0 { folded(text) } else { nil } })
        var output: [ArticleBlock] = []
        output.reserveCapacity(blocks.count)
        var seenImages: [URL] = []
        for block in blocks {
            switch block {
            case .paragraph(let text):
                if let kept = cleanText(text) { output.append(.paragraph(kept)) }
            case .listItem(let text):
                if !headings.contains(folded(text)), let kept = cleanText(text) { output.append(.listItem(kept)) }
            case .quote(let text):
                if let kept = cleanText(text) { output.append(.quote(kept)) }
            case .heading(let text):
                if !isBoilerplate(text), !isOrphanFiller(text) { output.append(.heading(text)) }
            case .image(let url, let caption):
                // The same photo is often repeated (lazy-load placeholder + real tag).
                guard !seenImages.contains(where: { ImageIdentity.same($0, url) }) else { continue }
                seenImages.append(url)
                output.append(.image(url, caption: cleanCaption(caption)))
            case .table, .callout, .embedCard:
                output.append(block)
            }
        }
        return droppingRepeats(output)
    }

    /// A photo credit written as its own paragraph ("Zürich. Sursa foto: arhivă personală") belongs
    /// to the picture above it; without a picture it is a broken caption and goes away.
    static func attachingCaptions(_ blocks: [ArticleBlock]) -> [ArticleBlock] {
        var output: [ArticleBlock] = []
        for block in blocks {
            guard case .paragraph(let text) = block, text.count <= 220,
                  text.contains(/(?i)(?:surs[aă]\s+foto|foto|credit foto)\s*:\s*[^:]{2,80}$/) else {
                output.append(block)
                continue
            }
            if case .image(let url, nil)? = output.last {
                output[output.count - 1] = .image(url, caption: cleanCaption(text))
            }
        }
        return output
    }

    /// The lead is often the first body sentence again, sometimes with a source credit added:
    /// keeps the longer of the two. Also drops a paragraph repeated right after itself.
    static func droppingRepeats(_ blocks: [ArticleBlock]) -> [ArticleBlock] {
        var output: [ArticleBlock] = []
        for block in blocks {
            if case .paragraph(let text) = block, case .paragraph(let previous)? = output.last, isRepeat(previous, text) {
                if text.count > previous.count { output[output.count - 1] = block }
                continue
            }
            // Key points or a photo may sit between the lead and its repetition.
            if case .paragraph(let text) = block, (2...4).contains(output.count), case .paragraph(let lead) = output[0], isRepeat(lead, text) {
                if text.count > lead.count { output[0] = block }
                continue
            }
            output.append(block)
        }
        return output
    }

    static func isRepeat(_ a: String, _ b: String) -> Bool {
        let first = folded(a).split(separator: " "), second = folded(b).split(separator: " ")
        let (short, long) = first.count <= second.count ? (first, second) : (second, first)
        guard short.count >= 6 else { return first == second }
        let words = Set(long)
        // "La Cluj vor fi 12 grade" after "La Iași vor fi 9 grade": same sentence, another fact.
        guard short.allSatisfy({ !$0.contains(where: \.isNumber) || words.contains($0) }) else { return false }
        let shared = short.count(where: words.contains)
        // Nearly every word of the shorter one, and no long new text in the longer one.
        return Double(shared) >= Double(short.count) * 0.9 && Double(long.count) <= Double(short.count) * 1.5 + 4
    }

    /// Agerpres signs its texts inside the last paragraph: "… AGERPRES/(AS - redactor: …)".
    static func droppingAgencyCredit(_ blocks: [ArticleBlock]) -> [ArticleBlock] {
        blocks.compactMap { block in
            guard case .paragraph(let text) = block,
                  let range = text.firstRange(of: /\s*\(?AGERPRES\s*[\/,]?\s*\((?:[^()]|\([^()]*\))*\)?\s*$/) else { return block }
            let kept = String(text[..<range.lowerBound])
            return kept.count > 1 ? .paragraph(kept) : nil
        }
    }

    /// The paragraph with any promo tail removed, or nil when the whole line is boilerplate.
    public static func cleanText(_ text: String) -> String? {
        let trimmed = HTMLText.collapseWhitespace(text)
        // Trim a promo tail first, so "…a declarat el. Urmărește-ne pe Google News" keeps its sentence.
        let stripped = strippingPromoTail(trimmed)
        guard stripped.count > 1, !isBoilerplate(stripped), !isOrphanFiller(stripped), StaffLine.staff(stripped) == nil else { return nil }
        return stripped
    }

    // MARK: - Rules

    /// Lowercased, diacritic-folded, punctuation → space, whitespace collapsed.
    static func folded(_ text: String) -> String {
        RomanianText.normalize(text).split(separator: " ").joined(separator: " ")
    }

    /// Related-article markers. A paragraph that starts with one (usually followed by ":" and
    /// a headline) is a cross-promo link, whatever its length.
    static let relatedPrefixes = [
        "citeste si", "cititi si", "citeste si despre", "citeste mai mult", "citeste mai multe", "vezi si", "vezi aici",
        "recomandari", "recomandarea noastra", "articole similare", "articole recomandate", "alte stiri",
        "mai mult despre", "nu rata", "te ar putea interesa", "s ar putea sa te intereseze", "afla mai multe",
        "stiri similare", "pe aceeasi tema", "legaturi utile", "adauga ne ca sursa", "adauga ca sursa",
        "setarile tale privind cookie",
    ]

    /// Channel words of audience prompts.
    static let promoChannels = [
        "google news", "google discover", "whatsapp", "telegram", "newsletter", "aplicatia", "aplicatie", "facebook", "instagram",
        "tiktok", "youtube", "canalul", "canal", "notificari", "podcast",
    ]

    /// Calls to action that, together with a channel word, make an audience prompt.
    static let promoVerbs = [
        "urmareste", "urmariti", "urmareste ne", "aboneaza", "abonati", "abonare", "alatura", "intra pe", "intra in",
        "descarca", "click", "apasa", "da follow", "fii la curent", "afla primul", "afla primii", "afla rapid",
        "comunitatea", "instaleaza", "activeaza", "inscrie te", "te poti abona",
    ]

    /// Words by which an outlet refers to itself in its own prompts.
    static let selfReferences = [
        "ne", "noastra", "nostru", "noastre", "nostri", "digi24", "protv", "pro tv", "observator", "hotnews",
        "kanal d", "kanald", "agerpres", "antena",
    ]

    /// Lines that are never journalism when short, matched as prefixes of the folded text.
    static let shortPrefixes = [
        "sursa foto", "foto sursa", "foto shutterstock", "foto: shutterstock", "foto profimedia", "foto inquam",
        "click aici", "loading", "publicitate", "continut sponsorizat", "articol sponsorizat", "material publicitar",
        "advertorial", "galerie foto", "vezi galeria", "vezi toate fotografiile", "vezi foto",
        "vezi video", "etichete", "tag uri", "taguri", "tags", "cuvinte cheie", "lasa un comentariu",
        "adauga un comentariu", "scrie un comentariu", "comentarii", "comenteaza", "distribuie", "editor",
    ]

    /// Copyright / reproduction disclaimers (site footers that leak into the body).
    static let footerMarkers = [
        "toate drepturile rezervate", "all rights reserved", "copyright", "preluarea integrala",
        "reproducerea integrala", "este interzisa preluarea", "fara acordul scris", "fara acordul prealabil",
        "orice reproducere", "retransmisia integrala",
    ]

    /// Navigation leftovers that are never a paragraph on their own.
    static let fillerWords: Set<String> = [
        "foto", "video", "foto video", "video foto", "galerie", "galerie foto", "distribuie", "share", "sursa",
        "sursa foto", "publicitate", "reclama", "sondaj", "comentarii", "comenteaza", "tweet", "print",
        "printeaza", "trimite", "email", "e mail", "abonare", "aboneaza te", "citeste", "citeste si", "vezi",
        "vezi si", "update", "loading", "se incarca", "advertorial", "continut sponsorizat", "foto galerie",
        "playlist", "urmatorul articol", "articolul anterior", "inapoi", "mai mult", "mai multe", "detalii",
        "facebook", "twitter", "whatsapp", "telegram", "x", "linkedin", "copiaza link", "copiaza linkul",
        "profimedia", "shutterstock", "inquam photos", "getty images", "hepta",
    ]

    /// Cross-promo, audience prompts, polls, tags, comment placeholders and footers.
    public static func isBoilerplate(_ text: String) -> Bool {
        let folded = folded(text)
        guard !folded.isEmpty else { return true }
        if relatedPrefixes.contains(where: { startsWithWord(folded, $0) }) {
            // "Citește și: …" / "Vezi și …" lines are links whatever their length; a genuine
            // paragraph never opens with these words.
            return folded.count < 400
        }
        if folded.count < 220, promoChannels.contains(where: { containsWordPrefix(folded, $0) }) {
            // A call to action about the outlet's own channels, not a story that mentions WhatsApp.
            let opensWithCall = promoVerbs.contains { startsWithWord(folded, $0) }
            let selfReference = selfReferences.contains { containsWord(folded, $0) }
            if opensWithCall || (selfReference && promoVerbs.contains(where: folded.contains)) { return true }
        }
        if folded.count < 140, shortPrefixes.contains(where: { startsWithWord(folded, $0) }) {
            return true
        }
        // "FOTO: Inquam Photos", "VIDEO | Momentul…", "Foto/ Profimedia" credits and labels (not "Video-ul…").
        if folded.count < 140, text.firstMatch(of: /^\s*(?:(?i:foto|video|galerie foto)\s*[:|\/]|(?:FOTO|VIDEO)(?:\s|$))/) != nil {
            return true
        }
        if folded.count < 400 {
            if text.trimmingCharacters(in: .whitespaces).hasPrefix("©") { return true }
            if footerMarkers.contains(where: folded.contains) { return true }
        }
        return false
    }

    /// A standalone 1–3 word navigation leftover ("FOTO", "VIDEO", "Distribuie", "Sursa:").
    public static func isOrphanFiller(_ text: String) -> Bool {
        let folded = folded(text)
        guard folded.split(separator: " ").count <= 3 else { return false }
        return fillerWords.contains(folded)
    }

    /// Cuts a "Citește și: …" / "Urmărește-ne pe Google News" tail glued after the last sentence.
    static func strippingPromoTail(_ text: String) -> String {
        let pattern = #"([.!?…”"»)])\s+(?:cite[șşs]te\s+[șşs]i|vezi\s+[șşs]i|nu\s+rata|mai\s+mult\s+despre|urm[ăa]re[șşs]te-ne|abonea[zț]ă-te|aboneaz[ăa]-te|descarc[ăa]\s+aplica[țţt]ia)\b.*$"#
        guard let regex = try? Regex(pattern).ignoresCase().dotMatchesNewlines(),
              let match = text.firstMatch(of: regex) else { return text }
        let head = text[..<match.range.lowerBound]
        // Keep the sentence terminator (first character of the match).
        let terminator = text[match.range].prefix(1)
        let kept = String(head + terminator)
        // Only trim when a real paragraph remains.
        return kept.count >= 40 ? kept : text
    }

    /// Caption without "[Sursa: …]" / "Sursa foto: …" duplicate credits; nil when nothing remains.
    public static func cleanCaption(_ caption: String?) -> String? {
        guard var caption else { return nil }
        caption = caption.replacing(/\[\s*(?i:sursa|sursă|foto|credit)[^\]]*\]/, with: "")
        caption = caption.replacing(/\(\s*(?i:sursa foto|sursă foto|foto)\s*:[^)]*\)/, with: "")
        if let range = caption.firstRange(of: /(?i)\s*(?:sursa|sursă)\s+foto\s*:.*$/) {
            caption.removeSubrange(range)
        }
        caption = HTMLText.collapseWhitespace(caption)
        guard caption.count > 1, !isOrphanFiller(caption) else { return nil }
        // "G4Media" / "Digi24" under a photo names the outlet, not the picture.
        if caption.count < 25, AuthorNormalizer.isDesk(caption) { return nil }
        let folded = folded(caption)
        if folded.hasPrefix("sursa foto") || folded.hasPrefix("foto ") && folded.count < 40 { return nil }
        return caption
    }

    private static func startsWithWord(_ folded: String, _ prefix: String) -> Bool {
        folded == prefix || folded.hasPrefix(prefix + " ")
    }

    /// "newsletter" matches "newsletterul", "aplicatia" matches "aplicatiaa…".
    private static func containsWordPrefix(_ folded: String, _ word: String) -> Bool {
        (" " + folded).contains(" " + word)
    }

    private static func containsWord(_ folded: String, _ word: String) -> Bool {
        (" " + folded + " ").contains(" " + word + " ")
    }
}

/// Rejects images that are not editorial photos: tracking pixels, author avatars, social share
/// icons, logos, badges and promo banners.
public enum ReaderImageFilter {
    /// Path tokens that mark non-editorial artwork.
    static let blockedTokens: Set<String> = [
        "avatar", "avatars", "gravatar", "author", "authors", "autor", "autori", "profile", "profil",
        "pixel", "tracking", "tracker", "beacon", "spacer", "blank", "transparent", "placeholder", "lazy",
        "share", "sharing", "social", "facebook", "fb", "twitter", "whatsapp", "telegram", "instagram",
        "tiktok", "linkedin", "pinterest", "youtube", "googlenews", "gnews", "appstore", "googleplay", "playstore",
        "badge", "badges", "banner", "banners", "promo", "promotion", "sponsor", "sponsored", "advert", "ads",
        "adserver", "emoji", "emojis", "icon", "icons", "favicon", "logo", "logos", "sprite", "button", "btn",
        "1x1", "newsletter",
    ]

    /// Words in `class` / `alt` / `id` attributes that mark non-editorial images.
    static let blockedAttributeWords = [
        "avatar", "author", "autor", "gravatar", "emoji", "icon", "logo", "share", "social", "badge", "banner",
        "promo", "sponsor", "pixel", "tracking", "newsletter",
    ]

    /// - Parameters:
    ///   - width / height: declared size (`width`/`height` attributes or URL query), if any.
    ///   - attributes: `class`, `id` and `alt` of the image and its wrapper.
    public static func isEditorial(_ url: URL, width: Int? = nil, height: Int? = nil, attributes: [String] = []) -> Bool {
        let lower = url.absoluteString.lowercased()
        if lower.hasPrefix("data:") { return false }
        if PromoImageFilter.isPromo(url) { return false }
        let path = url.path().lowercased()
        if path.hasSuffix(".svg") || path.hasSuffix(".gif") || path.hasSuffix(".ico") { return false }
        // Photos received over WhatsApp keep the app's file name ("WhatsApp-Image-2025-09-08…").
        let name = path.replacing("whatsapp-image", with: "photo")
        let tokens = Set(name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        if !tokens.isDisjoint(with: blockedTokens) { return false }
        if lower.contains("gravatar.com") || lower.contains("/wp-content/plugins/") { return false }

        let queryWidth = queryInt(url, ["w", "width", "resize_w"])
        let queryHeight = queryInt(url, ["h", "height", "resize_h"])
        if let w = width ?? queryWidth, w < 200 { return false }
        if let h = height ?? queryHeight, h < 100 { return false }

        let attributeText = attributes.joined(separator: " ").lowercased()
        if blockedAttributeWords.contains(where: attributeText.contains) { return false }
        return true
    }

    private static func queryInt(_ url: URL, _ names: [String]) -> Int? {
        guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        for item in items where names.contains(item.name.lowercased()) {
            if let value = item.value.flatMap({ Int($0) }) { return value }
        }
        return nil
    }
}
