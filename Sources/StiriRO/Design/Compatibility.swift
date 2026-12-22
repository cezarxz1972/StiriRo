import SwiftUI

/// The Liquid Glass looks of macOS 26, with a plain material on macOS 15.
extension View {
    /// Soft fade where the list scrolls under the toolbar (macOS 26 and later).
    @ViewBuilder
    func softTopEdge() -> some View {
        if #available(macOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    /// No bar behind the toolbar's glass buttons. On macOS 15 the buttons have no glass of their own,
    /// so the bar stays and keeps scrolled text from showing through them.
    @ViewBuilder
    func clearToolbar() -> some View {
        if #available(macOS 26, *) {
            toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        } else {
            self
        }
    }

    @ViewBuilder
    func glassSurface(in shape: some Shape, interactive: Bool = false) -> some View {
        if #available(macOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }
}
