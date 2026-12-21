import Foundation

public enum EntityType: String, Codable, Sendable, CaseIterable, Hashable {
    case person, institution, location

    public var label: String {
        switch self {
        case .person: "Persoană"
        case .institution: "Instituție"
        case .location: "Loc"
        }
    }

    public var systemImage: String {
        switch self {
        case .person: "person.fill"
        case .institution: "building.columns.fill"
        case .location: "mappin.and.ellipse"
        }
    }
}

/// A person, institution or place named by an article, in one canonical form.
public struct NamedEntity: Sendable, Hashable, Codable, Identifiable {
    /// Folded key every spelling and case form shares ("ministerul sanatatii").
    public let norm: String
    /// Nominative form for display ("Ministerul Sănătății").
    public let display: String
    public let type: EntityType

    public var id: String { norm }

    public init(norm: String, display: String, type: EntityType) {
        self.norm = norm
        self.display = display
        self.type = type
    }

    init(_ display: String, _ type: EntityType) {
        self.init(norm: RomanianText.normalize(display).split(separator: " ").joined(separator: " "), display: display, type: type)
    }
}
