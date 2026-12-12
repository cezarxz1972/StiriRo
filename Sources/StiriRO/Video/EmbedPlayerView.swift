import StiriCore
import SwiftUI
import WebKit

/// The outlet's embeddable video player page in a minimal, non-persistent WKWebView with the
/// ad blocker applied. Nothing plays until the user presses play inside it, and the web view
/// is torn down (playback stopped, page unloaded) as soon as it leaves the hierarchy.
struct EmbedPlayerView: View {
    let url: URL
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let rulesState = State<WKContentRuleList?>(initialValue: nil)
    private var rules: WKContentRuleList? {
        get { rulesState.wrappedValue }
        nonmutating set { rulesState.wrappedValue = newValue }
    }
    private let readyState = State<Bool>(initialValue: false)
    private var ready: Bool {
        get { readyState.wrappedValue }
        nonmutating set { readyState.wrappedValue = newValue }
    }

    var body: some View {
        ZStack {
            Color.black
            if ready {
                EmbedWebView(url: url, rules: rules)
            } else {
                ProgressView().controlSize(.small).tint(.white)
            }
        }
        .task {
            rules = await ContentBlocker.ruleList()
            ready = true
        }
    }
}

private struct EmbedWebView: NSViewRepresentable {
    let url: URL
    let rules: WKContentRuleList?

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Never autoplay: media waits for a click inside the player.
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.preferences.isElementFullscreenEnabled = true
        if let rules {
            configuration.userContentController.add(rules)
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = HTTPClient.userAgent
        webView.underPageBackgroundColor = .black
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    static func dismantleNSView(_ webView: WKWebView, coordinator: ()) {
        // Pause any media first so audio stops immediately, then unload everything.
        webView.pauseAllMediaPlayback()
        webView.closeAllMediaPresentations {}
        webView.stopLoading()
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.loadHTMLString("", baseURL: nil)
        webView.removeFromSuperview()
    }
}
