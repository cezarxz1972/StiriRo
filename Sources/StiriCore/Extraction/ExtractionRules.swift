import Foundation

/// Per-outlet CSS selectors, verified against live article pages (December 2026).
struct ExtractionRules: Sendable {
    let lead: [String]
    let body: [String]
    let author: [String]
    let remove: [String]

    static func rules(for source: NewsSource?) -> ExtractionRules {
        switch source {
        case .digi24:
            ExtractionRules(
                lead: [".article-intro", ".data-app-meta-article > p:first-of-type"],
                body: [".entry.data-app-meta-article", "article .entry", ".article-content"],
                author: [".author-meta a", ".article-author", "[rel=author]"],
                remove: [".article-related", ".related-news", ".entry-video", ".video-player", ".gallery-slider"]
            )
        case .protv:
            ExtractionRules(
                lead: [".article-content__lead"],
                body: [".article-content__text", ".article-text"],
                author: [".article-author", "a[href*=/autor/]"],
                remove: [".ai-summary", ".article-summary", ".brands-section", ".suggested-articles", ".main-videoplayer-container"]
            )
        case .observator:
            ExtractionRules(
                // The lead paragraph sits at the end of the header block, which is stripped.
                lead: [".header-cnt > p", "article.cnt > p"],
                body: ["article.cnt", ".center-cnt"],
                author: [".article-autor a", ".headline-link"],
                remove: [
                    ".lista-linkuri-in-article", ".linkuri-in-article", ".small-news", ".share-nav", ".space-all",
                    ".header-cnt", ".headline-author", "[class*=autor-item]", "[class*=autor-info]",
                ]
            )
        case .agerpres:
            ExtractionRules(
                lead: [],
                body: [".mx-auto.pt-3", "article .mx-auto"],
                author: [".article-author", "[rel=author]"],
                remove: [".form-check-reverse", ".news-description"]
            )
        case .kanald:
            ExtractionRules(
                lead: [".lead-title"],
                body: [".article-body.entry-content", ".article-body"],
                author: [".author-name", ".article-author", "[rel=author]"],
                remove: [".video-wrapper", ".next-slide", ".prev-slide", ".card-body"]
            )
        case .hotnews:
            ExtractionRules(
                lead: [],
                body: [".article-single-content", ".entry-content"],
                author: [".author-name", "a[href*=/author/]", "[rel=author]"],
                remove: [".hn-related", ".wp-block-embed", "[class*=hn2-as]"]
            )
        case nil:
            ExtractionRules(lead: [], body: ["article", "main"], author: ["[rel=author]", ".author"], remove: [])
        default:
            // Custom RSS sources: the common WordPress / news-theme containers, most specific
            // first, then the generic `article` / `main` the block walker already handles.
            ExtractionRules(
                lead: [".entry-summary", ".article-lead", ".lead"],
                body: [".entry-content", ".post-content", ".article-content", ".article-body", ".single-content",
                       "[itemprop=articleBody]", "article", "main"],
                author: [".author-name", "[rel=author]", ".byline a", ".byline", "a[href*=/author/]", "a[href*=/autor/]",
                         ".post-author", ".author"],
                remove: [".wp-block-embed", ".jp-relatedposts", ".sharedaddy", ".yarpp-related"]
            )
        }
    }

    /// Ads, trackers, cookie banners, newsletter boxes, social widgets and clickbait blocks.
    static let globalRemove: [String] = [
        "script", "style", "noscript", "iframe", "form", "button", "svg", "ins", "nav", "footer", "aside",
        "video", "audio", "object", "embed",
        "[class*=banner]", "[id*=banner]", "[class^=ad-]", "[class~=(^|\\s)ad-]", "[id^=ad-]", "[id^=div-gpt]",
        "[class*=adsense]", "[class*=AdSense]", "[class*=advert]", "[class*=dfp]", "[data-ad-slot]",
        "[class*=outstream]", "[class*=newsletter]", "[class*=cookie]", "[class*=consent]", "[class*=gdpr]",
        "[class*=share]", "[class*=social]", "[class*=related]", "[class*=recomand]", "[class*=popular]",
        "[class*=comments]", "[class*=widget]", "[class*=sponsor]", "[class*=promo]", "[class*=taboola]",
        "[id*=taboola]", "[class*=outbrain]", "[class*=paywall]", "[class*=subscribe]", "[class*=follow]",
        "[class*=breadcrumb]", "[class*=tags]", "[class*=recommended]", "[class*=most-read]", "[class*=read-also]",
        // Polls, comment placeholders, tag clouds, social embed wrappers and site footers.
        "[class*=poll]", "[id*=poll]", "[class*=sondaj]", "[id*=sondaj]", "[class*=quiz]", "[class*=survey]",
        "[class*=comment]", "#comments", "#disqus_thread", "[class*=disqus]", "[class*=tag-cloud]", "[class*=tagcloud]",
        "[class*=post-tags]", "[class*=article-tags]", "[class*=citeste-si]", "[class*=vezi-si]", "[class*=alte-stiri]",
        "[class*=google-news]", "[class*=gnews]", "[class*=whatsapp]", "[class*=telegram]", "[class*=app-download]",
        "[class*=copyright]", "[class*=disclaimer]", "[class*=author-box]", "[class*=author-bio]", "[class*=avatar]",
        ".twitter-tweet:not(:has(p))", ".instagram-media:not(:has(p))", ".tiktok-embed:not(:has(p))", ".fb-post",
    ]
}
