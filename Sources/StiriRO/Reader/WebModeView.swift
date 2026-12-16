import StiriCore
import SwiftUI
import WebKit

/// Waits for the compiled blocker, then shows the page in a hardened WKWebView.
struct WebModeContainer: View {
    let url: URL
    var blocking: VideoFallback.Blocking = .full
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
            if ready {
                WebModeView(url: url, rules: rules)
            } else {
                Spinner(.regular, label: "Se pregătește modul web…")
            }
        }
        .task(id: blocking == .full) {
            // Player-safe profile: lets the player's ad SDK load so anti-adblock locks
            // (Observator) don't swap in their "adblocker detected" clip; trackers stay blocked.
            rules = await ContentBlocker.ruleList(blocking == .full ? .full : .playerSafe)
            ready = true
        }
    }
}

/// A non-persistent, ad-blocked web view. When this view leaves the hierarchy the
/// WKWebView is torn down so no WebKit process lingers in memory.
struct WebModeView: NSViewRepresentable {
    let url: URL
    let rules: WKContentRuleList?

    func makeCoordinator() -> EmbedCoordinator {
        // Same safe delegate as the video embeds: popups never spawn windows, JS dialogs never hang.
        EmbedCoordinator(onStateChange: { _ in })
    }

    func makeNSView(context: Context) -> WKWebView {
        // Counted so periodic cache clearing never wipes WebKit data under a live page/video.
        WebActivity.begin()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        if let rules {
            configuration.userContentController.add(rules)
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = HTTPClient.userAgent
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        MediaIdleController.shared.register(webView)
        context.coordinator.load(url, in: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        // Reloads only if the article URL changed, never on a plain re-render.
        context.coordinator.load(url, in: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: EmbedCoordinator) {
        WebActivity.end()
        MediaIdleController.shared.unregister(webView)
        coordinator.detach()
        webView.pauseAllMediaPlayback()
        webView.closeAllMediaPresentations {}
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        // Unload the page so its WebContent process (and any media buffers) can be reclaimed now.
        webView.loadHTMLString("", baseURL: nil)
        webView.removeFromSuperview()
    }
}
