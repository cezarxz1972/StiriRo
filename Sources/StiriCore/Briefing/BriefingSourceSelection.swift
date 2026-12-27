import Foundation

/// Which outlets the briefing uses: all enabled ones, a single one, or a chosen subset.
///
/// Works like a Finder selection. A click picks one outlet (clicking the only selected one goes
/// back to all), ⌘Click adds or removes outlets.
public struct BriefingSourceSelection: Hashable, Sendable {
    /// Raw ids of the chosen outlets; nil = every enabled outlet. Never an empty set.
    public private(set) var sourceIDs: Set<String>?
    /// Parts of the Știrile ProTV site (`ProTVEcosystemRegistry` ids); empty = all of it. Only while
    /// that outlet is picked.
    public private(set) var subsites: Set<String>

    public init(sourceIDs: Set<String>? = nil, subsites: Set<String> = []) {
        self.sourceIDs = sourceIDs?.isEmpty == true ? nil : sourceIDs
        self.subsites = self.sourceIDs?.contains(NewsSource.protv.rawValue) == true ? subsites : []
    }

    /// The outlet must be picked first.
    public mutating func setSubsites(_ ids: Set<String>) { self = BriefingSourceSelection(sourceIDs: sourceIDs, subsites: ids) }

    public static let all = BriefingSourceSelection()

    public var isAll: Bool { sourceIDs == nil }

    /// `source` was picked individually (its chip is highlighted). False while "Toate" is on.
    public func isPicked(_ source: NewsSource) -> Bool { sourceIDs?.contains(source.rawValue) == true }

    /// The outlets to read, in the order of `available`. Outlets disabled or removed since they
    /// were picked are skipped; with none left, all of them are used.
    public func sources(in available: [NewsSource]) -> [NewsSource] {
        guard let sourceIDs else { return available }
        let picked = available.filter { sourceIDs.contains($0.rawValue) }
        return picked.isEmpty ? available : picked
    }

    /// Click: only this outlet, or back to all when it already was the only one.
    public mutating func click(_ source: NewsSource) {
        if sourceIDs == [source.rawValue] { reset() } else { selectOnly(source) }
    }

    /// ⌘Click: adds or removes one outlet. Removing the last one, or adding the last one missing,
    /// goes back to all.
    public mutating func toggle(_ source: NewsSource, available: [NewsSource]) {
        var ids = sourceIDs ?? []
        if ids.remove(source.rawValue) == nil { ids.insert(source.rawValue) }
        self = BriefingSourceSelection(sourceIDs: ids, subsites: subsites).normalized(for: available)
    }

    /// „Doar această sursă".
    public mutating func selectOnly(_ source: NewsSource) { self = BriefingSourceSelection(sourceIDs: [source.rawValue], subsites: subsites) }

    /// „Resetează la toate".
    public mutating func reset() { self = .all }

    /// Without outlets that are no longer available; all when none, or every one, is left.
    public func normalized(for available: [NewsSource]) -> BriefingSourceSelection {
        guard let sourceIDs else { return self }
        let known = Set(available.map(\.rawValue)), kept = sourceIDs.intersection(known)
        return BriefingSourceSelection(sourceIDs: kept == known && known.count > 1 ? nil : kept, subsites: subsites)
    }
}

/// The resolved outlets of one briefing, and how titles, Markdown and file names call them.
public struct BriefingScope: Hashable, Sendable {
    public let isAll: Bool
    public let sources: [NewsSource]
    /// The chosen parts of the Știrile ProTV site; empty = all of it.
    public let subsites: Set<String>

    public init(selection: BriefingSourceSelection, available: [NewsSource]) {
        let normalized = selection.normalized(for: available)
        isAll = normalized.isAll
        sources = normalized.sources(in: available)
        subsites = sources.contains(.protv) ? normalized.subsites : []
    }

    /// "Știrile ProTV (Inspectorul PRO)" when only parts of the site are read.
    private func name(_ source: NewsSource) -> String {
        guard source == .protv, let parts = ProTVEcosystemRegistry.title(of: subsites) else { return source.displayName }
        return "\(source.displayName) (\(parts))"
    }

    /// Masthead: "Toate sursele (6)", "Observator", "Digi24, HotNews" or "4 surse".
    public var title: String {
        if isAll { return "Toate sursele (\(sources.count))" }
        return sources.count > 3 ? "\(sources.count) surse" : listing
    }

    /// Markdown header: "Toate sursele", or every chosen outlet by name.
    public var listing: String {
        isAll ? "Toate sursele" : sources.map(name).joined(separator: ", ")
    }

    /// File name part in plain ASCII: "Toate", "Stirile-ProTV", "Digi24-HotNews" or "4-surse".
    public var fileComponent: String {
        if isAll { return "Toate" }
        if sources.count > 3 { return "\(sources.count)-surse" }
        return sources.map { Self.ascii(name($0)) }.joined(separator: "-")
    }

    private static func ascii(_ name: String) -> String {
        let plain = name.folding(options: .diacriticInsensitive, locale: Locale(identifier: "ro_RO"))
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return words.isEmpty ? "Sursa" : words.joined(separator: "-")
    }
}
