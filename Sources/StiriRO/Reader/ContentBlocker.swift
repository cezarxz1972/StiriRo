import WebKit

/// Compiles (once) a WebKit content-blocking rule list for ad networks, trackers and
/// cookie/newsletter overlays used by Romanian news sites.
@MainActor
enum ContentBlocker {
    private static var compiled: WKContentRuleList?

    static func ruleList() async -> WKContentRuleList? {
        if let compiled { return compiled }
        guard let store = WKContentRuleListStore.default() else { return nil }
        let identifier = "StiriRO-Blocker-v1"
        if let existing = try? await store.contentRuleList(forIdentifier: identifier) {
            compiled = existing
            return existing
        }
        let list = try? await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rulesJSON)
        compiled = list
        return list
    }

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

    private static var rulesJSON: String {
        var rules: [[String: Any]] = blockedDomains.map { domain in
            [
                "trigger": ["url-filter": "^https?://([^/]+\\.)?\(domain.replacing(".", with: "\\."))/"],
                "action": ["type": "block"],
            ]
        }
        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": hiddenSelectors.joined(separator: ", ")],
        ])
        let data = (try? JSONSerialization.data(withJSONObject: rules)) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
