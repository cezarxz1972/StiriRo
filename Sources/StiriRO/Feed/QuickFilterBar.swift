import StiriCore
import SwiftUI

/// Compact triage toggles shared by Latest and Astăzi: video only, hard news only, hide read.
struct QuickFilterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 6) {
            QuickToggleChip(title: "Doar video", symbol: "play.fill", isOn: $model.quickFilters.videoOnly,
                            help: "Doar articolele cu video")
            QuickToggleChip(title: "Fără advertoriale / monden", symbol: "newspaper", isOn: $model.quickFilters.hardNewsOnly,
                            help: "Doar hard news: fără (P), horoscop, monden, lifestyle sau clickbait")
            QuickToggleChip(title: "Ascunde citite", symbol: "eye.slash", isOn: $model.quickFilters.hideRead,
                            help: "Ascunde articolele deja citite")
            if model.quickFilters.isActive {
                Button("Resetează") { model.quickFilters = QuickFilters() }
                    .buttonStyle(.link)
                    .font(.callout)
                    .padding(.leading, 4)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filtre rapide")
    }
}

/// Capsule toggle in the style of `FilterChip`.
struct QuickToggleChip: View {
    let title: String
    let symbol: String
    let isOn: Binding<Bool>
    var help: String

    var body: some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
                .font(.callout.weight(isOn.wrappedValue ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(isOn.wrappedValue ? Color.white : Color.primary)
                .background(isOn.wrappedValue ? Theme.accent : Theme.card, in: .capsule)
                .overlay { Capsule().strokeBorder(Theme.cardBorder, lineWidth: isOn.wrappedValue ? 0 : 1) }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityAddTraits(isOn.wrappedValue ? [.isSelected, .isToggle] : .isToggle)
    }
}
