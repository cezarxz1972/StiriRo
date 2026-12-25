import AppKit
import StiriCore
import SwiftUI

/// Main window: translucent sidebar + detail navigation stack (feed → reader).
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    private let columns = State<NavigationSplitViewVisibility>(initialValue: .automatic)
    private let searchFocus = FocusState<Bool>()

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: columns.projectedValue) {
            SidebarView()
        } detail: {
            NavigationStack(path: $model.path) {
                DetailView()
                    .navigationDestination(for: Article.self) { article in
                        ReaderView(article: article)
                    }
            }
            // The list stays alive under the reader tabs (scroll position kept), hidden from
            // view, clicks and VoiceOver while the workspace is in front.
            .opacity(model.isWorkspaceVisible ? 0 : 1)
            .allowsHitTesting(!model.isWorkspaceVisible)
            .accessibilityHidden(model.isWorkspaceVisible)
            .overlay {
                if model.isWorkspaceVisible {
                    ReaderWorkspace()
                }
            }
            .overlay(alignment: .top) {
                // Latest shows the pill in its own header.
                if let pill = model.refreshPill, model.selection != .latest || model.search.isActive {
                    RefreshPill(text: pill).padding(.top, 8)
                }
            }
            .animation(.default, value: model.refreshPill)
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Caută (⌘K)")
        .searchFocused(searchFocus.projectedValue)
        .onChange(of: model.searchRequest) {
            // The field lives in the sidebar, which may be collapsed (full screen, narrow window).
            columns.wrappedValue = .all
            searchFocus.wrappedValue = true
        }
        .toolbar(removing: .title)
        .clearToolbar()
        .toolbar {
            MainToolbar()
        }
        .tint(Theme.accent)
        .sheet(item: $model.editorialSheet) { sheet in
            switch sheet {
            case .revision(let article):
                RevisionDiffSheet(article: article)
            case .timeline(let article):
                TimelineSheet(article: article)
            case .dossier(let entity):
                EntityDossierView(entity: entity)
            case .pressroomStats:
                PressroomStatsView()
            case .openLink(let newTab):
                OpenURLReaderSheet(opensInNewTab: newTab)
            case .siteCheck(let source):
                SiteCheckSheet(source: source)
            case .onlineResult(let result):
                OnlineResultSheet(result: result, page: model.onlineSearch.resolved[result.id] ?? NewsSearchURL.publisherURL(result.link))
            }
        }
        .sheet(item: $model.smartFolderDraft) { draft in
            SmartFolderEditor(draft: draft)
        }
        .frame(minWidth: 820, minHeight: 560)
        .task { await model.start() }
        .onAppear {
            // Lets a notification click reopen the window after it was closed (background alerts).
            let openWindow = openWindow
            model.openMainWindow = { openWindow(id: "main") }
        }
        .background(SystemEventsObserver())
        .background(MainWindowAnchor { window in model.registerMainWindow(window) })
    }
}

/// Reports the window it is placed in, so ⌘W and Quick Look act only in NewsRo's main windows.
struct MainWindowAnchor: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {}

    final class AnchorView: NSView {
        var onWindow: (@MainActor (NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow?(window) }
        }
    }
}

/// Subtle toolbar controls: refresh, reader font size, filter, settings.
struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.currentArticle == nil {
                if !model.tabs.isEmpty {
                    Button {
                        model.showTabs()
                    } label: {
                        Label("Taburi (\(model.tabs.count))", systemImage: "square.on.square")
                    }
                    .help("Înapoi la taburile deschise (\(model.tabs.count))")
                }

                Button("Deschide link în Reader", systemImage: "link.badge.plus") {
                    model.showOpenLink()
                }
                .help("Deschide orice link în Reader, fără reclame (⇧⌘O)")

                Button {
                    Task { await model.forceRefresh() }
                } label: {
                    Label("Reîmprospătează", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: (model.isRefreshing || model.isRefreshingWire) && model.allowsContinuousAnimation)
                }
                .help("Reîmprospătează acum, fără cache (⌘R)")
                .disabled(model.isRefreshing)

                FontSizeMenu()
                FilterMenu()

                SettingsLink {
                    Label("Setări", systemImage: "gearshape")
                }
                .help("Setări (⌘,)")
            }
        }
    }
}

struct FontSizeMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Button("Mărește textul", systemImage: "textformat.size.larger", action: model.increaseFont)
            Button("Micșorează textul", systemImage: "textformat.size.smaller", action: model.decreaseFont)
            Button("Dimensiune normală", action: model.resetFont)
            Divider()
            Text("Text cititor: \(Int((model.readerFontScale * 100).rounded()))%")
        } label: {
            Label("Dimensiunea textului", systemImage: "textformat.size")
        }
        .help("Dimensiunea textului în cititor")
    }
}

struct FilterMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu {
            Section("Surse afișate") {
                ForEach(model.allSources) { source in
                    Toggle(source.displayName, isOn: Binding(
                        get: { model.enabledSources.contains(source) },
                        set: { isOn in
                            if isOn {
                                model.enabledSources.insert(source)
                            } else if model.enabledSources.count > 1 {
                                model.enabledSources.remove(source)
                            }
                        }
                    ))
                }
            }
            Divider()
            Toggle("Ascunde advertoriale și horoscop", isOn: $model.hideNoise)
        } label: {
            Label("Filtru", systemImage: "line.3.horizontal.decrease.circle")
        }
        .help("Filtrează sursele")
    }
}

/// "Evoluția subiectului" as a sheet over the reader.
struct TimelineSheet: View {
    let article: Article
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        StoryTimelineView(source: .article(article))
            .frame(minWidth: 620, idealWidth: 760, maxWidth: 980, minHeight: 480, idealHeight: 720)
            .background(Theme.canvas)
            .overlay(alignment: .topTrailing) {
                Button("Gata") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .padding(16)
            }
    }
}
