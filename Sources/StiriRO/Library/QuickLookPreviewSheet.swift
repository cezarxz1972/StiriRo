import AppKit
import Observation
import StiriCore
import SwiftUI

/// Finder-style Quick Look for article lists (Latest, search results, Salvate, Istoric):
/// ↑ / ↓ (or K / J) select a row, Space toggles a floating preview, Enter opens the article,
/// S saves it, Space / Esc close. Keys are read by a local key-down monitor that never takes a
/// key while any text input has focus (Caută, ⌘F, Ediție pe dată, list filters, every
/// `TextField`), while a sheet is up, with ⌘ / ⌃ / ⌥ held, or while a reader is in front. The
/// preview is an overlay, so closing it leaves the list exactly where it was: no reload.
@Observable
@MainActor
final class QuickLookController {
    /// The keyboard-selected row (highlighted).
    var selectedID: String?
    /// The article shown in the preview panel.
    private(set) var previewed: Article?
    /// The rows in on-screen order (kept in sync by the list).
    @ObservationIgnored var articles: [Article] = []

    var isPreviewing: Bool { previewed != nil }

    private var selected: Article? {
        guard let selectedID else { return nil }
        return articles.first { $0.id == selectedID }
    }

    func preview(_ article: Article) {
        selectedID = article.id
        previewed = article
        // Space, arrows and S now reach the list even if a text field had focus before.
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    func close() { previewed = nil }

    /// Applies a key action; false when it does not apply (the key then goes through).
    func perform(_ action: QuickLookKeys.Action, model: AppModel) -> Bool {
        switch action {
        case .moveUp, .moveDown:
            guard let next = QuickLookKeys.move(from: selectedID, in: articles.map(\.id), by: action == .moveUp ? -1 : 1) else { return false }
            selectedID = next
            // The open preview follows the selection, as in Finder.
            if isPreviewing, let article = selected { previewed = article }
            return true
        case .togglePreview:
            if isPreviewing {
                close()
            } else {
                if selected == nil { selectedID = articles.first?.id }
                guard let article = selected else { return false }
                previewed = article
            }
            return true
        case .open:
            guard let article = previewed ?? selected else { return false }
            close()
            model.open(article)
            return true
        case .save:
            guard let article = previewed else { return false }
            model.toggleSaved(article)
            return true
        case .close:
            guard isPreviewing else { return false }
            close()
            return true
        }
    }

    /// A list change can remove the selected or previewed row.
    func listChanged(_ articles: [Article]) {
        self.articles = articles
        let ids = Set(articles.map(\.id))
        if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        if let previewed, !ids.contains(previewed.id) { close() }
    }
}

/// Installs the key monitor only while its list is on screen (none otherwise: zero idle cost).
@MainActor
final class QuickLookKeyMonitor {
    private var token: Any?

    func install(_ handler: @escaping @MainActor (NSEvent) -> Bool) {
        guard token == nil else { return }
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let consumed = MainActor.assumeIsolated { handler(event) }
            return consumed ? nil : event
        }
    }

    func remove() {
        if let token { NSEvent.removeMonitor(token) }
        token = nil
    }

    /// The monitor's key, or nil for keys Quick Look never uses.
    static func key(for event: NSEvent) -> QuickLookKeys.Key? {
        switch event.keyCode {
        case 126: return .up
        case 125: return .down
        case 49: return .space
        case 36, 76: return .enter
        case 53: return .escape
        default:
            guard let character = event.charactersIgnoringModifiers?.first else { return nil }
            return .character(character)
        }
    }
}

/// Selection highlight for cards and rows of a Quick Look list.
struct QuickLookSelectionKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var quickLookSelectedID: String? {
        get { self[QuickLookSelectionKey.self] }
        set { self[QuickLookSelectionKey.self] = newValue }
    }
}

extension View {
    /// Keyboard selection and Space Quick Look over `articles` (in on-screen order). Apply to
    /// the list's `ScrollView`; rows need `.id(article.id)` so the selection scrolls into view.
    func quickLook(_ articles: [Article]) -> some View {
        modifier(QuickLookList(articles: articles))
    }
}

private struct QuickLookList: ViewModifier {
    let articles: [Article]

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let controllerState = State<QuickLookController>(initialValue: QuickLookController())
    private var controller: QuickLookController { controllerState.wrappedValue }
    private let monitorState = State<QuickLookKeyMonitor>(initialValue: QuickLookKeyMonitor())

    func body(content: Content) -> some View {
        let controller = controller
        ScrollViewReader { proxy in
            content
                .environment(\.quickLookSelectedID, controller.selectedID)
                .environment(controller)
                .onChange(of: controller.selectedID) { _, id in
                    guard let id else { return }
                    withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
                }
        }
        .overlay {
            if let article = controller.previewed {
                QuickLookPreviewPanel(article: article, controller: controller)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(.snappy(duration: 0.16), value: controller.previewed?.id)
        .onAppear {
            controller.listChanged(articles)
            monitorState.wrappedValue.install(Self.keyHandler(controller: controller, model: model))
        }
        .onDisappear {
            monitorState.wrappedValue.remove()
            controller.close()
        }
        .onChange(of: articles.map(\.id)) { controller.listChanged(articles) }
        .onChange(of: model.isFeedOnScreen) { _, onScreen in
            if !onScreen { controller.close() }
        }
    }

    /// Built outside the view's closures, so the monitor holds neither object, not even through
    /// an enclosing closure.
    private static func keyHandler(controller: QuickLookController, model: AppModel) -> @MainActor (NSEvent) -> Bool {
        { [weak controller, weak model] event in
            guard let controller, let model else { return false }
            return handle(event, controller: controller, model: model)
        }
    }

    private static func handle(_ event: NSEvent, controller: QuickLookController, model: AppModel) -> Bool {
        guard model.isFeedOnScreen, model.editorialSheet == nil,
              let window = event.window, window.isKeyWindow, window.attachedSheet == nil, model.isMainWindow(window),
              let key = QuickLookKeyMonitor.key(for: event) else { return false }
        // Any text input (the field editor of every TextField / search field, text views).
        let typing = window.firstResponder is NSText
        let modifiers = !event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        guard let action = QuickLookKeys.action(for: key, previewOpen: controller.isPreviewing,
                                                textInputFocused: typing, hasCommandModifiers: modifiers) else { return false }
        return controller.perform(action, model: model)
    }
}

/// Floating Apple-style preview: logo, headline, verified byline and exact date, downsampled
/// hero thumbnail, lead and the first two paragraphs (cached body, or a fetch that is
/// cancelled the moment the panel closes).
struct QuickLookPreviewPanel: View {
    let article: Article
    let controller: QuickLookController

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let contentState = State<ExtractedArticle?>(initialValue: nil)
    private let loadingState = State<Bool>(initialValue: true)

    var body: some View {
        let content = contentState.wrappedValue
        let author = AuthorNormalizer.best([content?.author, model.author(for: article)])
        let verified = content?.publishedAt.map { VerifiedDate(date: $0, precision: .second) } ?? model.publishedDate(for: article)
        let lead = article.summary.isEmpty ? nil : article.summary
        let paragraphs = QuickLookExcerpt.paragraphs(content?.blocks ?? [], lead: lead)
        ZStack {
            // Click outside closes, like Quick Look.
            Color.black.opacity(0.16)
                .contentShape(.rect)
                .onTapGesture { controller.close() }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            SourceWordmark(source: article.source, size: 12)
                            if article.source.isExternal {
                                Text(NewsSource.externalTag)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            UpdatedBadge(article: article)
                        }
                        Text(content?.title ?? article.title)
                            .displayFont(size: 22, weight: .bold)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        HStack(spacing: 6) {
                            if let author {
                                Text(author).fontWeight(.semibold).foregroundStyle(.primary)
                                if verified != nil { Text("·") }
                            }
                            if let exact = RomanianDate.exact(verified) {
                                Text(exact).monospacedDigit()
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                        if (content?.leadImageURL ?? article.imageURL) != nil {
                            RemoteImage(url: content?.leadImageURL ?? article.imageURL, source: article.source, articleURL: article.url)
                                .aspectRatio(16 / 9, contentMode: .fill)
                                .frame(maxWidth: .infinity, maxHeight: 230)
                                .clipShape(.rect(cornerRadius: Theme.innerRadius))
                        }
                        if let lead {
                            Text(lead)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(paragraphs, id: \.self) { paragraph in
                            Text(paragraph)
                                .font(.system(size: 14))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        if loadingState.wrappedValue && paragraphs.isEmpty {
                            HStack(spacing: 8) {
                                Spinner(.small)
                                Text("Se încarcă primele paragrafe…").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(20)
                }
                .frame(maxHeight: 520)

                Divider()
                HStack(spacing: 10) {
                    Button("Închide (Space / Esc)") { controller.close() }
                    Spacer()
                    Button(model.isSaved(article) ? "Salvat (S)" : "Salvează (S)",
                           systemImage: model.isSaved(article) ? "bookmark.fill" : "bookmark") {
                        model.toggleSaved(article)
                    }
                    Button("Deschide complet (Enter)") {
                        controller.close()
                        model.open(article)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                }
                .controlSize(.regular)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .frame(width: 580)
            .background(.regularMaterial, in: .rect(cornerRadius: Theme.panelRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.panelRadius, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Previzualizare: \(article.title)")
        }
        .task(id: article.id) {
            loadingState.wrappedValue = true
            contentState.wrappedValue = nil
            // Cancelled with the panel (or when the selection moves on).
            let loaded = await model.quickLookContent(for: article)
            guard !Task.isCancelled else { return }
            contentState.wrappedValue = loaded
            loadingState.wrappedValue = false
        }
    }
}

/// The subtle hover action on Quick Look rows.
struct QuickLookHoverButton: View {
    let article: Article
    let controller: QuickLookController

    var body: some View {
        Button {
            controller.preview(article)
        } label: {
            Image(systemName: "eye")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 26)
                .glassEffect(.regular, in: .circle)
        }
        .buttonStyle(.plain)
        .help("Quick Look (Space)")
        .accessibilityLabel("Quick Look")
    }
}
