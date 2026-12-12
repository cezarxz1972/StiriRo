import Foundation

/// How often feeds refresh automatically while the window is visible.
enum RefreshInterval: Int, CaseIterable, Identifiable {
    case manual = 0
    case fifteen = 15
    case thirty = 30
    case sixty = 60

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .manual: "Doar manual (⌘R)"
        case .fifteen: "La 15 minute"
        case .thirty: "La 30 de minute"
        case .sixty: "La fiecare oră"
        }
    }

    var duration: Duration? {
        self == .manual ? nil : .seconds(rawValue * 60)
    }
}
