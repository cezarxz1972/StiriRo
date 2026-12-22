import SwiftUI

/// Shown on first launch before any story has loaded.
struct FeedPlaceholder: View {
    var isLoading: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        if isLoading {
            VStack(spacing: 14) {
                Spinner(.large)
                Text("Se încarcă știrile de azi…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 360)
        } else {
            EmptyState(title: "Nicio știre disponibilă", symbol: "wifi.slash", message: "Verifică conexiunea la internet, apoi reîncearcă (⌘R).",
                       actionTitle: "Reîncearcă") { Task { await model.forceRefresh() } }
        }
    }
}
