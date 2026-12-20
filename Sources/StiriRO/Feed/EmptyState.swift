import SwiftUI

/// The one empty page used everywhere: what is missing, why, and the next thing to do.
struct EmptyState: View {
    let title: String
    let symbol: String
    let message: String
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            if let actionTitle {
                Button(actionTitle, action: action).buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 300)
    }
}

/// Quick filters hid everything on a page that does have stories.
struct FilteredOutState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        EmptyState(title: "Nicio știre pentru filtrele alese", symbol: "line.3.horizontal.decrease.circle",
                   message: "Filtrele rapide ascund toate știrile de pe pagină.", actionTitle: "Șterge filtrele") {
            model.quickFilters = .init()
        }
    }
}
