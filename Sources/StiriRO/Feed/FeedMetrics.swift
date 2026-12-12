import Foundation

/// Responsive column counts for a content width.
struct FeedMetrics: Equatable {
    let heroColumns: Int
    let splitColumns: Int
    let gridColumns: Int
    let compactColumns: Int

    static let spacing: Double = 22
    static let horizontalPadding: Double = 44

    init(width: Double) {
        switch width {
        case ..<640:
            heroColumns = 1; splitColumns = 1; gridColumns = 1; compactColumns = 1
        case ..<940:
            heroColumns = 2; splitColumns = 1; gridColumns = 2; compactColumns = 1
        case ..<1400:
            heroColumns = 3; splitColumns = 2; gridColumns = 3; compactColumns = 2
        default:
            heroColumns = 3; splitColumns = 2; gridColumns = 4; compactColumns = 3
        }
    }
}
