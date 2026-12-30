#if os(macOS)
import Combine
import Foundation

public enum XMageSessionStreamEvent: Sendable {
    case callback(XMageNativeEvent)
    case failure(String)
}

/// Bounded policy for re-establishing a fresh XMage session after a transient
/// startup or transport failure. Credentials are obtained by the caller per
/// attempt and are never retained by the controller.
public struct XMageReconnectPolicy: Sendable {
    public let maxAttempts: Int
    public let initialDelayMilliseconds: UInt64
    public let maximumDelayMilliseconds: UInt64

    public init(
        maxAttempts: Int = 3,
        initialDelayMilliseconds: UInt64 = 500,
        maximumDelayMilliseconds: UInt64 = 8_000
    ) {
        self.maxAttempts = min(max(maxAttempts, 1), 6)
        self.initialDelayMilliseconds = min(initialDelayMilliseconds, 30_000)
        self.maximumDelayMilliseconds = min(
            max(maximumDelayMilliseconds, initialDelayMilliseconds),
            60_000
        )
    }
}

/// App-facing asynchronous owner for one native XMage session.
///
/// All native socket polling runs on a detached task. UI state is published on
/// the main actor. The controller does not retain credentials after connect;
/// XMageNativeSession copies the configuration into Rust during startup.
@MainActor
public final class XMageSessionController: ObservableObject {
    @Published public private(set) var isConnecting = false
    @Published public private(set) var isConnected = false
    @Published public private(set) var latestEvent: XMageNativeEvent?
    @Published public private(set) var events: [XMageNativeEvent] = []
    @Published public private(set) var lastError: String?

    private var nativeSession: XMageNativeSession?
    private var pollTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var streamContinuation: AsyncStream<XMageSessionStreamEvent>.Continuation?
    private var connectionGeneration: UInt64 = 0
    private var reconnectGeneration: UInt64 = 0
    private var disconnectedForSleep = false

    public init() {}

    /// Starts callback-first user login and the Rust session runtime.
    /// This method suspends while networking starts; call it from a Task, not
    /// synchronously in a SwiftUI view body.
    public func connect(options: XMageNativeConnectionOptions) async throws {
        reconnectGeneration &+= 1
        try await connectInternal(options: options)
    }

    private func connectInternal(options: XMageNativeConnectionOptions) async throws {
        // Invalidate any older connect attempt before the first suspension.
        // A second connect therefore wins even when both are waiting for the
        // previous session's poll task to shut down.
        connectionGeneration &+= 1
        let generation = connectionGeneration
        await stopCurrentSession()
        guard generation == connectionGeneration, !Task.isCancelled else {
            throw CancellationError()
        }

        disconnectedForSleep = false
        isConnecting = true
        lastError = nil
        latestEvent = nil
        events = []

        do {
            let session = try await Task.detached(priority: .userInitiated) {
                try XMageNativeSession(options: options)
            }.value

            // Native startup is synchronous and cannot be interrupted while
            // Rust is connecting/authenticating. If logout, sleep, or a newer
            // connect happened meanwhile, close this late session immediately.
            guard generation == connectionGeneration, !Task.isCancelled else {
                try? session.shutdown()
                throw CancellationError()
            }

            let stream = AsyncStream<XMageSessionStreamEvent>.makeStream(
                bufferingPolicy: .bufferingNewest(256)
            )
            nativeSession = session
            streamContinuation = stream.continuation
            isConnecting = false
            isConnected = true

            eventTask = Task { @MainActor [weak self] in
                for await event in stream.stream {
                    guard let self else { return }
                    switch event {
                    case .callback(let callback):
                        self.latestEvent = callback
                        self.events.append(callback)
                        if self.events.count > 250 {
                            self.events.removeFirst(self.events.count - 250)
                        }
                    case .failure(let message):
                        self.lastError = message
                        self.isConnected = false
                    }
                }
            }

            pollTask = Task.detached(priority: .userInitiated) {
                defer { stream.continuation.finish() }
                do {
                    while !Task.isCancelled {
                        if let event = try session.nextEvent() {
                            stream.continuation.yield(.callback(event))
                        } else {
                            // poll() is nonblocking when no network data is
                            // ready. A short sleep prevents a busy-spin while
                            // preserving responsive callback delivery.
                            do {
                                try await Task.sleep(nanoseconds: 10_000_000)
                            } catch is CancellationError {
                                break
                            }
                        }
                    }
                } catch {
                    if !Task.isCancelled {
                        stream.continuation.yield(.failure(error.localizedDescription))
                    }
                }

                try? session.shutdown()
            }
        } catch {
            if generation == connectionGeneration {
                isConnecting = false
                isConnected = false
                if !(error is CancellationError) {
                    lastError = error.localizedDescription
                }
            }
            throw error
        }
    }

    /// Retry session startup with bounded exponential backoff.
    ///
    /// The options provider is invoked on every attempt so an app can fetch
    /// fresh credentials or rotated session metadata. The caller classifies
    /// transient errors; authentication and protocol failures should return
    /// false. A normal disconnect, a newer connect, or task cancellation
    /// invalidates the retry loop.
    public func connectWithRetry(
        policy: XMageReconnectPolicy = XMageReconnectPolicy(),
        optionsProvider: @escaping @MainActor () async throws -> XMageNativeConnectionOptions,
        shouldRetry: @escaping @MainActor (Error) -> Bool
    ) async throws {
        reconnectGeneration &+= 1
        let generation = reconnectGeneration
        var delay = policy.initialDelayMilliseconds
        var lastStartupError: Error?
        defer {
            if generation == reconnectGeneration {
                isConnecting = false
            }
        }

        for attempt in 1...policy.maxAttempts {
            try Task.checkCancellation()
            guard generation == reconnectGeneration else {
                throw CancellationError()
            }

            do {
                let options = try await optionsProvider()
                try Task.checkCancellation()
                guard generation == reconnectGeneration else {
                    throw CancellationError()
                }
                try await connectInternal(options: options)
                return
            } catch {
                if error is CancellationError {
                    throw error
                }
                lastStartupError = error
                guard attempt < policy.maxAttempts, shouldRetry(error) else {
                    isConnecting = false
                    isConnected = false
                    lastError = error.localizedDescription
                    throw error
                }
                isConnecting = true
            }

            try await Task.sleep(nanoseconds: delay * 1_000_000)
            guard generation == reconnectGeneration else {
                throw CancellationError()
            }
            delay = min(delay > policy.maximumDelayMilliseconds / 2
                ? policy.maximumDelayMilliseconds
                : delay * 2, policy.maximumDelayMilliseconds)
        }

        throw lastStartupError ?? XMageNativeSessionError.start("connection attempts exhausted")
    }

    /// Stops polling and asks Rust to remove the listener, close callback
    /// sockets, release the callback lease and close the primary RPC socket.
    public func disconnect() async {
        // Invalidate both a connect still waiting for native startup and any
        // retry loop waiting for fresh options or a backoff delay.
        connectionGeneration &+= 1
        reconnectGeneration &+= 1
        await stopCurrentSession()
    }

    /// Close the session before macOS enters system sleep. The current Rust
    /// runtime is deliberately not resumed with stale callback sockets.
    public func handleSystemSleep() async {
        guard isConnecting || isConnected else { return }
        disconnectedForSleep = true
        await disconnect()
        lastError = "XMage disconnected before system sleep. Reconnect after wake."
    }

    /// Surface that a fresh login is required after wake; no stale session is
    /// silently reused.
    public func handleSystemWake() {
        guard disconnectedForSleep else { return }
        disconnectedForSleep = false
        lastError = "Mac woke from sleep. Reconnect to resume XMage."
    }

    private func stopCurrentSession() async {
        pollTask?.cancel()
        if let pollTask {
            await pollTask.value
        }
        pollTask = nil
        eventTask?.cancel()
        eventTask = nil
        streamContinuation?.finish()
        streamContinuation = nil
        nativeSession = nil
        isConnecting = false
        isConnected = false
    }

    /// Send a typed Boolean prompt response through the serialized Rust RPC worker.
    public func sendPlayerBoolean(
        gameID: String,
        playerSessionID: String,
        value: Bool
    ) async throws {
        guard isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await nativeSession.sendPlayerBoolean(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    /// Send a typed Integer prompt response through the serialized Rust RPC worker.
    public func sendPlayerInteger(
        gameID: String,
        playerSessionID: String,
        value: Int32
    ) async throws {
        guard isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await nativeSession.sendPlayerInteger(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    /// Send a typed String prompt response through the serialized Rust RPC worker.
    public func sendPlayerString(
        gameID: String,
        playerSessionID: String,
        value: String
    ) async throws {
        guard isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await nativeSession.sendPlayerString(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    /// Send a schema-pinned ManaType choice through the serialized Rust RPC worker.
    public func sendPlayerManaType(
        firstUUID: String,
        secondUUID: String,
        playerSessionID: String,
        manaType: XMageManaType
    ) async throws {
        guard isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await nativeSession.sendPlayerManaType(
                firstUUID: firstUUID,
                secondUUID: secondUUID,
                playerSessionID: playerSessionID,
                manaType: manaType
            )
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    /// Send a typed UUID prompt response through the serialized Rust RPC worker.
    public func sendPlayerUUID(
        gameID: String,
        playerSessionID: String,
        valueUUID: String
    ) async throws {
        guard isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await nativeSession.sendPlayerUUID(
                gameID: gameID,
                playerSessionID: playerSessionID,
                valueUUID: valueUUID
            )
        } catch {
            lastError = error.localizedDescription
            throw error
        }
    }

    deinit {
        pollTask?.cancel()
        eventTask?.cancel()
        streamContinuation?.finish()
    }
}
#endif
