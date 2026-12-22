import Foundation
import os

/// Runs one compaction request against a wall-clock limit. The caller gets its
/// answer when the limit passes even if the request is still unwinding: the
/// work is cancelled, never waited for.
enum CompactionDeadline {
    struct Expired: Error, Sendable, Equatable {
        let seconds: Double
    }

    static func run<Value: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let race = Race<Value>()
        let work = Task(priority: .high) { race.finish(await Result(catching: operation)) }
        let limit = max(0, seconds.isFinite ? seconds : 0)
        let timer = Task {
            try await Task.sleep(for: .seconds(limit))
            race.finish(.failure(Expired(seconds: limit)))
        }
        defer {
            work.cancel()
            timer.cancel()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { race.install($0) }
        } onCancel: {
            race.finish(.failure(CancellationError()))
        }
    }

    /// First result wins; later ones are dropped.
    private final class Race<Value: Sendable>: Sendable {
        private struct State {
            var continuation: CheckedContinuation<Value, Error>?
            var result: Result<Value, Error>?
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        func install(_ continuation: CheckedContinuation<Value, Error>) {
            let result = state.withLock { s -> Result<Value, Error>? in
                if s.result == nil { s.continuation = continuation }
                return s.result
            }
            if let result { continuation.resume(with: result) }
        }

        func finish(_ result: Result<Value, Error>) {
            let continuation = state.withLock { s -> CheckedContinuation<Value, Error>? in
                guard s.result == nil else { return nil }
                s.result = result
                defer { s.continuation = nil }
                return s.continuation
            }
            continuation?.resume(with: result)
        }
    }
}

extension Result where Failure == Error {
    fileprivate init(catching body: @Sendable () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
