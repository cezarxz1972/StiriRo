import Foundation

/// One piece of work for everyone who asks for the same thing at the same time.
///
/// Whoever asks first starts it; the others wait for its answer. Someone who gives up leaves at
/// once, and the work itself stops when nobody waits for it any more.
actor SingleFlight<Key: Hashable & Sendable, Value: Sendable> {
    private struct Flight {
        var id: Int
        var task: Task<Void, Never>
        var waiting: [Int: CheckedContinuation<Value, any Error>]
    }

    private var flights: [Key: Flight] = [:]
    private var lastID = 0

    var count: Int { flights.count }

    func run(_ key: Key, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        lastID += 1
        let id = lastID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, any Error>) in
                guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
                if flights[key] != nil {
                    flights[key]?.waiting[id] = continuation
                    return
                }
                let task = Task { [weak self] in
                    let result: Result<Value, any Error>
                    do { result = .success(try await work()) } catch { result = .failure(error) }
                    await self?.land(key, id, result)
                }
                flights[key] = Flight(id: id, task: task, waiting: [id: continuation])
            }
        } onCancel: {
            Task { [weak self] in await self?.leave(key, id) }
        }
    }

    private func land(_ key: Key, _ id: Int, _ result: Result<Value, any Error>) {
        guard let flight = flights[key], flight.id == id else { return }
        flights[key] = nil
        for continuation in flight.waiting.values { continuation.resume(with: result) }
    }

    private func leave(_ key: Key, _ id: Int) {
        guard let continuation = flights[key]?.waiting.removeValue(forKey: id) else { return }
        continuation.resume(throwing: CancellationError())
        guard let flight = flights[key], flight.waiting.isEmpty else { return }
        flight.task.cancel()
        flights[key] = nil
    }
}
