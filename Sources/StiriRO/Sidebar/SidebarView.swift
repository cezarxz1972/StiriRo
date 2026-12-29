import StiriCore
import SwiftUI

/// Translucent sidebar: search, Astăzi, top stories, library, sources and categories.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let libraryExpandedState = State<Bool>(initialValue: true)
    private var libraryExpanded: Bool {
        get { libraryExpandedState.wrappedValue }
        nonmutating set { libraryExpandedState.wrappedValue = newValue }
    }
    private let sourcesExpandedState = State<Bool>(initialValue: true)
    private var sourcesExpanded: Bool {
        get { sourcesExpandedState.wrappedValue }
        nonmutating set { sourcesExpandedState.wrappedValue = newValue }
    }
    private let foldersExpandedState = State<Bool>(initialValue: true)
    private let categoriesExpandedState = State<Bool>(initialValue: true)
    private var categoriesExpanded: Bool {
        get { categoriesExpandedState.wrappedValue }
        nonmutating set { categoriesExpandedState.wrappedValue = newValue }
    }

    var body: some View {
        // The pinned Latest button and "Actualizat" footer sit below the scrolling list (not over
        // it), on an opaque sidebar material, so category rows never show through them.
        VStack(spacing: 0) {
            list
            Divider()
            VStack(spacing: 0) {
                LatestSidebarButton()
                SidebarFooter()
            }
            .background(.regularMaterial)
        }
        .navigationSplitViewColumnWidth(min: 210, ideal: 235, max: 320)
    }

    private var list: some View {
        @Bindable var model = model
        return List(selection: $model.selection) {
            Section {
                SidebarRow(title: "Astăzi", symbol: "newspaper.fill", item: .today)
                    .tag(SidebarItem.today)
                SidebarRow(title: "Briefing", symbol: "list.bullet.rectangle.portrait.fill", item: .briefing)
                    .tag(SidebarItem.briefing)
                SidebarRow(title: "Ediție pe dată", symbol: "calendar", item: .dateEdition)
                    .tag(SidebarItem.dateEdition)
                SidebarRow(title: "Cele mai importante", symbol: "flame.fill", item: .top)
                    .tag(SidebarItem.top)
                SidebarRow(title: "Căutare online", symbol: "magnifyingglass", item: .onlineSearch)
                    .tag(SidebarItem.onlineSearch)
            }

            Section("Bibliotecă", isExpanded: libraryExpandedState.projectedValue) {
                SidebarRow(title: "Articole salvate", symbol: "bookmark.fill", item: .saved, count: model.saved.count)
                    .tag(SidebarItem.saved)
                SidebarRow(title: "Istoric", symbol: "clock.fill", item: .history)
                    .tag(SidebarItem.history)
            }

            Section(isExpanded: foldersExpandedState.projectedValue) {
                ForEach(model.smartFolders) { folder in
                    SidebarRow(title: folder.name, symbol: folder.icon, item: .smartFolder(folder.id),
                               count: model.smartFolderUnread[folder.id] ?? 0)
                        .tag(SidebarItem.smartFolder(folder.id))
                        .contextMenu {
                            Button("Editează", systemImage: "slider.horizontal.3") { model.editSmartFolder(folder) }
                            Button("Marchează toate ca citite", systemImage: "envelope.open") { model.markSmartFolderRead(folder) }
                                .disabled((model.smartFolderUnread[folder.id] ?? 0) == 0)
                            Divider()
                            Button("Șterge", systemImage: "trash", role: .destructive) { model.deleteSmartFolder(folder) }
                        }
                }
                .onMove { offsets, destination in model.moveSmartFolders(from: offsets, to: destination) }
            } header: {
                HStack {
                    Text("Dosare inteligente")
                    Spacer()
                    Button("Dosar inteligent nou", systemImage: "plus") { model.newSmartFolder() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Dosar inteligent nou: o căutare, un jurnalist sau o sursă + temă, actualizat local")
                }
                // The list merges the header into one accessibility heading, which hides the button.
                .accessibilityAction(named: "Dosar inteligent nou") { model.newSmartFolder() }
            }

            Section("Surse", isExpanded: sourcesExpandedState.projectedValue) {
                ForEach(model.allSources) { source in
                    SourceSidebarRow(source: source, status: model.sourceStatus[source] ?? .unknown)
                        .tag(SidebarItem.source(source))
                }
            }

            Section("Categorii", isExpanded: categoriesExpandedState.projectedValue) {
                ForEach(NewsCategory.sidebarCategories) { category in
                    SidebarRow(title: category.displayName, symbol: category.symbolName, item: .category(category))
                        .tag(SidebarItem.category(category))
                }
            }
        }
        .listStyle(.sidebar)
    }
}

/// Icon and title of one sidebar row. The icon is laid out and coloured here, not by the list:
/// a `Label` in a sidebar hands its symbol to AppKit, which draws it in the row's tint, and that
/// tint is not guaranteed to stand out from the sidebar or from the selection.
struct SidebarRowLayout<Icon: View, Title: View>: View {
    let item: SidebarItem
    @ViewBuilder let icon: (_ isSelected: Bool) -> Icon
    @ViewBuilder let title: Title

    @Environment(AppModel.self) private var model

    var body: some View {
        let isSelected = model.selection == item
        HStack(spacing: 8) {
            // Outlet marks are 20 points wide, so symbols are centred in the same column.
            icon(isSelected).frame(width: 20, alignment: .center)
            // The list sets only a `Label` in bold when it is selected.
            title.lineLimit(1).fontWeight(isSelected ? .bold : nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A sidebar symbol in the text colour, which is light in Dark Mode and dark in Light Mode.
struct SidebarSymbol: View {
    let name: String
    let isSelected: Bool
    /// Raised only while the selection is filled with the accent. The selection of a list without
    /// the keyboard is a pale grey, where a white symbol would vanish in Light Mode.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 13.5, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(color)
            .frame(width: 18, alignment: .center)
            .accessibilityHidden(true)
    }

    private var color: Color {
        if prominence == .increased { return .white }
        return isSelected ? .primary : .primary.opacity(0.72)
    }
}

struct SidebarRow: View {
    let title: String
    let symbol: String
    let item: SidebarItem
    var count: Int = 0

    var body: some View {
        SidebarRowLayout(item: item) { isSelected in
            SidebarSymbol(name: symbol, isSelected: isSelected)
        } title: {
            Text(title)
        }
        .badge(count)
    }
}

/// Outlet row with its real brand mark and a subtle offline indicator.
struct SourceSidebarRow: View {
    let source: NewsSource
    let status: SourceStatus

    var body: some View {
        SidebarRowLayout(item: .source(source)) { _ in
            SourceMark(source: source, size: 20)
        } title: {
            Text(source.displayName)
            if case .offline(let message, _) = status {
                Spacer()
                Image(systemName: "exclamationmark.icloud")
                    .foregroundStyle(.secondary)
                    .help("Nu s-a putut actualiza: \(message)")
                    .accessibilityLabel("Offline")
            }
        }
    }
}

/// Last update time at the bottom of the sidebar.
struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            if model.isRefreshing {
                Spinner(.mini)
                Text("Se actualizează…")
            } else if let last = model.lastRefresh {
                Image(systemName: "checkmark.circle")
                Text("Actualizat \(RomanianDate.clock(max(last, model.wireRefreshedAt ?? last)))")
                    .monospacedDigit()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// Always-visible "Latest" entry pinned at the bottom of the sidebar: crimson bolt that pulses once on new items,
/// bold label and an unread counter for items that arrived since the last visit.
struct LatestSidebarButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isSelected = model.selection == .latest && !model.search.isActive
        Button {
            if model.search.isActive { model.searchText = "" }
            model.selection = .latest
        } label: {
            HStack(spacing: 8) {
                ZStack {
                    // One pulse each time new items arrive, never a loop.
                    if model.latestUnread > 0, !reduceMotion, model.activity == .active {
                        Circle()
                            .fill(Theme.accent.opacity(0.35))
                            .frame(width: 22, height: 22)
                            .phaseAnimator([0.0, 1.0, 2.0], trigger: model.latestUnread) { circle, phase in
                                circle.scaleEffect(phase == 1 ? 1 : 0.7).opacity(phase == 1 ? 1 : 0)
                            } animation: { _ in .easeOut(duration: 0.5) }
                    }
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(isSelected ? .white : Theme.accent)
                }
                .frame(width: 22, height: 22)
                Text("Latest")
                    .font(.body.weight(.bold))
                    .foregroundStyle(isSelected ? .white : .primary)
                Spacer()
                if model.isRefreshingWire {
                    Spinner(.mini)
                } else if model.latestUnread > 0 {
                    Text(model.latestUnread > 99 ? "99+" : "\(model.latestUnread)")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Theme.accent : .white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(isSelected ? Color.white : Theme.accent, in: .capsule)
                        .accessibilityLabel("\(model.latestUnread) știri noi")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isSelected ? Theme.accent : Color.primary.opacity(0.05), in: .rect(cornerRadius: Theme.controlRadius))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .help("Ultimele știri, în ordine cronologică exactă")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
