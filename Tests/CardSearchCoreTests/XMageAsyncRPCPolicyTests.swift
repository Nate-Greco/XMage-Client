import XCTest
@testable import CardSearchCore

final class XMageAsyncRPCPolicyTests: XCTestCase {
    private actor CleanupRecorder {
        private(set) var cleanedUpValue: String?

        func record(_ value: String) {
            cleanedUpValue = value
        }
    }

    func testCancelledTableCreationRunsCompensatingCleanupBeforeThrowing() async throws {
        let recorder = CleanupRecorder()
        let submittedRPC = Task.detached(priority: .userInitiated) {
            try await Task.sleep(nanoseconds: 30_000_000)
            return "created-table-id"
        }
        let caller = Task {
            try await XMageAsyncRPCPolicy.awaitCompletion(
                of: submittedRPC,
                cleanupIfCancelled: { tableID in
                    await recorder.record(tableID)
                }
            )
        }

        caller.cancel()
        do {
            _ = try await caller.value
            XCTFail("cancelled table creation should report cancellation after cleanup")
        } catch is CancellationError {
            // Expected after the submitted create result has been compensated.
        }

        let cleanedUpValue = await recorder.cleanedUpValue
        XCTAssertEqual(cleanedUpValue, "created-table-id")
    }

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
