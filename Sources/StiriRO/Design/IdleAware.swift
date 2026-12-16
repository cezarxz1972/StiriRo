import SwiftUI

// `@Entry` is a SwiftUI macro whose plugin ships only with Xcode, so the key is declared by hand.
private struct AppIdleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `AppModel.isAppIdle`, injected at each scene's root: views gate repeating animations,
    /// spinners, `TimelineView`s and image loads on it.
    var isAppIdle: Bool {
        get { self[AppIdleKey.self] }
        set { self[AppIdleKey.self] = newValue }
    }
}

/// An indeterminate spinner that renders a static placeholder of the same size while the app is
/// idle (minimized, hidden, occluded) or Reduce Motion is on with nothing to show, so no
/// CoreAnimation frames are produced for a window nobody can see.
struct Spinner: View {
    var size: ControlSize
    var label: String?
    @Environment(\.isAppIdle) private var isAppIdle

    init(_ size: ControlSize = .regular, label: String? = nil) {
        self.size = size
        self.label = label
    }

    var body: some View {
        if isAppIdle {
            VStack(spacing: 8) {
                Color.clear.frame(width: side, height: side)
                if let label { Text(label).foregroundStyle(.secondary) }
            }
            .accessibilityLabel(label ?? "Se încarcă")
        } else if let label {
            ProgressView(label).controlSize(size)
        } else {
            ProgressView().controlSize(size)
        }
    }

    private var side: CGFloat {
        switch size {
        case .mini: 10
        case .small: 16
        case .large, .extraLarge: 48
        default: 32
        }
    }
}
