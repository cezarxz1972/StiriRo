import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A line for requests that must leave one at a time, first come, first served.
///
/// Who gives up while waiting leaves the line at once. `leave()` never waits, so it fits in a `defer`.
final class SerialTurns: Sendable {
    private struct State {
        var isTaken = false
        var lastID = 0
        var waiting: [(id: Int, turn: CheckedContinuation<Void, any Error>)] = []
    }

    private enum Entry { case now, later, cancelled }

    private let state = Mutex(State())

    /// Returns when it is the caller's turn. Every success must be followed by one `leave()`.
    func enter() async throws {
        let id = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (turn: CheckedContinuation<Void, any Error>) in
                let entry = state.withLock { state -> Entry in
                    // Looked at under the lock: a cancellation from here on finds the caller in line.
                    if Task.isCancelled { return .cancelled }
                    guard state.isTaken else {
                        state.isTaken = true
                        return .now
                    }
                    state.waiting.append((id, turn))
                    return .later
                }
                switch entry {
                case .now: turn.resume()
                case .later: break
                case .cancelled: turn.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let turn = state.withLock { state in
                state.waiting.firstIndex { $0.id == id }.map { state.waiting.remove(at: $0).turn }
            }
            turn?.resume(throwing: CancellationError())
        }
    }

    func leave() {
        let next = state.withLock { state -> CheckedContinuation<Void, any Error>? in
            guard !state.waiting.isEmpty else {
                state.isTaken = false
                return nil
            }
            return state.waiting.removeFirst().turn
        }
        next?.resume()
    }
}

/// A hard limit on how long an answer may take.
enum Deadline {
    /// Throws `URLError(.timedOut)` after `limit`, even if `work` does not notice that it was cancelled.
    static func run<Value: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        // Its waiters leave at once, whatever the work does.
        let flight = SingleFlight<Int, Value>()
        return try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await flight.run(0, work) }
            group.addTask {
                try await Task.sleep(for: limit)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }
}
