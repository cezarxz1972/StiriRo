import StiriCore
import SwiftUI

/// Main window: translucent sidebar + detail navigation stack (feed → reader).
struct ContentView: View {
    @Environment(AppModel.self) private var model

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
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Caută")
        .task(id: model.searchText) {
            // Debounce; typing cancels the previous task.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            model.updateSearch()
        }
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            MainToolbar()
        }
        .tint(Theme.accent)
        .frame(minWidth: 820, minHeight: 560)
        .task { await model.start() }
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
                    Task { await model.refresh() }
                } label: {
                    Label("Reîmprospătează", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: model.isRefreshing)
                }
                .help("Reîmprospătează (⌘R)")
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
                ForEach(NewsSource.allCases) { source in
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
