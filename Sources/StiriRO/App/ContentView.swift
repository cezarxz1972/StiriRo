import StiriCore
import SwiftUI

/// Main window: translucent sidebar + detail navigation stack (feed → reader).
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
        } detail: {
            NavigationStack(path: $model.path) {
                DetailView()
                    .navigationDestination(for: Article.self) { article in
                        ReaderView(article: article)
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
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Caută")
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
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
            case .pressroomStats:
                PressroomStatsView()
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .task { await model.start() }
        .onAppear {
            // Lets a notification click reopen the window after it was closed (background alerts).
            let openWindow = openWindow
            model.openMainWindow = { openWindow(id: "main") }
        }
        .background(SystemEventsObserver())
    }
}

/// Subtle toolbar controls: refresh, reader font size, filter, settings.
struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.currentArticle == nil {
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
