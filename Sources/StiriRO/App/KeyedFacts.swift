import Observation

/// Facts learned about articles one batch at a time (bylines, dates), where a view depends only on
/// the article it shows. With a plain observable dictionary every new entry redraws every card on
/// the page, several times a second while pages are being read in the background.
@MainActor
final class KeyedFacts<Value: Equatable> {
    @Observable
    @MainActor
    final class Entry {
        var value: Value?
        init(_ value: Value?) { self.value = value }
    }

    private var values: [String: Value] = [:]
    /// Only for keys a view has asked about.
    private var entries: [String: Entry] = [:]

    /// For views: the caller is updated when this key changes.
    subscript(key: String) -> Value? {
        if let entry = entries[key] { return entry.value }
        let entry = Entry(values[key])
        entries[key] = entry
        return entry.value
    }

    /// For everything else: reads without being told of changes.
    func peek(_ key: String) -> Value? { values[key] }

    /// nil forgets it.
    func set(_ value: Value?, for key: String) {
        guard values[key] != value else { return }
        values[key] = value
        entries[key]?.value = value
    }

    func merge(_ found: [String: Value]) {
        for (key, value) in found where values[key] != value {
            values[key] = value
            entries[key]?.value = value
        }
    }
}
