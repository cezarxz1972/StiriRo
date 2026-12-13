import WebKit

/// Compiles (once per kind) WebKit content-blocking rule lists for ad networks, trackers and
/// cookie/newsletter overlays used by Romanian news sites.
///
/// - `.full`: article browsing (`WebModeView`) and generic embeds.
/// - `.playerSafe`: video players that refuse to start when their ad SDK cannot load. Observator's
///   Antena player swaps in an "adblocker detected" clip when Google's IMA script
///   (`imasdk.googleapis.com`) fails to load, so this list lets that one script through, keeps
///   every other tracker blocked and hides nothing with CSS (player controls use "ad"-like
///   class names). The player itself is requested with `ads=0`.
@MainActor
enum ContentBlocker {
    enum Kind: String {
        case full = "StiriRO-Blocker-v1"
        case playerSafe = "StiriRO-PlayerSafe-v1"
    }

    private static var compiled: [Kind: WKContentRuleList] = [:]

    static func ruleList(_ kind: Kind = .full) async -> WKContentRuleList? {
        if let list = compiled[kind] { return list }
        guard let store = WKContentRuleListStore.default() else { return nil }
        if let existing = try? await store.contentRuleList(forIdentifier: kind.rawValue) {
            compiled[kind] = existing
            return existing
        }
        let list = try? await store.compileContentRuleList(forIdentifier: kind.rawValue, encodedContentRuleList: rulesJSON(kind))
        compiled[kind] = list
        return list
    }

    /// Ad SDKs a player must load to start at all (never the ads themselves).
    private static let playerRequiredDomains: Set<String> = ["imasdk.googleapis.com"]

    private static let blockedDomains = [
        "doubleclick.net", "googlesyndication.com", "googletagservices.com", "googletagmanager.com",
        "google-analytics.com", "adservice.google.com", "googleadservices.com", "imasdk.googleapis.com",
        "amazon-adsystem.com", "adnxs.com", "adform.net", "rubiconproject.com", "pubmatic.com", "criteo.com",
        "criteo.net", "casalemedia.com", "openx.net", "smartadserver.com", "teads.tv", "taboola.com",
        "outbrain.com", "cxense.com", "gemius.pl", "hotjar.com", "scorecardresearch.com", "quantserve.com",
        "chartbeat.com", "chartbeat.net", "facebook.net", "connect.facebook.net", "onesignal.com",
        "pushpushgo.com", "sendpulse.com", "revcontent.com", "mgid.com", "adocean.pl", "2performant.com",
        "ad.360yield.com", "httpool.com", "brid.tv", "seedtag.com", "yieldlove.com", "id5-sync.com",
        "privacy-mgmt.com", "cookielaw.org", "onetrust.com", "quantcast.com", "didomi.io",
    ]

    private static let hiddenSelectors = [
        "[id^='div-gpt']", "[class*='banner']", "[class*='outstream']", "[class*='advert']", "[class^='ad-']",
        "[class*=' ad-']", "[class*='adsense']", "[data-ad-slot]", ".ads-div", "[class*='cookie']",
        "[id*='cookie']", "#onetrust-banner-sdk", "#onetrust-consent-sdk", ".fc-consent-root", "#qc-cmp2-container",
        "[class*='newsletter']", "[class*='popup']", "[class*='taboola']", "[class*='recommended-videos']",
        "[class*='sticky-video']", "[class*='gdpr']", "[class*='consent']",
    ]

    private static func rulesJSON(_ kind: Kind) -> String {
        let domains = kind == .full ? blockedDomains : blockedDomains.filter { !playerRequiredDomains.contains($0) }
        var rules: [[String: Any]] = domains.map { domain in
            [
                "trigger": ["url-filter": "^https?://([^/]+\\.)?\(domain.replacing(".", with: "\\."))/"],
                "action": ["type": "block"],
            ]
        }
        if kind == .full {
            rules.append([
                "trigger": ["url-filter": ".*"],
                "action": ["type": "css-display-none", "selector": hiddenSelectors.joined(separator: ", ")],
            ])
        }
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
