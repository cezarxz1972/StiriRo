import Foundation

/// Editorial categories shown in the sidebar.
public enum NewsCategory: String, Codable, CaseIterable, Sendable, Identifiable {
    case actualitate
    case politica
    case economie
    case extern
    case sport
    case techStiinta
    case sanatate
    case educatie
    case divers

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .actualitate: "Actualitate"
        case .politica: "Politică"
        case .economie: "Economie"
        case .extern: "Extern"
        case .sport: "Sport"
        case .techStiinta: "Tech & Știință"
        case .sanatate: "Sănătate"
        case .educatie: "Educație"
        case .divers: "Diverse"
        }
    }

    public var symbolName: String {
        switch self {
        case .actualitate: "newspaper"
        case .politica: "building.columns"
        case .economie: "chart.line.uptrend.xyaxis"
        case .extern: "globe.europe.africa"
        case .sport: "sportscourt"
        case .techStiinta: "atom"
        case .sanatate: "cross.case"
        case .educatie: "graduationcap"
        case .divers: "square.grid.2x2"
        }
    }

    /// Categories listed in the sidebar (Diverse is only used internally).
    public static let sidebarCategories: [NewsCategory] = [
        .actualitate, .politica, .economie, .extern, .sport, .techStiinta, .sanatate, .educatie,
    ]

    /// Tolerant decoding: a category this build does not know (a newer or older version wrote
    /// it) becomes `.divers` instead of failing the whole cached article.
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = NewsCategory(rawValue: raw) ?? .divers
    }
}
