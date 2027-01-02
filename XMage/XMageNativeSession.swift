#if os(macOS)
import Darwin
import Dispatch
import Foundation
import XmageFFI

#if XMAGE_LIVE_ACCEPTANCE_TESTING
@_silgen_name("xmage_session_test_drop_callback_control")
private func xmageSessionTestDropCallbackControl(
    _ handle: OpaquePointer,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

@_silgen_name("xmage_session_test_drop_primary_connection")
private func xmageSessionTestDropPrimaryConnection(
    _ handle: OpaquePointer,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

@_silgen_name("xmage_session_test_player_session_valid")
private func xmageSessionTestPlayerSessionValid(
    _ handle: OpaquePointer,
    _ playerSessionID: UnsafePointer<CChar>,
    _ validOut: UnsafeMutablePointer<UInt8>,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

@_silgen_name("xmage_session_test_callback_socket_ready")
private func xmageSessionTestCallbackSocketReady(
    _ handle: OpaquePointer,
    _ readyOut: UnsafeMutablePointer<UInt8>,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

@_silgen_name("xmage_session_test_control_ping_count")
private func xmageSessionTestControlPingCount(
    _ handle: OpaquePointer,
    _ pingCountOut: UnsafeMutablePointer<UInt64>,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32

@_silgen_name("xmage_session_test_lifecycle")
private func xmageSessionTestLifecycle(
    _ handle: OpaquePointer,
    _ lifecycleOut: UnsafeMutablePointer<UInt32>,
    _ errorOut: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
) -> Int32
#endif

private struct XMageDeckSubmissionPayload: Encodable {
    let name: String
    let author: String
    let cards: [XMageDeckCardEntry]
    let sideboard: [XMageDeckCardEntry]
}

/// Owns one Rust session handle. Call nextEvent from a background task; the
/// underlying transport is polled synchronously and may perform a bounded
/// action-4 socket handshake. Always call shutdown on logout when possible.
public final class XMageNativeSession: XMageSessionDriving, @unchecked Sendable {
    private let lock = NSLock()
    private let operationGate = XMageSessionOperationGate()
    private let username: String
    private let playerSessionID: String
    private var handle: OpaquePointer?

    public static var apiVersion: UInt32 {
        xmage_ffi_api_version()
    }

    public init(options: XMageNativeConnectionOptions) throws {
        username = options.username
        playerSessionID = options.playerSessionID
        var startError: UnsafeMutablePointer<CChar>?
        var startErrorCode: Int32 = 0
        let strings: [String?] = [
            options.primaryHost,
            options.callbackHost,
            options.username,
            options.password,
            options.transportSessionID,
            options.playerSessionID,
            options.restoreSessionID,
            options.leaseSessionID,
            options.leasePingerID,
            options.listenerID,
            options.userID,
            options.userFlag,
            options.clientBuildTime,
            options.clientReleaseInfo
        ]

        let created = withCStringPointers(strings) { pointers -> OpaquePointer? in
            var cOptions = XmageSessionOptions(
                primary_host: pointers[0],
                primary_port: options.primaryPort,
                callback_host: pointers[1],
                callback_port: options.callbackPort,
                username: pointers[2],
                password: pointers[3],
                transport_session_id: pointers[4],
                player_session_id: pointers[5],
                restore_session_id: pointers[6],
                lease_session_id: pointers[7],
                lease_pinger_id: pointers[8],
                listener_id: pointers[9],
                user_id_str: pointers[10],
                user_flag: pointers[11],
                client_major: options.clientMajor,
                client_minor: options.clientMinor,
                client_release: options.clientRelease,
                client_build_time: pointers[12],
                client_release_info: pointers[13],
                connect_timeout_ms: options.connectTimeoutMilliseconds,
                io_timeout_ms: options.ioTimeoutMilliseconds,
                callback_gap_timeout_ms: options.callbackGapTimeoutMilliseconds
            )
            return xmage_session_start_with_error_code(
                &cOptions,
                &startError,
                &startErrorCode
            )
        }

        guard let created else {
            let message = takeCString(&startError) ?? "unknown error"
            let failureKind = XMageNativeStartFailureKind(rawValue: startErrorCode) ?? .nonRetryable
            throw XMageNativeSessionError.classifiedStart(message, failureKind)
        }
        handle = created
    }

    /// Returns nil when no callback is ready. Invoke off the main UI thread.
    private func beginAsyncOperation() throws {
        guard operationGate.enter() else {
            throw XMageNativeSessionError.rpc("session is shutting down")
        }
    }

    private func endAsyncOperation() {
        operationGate.leave()
    }

    private func sessionHandleForAsyncOperation() throws -> OpaquePointer {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        return handle
    }

    public func nextEvent() throws -> XMageNativeEvent? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.poll("session has already been shut down")
        }

        var eventPointer: UnsafeMutablePointer<XmageOwnedEvent>?
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_next_event(handle, &eventPointer, &errorPointer)
        if status < 0 {
            throw XMageNativeSessionError.poll(takeCString(&errorPointer) ?? "unknown error")
        }
        guard status == 1 else {
            return nil
        }
        guard let eventPointer else {
            throw XMageNativeSessionError.invalidEvent
        }
        defer { xmage_event_free(eventPointer) }

        let event = eventPointer.pointee
        guard
            let method = event.method_name,
            let kind = event.event_kind,
            let payload = event.payload_json
        else {
            throw XMageNativeSessionError.invalidEvent
        }
        let rawBytes: Data
        if event.raw_wire_length == 0 {
            rawBytes = Data()
        } else if let bytes = event.raw_wire_bytes {
            rawBytes = Data(bytes: bytes, count: event.raw_wire_length)
        } else {
            throw XMageNativeSessionError.invalidEvent
        }

        let nativeEvent = XMageNativeEvent(
            messageID: event.message_id,
            methodName: String(cString: method),
            eventKind: String(cString: kind),
            objectID: event.object_id.map { String(cString: $0) },
            payloadJSON: String(cString: payload),
            rawWireBytes: rawBytes
        )
        #if XMAGE_LIVE_ACCEPTANCE_TESTING
        try XMageLiveWireCapture.appendIfConfigured(nativeEvent)
        #endif
        return nativeEvent
    }

    public func lifecycle() throws -> XMageNativeSessionLifecycle {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }

        var lifecycleCode = UInt32.max
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard xmage_session_lifecycle(handle, &lifecycleCode, &errorPointer) == 0,
              let lifecycle = XMageNativeSessionLifecycle(rawValue: lifecycleCode) else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "Rust returned an unknown session lifecycle"
            )
        }
        return lifecycle
    }

#if XMAGE_LIVE_ACCEPTANCE_TESTING
    private typealias LiveAcceptanceHook = (
        OpaquePointer,
        UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
    ) -> Int32

    private func runLiveAcceptanceHook(_ hook: LiveAcceptanceHook) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard hook(handle, &errorPointer) == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "live acceptance fault injection failed"
            )
        }
    }

    func dropCallbackControlForLiveAcceptance() throws {
        try runLiveAcceptanceHook(xmageSessionTestDropCallbackControl)
    }

    func dropPrimaryConnectionForLiveAcceptance() throws {
        try runLiveAcceptanceHook(xmageSessionTestDropPrimaryConnection)
    }

    func liveAcceptancePlayerSessionValid(playerSessionID: String) async throws -> Bool {
        try beginAsyncOperation()
        defer { endAsyncOperation() }

        // The operation gate keeps the native handle alive during this async
        // diagnostic request. Copy it under the short session lock, then release
        // that lock before the C hook waits for the primary-RPC response.
        let sessionHandle = try sessionHandleForAsyncOperation()

        return try await Task.detached(priority: .utility) {
            try Self.liveAcceptancePlayerSessionValidSynchronously(
                handle: sessionHandle,
                playerSessionID: playerSessionID
            )
        }.value
    }

    private static func liveAcceptancePlayerSessionValidSynchronously(
        handle: OpaquePointer,
        playerSessionID: String
    ) throws -> Bool {
        var valid: UInt8 = 0
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = playerSessionID.withCString {
            xmageSessionTestPlayerSessionValid(handle, $0, &valid, &errorPointer)
        }
        guard status == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "could not validate live XMage player session"
            )
        }
        return valid != 0
    }

    func liveAcceptanceCallbackSocketReady() throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        var ready: UInt8 = 0
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmageSessionTestCallbackSocketReady(handle, &ready, &errorPointer)
        guard status == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "could not inspect live action-4 callback socket"
            )
        }
        return ready != 0
    }

    func liveAcceptanceControlPingCount() throws -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        var pingCount: UInt64 = 0
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmageSessionTestControlPingCount(handle, &pingCount, &errorPointer)
        guard status == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "could not read Bisocket control keepalive count"
            )
        }
        return pingCount
    }

    func liveAcceptanceLifecycle() throws -> UInt32 {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        var lifecycle: UInt32 = .max
        var errorPointer: UnsafeMutablePointer<CChar>?
        guard xmageSessionTestLifecycle(handle, &lifecycle, &errorPointer) == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "could not read live acceptance lifecycle"
            )
        }
        return lifecycle
    }
#endif

    /// Read the choices returned by ServerState during successful login.
    public func lobbyOptions() throws -> XMageServerLobbyOptions {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        var jsonPointer: UnsafeMutablePointer<CChar>?
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_get_lobby_options(
            handle,
            &jsonPointer,
            &errorPointer
        )
        guard status == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "could not read server lobby options"
            )
        }
        guard let json = takeCString(&jsonPointer),
              let data = json.data(using: .utf8) else {
            throw XMageNativeSessionError.invalidEvent
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(XMageServerLobbyOptions.self, from: data)
    }

    /// Fetch the user's main-room table list through the serialized Rust RPC
    /// worker. Callback polling continues independently while the RPC is pending.
    public func listTables() async throws -> [XMageLobbyTable] {
        try beginAsyncOperation()
        defer { endAsyncOperation() }
        try Task.checkCancellation()
        let callID = try queueTableList()
        let payload = try await waitForTableList(callID)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([XMageLobbyTable].self, from: Data(payload.utf8))
    }

    /// Start a full table after all required player seats have been filled.
    /// XMage does not start a match as a side effect of roomJoinTable.
    public func startMatch(tableID: String, playerSessionID: String) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([playerSessionID, tableID]) { pointers in
                    xmage_session_start_match(
                        handle,
                        pointers[0],
                        pointers[1],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Quit a running match through MageServer.matchQuit. Lobby leaveTable
    /// is invalid once the server has moved the table to STARTING/DUELING.
    public func quitMatch(gameID: String, playerSessionID: String) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([gameID, playerSessionID]) { pointers in
                    xmage_session_match_quit(
                        handle,
                        pointers[0],
                        pointers[1],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Ask the server to watch a table in the resolved main room.
    public func watchTable(tableID: String, playerSessionID: String) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([playerSessionID, tableID]) { pointers in
                    xmage_session_watch_table(
                        handle,
                        pointers[0],
                        pointers[1],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Join the actual game after START_GAME. The stock XMage client always
    /// calls MageServer.gameJoin before it can receive player prompts.
    public func joinGame(gameID: String, playerSessionID: String) async throws {
        try await invoke(
            method: "gameJoin",
            arguments: [.uuid(gameID), .string(playerSessionID)]
        )
    }

    /// Start receiving game callbacks after roomWatchTable has selected the table.
    /// XMage uses a separate MageServer.gameWatchStart RPC for this second step.
    public func watchGame(gameID: String, playerSessionID: String) async throws {
        let result = try await invokeResult(
            method: "gameWatchStart",
            arguments: [.uuid(gameID), .string(playerSessionID)]
        )
        guard try result.decodeBooleanResult() == true else {
            throw XMageNativeSessionError.rpcRejected("XMage did not accept gameWatchStart")
        }
    }

    /// Resolve the dedicated game-chat UUID used by XMage's stock GamePanel.
    public func gameChatID(gameID: String) async throws -> String {
        let result = try await invokeResult(
            method: "chatFindByGame",
            arguments: [.uuid(gameID)]
        )
        guard let chatID = try result.decodeUUIDResult() else {
            throw XMageNativeSessionError.rpc("XMage returned no game chat for game \(gameID)")
        }
        return chatID
    }

    /// Join the game's chat as the authenticated session user.
    public func joinChat(chatID: String) async throws {
        try await invoke(
            method: "chatJoin",
            arguments: [
                .uuid(chatID),
                .string(playerSessionID),
                .string(username)
            ]
        )
    }

    /// Leave a chat previously joined by this session.
    public func leaveChat(chatID: String) async throws {
        try await invoke(
            method: "chatLeave",
            arguments: [
                .uuid(chatID),
                .string(playerSessionID)
            ]
        )
    }

    /// Send a chat message using the authenticated account's display name.
    public func sendChatMessage(chatID: String, message: String) async throws {
        try await invoke(
            method: "chatSendMessage",
            arguments: [
                .uuid(chatID),
                .string(username),
                .string(message)
            ]
        )
    }

    /// Create a main-room table and return the table UUID from the server's
    /// TableView response so the owner can immediately take the human seat.
    /// Once queued, creation cannot be retracted over JBoss Remoting. Always
    /// consume the server's response and return its UUID so cancellation cannot
    /// leave an untracked table behind.
    public func createTable(
        tableName: String,
        gameType: String,
        deckType: String,
        password: String?,
        playerSessionID: String
    ) async throws -> String {
        try beginAsyncOperation()
        defer { endAsyncOperation() }
        try Task.checkCancellation()
        let callID = try queueRPC { handle, callIDOut, errorOut in
            withCStringPointers([
                playerSessionID,
                tableName,
                gameType,
                deckType,
                password ?? ""
            ]) { pointers in
                xmage_session_create_table(
                    handle,
                    pointers[0],
                    pointers[1],
                    pointers[2],
                    pointers[3],
                    pointers[4],
                    callIDOut,
                    errorOut
                )
            }
        }
        return try await waitForCreatedTable(callID, playerSessionID: playerSessionID)
    }

    /// Remove a newly created table if the creator cannot join its human seat.
    public func removeTable(tableID: String, playerSessionID: String) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([playerSessionID, tableID]) { pointers in
                    xmage_session_remove_table(
                        handle,
                        pointers[0],
                        pointers[1],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Leave a table after a successful join using the stock player action.
    public func leaveTable(tableID: String, playerSessionID: String) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([playerSessionID, tableID]) { pointers in
                    xmage_session_leave_table(
                        handle,
                        pointers[0],
                        pointers[1],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Join a table with the current deck-builder's exact printing references.
    public func joinTable(
        tableID: String,
        playerName: String,
        deckName: String,
        author: String,
        cards: [XMageDeckCardEntry],
        sideboard: [XMageDeckCardEntry],
        password: String,
        playerSessionID: String
    ) async throws {
        let payload = XMageDeckSubmissionPayload(
            name: deckName,
            author: author,
            cards: cards,
            sideboard: sideboard
        )
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let data = try encoder.encode(payload)
        guard let deckJSON = String(data: data, encoding: .utf8) else {
            throw XMageNativeSessionError.rpc("could not encode the selected deck")
        }

        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([
                    playerSessionID,
                    tableID,
                    playerName,
                    deckJSON,
                    password
                ]) { pointers in
                    xmage_session_join_table(
                        handle,
                        pointers[0],
                        pointers[1],
                        pointers[2],
                        pointers[3],
                        pointers[4],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    private func queueTableList() throws -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }

        var callID: UInt64 = 0
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_queue_table_list(handle, &callID, &errorPointer)
        guard status == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "could not queue table-list request"
            )
        }
        guard callID != 0 else {
            throw XMageNativeSessionError.rpc("Rust returned an invalid table-list call ID")
        }
        return callID
    }

    private func pollCreatedTable(_ callID: UInt64) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }

        var tableIDPointer: UnsafeMutablePointer<CChar>?
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_poll_created_table(
            handle,
            callID,
            &tableIDPointer,
            &errorPointer
        )
        guard status >= 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "table creation failed"
            )
        }
        guard status == 1 else { return nil }
        guard let tableID = takeCString(&tableIDPointer) else {
            throw XMageNativeSessionError.invalidEvent
        }
        return tableID
    }

    private func waitForCreatedTable(
        _ callID: UInt64,
        playerSessionID: String
    ) async throws -> String {
        let pollingTask = Task.detached(priority: .userInitiated) {
            while true {
                if let tableID = try self.pollCreatedTable(callID) {
                    return tableID
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        return try await XMageAsyncRPCPolicy.awaitCompletion(
            of: pollingTask,
            cleanupIfCancelled: { tableID in
                try await self.removeCreatedTableAfterCancellation(
                    tableID: tableID,
                    playerSessionID: playerSessionID
                )
            }
        )
    }

    /// Compensate for a createTable that completed after its caller cancelled.
    /// This bypasses the normal pre-submit cancellation check because this
    /// cleanup is itself required to avoid leaving an untracked empty table.
    private func removeCreatedTableAfterCancellation(
        tableID: String,
        playerSessionID: String
    ) async throws {
        let callID = try queueRPC { handle, callIDOut, errorOut in
            withCStringPointers([playerSessionID, tableID]) { pointers in
                xmage_session_remove_table(
                    handle,
                    pointers[0],
                    pointers[1],
                    callIDOut,
                    errorOut
                )
            }
        }
        try await waitForRPC(callID)
    }

    private func pollTableList(_ callID: UInt64) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }

        var jsonPointer: UnsafeMutablePointer<CChar>?
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_poll_table_list(
            handle,
            callID,
            &jsonPointer,
            &errorPointer
        )
        guard status >= 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "table-list request failed"
            )
        }
        guard status == 1 else {
            return nil
        }
        guard let json = takeCString(&jsonPointer) else {
            throw XMageNativeSessionError.invalidEvent
        }
        return json
    }

    private func waitForTableList(_ callID: UInt64) async throws -> String {
        let pollingTask = Task.detached(priority: .userInitiated) {
            while true {
                try Task.checkCancellation()
                if let json = try self.pollTableList(callID) {
                    return json
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        do {
            return try await withTaskCancellationHandler {
                try await pollingTask.value
            } onCancel: {
                pollingTask.cancel()
            }
        } catch is CancellationError {
            _ = try? await Task.detached(priority: .utility) {
                try self.cancelRPC(callID)
            }.value
            throw CancellationError()
        }
    }

    /// Invoke any of the 70 pinned MageServer RPCs with schema-checked tagged arguments.
    /// Rust validates the exact signature and serializes supported DTOs; arbitrary Java maps are rejected.
    public func invoke(method: String, arguments: [XMageRPCArgument]) async throws {
        let encodedArguments = try JSONEncoder().encode(arguments)
        guard let argumentsJSON = String(data: encodedArguments, encoding: .utf8) else {
            throw XMageNativeSessionError.rpc("could not encode catalog RPC arguments")
        }

        try await sendCatalogRPCCompletion {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([method, argumentsJSON]) { pointers in
                    xmage_session_call_json(
                        handle,
                        pointers[0],
                        pointers[1],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    public func invokeResult(
        method: String,
        arguments: [XMageRPCArgument]
    ) async throws -> XMageRPCResult {
        let encodedArguments = try JSONEncoder().encode(arguments)
        guard let argumentsJSON = String(data: encodedArguments, encoding: .utf8) else {
            throw XMageNativeSessionError.rpc("could not encode catalog RPC arguments")
        }

        let json = try await sendCatalogRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([method, argumentsJSON]) { pointers in
                    xmage_session_call_json(
                        handle,
                        pointers[0],
                        pointers[1],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
        return XMageRPCResult(json: json)
    }

    /// Fetch the server's room activity and player summaries using the pinned roomGetUsers DTO.
    public func getRoomUsers(roomID: String) async throws -> [XMageRoomUsersSnapshot?]? {
        let result = try await invokeResult(method: "roomGetUsers", arguments: [.uuid(roomID)])
        return try result.decodeTypedResult([XMageRoomUsersSnapshot?].self)
    }

    /// Fetch the pinned tournament summary, including standings and round/game results.
    public func getTournament(tournamentID: String) async throws -> XMageTournamentSnapshot? {
        let result = try await invokeResult(
            method: "tournamentFindById",
            arguments: [.uuid(tournamentID)]
        )
        return try result.decodeTypedResult(XMageTournamentSnapshot.self)
    }

    /// Fetch the server's completed matches for one room.
    public func getFinishedMatches(roomID: String) async throws -> [XMageMatchSnapshot?]? {
        let result = try await invokeResult(
            method: "roomGetFinishedMatches",
            arguments: [.uuid(roomID)]
        )
        return try result.decodeTypedResult([XMageMatchSnapshot?].self)
    }

    /// Look up one table in a room using the pinned TableView projection.
    public func getTable(roomID: String, tableID: String) async throws -> XMageLobbyTable? {
        let result = try await invokeResult(
            method: "roomGetTableById",
            arguments: [.uuid(roomID), .uuid(tableID)]
        )
        return try result.decodeTypedResult(XMageLobbyTable.self)
    }

    /// Submit a draft pick and return the server's next typed DraftPickView.
    public func sendDraftCardPick(
        tournamentID: String,
        playerSessionID: String,
        pickedCardID: String,
        selectedCardIDs: Set<String>
    ) async throws -> XMageDraftPickResultSnapshot? {
        let result = try await invokeResult(
            method: "sendDraftCardPick",
            arguments: [
                .uuid(tournamentID),
                .string(playerSessionID),
                .uuid(pickedCardID),
                .uuidSet(selectedCardIDs.sorted())
            ]
        )
        return try result.decodeTypedResult(XMageDraftPickResultSnapshot.self)
    }

    /// Send a Boolean prompt response without blocking callback delivery.
    public func sendPlayerBoolean(
        gameID: String,
        playerSessionID: String,
        value: Bool
    ) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([gameID, playerSessionID]) { pointers in
                    xmage_session_send_player_boolean(
                        handle,
                        pointers[0],
                        pointers[1],
                        value ? 1 : 0,
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Send an Integer prompt response without blocking callback delivery.
    public func sendPlayerInteger(
        gameID: String,
        playerSessionID: String,
        value: Int32
    ) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([gameID, playerSessionID]) { pointers in
                    xmage_session_send_player_integer(
                        handle,
                        pointers[0],
                        pointers[1],
                        value,
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Send a String prompt response without blocking callback delivery.
    public func sendPlayerString(
        gameID: String,
        playerSessionID: String,
        value: String
    ) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([gameID, playerSessionID, value]) { pointers in
                    xmage_session_send_player_string(
                        handle,
                        pointers[0],
                        pointers[1],
                        pointers[2],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Send a typed ManaType prompt response using the pinned XMage enum.
    public func sendPlayerManaType(
        firstUUID: String,
        secondUUID: String,
        playerSessionID: String,
        manaType: XMageManaType
    ) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([firstUUID, secondUUID, playerSessionID, manaType.rawValue]) { pointers in
                    xmage_session_send_player_mana_type(
                        handle,
                        pointers[0],
                        pointers[1],
                        pointers[2],
                        pointers[3],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    /// Send a UUID prompt response without blocking callback delivery.
    public func sendPlayerUUID(
        gameID: String,
        playerSessionID: String,
        valueUUID: String
    ) async throws {
        try await sendPromptRPC {
            try self.queueRPC { handle, callIDOut, errorOut in
                withCStringPointers([gameID, playerSessionID, valueUUID]) { pointers in
                    xmage_session_send_player_uuid(
                        handle,
                        pointers[0],
                        pointers[1],
                        pointers[2],
                        callIDOut,
                        errorOut
                    )
                }
            }
        }
    }

    private typealias PromptRpcEnqueue = (
        OpaquePointer,
        UnsafeMutablePointer<UInt64>,
        UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
    ) -> Int32

    /// Honor cancellation before submission. Once queued, consume the RPC's
    /// definitive response instead of abandoning a possibly completed side effect.
    private func sendPromptRPC(
        _ enqueue: @escaping @Sendable () throws -> UInt64
    ) async throws {
        try beginAsyncOperation()
        defer { endAsyncOperation() }
        try Task.checkCancellation()
        let callID = try enqueue()
        try await waitForRPC(callID)
    }

    /// Generic catalog calls preserve Boolean false and return the projected result.
    private func sendCatalogRPC(
        _ enqueue: @escaping @Sendable () throws -> UInt64
    ) async throws -> String {
        try beginAsyncOperation()
        defer { endAsyncOperation() }
        try Task.checkCancellation()
        let callID = try enqueue()
        return try await waitForCatalogRPCResult(callID)
    }

    /// Complete a generic RPC without projecting a result the caller discards.
    private func sendCatalogRPCCompletion(
        _ enqueue: @escaping @Sendable () throws -> UInt64
    ) async throws {
        try beginAsyncOperation()
        defer { endAsyncOperation() }
        try Task.checkCancellation()
        let callID = try enqueue()
        try await waitForCatalogRPC(callID)
    }

    private func queueRPC(_ enqueue: PromptRpcEnqueue) throws -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }

        var callID: UInt64 = 0
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = enqueue(handle, &callID, &errorPointer)
        guard status == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "unknown error"
            )
        }
        guard callID != 0 else {
            throw XMageNativeSessionError.rpc("Rust returned an invalid RPC call ID")
        }
        return callID
    }

    private func pollRPC(_ callID: UInt64) throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_poll_rpc(handle, callID, &errorPointer)
        guard status >= 0 else {
            let message = takeCString(&errorPointer) ?? "unknown error"
            let rejectionPrefix = "XMAGE_RPC_REJECTED:"
            if message.hasPrefix(rejectionPrefix) {
                let detail = message
                    .dropFirst(rejectionPrefix.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw XMageNativeSessionError.rpcRejected(detail)
            }
            throw XMageNativeSessionError.rpc(message)
        }
        return status
    }

    private func pollCatalogRPC(_ callID: UInt64) throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_poll_catalog_rpc(handle, callID, &errorPointer)
        guard status >= 0 else {
            let message = takeCString(&errorPointer) ?? "unknown error"
            let rejectionPrefix = "XMAGE_RPC_REJECTED:"
            if message.hasPrefix(rejectionPrefix) {
                let detail = message
                    .dropFirst(rejectionPrefix.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw XMageNativeSessionError.rpcRejected(detail)
            }
            throw XMageNativeSessionError.rpc(message)
        }
        return status
    }

    private func pollCatalogRPCResult(_ callID: UInt64) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.rpc("session has already been shut down")
        }
        var jsonPointer: UnsafeMutablePointer<CChar>?
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_poll_catalog_rpc_json(
            handle,
            callID,
            &jsonPointer,
            &errorPointer
        )
        guard status >= 0 else {
            let message = takeCString(&errorPointer) ?? "unknown error"
            let rejectionPrefix = "XMAGE_RPC_REJECTED:"
            if message.hasPrefix(rejectionPrefix) {
                let detail = message
                    .dropFirst(rejectionPrefix.count)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw XMageNativeSessionError.rpcRejected(detail)
            }
            throw XMageNativeSessionError.rpc(message)
        }
        guard status == 1 else { return nil }
        guard let json = takeCString(&jsonPointer) else {
            throw XMageNativeSessionError.rpc("completed RPC returned no result JSON")
        }
        return json
    }

    private func cancelRPC(_ callID: UInt64) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_cancel_rpc(handle, callID, &errorPointer)
        guard status == 0 else {
            throw XMageNativeSessionError.rpc(
                takeCString(&errorPointer) ?? "unknown error"
            )
        }
    }

    private func waitForRPC(_ callID: UInt64) async throws {
        let pollingTask = Task.detached(priority: .userInitiated) {
            while true {
                if try self.pollRPC(callID) == 1 {
                    return
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        try await XMageAsyncRPCPolicy.awaitCompletion(of: pollingTask)
    }

    private func waitForCatalogRPC(_ callID: UInt64) async throws {
        let pollingTask = Task.detached(priority: .userInitiated) {
            while true {
                if try self.pollCatalogRPC(callID) == 1 {
                    return
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        try await XMageAsyncRPCPolicy.awaitCompletion(of: pollingTask)
    }

    private func waitForCatalogRPCResult(_ callID: UInt64) async throws -> String {
        let pollingTask = Task.detached(priority: .userInitiated) {
            while true {
                if let result = try self.pollCatalogRPCResult(callID) {
                    return result
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        return try await XMageAsyncRPCPolicy.awaitCompletion(of: pollingTask)
    }

    /// Consumes the native handle and attempts removeListener, lease release,
    /// callback socket shutdown, and primary RPC close.
    ///
    /// This call blocks while the Rust RPC worker drains and exits. Async
    /// callers should use shutdownAsync() to keep the wait off interactive QoS.
    public func shutdown() throws {
        try shutdown(keepingGamesActive: false)
    }

    public func shutdown(keepingGamesActive: Bool) throws {
        operationGate.closeAndWait()
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        self.handle = nil
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = keepingGamesActive
            ? xmage_session_shutdown_keep_games_active(handle, &errorPointer)
            : xmage_session_shutdown(handle, &errorPointer)
        guard status == 0 else {
            throw XMageNativeSessionError.shutdown(takeCString(&errorPointer) ?? "unknown error")
        }
    }

    deinit {
        if let handle {
            // Deinitialization can occur on a user-initiated task. Teardown
            // blocks while Rust drains and joins its RPC worker, so never do
            // that wait synchronously on the releasing thread.
            DispatchQueue.global(qos: .utility).async {
                _ = xmage_session_shutdown(handle, nil)
            }
        }
    }
}

private func withCStringPointers<T>(
    _ strings: [String?],
    body: ([UnsafePointer<CChar>?]) throws -> T
) rethrows -> T {
    let allocated: [UnsafeMutablePointer<CChar>?] = strings.map { value in
        guard let value else { return nil }
        return strdup(value)
    }
    defer {
        allocated.forEach { pointer in
            if let pointer {
                free(pointer)
            }
        }
    }
    return try body(allocated.map { pointer in
        pointer.map { UnsafePointer($0) }
    })
}

private func takeCString(_ pointer: inout UnsafeMutablePointer<CChar>?) -> String? {
    guard let value = pointer else { return nil }
    pointer = nil
    let message = String(cString: value)
    xmage_string_free(value)
    return message
}
#endif
