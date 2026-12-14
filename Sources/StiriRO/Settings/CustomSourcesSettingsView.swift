import StiriCore
import SwiftUI

/// Settings › "Surse RSS personalizate": add any RSS / Atom feed or site address, quick preset
/// chips, the managed list (logo, editable name, feed, status, toggle, logo refresh, delete)
/// and OPML import / export.
struct CustomSourcesSettingsView: View {
    @Environment(AppModel.self) private var model
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let addressState = State<String>(initialValue: "")
    private var address: String {
        get { addressState.wrappedValue }
        nonmutating set { addressState.wrappedValue = newValue }
    }
    private let pendingDeleteState = State<CustomSource?>(initialValue: nil)
    private var pendingDelete: CustomSource? {
        get { pendingDeleteState.wrappedValue }
        nonmutating set { pendingDeleteState.wrappedValue = newValue }
    }

    private var custom: CustomSourcesModel { model.customSources }

    var body: some View {
        Form {
            addSection
            listSection
            opmlSection
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Ștergi sursa „\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { source in
            Button("Șterge sursa și articolele din cache", role: .destructive) {
                Task { await custom.delete(source, removeArticles: true) }
            }
            Button("Șterge doar sursa") {
                Task { await custom.delete(source, removeArticles: false) }
            }
            Button("Anulează", role: .cancel) {}
        } message: { _ in
            Text("Logo-ul salvat local este șters. Articolele salvate și istoricul se păstrează întotdeauna.")
        }
        .task { await custom.reloadCounts() }
    }

    // MARK: Add

    private var addSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("Lipește link RSS sau adresa site-ului…", text: addressState.projectedValue,
                          prompt: Text("ex. https://www.g4media.ro/feed"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .onSubmit(add)
                    .onChange(of: address) { _, _ in custom.clearError() }
                    .disabled(custom.isAdding)
                Button(action: add) {
                    HStack(spacing: 6) {
                        if custom.isAdding { ProgressView().controlSize(.small) }
                        Text("Adaugă sursa")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(custom.isAdding || address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let error = custom.addError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if !custom.presets.isEmpty {
                HStack(spacing: 6) {
                    Text("Sugestii:").font(.caption).foregroundStyle(.secondary)
                    ForEach(custom.presets) { preset in
                        Button("+ \(preset.name)") {
                            address = preset.address
                            add()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(custom.isAdding)
                    }
                }
            }
            if let message = custom.statusMessage {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Surse RSS personalizate")
        } footer: {
            Text("Merge cu orice flux RSS, Atom sau adresă de site: fluxul, numele și logo-ul sunt găsite automat. Sursele WordPress primesc și căutare în arhivă, după autor și pe dată.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func add() {
        let input = address
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        Task {
            await custom.add(input)
            if custom.addError == nil { address = "" }
        }
    }

    // MARK: List

    private var listSection: some View {
        Section("Sursele tale") {
            if custom.sources.isEmpty {
                Text("Nicio sursă adăugată încă.")
                    .foregroundStyle(.secondary)
            }
            ForEach(custom.sources) { source in
                CustomSourceRow(source: source, onDelete: { pendingDelete = source })
            }
        }
    }

    // MARK: OPML

    private var opmlSection: some View {
        Section {
            HStack {
                Button {
                    Task { await custom.importOPML() }
                } label: {
                    Label("Importă OPML…", systemImage: "square.and.arrow.down")
                }
                .disabled(custom.isImporting)
                if custom.isImporting { ProgressView().controlSize(.small) }
                Menu {
                    Button("Doar sursele personalizate") {
                        custom.exportOPML(includeBuiltIn: false, enabled: model.enabledSources)
                    }
                    .disabled(custom.sources.isEmpty)
                    Button("Toate sursele active (inclusiv cele incluse)") {
                        custom.exportOPML(includeBuiltIn: true, enabled: model.enabledSources)
                    }
                } label: {
                    Label("Exportă OPML…", systemImage: "square.and.arrow.up")
                }
                .fixedSize()
            }
        } header: {
            Text("OPML")
        } footer: {
            Text("Importul acceptă fișiere OPML 1.0 / 2.0 cu foldere; sursele deja existente sunt sărite, iar logo-urile și primele articole se încarcă câte 4 odată.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// One custom source: logo, editable name, feed URL, status, enable toggle and actions.
private struct CustomSourceRow: View {
    let source: CustomSource
    let onDelete: () -> Void
    @Environment(AppModel.self) private var model
    private let nameState = State<String>(initialValue: "")
    private var name: String {
        get { nameState.wrappedValue }
        nonmutating set { nameState.wrappedValue = newValue }
    }

    private var custom: CustomSourcesModel { model.customSources }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            SourceMark(source: source.source, size: 30)
                .id("\(source.id)-\(source.logoFilename ?? "")-\(custom.logoRevision)")
            VStack(alignment: .leading, spacing: 2) {
                TextField("Nume", text: nameState.projectedValue)
                    .textFieldStyle(.plain)
                    .font(.body.weight(.semibold))
                    .onSubmit { custom.rename(source, to: name) }
                    .onAppear { name = source.name }
                    .onChange(of: source.name) { _, newValue in name = newValue }
                Text(source.feedURL.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(isOffline ? .orange : .secondary)
            }
            Spacer(minLength: 8)
            if custom.refreshingLogos.contains(source.id) {
                ProgressView().controlSize(.small)
            }
            Menu {
                Button("Actualizează logo") { Task { await custom.refreshLogo(source) } }
                Button("Deschide site-ul") { model.openURLInSafari(source.siteURL) }
                Divider()
                Button("Șterge…", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Actualizează logo, deschide site-ul sau șterge sursa")
            Toggle("Activă", isOn: Binding(get: { source.isEnabled }, set: { custom.setEnabled(source, $0) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(source.isEnabled ? "Dezactivează sursa" : "Activează sursa")
        }
        .padding(.vertical, 2)
    }

    private var isOffline: Bool {
        if case .offline = model.sourceStatus[source.source] { return true }
        return false
    }

    private var status: String {
        let count = custom.articleCounts[source.id] ?? 0
        var parts: [String] = []
        if !source.isEnabled { parts.append("Dezactivată") }
        switch model.sourceStatus[source.source] {
        case .offline(let message, _)?: parts.append("Nu s-a putut actualiza: \(message)")
        case .ok(let fresh)?: parts.append("\(fresh) în flux")
        default: break
        }
        parts.append(count == 1 ? "1 articol indexat" : "\(count) articole indexate")
        if source.isWordPress { parts.append("WordPress: căutare, autor, dată") }
        return parts.joined(separator: " · ")
    }
}
