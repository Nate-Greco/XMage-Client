import Foundation

enum XMageAsyncRPCPolicy {
    static func isLosslessStreamYield<Element>(
        _ result: AsyncStream<Element>.Continuation.YieldResult
    ) -> Bool {
        if case .enqueued = result { return true }
        return false
    }

    /// Await a submitted RPC's detached poller without propagating caller
    /// cancellation to it. JBoss cannot retract an invocation already queued
    /// on the socket, so the final server response must still be consumed.
    static func awaitCompletion<Value: Sendable>(
        of task: Task<Value, Error>
    ) async throws -> Value {
        try await task.value
    }

    /// Wait for a submitted creation request. If its caller was cancelled while
    /// waiting, run the supplied compensating action before reporting cancellation.
    static func awaitCompletion<Value: Sendable>(
        of task: Task<Value, Error>,
        cleanupIfCancelled: @escaping @Sendable (Value) async throws -> Void
    ) async throws -> Value {
        let value = try await task.value
        guard Task.isCancelled else { return value }
        try await cleanupIfCancelled(value)
        throw CancellationError()
    }
}
