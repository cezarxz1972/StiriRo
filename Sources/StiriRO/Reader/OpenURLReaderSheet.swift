import AppKit
import StiriCore
import SwiftUI

/// „Deschide link în Reader…" (⇧⌘O, and ⌘T for a new tab): any article on the web, ad-free in
/// the Reader with ⌘F, quotes and „Salvează offline".
struct OpenURLReaderSheet: View {
    /// ⌘T: the page opens in a new reader tab.
    let opensInNewTab: Bool

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    // `@State` is a macro in the macOS 27.2 SDK whose plugin ships only with Xcode, so state
    // is declared with the `State` property-wrapper type directly (see README).
    private let textState = State<String>(initialValue: "")
    private var text: String {
        get { textState.wrappedValue }
        nonmutating set { textState.wrappedValue = newValue }
    }
    private let errorState = State<String?>(initialValue: nil)
    private var errorMessage: String? {
        get { errorState.wrappedValue }
        nonmutating set { errorState.wrappedValue = newValue }
    }
    private let saveOfflineState = State<Bool>(initialValue: false)
    private let loadState = State<Task<Void, Never>?>(initialValue: nil)
    private var loadTask: Task<Void, Never>? {
        get { loadState.wrappedValue }
        nonmutating set { loadState.wrappedValue = newValue }
    }
    private let focusState = FocusState<Bool>()

    private var normalized: URL? { ExternalURL.normalize(text) }
    private var isLoading: Bool { loadTask != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Label(opensInNewTab ? "Tab nou" : "Deschide link în Reader", systemImage: "link.badge.plus")
                    .font(.title3.weight(.semibold))
                Text("Orice articol de pe web, fără reclame, în cititorul \(Brand.name).")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                TextField("https://…", text: textState.projectedValue)
                    .textFieldStyle(.roundedBorder)
                    .focused(focusState.projectedValue)
                    .onSubmit(open)
                    .disabled(isLoading)
                    .accessibilityLabel("Adresa articolului")
                Button("Lipește", systemImage: "doc.on.clipboard") {
                    if let string = NSPasteboard.general.string(forType: .string) {
                        text = string.trimmingCharacters(in: .whitespacesAndNewlines)
                        errorMessage = nil
                    }
                }
                .labelStyle(.iconOnly)
                .help("Lipește din clipboard")
                .disabled(isLoading)
                Button("Golește", systemImage: "xmark.circle.fill") {
                    text = ""
                    errorMessage = nil
                    focusState.wrappedValue = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Golește")
                .disabled(text.isEmpty || isLoading)
            }

            Toggle("Salvează offline în „Salvate” (căutabil, sursa „\(NewsSource.externalTag)”)", isOn: saveOfflineState.projectedValue)
                .disabled(isLoading)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !text.isEmpty, normalized == nil {
                Text("Introdu o adresă http:// sau https://")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if isLoading {
                    Spinner(.small)
                    Text("Se încarcă pagina…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Anulează", role: .cancel) {
                    loadTask?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Deschide în Reader", action: open)
                    .keyboardShortcut(.defaultAction)
                    .disabled(normalized == nil || isLoading)
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear {
            // A link on the clipboard is filled in for a 1-click open.
            if text.isEmpty, let link = ExternalURL.pasteboardLink(NSPasteboard.general.string(forType: .string)) {
                text = link.absoluteString
            }
            focusState.wrappedValue = true
        }
        .onDisappear { loadTask?.cancel() }
    }

    private func open() {
        guard !isLoading else { return }
        guard let url = normalized else {
            errorMessage = ExternalPage.Failure.invalidURL.localizedDescription
            return
        }
        errorMessage = nil
        let saveOffline = saveOfflineState.wrappedValue
        let model = model
        let dismiss = dismiss
        loadTask = Task { @MainActor in
            defer { loadTask = nil }
            do {
                try await model.openExternalLink(url, inNewTab: opensInNewTab, saveOffline: saveOffline)
                dismiss()
            } catch is CancellationError {
                // Closed by the user.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
