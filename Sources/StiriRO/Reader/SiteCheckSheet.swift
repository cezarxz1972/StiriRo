import StiriCore
import SwiftUI
import WebKit

/// The outlet's own page in a normal web view, for a site that asks for a check in a browser.
///
/// The person passes the check here, as in Safari; NewsRo never answers it for them. The headlines
/// are taken from the page they have open, so the outlet's list is current again.
struct SiteCheckSheet: View {
    let source: NewsSource

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let importedState = State<Int>(initialValue: 0)
    private var imported: Int {
        get { importedState.wrappedValue }
        nonmutating set { importedState.wrappedValue = newValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(source.displayName) cere o verificare").font(.headline)
                    Group {
                        if imported > 0 {
                            Label("Am preluat \(imported) știri din pagina deschisă.", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("Treci verificarea dacă apare. Știrile sunt preluate când se încarcă pagina principală.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                }
                Spacer()
                Button("Gata") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
            Divider()
            SiteCheckWebView(url: source.homepageURL) { html in
                let count = await model.importHomepage(html, source: source)
                if count > 0 { imported = count }
            }
        }
        .frame(width: 920, height: 640)
    }
}

private struct SiteCheckWebView: NSViewRepresentable {
    let url: URL
    let onPage: @MainActor (String) async -> Void

    func makeCoordinator() -> Coordinator { Coordinator(homepage: url, onPage: onPage) }

    func makeNSView(context: Context) -> WKWebView {
        // Counted so periodic cache clearing never wipes WebKit data under a live page.
        WebActivity.begin()
        // Default store and WebKit's own User-Agent, no blocker: an ordinary browser that remembers
        // the check the person passed.
        let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        webView.allowsBackForwardNavigationGestures = true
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
        private let homepage: URL
        private let onPage: @MainActor (String) async -> Void

        init(homepage: URL, onPage: @escaping @MainActor (String) async -> Void) {
            self.homepage = homepage
            self.onPage = onPage
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let page = webView.url, page.host() == homepage.host(), page.path().count <= 1 else { return }
            Task {
                guard let html = try? await webView.evaluateJavaScript("document.documentElement.outerHTML") as? String else { return }
                await onPage(html)
            }
        }
    }
}
