import Foundation

/// Rows whose site had no room for their page when they were shown (`SiteGate`'s allowance), read
/// one by one once it has. They wait here apart, so the rows of other sites never wait with them.
@MainActor
public final class PostponedPages {
    private var waiting: [Article] = []
    private var task: Task<Void, Never>?

    public init() {}

    public var count: Int { waiting.count }

    public func add(_ rows: [Article]) {
        let known = Set(waiting.map(\.id))
        waiting += rows.filter { !known.contains($0.id) }
    }

    /// Goes on with what waits, in order.
    /// - Parameter read: returns once the page was read, or will not be.
    public func start(read: @escaping @MainActor (Article) async -> Void) {
        guard task == nil, !waiting.isEmpty else { return }
        task = Task { [weak self] in
            while let article = self?.waiting.first, !Task.isCancelled {
                await read(article)
                guard !Task.isCancelled else { return }
                self?.waiting.removeAll { $0.id == article.id }
            }
            guard !Task.isCancelled else { return }
            self?.task = nil
        }
    }

    /// Stops; the page being read goes first next time.
    public func pause() {
        task?.cancel()
        task = nil
    }

    public func clear() {
        pause()
        waiting = []
    }
}
