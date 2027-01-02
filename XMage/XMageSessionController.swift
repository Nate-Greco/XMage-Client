#if os(macOS)
import Combine
import Foundation

public enum XMageSessionStreamEvent: Sendable {
    case callback(XMageNativeEvent)
    case reconnectRequired(String)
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

private struct XMageReconnectConfiguration {
    let policy: XMageReconnectPolicy
    let optionsProvider: @MainActor () async throws -> XMageNativeConnectionOptions
    let shouldRetry: @MainActor (Error) -> Bool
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
/// controller retains the caller's options provider for recovery, not the
/// returned options or password as controller state.
private struct XMageControllerSessionOperation {
    let cancel: @MainActor () -> Void
    let wait: @MainActor () async -> Void
}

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

    private var nativeSession: (any XMageSessionDriving)?
    private var playerSessionID: String?
    private var requestedGameJoins = Set<String>()
    private var requestedGameWatches = Set<String>()
    private var pendingRestoreSessionID: String?
    private var playerName: String?
    private var pollTask: Task<Void, Never>?
    private var eventTask: Task<Void, Never>?
    private var automaticReconnectTask: Task<Void, Never>?
    private var automaticReconnectTaskID: UUID?
    private var inFlightSessionOperations: [UUID: XMageControllerSessionOperation] = [:]
    private var streamContinuation: AsyncStream<XMageSessionStreamEvent>.Continuation?
    private var connectionGeneration: UInt64 = 0
    private var reconnectGeneration: UInt64 = 0
    private var reconnectConfiguration: XMageReconnectConfiguration?
    private var disconnectedForSleep = false
    private let sessionFactory: XMageSessionFactory

    public init(sessionFactory: @escaping XMageSessionFactory) {
        self.status = XMageSessionStatus()
        self.sessionFactory = sessionFactory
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
        cancelAutomaticReconnect()
        reconnectGeneration &+= 1
        reconnectConfiguration = nil
        let restoringSessionID = pendingRestoreSessionID
        let nextOptions = restoringSessionID.map {
            Self.replacementOptions(options, restoringSessionID: $0)
        } ?? options
        try await connectInternal(
            options: nextOptions,
            preservingClientState: restoringSessionID != nil
        )
    }

    private func connectInternal(
        options: XMageNativeConnectionOptions,
        preservingClientState: Bool = false
    ) async throws {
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
        if preservingClientState {
            clientState.prepareForRestoredSession()
        } else {
            clientState = XMageSessionClientState()
        }

        do {
            let factory = sessionFactory
            let session = try await Task.detached(priority: .userInitiated) {
                try factory(options)
            }.value

            // Native startup is synchronous and cannot be interrupted while
            // Rust is connecting/authenticating. If logout, sleep, or a newer
            // connect happened meanwhile, close this late session immediately.
            guard generation == connectionGeneration, !Task.isCancelled else {
                try? await session.shutdownAsync()
                throw CancellationError()
            }

            // Lobby options are read asynchronously before publishing the
            // session as controller-owned. Logout or a newer connect can win
            // during this await; in that case close this late native session
            // instead of resurrecting it after stopCurrentSession() returned.
            let lobbyOptions = try? await Task.detached(priority: .utility) {
                try session.lobbyOptions()
            }.value
            guard generation == connectionGeneration, !Task.isCancelled else {
                try? await session.shutdownAsync()
                throw CancellationError()
            }

            let stream = AsyncStream<XMageSessionStreamEvent>.makeStream(
                // Keep the handoff bounded. If the main-actor consumer falls
                // behind far enough to lose a callback, fail the session rather
                // than silently continue with a potentially stale game state.
                bufferingPolicy: .bufferingNewest(16)
            )
            nativeSession = session
            playerSessionID = options.playerSessionID
            pendingRestoreSessionID = nil
            playerName = options.username
            status.lobbyOptions = lobbyOptions
            streamContinuation = stream.continuation
            if preservingClientState {
                // The replacement is authenticated. Release the previous
                // recovery task before its new event consumer can observe a
                // second transport loss and schedule another restoration.
                automaticReconnectTask = nil
                automaticReconnectTaskID = nil
            }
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
                            ),
                            sessionGeneration: generation
                        )
                        if callback.eventKind == "table.start_game",
                           let gameID = callback.objectID,
                           self.requestedGameJoins.insert(gameID).inserted,
                           let nativeSession = self.nativeSession,
                           let playerSessionID = self.playerSessionID {
                            do {
                                try await self.performSessionOperation(generation: generation) {
                                    try await nativeSession.joinGame(
                                        gameID: gameID,
                                        playerSessionID: playerSessionID
                                    )
                                }
                            } catch {
                                self.requestedGameJoins.remove(gameID)
                                if generation == self.connectionGeneration, self.status.isConnected {
                                    self.status.lastError = "Could not join started game: \(error.localizedDescription)"
                                }
                            }
                        }
                        if callback.eventKind == "table.watch_game",
                           let gameID = callback.objectID,
                           self.requestedGameWatches.insert(gameID).inserted,
                           let nativeSession = self.nativeSession,
                           let playerSessionID = self.playerSessionID {
                            do {
                                try await self.performSessionOperation(generation: generation) {
                                    try await nativeSession.watchGame(
                                        gameID: gameID,
                                        playerSessionID: playerSessionID
                                    )
                                }
                            } catch {
                                self.requestedGameWatches.remove(gameID)
                                if generation == self.connectionGeneration, self.status.isConnected {
                                    self.status.lastError = "Could not start watching game: \(error.localizedDescription)"
                                }
                            }
                        }
                        self.events.append(callback)
                        self.retainedEventBytes += Self.retainedCost(of: callback)
                        while self.events.count > self.maximumRetainedEventCount
                            || self.retainedEventBytes > self.maximumRetainedEventBytes {
                            guard !self.events.isEmpty else { break }
                            let removed = self.events.removeFirst()
                            self.retainedEventBytes -= Self.retainedCost(of: removed)
                        }
                    case .reconnectRequired(let message):
                        self.status.lastError = message
                        self.status.isConnected = false
                        if let playerSessionID = self.playerSessionID {
                            self.pendingRestoreSessionID = playerSessionID
                        }
                        guard self.reconnectConfiguration != nil,
                              self.pendingRestoreSessionID != nil else {
                            self.status.isConnecting = false
                            continue
                        }
                        self.status.isConnecting = true
                        guard self.automaticReconnectTask == nil else {
                            continue
                        }
                        let generation = self.reconnectGeneration
                        let taskID = UUID()
                        self.automaticReconnectTaskID = taskID
                        self.automaticReconnectTask = Task { @MainActor [weak self] in
                            guard let self else { return }
                            await self.reconnectAfterTransportFailure(
                                generation: generation
                            )
                            guard self.automaticReconnectTaskID == taskID else {
                                return
                            }
                            self.automaticReconnectTaskID = nil
                            self.automaticReconnectTask = nil
                        }
                    case .failure(let message):
                        self.status.lastError = message
                        self.status.isConnected = false
                    }
                }

                // Let recovery finish first: connectInternal() owns teardown
                // when it starts, while a failed options provider leaves the
                // old disconnected session for this finalizer to close.
                guard let self,
                      generation == self.connectionGeneration else {
                    return
                }
                let reconnectTask = self.automaticReconnectTask
                Task { @MainActor [weak self] in
                    if let reconnectTask {
                        await reconnectTask.value
                    }
                    guard let self,
                          generation == self.connectionGeneration,
                          self.nativeSession != nil else {
                        return
                    }
                    await self.stopCurrentSession()
                }
            }

            pollTask = Task.detached(priority: .userInitiated) {
                // Native teardown can wait for the default-QoS RPC worker,
                // so finish event delivery first, then suspend during cleanup.
                do {
                    while !Task.isCancelled {
                        if let event = try session.nextEvent() {
                            let yieldResult = stream.continuation.yield(.callback(event))
                            guard XMageAsyncRPCPolicy.isLosslessStreamYield(yieldResult) else {
                                if case .dropped = yieldResult {
                                    _ = stream.continuation.yield(.failure(
                                        "The XMage event consumer fell behind and callbacks were dropped. The session was closed to avoid continuing with incomplete game state."
                                    ))
                                }
                                break
                            }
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
                        let event: XMageSessionStreamEvent =
                            (try? session.lifecycle()) == .reconnectRequired
                            ? .reconnectRequired(error.localizedDescription)
                            : .failure(error.localizedDescription)
                        stream.continuation.yield(event)
                    }
                }
                stream.continuation.finish()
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

    /// Connect with bounded startup retry and enable recovery after a
    /// runtime enters ReconnectRequired.
    ///
    /// The options provider is invoked for every attempt. The retry predicate
    /// applies only to startup failures; poll failures trigger automatic
    /// restoration only when Rust reports ReconnectRequired.
    public func connectWithRetry(
        policy: XMageReconnectPolicy = XMageReconnectPolicy(),
        optionsProvider: @escaping @MainActor () async throws -> XMageNativeConnectionOptions,
        shouldRetry: @escaping @MainActor (Error) -> Bool
    ) async throws {
        cancelAutomaticReconnect()
        let configuration = XMageReconnectConfiguration(
            policy: policy,
            optionsProvider: optionsProvider,
            shouldRetry: shouldRetry
        )
        reconnectConfiguration = configuration
        let restoringSessionID = pendingRestoreSessionID
        try await performConnectWithRetry(
            configuration,
            restoringSessionID: restoringSessionID,
            preservingClientState: restoringSessionID != nil
        )
    }

    private func performConnectWithRetry(
        _ configuration: XMageReconnectConfiguration,
        restoringSessionID: String?,
        preservingClientState: Bool
    ) async throws {
        reconnectGeneration &+= 1
        let generation = reconnectGeneration
        status.isConnecting = true
        var delay = configuration.policy.initialDelayMilliseconds
        var lastStartupError: Error?
        defer {
            if generation == reconnectGeneration {
                status.isConnecting = false
            }
        }

        for attempt in 1...configuration.policy.maxAttempts {
            try Task.checkCancellation()
            guard generation == reconnectGeneration else {
                throw CancellationError()
            }

            do {
                var options = try await configuration.optionsProvider()
                if let restoringSessionID {
                    options = Self.replacementOptions(
                        options,
                        restoringSessionID: restoringSessionID
                    )
                }
                try Task.checkCancellation()
                guard generation == reconnectGeneration else {
                    throw CancellationError()
                }
                try await connectInternal(
                    options: options,
                    preservingClientState: preservingClientState
                )
                return
            } catch {
                if error is CancellationError {
                    throw error
                }
                lastStartupError = error
                guard attempt < configuration.policy.maxAttempts,
                      configuration.shouldRetry(error) else {
                    status.isConnecting = false
                    // An options-provider failure happens before connectInternal
                    // replaces the current session. Preserve any existing live
                    // connection; native startup failures update this state
                    // themselves in connectInternal's catch path.
                    status.lastError = error.localizedDescription
                    throw error
                }
                status.isConnecting = true
            }

            try await Task.sleep(nanoseconds: delay * 1_000_000)
            guard generation == reconnectGeneration else {
                throw CancellationError()
            }
            delay = min(delay > configuration.policy.maximumDelayMilliseconds / 2
                ? configuration.policy.maximumDelayMilliseconds
                : delay * 2, configuration.policy.maximumDelayMilliseconds)
        }

        throw lastStartupError ?? XMageNativeSessionError.start("connection attempts exhausted")
    }

    private func reconnectAfterTransportFailure(generation: UInt64) async {
        guard !Task.isCancelled,
              generation == reconnectGeneration,
              !disconnectedForSleep,
              let configuration = reconnectConfiguration,
              let restoringSessionID = pendingRestoreSessionID else {
            return
        }

        status.isConnecting = true
        do {
            try await performConnectWithRetry(
                configuration,
                restoringSessionID: restoringSessionID,
                preservingClientState: true
            )
        } catch {
            if !(error is CancellationError),
               !disconnectedForSleep {
                status.lastError = error.localizedDescription
                status.isConnected = false
            }
        }
    }

    private static func replacementOptions(
        _ supplied: XMageNativeConnectionOptions,
        restoringSessionID: String
    ) -> XMageNativeConnectionOptions {
        var options = supplied
        var used = Set([restoringSessionID])
        func freshID() -> String {
            while true {
                let value = UUID().uuidString
                if used.insert(value).inserted { return value }
            }
        }
        options.transportSessionID = freshID()
        options.playerSessionID = freshID()
        options.restoreSessionID = restoringSessionID
        options.leaseSessionID = freshID()
        options.leasePingerID = freshID()
        options.listenerID = freshID()
        return options
    }

    /// Stops polling and asks Rust to remove the listener, close callback
    /// sockets, release the callback lease and close the primary RPC socket.
    public func disconnect(keepingGamesActive: Bool = false) async {
        // Invalidate both a connect still waiting for native startup and any
        // retry loop waiting for fresh options or a backoff delay.
        cancelAutomaticReconnect()
        connectionGeneration &+= 1
        reconnectGeneration &+= 1
        if !keepingGamesActive {
            reconnectConfiguration = nil
            pendingRestoreSessionID = nil
        }
        await stopCurrentSession(keepingGamesActive: keepingGamesActive)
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

    private func cancelAutomaticReconnect() {
        automaticReconnectTask?.cancel()
        automaticReconnectTask = nil
        automaticReconnectTaskID = nil
    }

    private func stopCurrentSession(keepingGamesActive: Bool = false) async {
        let generation = connectionGeneration
        status.isConnected = false

        // Claim teardown ownership before the first suspension. A concurrent
        // disconnect/reconnect must not shut down the same native session twice.
        let session = nativeSession
        nativeSession = nil
        let pollTask = self.pollTask
        self.pollTask = nil
        let eventTask = self.eventTask
        self.eventTask = nil
        let streamContinuation = self.streamContinuation
        self.streamContinuation = nil

        let operations = Array(inFlightSessionOperations.values)
        operations.forEach { $0.cancel() }
        for operation in operations {
            await operation.wait()
        }

        pollTask?.cancel()
        if let pollTask {
            await pollTask.value
        }
        streamContinuation?.finish()
        eventTask?.cancel()
        if let eventTask {
            await eventTask.value
        }
        if let session {
            try? await session.shutdownAsync(keepingGamesActive: keepingGamesActive)
        }
        guard generation == connectionGeneration else { return }
        playerSessionID = nil
        requestedGameJoins.removeAll(keepingCapacity: true)
        requestedGameWatches.removeAll(keepingCapacity: true)
        playerName = nil
        status.lobbyOptions = nil
        status.isConnecting = false
        status.isConnected = false
    }

    /// Run work against one connection generation. Session replacement cancels
    /// the task and drains it before shutdown, so create-table cancellation can
    /// complete its compensating cleanup before the native handle is consumed.
    private func performSessionOperation<Value: Sendable>(
        generation: UInt64,
        operation: @escaping @MainActor @Sendable () async throws -> Value
    ) async throws -> Value {
        guard generation == connectionGeneration, status.isConnected else {
            throw CancellationError()
        }
        try Task.checkCancellation()

        let operationID = UUID()
        let task = Task { @MainActor in
            try await operation()
        }
        inFlightSessionOperations[operationID] = XMageControllerSessionOperation(
            cancel: { task.cancel() },
            wait: { _ = try? await task.value }
        )
        defer { inFlightSessionOperations[operationID] = nil }

        let value = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        guard generation == connectionGeneration, status.isConnected else {
            throw CancellationError()
        }
        return value
    }

    /// Read the current main-room table list without blocking callback delivery.
    public func listTables() async throws -> [XMageLobbyTable] {
        guard status.isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        let generation = connectionGeneration
        do {
            return try await performSessionOperation(generation: generation) {
                try await nativeSession.listTables()
            }
        } catch {
            if generation == connectionGeneration, status.isConnected {
                status.lastError = error.localizedDescription
            }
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
        clientState.beginWatchingGame()
        let generation = connectionGeneration
        do {
            try await performSessionOperation(generation: generation) {
                try await nativeSession.watchTable(
                    tableID: tableID,
                    playerSessionID: playerSessionID
                )
            }
        } catch {
            if generation == connectionGeneration, status.isConnected {
                status.lastError = error.localizedDescription
            }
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
        let generation = connectionGeneration
        do {
            return try await performSessionOperation(generation: generation) {
                try await nativeSession.createTable(
                    tableName: tableName,
                    gameType: gameType,
                    deckType: deckType,
                    password: password,
                    playerSessionID: playerSessionID
                )
            }
        } catch {
            if generation == connectionGeneration, status.isConnected {
                status.lastError = error.localizedDescription
            }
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
        let generation = connectionGeneration
        do {
            try await performSessionOperation(generation: generation) {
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
            }
        } catch {
            if generation == connectionGeneration, status.isConnected {
                status.lastError = error.localizedDescription
            }
            throw error
        }
    }

    /// Remove a just-created table if the owner's first human-seat join was
    /// explicitly rejected by the server.
    public func removeTable(tableID: String) async throws {
        guard status.isConnected,
              let nativeSession,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("not connected; cannot roll back the newly created table")
        }
        let generation = connectionGeneration
        do {
            try await performSessionOperation(generation: generation) {
                try await nativeSession.removeTable(
                    tableID: tableID,
                    playerSessionID: playerSessionID
                )
            }
        } catch {
            if generation == connectionGeneration, status.isConnected {
                status.lastError = error.localizedDescription
            }
            throw error
        }
    }

    /// Submit the integer value for a schema-validated GAME_GET_AMOUNT prompt.
    public func submitAmountPrompt(
        _ prompt: XMageGamePromptSnapshot,
        value: Int
    ) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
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
        clientState.dismissPrompt(prompt)
    }

    /// Submit the values for a GAME_GET_MULTI_AMOUNT prompt.
    ///
    /// XMage's stock client sends one space-separated integer per prompt entry
    /// through sendPlayerString; the bounds on each entry and the total are
    /// validated before any request is sent.
    public func submitMultiAmountPrompt(
        _ prompt: XMageGamePromptSnapshot,
        values: [Int]
    ) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsMultiAmountResponse,
              values.count == prompt.multiAmountMessages.count,
              let gameID = prompt.gameID,
              let minimum = prompt.minimum,
              let maximum = prompt.maximum,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("multi-amount response is invalid or the prompt is no longer active")
        }

        var total: Int64 = 0
        for (value, item) in zip(values, prompt.multiAmountMessages) {
            guard value >= item.minimum,
                  value <= item.maximum,
                  Int32(exactly: value) != nil else {
                throw XMageNativeSessionError.rpc("one or more multi-amount values are outside the server-provided bounds")
            }
            let (nextTotal, overflow) = total.addingReportingOverflow(Int64(value))
            guard !overflow else {
                throw XMageNativeSessionError.rpc("multi-amount total exceeds the supported range")
            }
            total = nextTotal
        }
        guard total >= Int64(minimum), total <= Int64(maximum) else {
            throw XMageNativeSessionError.rpc("multi-amount total is outside the server-provided bounds")
        }

        let response = values.map(String.init).joined(separator: " ")
        try await sendPlayerString(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: response
        )
        clientState.dismissPrompt(prompt)
    }

    /// Cancel GAME_GET_MULTI_AMOUNT only when the stock options map allows it.
    public func cancelMultiAmountPrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsMultiAmountResponse,
              prompt.canCancel == true,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("multi-amount prompt does not allow cancellation or is no longer active")
        }
        try await sendPlayerBoolean(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: false
        )
        clientState.dismissPrompt(prompt)
    }

    /// Answer the stock Yes/No GAME_ASK prompt with the corresponding Boolean.
    public func answerBooleanPrompt(
        _ prompt: XMageGamePromptSnapshot,
        value: Bool
    ) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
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
        clientState.dismissPrompt(prompt)
    }

    /// Select only a UUID advertised by the current GAME_TARGET callback.
    /// XMage treats repeated selections as toggles, so the server sends the next
    /// prompt after each UUID response.
    public func chooseTargetPrompt(
        _ prompt: XMageGamePromptSnapshot,
        targetID: String
    ) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsTargetResponse,
              prompt.targetOptionsComplete,
              let target = prompt.targetOptions.first(where: {
                  $0.id.caseInsensitiveCompare(targetID) == .orderedSame
              }),
              UUID(uuidString: target.id) != nil,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("target is not advertised by the active prompt or the prompt is stale")
        }
        try await sendPlayerUUID(
            gameID: gameID,
            playerSessionID: playerSessionID,
            valueUUID: target.id
        )
        clientState.dismissPrompt(prompt)
    }

    /// Finish an optional GAME_TARGET prompt using XMage's Boolean-false response.
    public func finishTargetSelectionPrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsTargetResponse,
              prompt.targetCanFinishSelection,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("target selection cannot finish yet or the prompt is stale")
        }
        try await sendPlayerBoolean(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: false
        )
        clientState.dismissPrompt(prompt)
    }

    /// Select a UUID explicitly advertised by GAME_SELECT's possibleAttackers or possibleBlockers.
    public func chooseSelectionPrompt(
        _ prompt: XMageGamePromptSnapshot,
        optionID: String
    ) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsSelectionResponse,
              prompt.selectionOptionsComplete,
              let option = prompt.selectionOptions.first(where: {
                  $0.id.caseInsensitiveCompare(optionID) == .orderedSame
              }),
              UUID(uuidString: option.id) != nil,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("selection is not advertised by the active prompt or the prompt is stale")
        }
        try await sendPlayerUUID(
            gameID: gameID,
            playerSessionID: playerSessionID,
            valueUUID: option.id
        )
        clientState.dismissPrompt(prompt)
    }

    /// Complete stock attacker/blocker selection with the OK Boolean response.
    public func finishSelectionPrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsSelectionResponse,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("selection prompt is unsupported or no longer active")
        }
        try await sendPlayerBoolean(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: true
        )
        clientState.dismissPrompt(prompt)
    }

    /// Invoke the stock "All attack" action only when the server advertises it.
    public func useSpecialSelectionPrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsSelectionResponse,
              prompt.selectionKind == .attackers,
              prompt.selectionSpecialLabel == "All attack",
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("the advertised special selection action is unavailable")
        }
        try await sendPlayerStringResponse(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: "special"
        )
        clientState.dismissPrompt(prompt)
    }

    /// Submit one of the UUID-keyed choices advertised by GAME_CHOOSE_ABILITY.
    public func chooseAbilityPrompt(
        _ prompt: XMageGamePromptSnapshot,
        choiceID: String
    ) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsAbilityResponse,
              let gameID = prompt.gameID,
              let playerSessionID,
              prompt.abilityChoices.contains(where: { $0.id == choiceID }),
              UUID(uuidString: choiceID) != nil else {
            throw XMageNativeSessionError.rpc("ability choice is invalid or the prompt is no longer active")
        }
        try await sendPlayerUUID(
            gameID: gameID,
            playerSessionID: playerSessionID,
            valueUUID: choiceID
        )
        clientState.dismissPrompt(prompt)
    }

    /// Submit a simple choice value or key, prefixing it only for special mode.
    public func chooseChoicePrompt(
        _ prompt: XMageGamePromptSnapshot,
        optionID: String,
        special: Bool
    ) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsChoiceResponse,
              let gameID = prompt.gameID,
              let playerSessionID,
              let choice = prompt.choice,
              let option = choice.options.first(where: { $0.id == optionID }),
              !special || choice.specialEnabled else {
            throw XMageNativeSessionError.rpc("choice selection is invalid or the prompt is no longer active")
        }
        let response = (special ? "#" : "") + option.responseValue
        try await sendPlayerStringResponse(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: response
        )
        clientState.dismissPrompt(prompt)
    }

    /// Cancel an optional Choice using Java null (not an empty string).
    public func cancelChoicePrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsChoiceResponse,
              prompt.choice?.canCancel == true,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("this choice is required or is no longer active")
        }
        try await sendPlayerStringResponse(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: nil
        )
        clientState.dismissPrompt(prompt)
    }

    /// Submit the stock null response for a special Choice that may be empty.
    public func submitEmptySpecialChoicePrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsChoiceResponse,
              prompt.choice?.specialEnabled == true,
              prompt.choice?.specialCanBeEmpty == true,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("this special choice cannot be empty or is no longer active")
        }
        try await sendPlayerStringResponse(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: nil
        )
        clientState.dismissPrompt(prompt)
    }

    /// Choose pile 1 (true) or pile 2 (false) for GAME_CHOOSE_PILE.
    /// XMage's stock PickPileDialog has exactly these two actions and no cancel.
    public func choosePilePrompt(
        _ prompt: XMageGamePromptSnapshot,
        pile1: Bool
    ) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsPileResponse,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("pile choice is invalid or the prompt is no longer active")
        }
        try await sendPlayerBoolean(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: pile1
        )
        clientState.dismissPrompt(prompt)
    }

    /// Cancel the stock ability picker using its Boolean-false cancellation response.
    public func cancelAbilityPrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.supportsAbilityResponse,
              let gameID = prompt.gameID,
              let playerSessionID else {
            throw XMageNativeSessionError.rpc("ability prompt is no longer active")
        }
        try await sendPlayerBoolean(
            gameID: gameID,
            playerSessionID: playerSessionID,
            value: false
        )
        clientState.dismissPrompt(prompt)
    }

    /// Cancel a numeric prompt using XMage's stock Boolean-false response.
    public func cancelAmountPrompt(_ prompt: XMageGamePromptSnapshot) async throws {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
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
        clientState.dismissPrompt(prompt)
    }

    /// Execute one of the actions advertised by an active USER_REQUEST_DIALOG.
    /// Returns true when the original client action requests application exit.
    public func respondToUserRequestButton(
        _ prompt: XMageGamePromptSnapshot,
        buttonIndex: Int
    ) async throws -> Bool {
        guard prompt.sessionGeneration == connectionGeneration,
              clientState.latestPrompt == prompt,
              prompt.kind == "prompt.user_request",
              let button = prompt.actionButtons.first(where: { $0.index == buttonIndex }) else {
            throw XMageNativeSessionError.rpc("user-request button is stale or was not advertised")
        }

        guard let action = button.action, !action.isEmpty else {
            clientState.dismissPrompt(prompt)
            return false
        }

        let gameID = prompt.gameID
        let sessionID = playerSessionID
        switch action {
        case "ADD_PERMISSION_TO_ROLLBACK_TURN":
            guard let gameID, let sessionID else { throw XMageNativeSessionError.rpc("rollback request has no active game session") }
            try await sendPlayerAction(.approveRollback, gameID: gameID, playerSessionID: sessionID)
        case "DENY_PERMISSION_TO_ROLLBACK_TURN":
            guard let gameID, let sessionID else { throw XMageNativeSessionError.rpc("rollback request has no active game session") }
            try await sendPlayerAction(.denyRollback, gameID: gameID, playerSessionID: sessionID)
        case "ADD_PERMISSION_TO_SEE_HAND_CARDS":
            guard let gameID, let sessionID, let relatedUserID = prompt.relatedUserID else {
                throw XMageNativeSessionError.rpc("hand-visibility request is missing its game or requesting-user UUID")
            }
            try await sendPlayerAction(
                .grantHandVisibility(toPlayerID: relatedUserID),
                gameID: gameID,
                playerSessionID: sessionID
            )
        case "CLIENT_CONCEDE_GAME":
            guard let gameID, let sessionID else { throw XMageNativeSessionError.rpc("concede request has no active game session") }
            try await sendPlayerAction(.concede, gameID: gameID, playerSessionID: sessionID)
        case "CLIENT_CONCEDE_MATCH":
            guard let gameID, let sessionID else { throw XMageNativeSessionError.rpc("match-concede request has no active game session") }
            try await invokeUserRequestRPC("matchQuit", arguments: [.uuid(gameID), .string(sessionID)])
        case "CLIENT_STOP_WATCHING":
            guard let gameID, let sessionID else { throw XMageNativeSessionError.rpc("stop-watching request has no game session") }
            try await invokeUserRequestRPC("gameWatchStop", arguments: [.uuid(gameID), .string(sessionID)])
        case "CLIENT_QUIT_TOURNAMENT":
            guard let tournamentID = prompt.tournamentID, let sessionID else {
                throw XMageNativeSessionError.rpc("quit-tournament request is missing its tournament UUID")
            }
            try await invokeUserRequestRPC("tournamentQuit", arguments: [.uuid(tournamentID), .string(sessionID)])
        case "CLIENT_QUIT_DRAFT_TOURNAMENT":
            guard let tournamentID = prompt.tournamentID, let sessionID else {
                throw XMageNativeSessionError.rpc("quit-draft request is missing its tournament UUID")
            }
            try await invokeUserRequestRPC("draftQuit", arguments: [.uuid(tournamentID), .string(sessionID)])
        case "CLIENT_REMOVE_TABLE":
            guard let roomID = prompt.roomID,
                  let tableID = prompt.tableID,
                  let sessionID else {
                throw XMageNativeSessionError.rpc("remove-table request is missing its room or table UUID")
            }
            try await invokeUserRequestRPC(
                "tableRemove",
                arguments: [.string(sessionID), .uuid(roomID), .uuid(tableID)]
            )
        case "CLIENT_REPLAY_ACTION":
            guard let gameID, let sessionID else { throw XMageNativeSessionError.rpc("replay-stop request has no game session") }
            try await invokeUserRequestRPC("replayStop", arguments: [.uuid(gameID), .string(sessionID)])
        case "CLIENT_RECONNECT", "RECONNECT":
            guard let configuration = reconnectConfiguration else {
                throw XMageNativeSessionError.rpc("this session has no reconnect options provider")
            }
            clientState.dismissPrompt(prompt)
            cancelAutomaticReconnect()
            let restoreID = pendingRestoreSessionID
            try await performConnectWithRetry(
                configuration,
                restoringSessionID: restoreID,
                preservingClientState: restoreID != nil
            )
            return false
        case "CLIENT_DISCONNECT_FULL":
            clientState.dismissPrompt(prompt)
            await disconnect()
            return false
        case "CLIENT_DISCONNECT_KEEP_GAMES":
            clientState.dismissPrompt(prompt)
            await disconnect(keepingGamesActive: true)
            return false
        case "CLIENT_EXIT_FULL":
            clientState.dismissPrompt(prompt)
            await disconnect()
            return true
        case "CLIENT_EXIT_KEEP_GAMES":
            clientState.dismissPrompt(prompt)
            await disconnect(keepingGamesActive: true)
            return true
        case "CLIENT_DOWNLOAD_SYMBOLS", "CLIENT_DOWNLOAD_CARD_IMAGES":
            throw XMageNativeSessionError.rpc("this action downloads local client assets; it is not a MageServer networking operation")
        default:
            throw XMageNativeSessionError.rpc("unsupported user-request action: \(action)")
        }

        clientState.dismissPrompt(prompt)
        return false
    }

    private func invokeUserRequestRPC(
        _ method: String,
        arguments: [XMageRPCArgument]
    ) async throws {
        guard status.isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        let generation = connectionGeneration
        try await performSessionOperation(generation: generation) {
            try await nativeSession.invoke(method: method, arguments: arguments)
        }
    }

    /// Submit a stock PlayerAction with only the payload type XMage assigns to that action.
    /// This intentionally does not expose the wire method's arbitrary Java Object parameter.
    public func sendPlayerAction(
        _ action: XMagePlayerAction,
        gameID: String,
        playerSessionID: String
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerAction(
                action,
                gameID: gameID,
                playerSessionID: playerSessionID
            )
        }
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

    public func sendPlayerStringResponse(
        gameID: String,
        playerSessionID: String,
        value: String?
    ) async throws {
        try await sendPrompt {
            try await $0.sendPlayerStringResponse(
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
        _ operation: @escaping @MainActor @Sendable (any XMageSessionDriving) async throws -> Void
    ) async throws {
        guard isConnected, let nativeSession else {
            throw XMageNativeSessionError.rpc("not connected")
        }
        let generation = connectionGeneration
        do {
            try await performSessionOperation(generation: generation) {
                try await operation(nativeSession)
            }
        } catch {
            if generation == connectionGeneration, status.isConnected {
                status.lastError = error.localizedDescription
            }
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
