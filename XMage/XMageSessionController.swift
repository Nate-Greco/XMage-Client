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

/// Low-churn session state observed by navigation and toolbar views.
///
/// Callback delivery updates the event controller, not this object, so an
/// incoming callback does not invalidate the deck-builder just to refresh a
/// connection badge.
@MainActor
public final class XMageSessionStatus: ObservableObject {
    @Published public fileprivate(set) var isConnecting = false
    @Published public fileprivate(set) var isConnected = false
    @Published public fileprivate(set) var lastError: String?
    @Published public fileprivate(set) var lobbyOptions: XMageServerLobbyOptions?
}
 
/// App-facing asynchronous owner for one native XMage session.
///
/// All native socket polling runs on a detached task. Event state is published
/// on the main actor, separately from the low-churn connection status. The
/// controller does not retain credentials after connect; XMageNativeSession
/// copies the configuration into Rust during startup.
@MainActor
public final class XMageSessionController: ObservableObject {
    public let status: XMageSessionStatus

    // Preserve read-only convenience access for existing app integrations.
    public var isConnecting: Bool { status.isConnecting }
    public var isConnected: Bool { status.isConnected }
    public var lastError: String? { status.lastError }

    @Published public private(set) var latestEvent: XMageNativeEvent?
    @Published public private(set) var events: [XMageNativeEvent] = []
    @Published public private(set) var clientState = XMageSessionClientState()

    private let maximumRetainedEventCount = 250
    private let maximumRetainedEventBytes = 8 * 1024 * 1024
    private var retainedEventBytes = 0

    private var nativeSession: XMageNativeSession?
    private var playerSessionID: String?
    private var playerName: String?
    private var pollTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var streamContinuation: AsyncStream<XMageSessionStreamEvent>.Continuation?
    private var connectionGeneration: UInt64 = 0
    private var reconnectGeneration: UInt64 = 0
    private var disconnectedForSleep = false

    public init() {
        self.status = XMageSessionStatus()
    }

    private static func retainedCost(of event: XMageNativeEvent) -> Int {
        event.rawWireBytes.count
            + event.payloadJSON.utf8.count
            + event.methodName.utf8.count
            + event.eventKind.utf8.count
            + (event.objectID?.utf8.count ?? 0)
    }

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
        status.isConnecting = true
        status.lastError = nil
        latestEvent = nil
        events = []
        retainedEventBytes = 0
        clientState = XMageSessionClientState()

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
            playerSessionID = options.playerSessionID
            playerName = options.username
            status.lobbyOptions = try? await Task.detached(priority: .utility) {
                try session.lobbyOptions()
            }.value
            streamContinuation = stream.continuation
            status.isConnecting = false
            status.isConnected = true

            eventTask = Task { @MainActor [weak self] in
                for await event in stream.stream {
                    guard let self else { return }
                    switch event {
                    case .callback(let callback):
                        self.latestEvent = callback
                        self.clientState.consume(
                            XMageApplicationEvent(
                                messageID: callback.messageID,
                                methodName: callback.methodName,
                                eventKind: callback.eventKind,
                                objectID: callback.objectID,
                                payloadJSON: callback.payloadJSON
                            )
                        )
                        self.events.append(callback)
                        self.retainedEventBytes += Self.retainedCost(of: callback)
                        while self.events.count > self.maximumRetainedEventCount
                            || self.retainedEventBytes > self.maximumRetainedEventBytes {
                            guard !self.events.isEmpty else { break }
                            let removed = self.events.removeFirst()
                            self.retainedEventBytes -= Self.retainedCost(of: removed)
                        }
                    case .failure(let message):
                        self.status.lastError = message
                        self.status.isConnected = false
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
                status.isConnecting = false
                status.isConnected = false
                if !(error is CancellationError) {
                    status.lastError = error.localizedDescription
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
                status.isConnecting = false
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
                    status.isConnecting = false
                    status.isConnected = false
                    status.lastError = error.localizedDescription
                    throw error
                }
                status.isConnecting = true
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
        status.lastError = "XMage disconnected before system sleep. Reconnect after wake."
    }

    /// Surface that a fresh login is required after wake; no stale session is
    /// silently reused.
    public func handleSystemWake() {
        guard disconnectedForSleep else { return }
        disconnectedForSleep = false
        status.lastError = "Mac woke from sleep. Reconnect to resume XMage."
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
        playerSessionID = nil
        playerName = nil
        status.lobbyOptions = nil
        status.isConnecting = false
        status.isConnected = false
    }

    /// Read the current main-room table list without blocking callback delivery.
    public func listTables() async throws -> [XMageLobbyTable] {
        guard status.isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            return try await nativeSession.listTables()
        } catch {
            status.lastError = error.localizedDescription
            throw error
        }
    }

    /// Watch a table from the main-room browser. The room UUID is cached by
    /// the native table-list request and playerSessionID is scoped to this login.
    public func watchTable(tableID: String) async throws {
        guard status.isConnected,
              let nativeSession,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await nativeSession.watchTable(
                tableID: tableID,
                playerSessionID: playerSessionID
            )
        } catch {
            status.lastError = error.localizedDescription
            throw error
        }
    }

    /// Create a table and return its server-assigned UUID.
    public func createTable(
        tableName: String,
        gameType: String,
        deckType: String,
        password: String?
    ) async throws -> String {
        guard status.isConnected,
              let nativeSession,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            return try await nativeSession.createTable(
                tableName: tableName,
                gameType: gameType,
                deckType: deckType,
                password: password,
                playerSessionID: playerSessionID
            )
        } catch {
            status.lastError = error.localizedDescription
            throw error
        }
    }

    /// Join with the deck-builder's selected exact card printings.
    public func joinTable(
        tableID: String,
        deckName: String,
        cards: [XMageDeckCardEntry],
        sideboard: [XMageDeckCardEntry],
        password: String
    ) async throws {
        guard status.isConnected,
              let nativeSession,
              let playerSessionID,
              let playerName else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await nativeSession.joinTable(
                tableID: tableID,
                playerName: playerName,
                deckName: deckName,
                author: playerName,
                cards: cards,
                sideboard: sideboard,
                password: password,
                playerSessionID: playerSessionID
            )
        } catch {
            status.lastError = error.localizedDescription
            throw error
        }
    }

    /// Remove a just-created table if the owner's first human-seat join fails.
    public func removeTable(tableID: String) async throws {
        guard status.isConnected,
              let nativeSession,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("not connected; cannot roll back the newly created table")
        }
        do {
            try await nativeSession.removeTable(
                tableID: tableID,
                playerSessionID: playerSessionID
            )
        } catch {
            status.lastError = error.localizedDescription
            throw error
        }
    }

    /// Submit the integer value for a schema-validated GAME_GET_AMOUNT prompt.
    public func submitAmountPrompt(
        _ prompt: XMageGamePromptSnapshot,
        value: Int
    ) async throws {
        guard clientState.latestPrompt?.messageID == prompt.messageID,
              prompt.supportsAmountResponse,
              let gameID = prompt.gameID,
              let minimum = prompt.minimum,
              let maximum = prompt.maximum,
              value >= minimum,
              value <= maximum,
              let response = Int32(exactly: value),
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("amount response is invalid or the prompt is no longer active")
        }
        try await sendPlayerInteger(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: response
        )
        clientState.dismissPrompt(messageID: prompt.messageID)
    }

    /// Cancel a numeric prompt using XMage's stock Boolean-false response.
    public func cancelAmountPrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard clientState.latestPrompt?.messageID == prompt.messageID,
              prompt.supportsAmountResponse,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("amount prompt is no longer active")
        }
        try await sendPlayerBoolean(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: false
        )
        clientState.dismissPrompt(messageID: prompt.messageID)
    }

    public func sendPlayerBoolean(
        gameID: String,
        playerSessionID: String,
        value: Bool
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerBoolean(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        }
    }

    public func sendPlayerInteger(
        gameID: String,
        playerSessionID: String,
        value: Int32
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerInteger(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        }
    }

    public func sendPlayerString(
        gameID: String,
        playerSessionID: String,
        value: String
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerString(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        }
    }

    public func sendPlayerManaType(
        firstUUID: String,
        secondUUID: String,
        playerSessionID: String,
        manaType: XMageManaType
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerManaType(
                firstUUID: firstUUID,
                secondUUID: secondUUID,
                playerSessionID: playerSessionID,
                manaType: manaType
            )
        }
    }

    public func sendPlayerUUID(
        gameID: String,
        playerSessionID: String,
        valueUUID: String
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerUUID(
                gameID: gameID,
                playerSessionID: playerSessionID,
                valueUUID: valueUUID
            )
        }
    }

    private func sendPrompt(
        _ operation: (XMageNativeSession) async throws -> Void
    ) async throws {
        guard isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await operation(nativeSession)
        } catch {
            status.lastError = error.localizedDescription
            throw error
        }
    }

    deinit {
        pollTask?.cancel()
        eventTask?.cancel()
        streamContinuation?.finish()
    }
}
#endif    /// Submit the integer value for a schema-validated GAME_GET_AMOUNT prompt.
    public func submitAmountPrompt(
        _ prompt: XMageGamePromptSnapshot,
        value: Int
    ) async throws {
        guard clientState.latestPrompt?.messageID == prompt.messageID,
              prompt.supportsAmountResponse,
              let gameID = prompt.gameID,
              let minimum = prompt.minimum,
              let maximum = prompt.maximum,
              value >= minimum,
              value <= maximum,
              let response = Int32(exactly: value),
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("amount response is invalid or the prompt is no longer active")
        }
        try await sendPlayerInteger(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: response
        )
        clientState.dismissPrompt(messageID: prompt.messageID)
    }

    /// Answer the stock Yes/No GAME_ASK prompt with the corresponding Boolean.
    public func answerBooleanPrompt(
        _ prompt: XMageGamePromptSnapshot,
        value: Bool
    ) async throws {
        guard clientState.latestPrompt?.messageID == prompt.messageID,
              prompt.supportsBooleanResponse,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("yes/no prompt is no longer active")
        }
        try await sendPlayerBoolean(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: value
        )
        clientState.dismissPrompt(messageID: prompt.messageID)
    }

    /// Cancel a numeric prompt using XMage's stock Boolean-false response.
    public func cancelAmountPrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard clientState.latestPrompt?.messageID == prompt.messageID,
              prompt.supportsAmountResponse,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("amount prompt is no longer active")
        }
        try await sendPlayerBoolean(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: false
        )
        clientState.dismissPrompt(messageID: prompt.messageID)
    }

    public func sendPlayerBoolean(
        gameID: String,
        playerSessionID: String,
        value: Bool
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerBoolean(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        }
    }

    public func sendPlayerInteger(
        gameID: String,
        playerSessionID: String,
        value: Int32
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerInteger(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        }
    }

    public func sendPlayerString(
        gameID: String,
        playerSessionID: String,
        value: String
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerString(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        }
    }

    public func sendPlayerManaType(
        firstUUID: String,
        secondUUID: String,
        playerSessionID: String,
        manaType: XMageManaType
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerManaType(
                firstUUID: firstUUID,
                secondUUID: secondUUID,
                playerSessionID: playerSessionID,
                manaType: manaType
            )
        }
    }

    public func sendPlayerUUID(
        gameID: String,
        playerSessionID: String,
        valueUUID: String
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerUUID(
                gameID: gameID,
                playerSessionID: playerSessionID,
                valueUUID: valueUUID
            )
        }
    }

    private func sendPrompt(
        _ operation: (XMageNativeSession) async throws -> Void
    ) async throws {
        guard isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        do {
            try await operation(nativeSession)
        } catch {
            status.lastError = error.localizedDescription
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
