import Foundation

/// Which picture is downloaded next. Pictures on screen go first, in the order they were asked for;
/// pictures just ahead of the reader use what is left. No host may take every place, so one slow or
/// silent outlet never holds up the others' pictures.
struct DownloadQueue {
    let limit: Int
    let perHost: Int
    /// Pictures ahead start only while fewer than this many downloads run.
    let aheadLimit: Int

    private var visible: [URL] = []
    private var ahead: [URL] = []
    private var active: Set<URL> = []
    private var activeByHost: [String: Int] = [:]

    init(limit: Int = 8, perHost: Int = 4, aheadLimit: Int = 3) {
        self.limit = limit
        self.perHost = perHost
        self.aheadLimit = aheadLimit
    }

    func contains(_ url: URL) -> Bool { active.contains(url) || visible.contains(url) || ahead.contains(url) }
    var isIdle: Bool { active.isEmpty && visible.isEmpty && ahead.isEmpty }

    mutating func addVisible(_ url: URL) {
        guard !active.contains(url), !visible.contains(url) else { return }
        ahead.removeAll { $0 == url }
        visible.append(url)
    }

    /// Replaces what was waiting ahead: only the pictures next to the current position matter.
    mutating func setAhead(_ urls: [URL]) {
        ahead = urls.filter { !active.contains($0) && !visible.contains($0) }
    }

    /// Nobody waits for it any more. A download that has started goes on.
    mutating func withdraw(_ url: URL) { visible.removeAll { $0 == url } }

    mutating func next() -> URL? {
        guard active.count < limit else { return nil }
        if let index = visible.firstIndex(where: { hasRoom($0) }) { return start(visible.remove(at: index)) }
        guard visible.isEmpty, active.count < aheadLimit, let index = ahead.firstIndex(where: { hasRoom($0) }) else { return nil }
        return start(ahead.remove(at: index))
    }

    mutating func finish(_ url: URL) {
        guard active.remove(url) != nil else { return }
        let host = Self.host(url)
        activeByHost[host] = activeByHost[host].flatMap { $0 > 1 ? $0 - 1 : nil }
    }

    static func host(_ url: URL) -> String { url.host()?.lowercased() ?? "" }

    private func hasRoom(_ url: URL) -> Bool { activeByHost[Self.host(url), default: 0] < perHost }

    private mutating func start(_ url: URL) -> URL {
        active.insert(url)
        activeByHost[Self.host(url), default: 0] += 1
        return url
    }
}
