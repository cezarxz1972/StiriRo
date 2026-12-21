import StiriCore
import SwiftUI

/// In-window reader tabs (⌘Click / ⌘T / ⌘W / ⌃Tab / ⌘1…⌘8) with an optional side-by-side
/// split („Compară alături").
///
/// Battery and RAM: only the active tab (and its split pane) has a live reader; switching tabs
/// destroys the other reader views, which tears down their `WKWebView` and `AVPlayer` (and stops
/// playback) at once. Inactive tabs are just `ReaderTab` values plus their `ReaderModel` (the
/// extracted text and scroll offset), so a tab comes back instantly with zero reload.
struct ReaderWorkspace: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            // Zero extra chrome while a single article is open.
            if model.tabs.showsTabBar {
                ReaderTabBar()
                Divider()
            }
            if let tab = model.tabs.active {
                if let split = tab.split {
                    HSplitView {
                        ReaderView(article: tab.item, reader: model.readerModel(for: tab.item), pane: .primary)
                            .id("tab-\(tab.id)-\(tab.item.id)")
                            .frame(minWidth: 380, maxWidth: .infinity)
                        ReaderView(article: split, reader: model.readerModel(for: split), pane: .secondary)
                            .id("split-\(tab.id)-\(split.id)")
                            .frame(minWidth: 380, maxWidth: .infinity)
                    }
                    .transition(.opacity)
                } else {
                    ReaderView(article: tab.item, reader: model.readerModel(for: tab.item), pane: .single)
                        .id("tab-\(tab.id)-\(tab.item.id)")
                }
            }
        }
        .background(Theme.canvas)
    }
}

/// Compact Safari-style tab strip, shown only with two or more tabs.
struct ReaderTabBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(model.tabs.tabs.enumerated()), id: \.element.id) { position, tab in
                ReaderTabItem(tab: tab, position: position, isActive: tab.id == model.tabs.activeID)
                if position < model.tabs.count - 1 {
                    Divider().frame(height: 16)
                }
            }
            Button {
                model.newTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 26)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Tab nou: deschide un link în Reader (⌘T)")
            .accessibilityLabel("Tab nou")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .frame(height: 32)
        .background(.bar)
    }
}

private struct ReaderTabItem: View {
    let tab: ReaderTab<Article>
    let position: Int
    let isActive: Bool

    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let isHoveredState = State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { isHoveredState.wrappedValue }
        nonmutating set { isHoveredState.wrappedValue = newValue }
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                model.closeTab(tab.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(.quaternary.opacity(isHovered ? 1 : 0), in: .rect(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isActive ? 1 : 0)
            .help("Închide tabul (⌘W)")
            .accessibilityLabel("Închide tabul")

            SourceMark(source: tab.item.source, size: 14)
            Text(tab.item.title)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            if tab.isSplit {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Comparație alăturată")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: 240, minHeight: 26)
        .background {
            RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous)
                .fill(isActive ? AnyShapeStyle(Theme.card) : AnyShapeStyle(Color.primary.opacity(isHovered ? 0.05 : 0)))
        }
        .overlay {
            if isActive {
                RoundedRectangle(cornerRadius: Theme.controlRadius, style: .continuous).strokeBorder(Theme.cardBorder, lineWidth: 1)
            }
        }
        .contentShape(.rect)
        .onTapGesture { model.activateTab(tab.id) }
        .onHover { isHovered = $0 }
        .help(position < 8 ? "\(tab.item.title) (⌘\(position + 1))" : tab.item.title)
        .contextMenu {
            Button("Închide tabul") { model.closeTab(tab.id) }
            Button("Închide celelalte taburi") { model.closeOtherTabs(keeping: tab.id) }
                .disabled(model.tabs.count < 2)
            Divider()
            Button("Deschide în Safari") { model.openInSafari(tab.item) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// Header of the right-hand pane: 1-click outlet picker, swap, close.
struct SplitPaneHeader: View {
    let article: Article
    @Environment(AppModel.self) private var model

    var body: some View {
        let primary = model.tabs.active?.item
        let candidates = primary.map { model.splitCandidates(for: $0).filter { $0.id != article.id } } ?? []
        HStack(spacing: 10) {
            Menu {
                if candidates.isEmpty {
                    Text("Nicio altă sursă pentru acest subiect")
                }
                ForEach(candidates) { other in
                    Button {
                        model.setSplitArticle(other)
                    } label: {
                        Text("\(other.source.displayName) — \(other.title)")
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    SourceMark(source: article.source, size: 16)
                    Text(article.source.displayName).font(.callout.weight(.semibold))
                }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .fixedSize()
            .help("Alege sursa din dreapta")

            Spacer()

            Button("Inversează", systemImage: "arrow.left.arrow.right") { model.swapSplit() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Inversează panourile")
            Button("Închide comparația", systemImage: "xmark") { model.closeSplit() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Închide comparația (Esc)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
