import StiriCore
import SwiftUI

/// Create / edit a „Dosar inteligent": name, SF Symbol, query, journalist, outlets, categories.
/// The live count under the form comes from the local index only.
struct SmartFolderEditor: View {
    let draft: SmartFolderDraft

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let folderState: State<SmartFolder>
    private var folder: SmartFolder {
        get { folderState.wrappedValue }
        nonmutating set { folderState.wrappedValue = newValue }
    }
    private let previewCountState = State<Int?>(initialValue: nil)

    init(draft: SmartFolderDraft) {
        self.draft = draft
        folderState = State(initialValue: draft.folder)
    }

    private var binding: Binding<SmartFolder> { folderState.projectedValue }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.isNew ? "Dosar inteligent nou" : "Editează dosarul")
                .font(.title2.weight(.bold))
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 8)
            Form {
                Section {
                    TextField("Nume", text: binding.name, prompt: Text("ex. Sănătate, Iohannis, Ion Popescu"))
                    iconPicker
                }
                Section {
                    TextField("Interogare", text: binding.query, prompt: Text("ex. \"Ministerul Sănătății\" OR spitale"))
                    TextField("Jurnalist", text: Binding(get: { folder.authorFilter ?? "" },
                                                         set: { folder.authorFilter = $0.isEmpty ? nil : $0 }),
                              prompt: Text("orice autor"))
                } footer: {
                    Text("Cuvintele se potrivesc fără diacritice și după început („iohan” găsește „Iohannis”). Folosește ghilimele pentru o expresie exactă și OR (sau SAU) între variante.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Section("Surse") {
                    chips(items: model.allSources.map { (id: $0.rawValue, title: $0.displayName) }, selection: binding.sourceIDs,
                          allTitle: "Toate sursele")
                }
                Section("Categorii") {
                    chips(items: NewsCategory.sidebarCategories.map { (id: $0.rawValue, title: $0.displayName) }, selection: binding.categories,
                          allTitle: "Toate categoriile")
                }
            }
            .formStyle(.grouped)

            HStack {
                if let count = previewCountState.wrappedValue {
                    Text("\(RomanianCount.format(count, one: "articol", many: "articole")) în arhiva locală")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else if folder.isEmpty {
                    Text("Adaugă o interogare, un jurnalist, o sursă sau o categorie.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Anulează", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.isNew ? "Salvează dosarul" : "Salvează") {
                    model.saveSmartFolder(SmartFolderDraft(folder: folder, isNew: draft.isNew))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folder.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 520, height: 600)
        .task(id: folder) {
            // Debounced live count while typing (SQLite COUNT, no network).
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            guard !folder.isEmpty, let store = model.store else {
                previewCountState.wrappedValue = nil
                return
            }
            let count = await store.smartFolderCount(folder)
            guard !Task.isCancelled else { return }
            previewCountState.wrappedValue = count
        }
    }

    private var iconPicker: some View {
        LabeledContent("Simbol") {
            FlowLayout(spacing: 4) {
                ForEach(SmartFolder.suggestedIcons, id: \.self) { icon in
                    let isOn = folder.icon == icon
                    Button {
                        folder.icon = icon
                    } label: {
                        Image(systemName: icon)
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 24, height: 24)
                            .foregroundStyle(isOn ? .white : .primary)
                            .background(isOn ? Theme.accent : Color.primary.opacity(0.06), in: .rect(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .help(icon)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
    }

    /// Multi-select chips; none selected means „all".
    private func chips(items: [(id: String, title: String)], selection: Binding<[String]>, allTitle: String) -> some View {
        FlowLayout(spacing: 6) {
            FilterChip(title: allTitle, isOn: selection.wrappedValue.isEmpty) { selection.wrappedValue = [] }
            ForEach(items, id: \.id) { item in
                let isOn = selection.wrappedValue.contains(item.id)
                FilterChip(title: item.title, source: NewsSource(rawValue: item.id), isOn: isOn) {
                    if isOn { selection.wrappedValue.removeAll { $0 == item.id } } else { selection.wrappedValue.append(item.id) }
                }
            }
        }
    }
}
