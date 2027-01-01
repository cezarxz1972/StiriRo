import StiriCore
import SwiftUI

/// The sidebar of Apple News, with NewsRo's pages: pink symbols, a pink selection that turns grey
/// while a story is open, section titles that fold, and white tiles for the categories.
///
/// The rows are laid out here instead of in a `List`: a list fills its selection with the system
/// accent, and only while it has the keyboard, where Apple News goes by what the page shows.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sidebarRowSize) private var rowSize
    @Environment(\.appearsActive) private var appearsActive
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let foldedState = State<Set<SidebarSection>>(initialValue: [])

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { rows }
                    .padding(.horizontal, SidebarMetrics.inset)
                    .padding(.vertical, 9)
            }
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand { direction in
                guard let item = neighbour(direction) else { return }
                model.showPage(item)
                scroller.scrollTo(item)
            }
        }
        // As in Apple News, the sidebar has no button of its own: View › Hide Sidebar (⌃⌘S).
        .toolbar(removing: .sidebarToggle)
        .frame(minWidth: 200)
        // Last: the split view does not see a width set under `toolbar(removing:)`.
        .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 320)
    }

    @ViewBuilder
    private var rows: some View {
        ForEach(Self.pages) { item in
            SidebarRow(title: item.title, item: item, count: item == .latest ? model.latestUnread : 0,
                       isBusy: item == .latest && model.isRefreshingWire) {
                if item == .today, let mark = AppMark.image {
                    SidebarAppMark(image: mark)
                } else {
                    Image(systemName: item.symbol)
                }
            }
        }

        section(.library, rows: Self.libraryPages.count) {
            ForEach(Self.libraryPages) { item in
                SidebarRow(title: item.title, item: item, count: item == .saved ? model.saved.count : 0) {
                    Image(systemName: item.symbol)
                }
            }
        }

        section(.folders, rows: model.smartFolders.count) {
            ForEach(model.smartFolders) { folder in
                SidebarRow(title: folder.name, item: .smartFolder(folder.id), count: model.smartFolderUnread[folder.id] ?? 0) {
                    Image(systemName: folder.icon)
                }
                .contextMenu { folderMenu(folder) }
                .draggable(folder.id)
                .dropDestination(for: String.self) { ids, _ in move(ids.first, onto: folder) }
            }
        }

        section(.sources, rows: model.allSources.count) {
            ForEach(model.allSources) { source in
                SidebarRow(title: source.displayName, item: .source(source), hasTile: true,
                           problem: (model.sourceStatus[source] ?? .unknown).sidebarProblem) {
                    SourceMark(source: source, size: SidebarMetrics(rowSize).tileSize)
                }
            }
        }

        section(.categories, rows: NewsCategory.sidebarCategories.count) {
            ForEach(NewsCategory.sidebarCategories) { category in
                SidebarRow(title: category.displayName, item: .category(category), hasTile: true) {
                    SidebarTile(symbol: category.symbolName)
                }
            }
        }
    }

    // MARK: Sections

    private func section(_ section: SidebarSection, rows: Int, @ViewBuilder content: () -> some View) -> some View {
        let isFolded = foldedState.wrappedValue.contains(section)
        return VStack(alignment: .leading, spacing: 0) {
            SidebarSectionHeader(title: section.title, isFolded: isFolded) {
                withAnimation(reduceMotion ? nil : SidebarMetrics.fold) {
                    foldedState.wrappedValue.formSymmetricDifference([section])
                }
            } accessory: {
                if section == .folders {
                    Button("Dosar inteligent nou", systemImage: "plus") { model.newSmartFolder() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(appearsActive ? SidebarColors.pink : SidebarColors.inactive)
                        .help("Dosar inteligent nou: o căutare, un jurnalist sau o sursă + temă, actualizat local")
                }
            }
            // Held at the bottom while the height changes, so the rows slide under their title.
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(height: isFolded ? 0 : CGFloat(rows) * SidebarMetrics(rowSize).rowHeight, alignment: .bottom)
                .clipped()
                .allowsHitTesting(!isFolded)
                .accessibilityHidden(isFolded)
        }
    }

    // MARK: Smart folders

    @ViewBuilder
    private func folderMenu(_ folder: SmartFolder) -> some View {
        let position = model.smartFolders.firstIndex { $0.id == folder.id } ?? 0
        Button("Editează", systemImage: "slider.horizontal.3") { model.editSmartFolder(folder) }
        Button("Marchează toate ca citite", systemImage: "envelope.open") { model.markSmartFolderRead(folder) }
            .disabled((model.smartFolderUnread[folder.id] ?? 0) == 0)
        Divider()
        Button("Mută mai sus", systemImage: "arrow.up") { model.moveSmartFolders(from: [position], to: position - 1) }
            .disabled(position == 0)
        Button("Mută mai jos", systemImage: "arrow.down") { model.moveSmartFolders(from: [position], to: position + 2) }
            .disabled(position >= model.smartFolders.count - 1)
        Divider()
        Button("Șterge", systemImage: "trash", role: .destructive) { model.deleteSmartFolder(folder) }
    }

    private func move(_ id: String?, onto target: SmartFolder) -> Bool {
        guard let from = model.smartFolders.firstIndex(where: { $0.id == id }),
              let to = model.smartFolders.firstIndex(where: { $0.id == target.id }), from != to else { return false }
        withAnimation(Motion.standard(reduceMotion: reduceMotion)) {
            model.moveSmartFolders(from: [from], to: to > from ? to + 1 : to)
        }
        return true
    }

    // MARK: Keyboard

    private static let pages: [SidebarItem] = [.search, .today, .latest, .briefing, .dateEdition, .top, .onlineSearch]
    private static let libraryPages: [SidebarItem] = [.saved, .history]

    /// ↑ and ↓ walk through the rows in sight.
    private func neighbour(_ direction: MoveCommandDirection) -> SidebarItem? {
        let folded = foldedState.wrappedValue
        var items = Self.pages
        if !folded.contains(.library) { items += Self.libraryPages }
        if !folded.contains(.folders) { items += model.smartFolders.map { .smartFolder($0.id) } }
        if !folded.contains(.sources) { items += model.allSources.map { .source($0) } }
        if !folded.contains(.categories) { items += NewsCategory.sidebarCategories.map { .category($0) } }
        let step = switch direction {
        case .up: -1
        case .down: 1
        default: 0
        }
        guard step != 0 else { return nil }
        guard let current = model.selection.flatMap(items.firstIndex(of:)) else { return items.first }
        return items.indices.contains(current + step) ? items[current + step] : nil
    }
}

private enum SidebarSection: Hashable {
    case library, folders, sources, categories

    var title: String {
        switch self {
        case .library: "Bibliotecă"
        case .folders: "Dosare inteligente"
        case .sources: "Surse"
        case .categories: "Categorii"
        }
    }
}

private extension SidebarItem {
    /// The symbol of the rows that have neither a logo nor a tile.
    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .today: "newspaper.fill"
        case .latest: "bolt.fill"
        case .briefing: "list.bullet.rectangle.portrait.fill"
        case .dateEdition: "calendar"
        case .top: "flame.fill"
        case .onlineSearch: "globe"
        case .saved: "bookmark.fill"
        case .history: "clock.fill"
        case .source, .category, .smartFolder: "folder.fill"
        }
    }
}

private extension SourceStatus {
    var sidebarProblem: String? {
        if case .offline(let message, _) = self { "Nu s-a putut actualiza: \(message)" } else { nil }
    }
}

/// One row: a pink symbol or a tile, the title, and quiet extras at the right end.
struct SidebarRow<Icon: View>: View {
    let title: String
    let item: SidebarItem
    var hasTile = false
    var count = 0
    var isBusy = false
    var problem: String?
    @ViewBuilder let icon: Icon

    @Environment(AppModel.self) private var model
    @Environment(\.sidebarRowSize) private var rowSize
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        let metrics = SidebarMetrics(rowSize)
        let isSelected = model.selection == item
        // Pink while its page is in front, grey while a story covers it.
        let isFilled = isSelected && appearsActive && model.currentArticle == nil
        HStack(spacing: 0) {
            icon
                .font(.system(size: metrics.symbolSize, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(isFilled ? .white : appearsActive ? SidebarColors.pink : SidebarColors.inactive)
                .opacity(hasTile && !appearsActive ? 0.5 : 1)
                .frame(width: hasTile ? metrics.tileSize : 2 * (metrics.symbolCentre - metrics.tileStart))
                .padding(.leading, metrics.tileStart)
                .frame(width: hasTile ? metrics.tileTitle : metrics.symbolTitle, alignment: .leading)
                .accessibilityHidden(true)
            Text(title)
                .font(isSelected ? .system(size: metrics.selectedTextSize, weight: .semibold) : .system(size: metrics.textSize))
                .lineLimit(1)
            Spacer(minLength: 4)
            extras(isFilled: isFilled)
        }
        .foregroundStyle(isFilled ? .white : appearsActive ? SidebarColors.title : SidebarColors.inactive)
        .padding(.trailing, 10)
        .frame(height: metrics.rowHeight)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: SidebarMetrics.selectionRadius, style: .continuous)
                    .fill(isFilled ? SidebarColors.pink : SidebarColors.quietSelection)
            }
        }
        .contentShape(.rect)
        .onTapGesture { model.showPage(item) }
        .id(item)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(count > 0 ? "\(count)" : problem ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.showPage(item) }
    }

    @ViewBuilder
    private func extras(isFilled: Bool) -> some View {
        if isBusy {
            Spinner(.mini)
        } else if let problem {
            Image(systemName: "exclamationmark.icloud")
                .foregroundStyle(.secondary)
                .help(problem)
        } else if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(isFilled ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(.secondary))
        }
    }
}

/// The app icon's own mark, in the colour of the row's symbols.
struct SidebarAppMark: View {
    let image: NSImage
    @Environment(\.sidebarRowSize) private var rowSize

    var body: some View {
        let side = SidebarMetrics(rowSize).symbolSize - 0.5
        Image(nsImage: image)
            .renderingMode(.template)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: side, height: side)
    }
}

/// A category as Apple News draws its sections: a black symbol on a white tile.
struct SidebarTile: View {
    let symbol: String
    @Environment(\.sidebarRowSize) private var rowSize

    var body: some View {
        let side = SidebarMetrics(rowSize).tileSize
        RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
            .fill(.white)
            .overlay {
                Image(systemName: symbol)
                    .symbolVariant(.fill)
                    .font(.system(size: side * 0.52, weight: .bold))
                    .foregroundStyle(.black)
            }
            .overlay {
                RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
                    .strokeBorder(.black.opacity(0.08), lineWidth: 0.5)
            }
            .frame(width: side, height: side)
    }
}

/// Grey section title with its chevron; a click anywhere on it folds the section.
private struct SidebarSectionHeader<Accessory: View>: View {
    let title: String
    let isFolded: Bool
    let toggle: () -> Void
    @ViewBuilder let accessory: Accessory
    @Environment(\.sidebarRowSize) private var rowSize
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        let metrics = SidebarMetrics(rowSize)
        HStack(spacing: 8) {
            Button(action: toggle) {
                Text(title)
                    .font(.system(size: 11, weight: .bold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityValue(isFolded ? "Restrâns" : "Extins")
            .accessibilityAddTraits(.isHeader)
            accessory
            Button(action: toggle) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(isFolded ? -90 : 0))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .foregroundStyle(appearsActive ? SidebarColors.sectionTitle : SidebarColors.inactive)
        .padding(.leading, metrics.tileStart)
        .padding(.trailing, 6)
        // The title stands nearer to its own rows than to those above.
        .padding(.top, 10)
        .frame(height: metrics.headerHeight)
    }
}
