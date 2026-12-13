import StiriCore
import SwiftUI

/// Quiet, non-blocking notice when an outlet could not be refreshed.
struct SourceStatusBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let offline = NewsSource.allCases.filter {
            if case .offline = model.sourceStatus[$0] { true } else { false }
        }
        if !offline.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                Text("\(offline.map(\.displayName).formatted()) nu a putut fi actualizat. Se afișează articolele salvate local.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reîncearcă") {
                    Task { await model.forceRefresh() }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Theme.card, in: .rect(cornerRadius: 10))
        }
    }
}
