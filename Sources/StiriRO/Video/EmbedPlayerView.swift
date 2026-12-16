import AppKit
import StiriCore
import SwiftUI
import WebKit

/// Loading / error state of an embedded player page.
enum EmbedLoadState: Equatable {
    case loading
    case loaded
    case failed
}

/// The outlet's embeddable video player page in a minimal, non-persistent WKWebView with the
/// ad blocker applied. Nothing plays until the user presses play inside it, and the web view
/// is torn down (playback stopped, delegates removed, page unloaded) as soon as it leaves the
/// hierarchy. Load failures surface through `onStateChange` so the caller can show a fallback.
///
/// With `observatorGUID`, the view hosts only Antena's ad-free player script (`ads=0`) in a tiny
/// page whose base URL is observatornews.ro (so the player gets the Referer it expects), with
/// the player-safe rule list: the full blocker stops Google's IMA loader, which makes this
/// player swap in its "adblocker detected" clip. The user already pressed our Play button, so
/// inline playback may start without a second click.
struct EmbedPlayerView: View {
    let url: URL
    var observatorGUID: String? = nil
    var onStateChange: (EmbedLoadState) -> Void = { _ in }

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
                EmbedWebView(url: url, observatorGUID: observatorGUID, rules: rules, onStateChange: onStateChange)
            }
        }
        .task {
            // Compilation failures return nil: the page then loads without the blocker.
            rules = await ContentBlocker.ruleList(observatorGUID == nil ? .full : .playerSafe)
            ready = true
        }
    }
}

private struct EmbedWebView: NSViewRepresentable {
    let url: URL
    let observatorGUID: String?
    let rules: WKContentRuleList?
    let onStateChange: (EmbedLoadState) -> Void

    func makeCoordinator() -> EmbedCoordinator {
        EmbedCoordinator(onStateChange: onStateChange)
    }

    func makeNSView(context: Context) -> WKWebView {
        // Counted so periodic cache clearing never wipes WebKit data under a live page/video.
        WebActivity.begin()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Generic embeds never autoplay: media waits for a click inside the player. The Observator
        // host page is created only after the user pressed our Play button, so it may start.
        configuration.mediaTypesRequiringUserActionForPlayback = observatorGUID == nil ? .all : []
        configuration.allowsAirPlayForMediaPlayback = true
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        if let rules {
            configuration.userContentController.add(rules)
        }
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = HTTPClient.userAgent
        webView.underPageBackgroundColor = .black
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        MediaIdleController.shared.register(webView)
        load(in: webView, coordinator: context.coordinator)
        return webView
    }

    private func load(in webView: WKWebView, coordinator: EmbedCoordinator) {
        if let observatorGUID, let html = ObservatorVideo.hostPageHTML(guid: observatorGUID) {
            coordinator.loadHTML(html, identity: url, baseURL: ObservatorVideo.referer, in: webView)
        } else {
            coordinator.load(url, in: webView)
        }
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        // Never reload on a SwiftUI re-render: only when the URL actually changed.
        context.coordinator.onStateChange = onStateChange
        load(in: webView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: EmbedCoordinator) {
        WebActivity.end()
        MediaIdleController.shared.unregister(webView)
        coordinator.detach()
        // Pause any media first so audio stops immediately, then unload everything.
        webView.pauseAllMediaPlayback()
        webView.closeAllMediaPresentations {}
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        // Unload the page (and its WebContent process work, media buffers) right away.
        webView.loadHTMLString("", baseURL: nil)
        webView.removeFromSuperview()
    }
}

/// Navigation + UI delegate for embedded players. Main-actor isolated (WebKit calls these on
/// the main thread); state changes are delivered on the next main-actor turn so SwiftUI state
/// is never mutated during a view update.
@MainActor
final class EmbedCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    var onStateChange: (EmbedLoadState) -> Void
    private(set) var lastLoadedURL: URL?
    private var detached = false
    private var watchdog: Task<Void, Never>?
    /// Repeats the last load (URL request or generated host page).
    private var lastLoad: ((WKWebView) -> Void)?
    /// A load was cut short when the app went idle; it starts again on restore.
    private var reloadOnResume = false

    init(onStateChange: @escaping (EmbedLoadState) -> Void) {
        self.onStateChange = onStateChange
    }

    func load(_ url: URL, in webView: WKWebView) {
        guard !detached, url != lastLoadedURL else { return }
        guard let safe = VideoURLNormalizer.normalize(url.absoluteString, relativeTo: nil) else {
            report(.failed)
            return
        }
        lastLoadedURL = url
        report(.loading)
        var request = URLRequest(url: safe)
        if ObservatorVideo.isObservator(safe) {
            request.setValue(ObservatorVideo.referer.absoluteString, forHTTPHeaderField: "Referer")
        }
        lastLoad = { $0.load(request) }
        webView.load(request)
        startWatchdog()
    }

    /// Loads a generated host page; `identity` dedupes re-renders like a URL load does.
    func loadHTML(_ html: String, identity: URL, baseURL: URL, in webView: WKWebView) {
        guard !detached, identity != lastLoadedURL else { return }
        lastLoadedURL = identity
        report(.loading)
        lastLoad = { $0.loadHTMLString(html, baseURL: baseURL) }
        webView.loadHTMLString(html, baseURL: baseURL)
        startWatchdog()
    }

    /// App idle: no watchdog wakeup, and a page still loading stops (network, CPU).
    func suspendForIdle(_ webView: WKWebView) {
        guard !detached else { return }
        watchdog?.cancel()
        watchdog = nil
        if webView.isLoading {
            webView.stopLoading()
            reloadOnResume = true
        }
    }

    /// Back on screen: restart a load the pause cut short.
    func resumeAfterIdle(_ webView: WKWebView) {
        guard !detached, reloadOnResume else { return }
        reloadOnResume = false
        lastLoad?(webView)
        startWatchdog()
    }

    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, !self.detached else { return }
            self.report(.failed)
        }
    }

    func detach() {
        detached = true
        lastLoad = nil
        watchdog?.cancel()
        watchdog = nil
        onStateChange = { _ in }
    }

    private func report(_ state: EmbedLoadState) {
        if state != .loading { watchdog?.cancel() }
        let callback = onStateChange
        Task { @MainActor [weak self] in
            guard let self, !self.detached else { return }
            callback(state)
        }
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        report(.loaded)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if !Self.isBenign(error) { report(.failed) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        if !Self.isBenign(error) { report(.failed) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        report(.failed)
    }

    // The async forms of the policy/dialog callbacks are used so no completion-handler type
    // annotations (@MainActor / @Sendable) can drift from the SDK and silently stop matching.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return .cancel }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        // Sub-frames of the player may use about:/blob:/data: documents.
        if !isMainFrame, ["about", "blob", "data", "http", "https"].contains(scheme) { return .allow }
        guard scheme == "http" || scheme == "https" || (scheme == "about" && url.absoluteString == "about:blank") else {
            return .cancel
        }
        // target="_blank" or a user click leaving the player's site: open in the browser instead
        // of navigating the inline player away or spawning a window.
        let leavesPlayer = navigationAction.navigationType == .linkActivated && isMainFrame && lastLoadedURL?.host() != url.host()
        if navigationAction.targetFrame == nil || leavesPlayer {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        return .allow
    }

    // MARK: WKUIDelegate

    /// Popups (`window.open`, `target=_blank`): never create an unmanaged window.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url,
           url.scheme == "https" || url.scheme == "http" {
            NSWorkspace.shared.open(url)
        }
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) {
        webView.stopLoading()
    }

    // JavaScript dialogs are answered immediately so a player script can never hang the page.
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {}

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        false
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        nil
    }

    /// Cancelled loads (-999) and policy interruptions (WebKit 102) are not failures.
    private static func isBenign(_ error: any Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return true }
        if nsError.domain == "WebKitErrorDomain" && (nsError.code == 102 || nsError.code == 204) { return true }
        return false
    }
}
