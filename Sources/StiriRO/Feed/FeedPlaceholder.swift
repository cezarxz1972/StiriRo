import SwiftUI

/// Shown on first launch before any story has loaded.
struct FeedPlaceholder: View {
    var isLoading: Bool

    var body: some View {
        if isLoading {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text("Se încarcă știrile de azi…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 360)
        } else {
            ContentUnavailableView(
                "Nicio știre disponibilă",
                systemImage: "wifi.slash",
                description: Text("Verifică conexiunea la internet și apasă ⌘R pentru a reîncerca.")
            )
            .frame(maxWidth: .infinity, minHeight: 360)
        }
    }
}
