import StiriCore
import SwiftUI

/// Quiet, non-blocking notice when an outlet could not be refreshed.
struct SourceStatusBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let offline = model.allSources.filter {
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
            .cardSurface(radius: Theme.innerRadius)
        }
    }
}

/// On the outlet's page: why nothing new arrives, and the way to its site.
struct SiteCheckNotice: View {
    let source: NewsSource
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.badge.shield.checkmark")
                .foregroundStyle(.orange)
            Text("\(source.displayName) cere o verificare în browser, așa că NewsRo nu poate aduce știri și poze noi. Se afișează ce e salvat local.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Deschide \(source.displayName)") { model.showSiteCheck(source) }
                .buttonStyle(.borderless)
                .foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .cardSurface(radius: Theme.innerRadius)
    }
}
