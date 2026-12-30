import Foundation

enum XMageAsyncRPCPolicy {
    /// Await a submitted RPC's detached poller without propagating caller
    /// cancellation to it. JBoss cannot retract an invocation already queued
    /// on the socket, so the final server response must still be consumed.
    static func awaitCompletion<Value: Sendable>(
        of task: Task<Value, Error>
    ) async throws -> Value {
        try await task.value
    }
}
