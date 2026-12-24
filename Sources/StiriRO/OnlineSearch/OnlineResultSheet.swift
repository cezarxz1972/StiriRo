import StiriCore
import SwiftUI
import WebKit

/// Follows a Google News link to the outlet's page, then opens that page in the Reader.
///
/// Google's links lead on only inside a browser. The web view stays hidden while that takes a moment;
/// when Google asks something first (its consent page), it is shown and the person answers there.
struct OnlineResultSheet: View {
    let result: NewsSearchResult

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let pageState: State<URL?>
    private var page: URL? {
        get { pageState.wrappedValue }
        nonmutating set { pageState.wrappedValue = newValue }
    }
    private let needsPersonState = State<Bool>(initialValue: false)
    private var needsPerson: Bool {
        get { needsPersonState.wrappedValue }
        nonmutating set { needsPersonState.wrappedValue = newValue }
    }
    private let errorState = State<String?>(initialValue: nil)
    private var errorMessage: String? {
        get { errorState.wrappedValue }
        nonmutating set { errorState.wrappedValue = newValue }
    }

    /// - Parameter page: the outlet's page, when this result was already opened once.
    init(result: NewsSearchResult, page: URL?) {
        self.result = result
        pageState = State<URL?>(initialValue: page)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.sourceName).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                Text(result.title).font(.headline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if needsPerson, page == nil {
                Text("Dacă Google cere acordul, alege o opțiune. Articolul se deschide apoi singur.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    Spinner(.small)
                    Text("Se deschide articolul…").foregroundStyle(.secondary)
                }
            }
            if page == nil {
                LinkFollower(url: result.link, onAsk: { needsPerson = true }, onPage: { page = $0 }, onFailure: {
                    errorMessage = "Linkul nu a putut fi deschis. Verifică conexiunea la internet."
                })
                .frame(height: needsPerson && errorMessage == nil ? 480 : 1)
                .opacity(needsPerson && errorMessage == nil ? 1 : 0)
            }
            HStack {
                Spacer()
                Button("Anulează", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Deschide în browser") {
                    model.openInDefaultBrowser(page ?? result.link)
                    dismiss()
                }
            }
        }
        .padding(20)
        .frame(width: needsPerson && page == nil && errorMessage == nil ? 820 : 480)
        .task(id: page) {
            guard let page else {
                // Usually there within a second or two; after that the person sees what the page shows.
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled, self.page == nil { needsPerson = true }
                return
            }
            await open(page)
        }
    }

    private func open(_ page: URL) async {
        model.onlineSearch.resolved[result.id] = page
        do {
            try await model.openExternalLink(page, inNewTab: false, saveOffline: false)
            dismiss()
        } catch is CancellationError {
            // Closed by the person.
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct LinkFollower: NSViewRepresentable {
    let url: URL
    let onAsk: @MainActor () -> Void
    let onPage: @MainActor (URL) -> Void
    let onFailure: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        // Counted so periodic cache clearing never wipes WebKit data under a live page.
        WebActivity.begin()
        // Default store: Google remembers the person's choice, as in any browser.
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.navigationDelegate = context.coordinator
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        WebActivity.end()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.loadHTMLString("", baseURL: nil)
        webView.removeFromSuperview()
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private let follower: LinkFollower
        private var isDone = false

        init(_ follower: LinkFollower) { self.follower = follower }

        /// The outlet's page is never loaded here: its address is all the Reader needs.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame ?? true else { return .allow }
            if isDone { return .cancel }
            guard let page = NewsSearchURL.publisherURL(action.request.url) else { return .allow }
            isDone = true
            follower.onPage(page)
            return .cancel
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if !isDone, webView.url?.host()?.hasPrefix("consent.") == true { follower.onAsk() }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            // The cancelled step to the outlet's page also ends here.
            if !isDone, (error as? URLError)?.code != .cancelled { follower.onFailure() }
        }
    }
}
