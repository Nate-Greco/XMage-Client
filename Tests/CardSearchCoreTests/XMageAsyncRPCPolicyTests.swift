import XCTest
@testable import CardSearchCore

final class XMageAsyncRPCPolicyTests: XCTestCase {
    private actor CleanupRecorder {
        private(set) var cleanedUpValue: String?

        func record(_ value: String) {
            cleanedUpValue = value
        }
    }

    func testShutdownGateWaitsForInFlightSubmittedOperations() {
        let gate = XMageSessionOperationGate()
        XCTAssertTrue(gate.enter())

        let shutdownStarted = DispatchSemaphore(value: 0)
        let shutdownFinished = DispatchSemaphore(value: 0)
        let shutdownThread = Thread {
            shutdownStarted.signal()
            gate.closeAndWait()
            shutdownFinished.signal()
        }
        shutdownThread.start()
        shutdownStarted.wait()

        XCTAssertEqual(
            shutdownFinished.wait(timeout: .now() + 0.05),
            .timedOut,
            "shutdown must not consume the session while a submitted RPC is still being polled"
        )

        gate.leave()
        XCTAssertEqual(shutdownFinished.wait(timeout: .now() + 1), .success)
        XCTAssertFalse(gate.enter(), "new operations must be rejected after shutdown starts")
    }

    func testCallbackStreamOverflowIsDetectedInsteadOfSilentlyAccepted() {
        let stream = AsyncStream<Int>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )

        XCTAssertTrue(XMageAsyncRPCPolicy.isLosslessStreamYield(
            stream.continuation.yield(1)
        ))
        let overflow = stream.continuation.yield(2)
        XCTAssertFalse(XMageAsyncRPCPolicy.isLosslessStreamYield(overflow))
        if case .dropped(let dropped) = overflow {
            XCTAssertEqual(dropped, 1)
        } else {
            XCTFail("expected the bounded stream to report the dropped callback")
        }

        stream.continuation.finish()
        XCTAssertFalse(XMageAsyncRPCPolicy.isLosslessStreamYield(
            stream.continuation.yield(3)
        ))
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
