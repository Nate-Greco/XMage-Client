import XCTest
@testable import CardSearchCore

final class XMageAsyncRPCPolicyTests: XCTestCase {
    func testCallerCancellationDoesNotAbandonAnAcceptedRPC() async throws {
        let submittedRPC = Task.detached(priority: .userInitiated) {
            try await Task.sleep(nanoseconds: 30_000_000)
            return "server acknowledged"
        }
        let caller = Task {
            try await XMageAsyncRPCPolicy.awaitCompletion(of: submittedRPC)
        }

        caller.cancel()
        let result = try await caller.value

        XCTAssertTrue(caller.isCancelled)
        XCTAssertEqual(result, "server acknowledged")
    }
}
