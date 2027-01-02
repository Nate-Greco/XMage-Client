#if os(macOS)
import Darwin
import Foundation

private struct AcceptanceFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private actor StartGameCapture {
    private var gameID: String?

    func record(_ value: String) {
        guard gameID == nil else { return }
        gameID = value
    }

    func value() -> String? {
        gameID
    }
}

private actor GameJoinResponses {
    private var joinedPlayers = Set<String>()

    func record(_ username: String) {
        joinedPlayers.insert(username.lowercased())
    }

    func contains(_ username: String) -> Bool {
        joinedPlayers.contains(username.lowercased())
    }
}

private actor AIGameProgress {
    private var callbackCount = 0
    private var highestTurn = 0
    private var sawAIActivePlayerAtLaterTurn = false
    private var promptKinds = Set<String>()

    func record(eventKind: String, payloadJSON: String, aiPlayerName: String) {
        callbackCount += 1
        if eventKind.hasPrefix("prompt.") {
            promptKinds.insert(eventKind)
        }

        guard let payload = try? JSONSerialization.jsonObject(
            with: Data(payloadJSON.utf8)
        ) as? [String: Any] else {
            return
        }
        let gameView = payload["game_view"] as? [String: Any] ?? payload
        if let turn = gameView["turn"] as? Int {
            highestTurn = max(highestTurn, turn)
        }
        if let activePlayer = gameView["active_player_name"] as? String,
           turn >= 2,
           activePlayer.caseInsensitiveCompare(aiPlayerName) == .orderedSame {
            sawAIActivePlayerAtLaterTurn = true
        }
    }

    func snapshot() -> (
        callbackCount: Int,
        highestTurn: Int,
        sawAIActivePlayerAtLaterTurn: Bool,
        promptKinds: [String]
    ) {
        (callbackCount, highestTurn, sawAIActivePlayerAtLaterTurn, promptKinds.sorted())
    }
}

private actor PlayerActionPayloadResponses {
    static let swordsmithPrompt = "Do you want to pay {X} to search and put Equipment?"

    private var nullActionPlayers = Set<String>()
    private var stringActionPlayers = Set<String>()
    private var initialActionPlayers = Set<String>()
    private var integerActionPlayers = Set<String>()
    private var uuidActionPlayers = Set<String>()
    private var deckViewCallbackPlayers = Set<String>()
    private var rollbackUnavailablePlayers = Set<String>()
    private var swordsmithIDsByPlayer: [String: String] = [:]
    private var unexpectedPromptPlayers = Set<String>()
    private var postResolutionPriorityPlayers = Set<String>()

    func recordGameActions(_ username: String) {
        let key = username.lowercased()
        nullActionPlayers.insert(key)
        stringActionPlayers.insert(key)
    }

    func claimInitialPayloadActions(_ username: String) -> Bool {
        initialActionPlayers.insert(username.lowercased()).inserted
    }

    func recordIntegerAction(_ username: String) {
        integerActionPlayers.insert(username.lowercased())
    }

    func recordUUIDAction(_ username: String) {
        uuidActionPlayers.insert(username.lowercased())
    }

    func recordDeckViewCallback(_ username: String) {
        deckViewCallbackPlayers.insert(username.lowercased())
    }

    func recordRollbackUnavailable(_ username: String) {
        rollbackUnavailablePlayers.insert(username.lowercased())
    }

    func recordSwordsmithCast(_ username: String, cardID: String) {
        swordsmithIDsByPlayer[username.lowercased()] = cardID
    }

    func hasSwordsmithCast(_ username: String) -> Bool {
        swordsmithIDsByPlayer[username.lowercased()] != nil
    }

    func recordUnexpectedSwordsmithPrompt(_ username: String) {
        unexpectedPromptPlayers.insert(username.lowercased())
    }

    func recordPostResolutionPriority(_ username: String) -> Bool {
        let key = username.lowercased()
        guard swordsmithIDsByPlayer[key] != nil else { return false }
        return postResolutionPriorityPlayers.insert(key).inserted
    }

    func hasUnexpectedPrompt() -> Bool {
        !unexpectedPromptPlayers.isEmpty
    }

    func isComplete(for usernames: [String]) -> Bool {
        let keys = usernames.map { $0.lowercased() }
        return keys.allSatisfy {
            nullActionPlayers.contains($0)
                && stringActionPlayers.contains($0)
                && integerActionPlayers.contains($0)
                && uuidActionPlayers.contains($0)
                && deckViewCallbackPlayers.contains($0)
                && rollbackUnavailablePlayers.contains($0)
                && swordsmithIDsByPlayer[$0] != nil
                && postResolutionPriorityPlayers.contains($0)
        } && unexpectedPromptPlayers.isEmpty
    }

    func diagnostics() -> String {
        let players = Set(nullActionPlayers)
            .union(stringActionPlayers)
            .union(initialActionPlayers)
            .union(integerActionPlayers)
            .union(uuidActionPlayers)
            .union(deckViewCallbackPlayers)
            .union(rollbackUnavailablePlayers)
            .union(swordsmithIDsByPlayer.keys)
            .union(unexpectedPromptPlayers)
            .union(postResolutionPriorityPlayers)
        return players.sorted().map { key in
            let flags = [
                "null=\(nullActionPlayers.contains(key))",
                "string=\(stringActionPlayers.contains(key))",
                "integer=\(integerActionPlayers.contains(key))",
                "uuid=\(uuidActionPlayers.contains(key))",
                "deck_callback=\(deckViewCallbackPlayers.contains(key))",
                "rollback_rejected=\(rollbackUnavailablePlayers.contains(key))",
                "swordsmith=\(swordsmithIDsByPlayer[key] ?? "none")",
                "post_resolution_priority=\(postResolutionPriorityPlayers.contains(key))",
                "unexpected_ask=\(unexpectedPromptPlayers.contains(key))"
            ]
            return key + "{" + flags.joined(separator: ",") + "}"
        }.joined(separator: "; ")
    }
}

private actor PlayableCardCastResponses {
    private var cardsByPlayer: [String: [String]] = [:]
    private var namesByPlayer: [String: [String]] = [:]
    private var manaSourcesByPlayer: [String: String] = [:]

    func record(_ username: String, cardID: String, cardName: String) {
        let key = username.lowercased()
        guard !(cardsByPlayer[key] ?? []).contains(where: { $0.caseInsensitiveCompare(cardID) == .orderedSame }) else {
            return
        }
        cardsByPlayer[key, default: []].append(cardID)
        namesByPlayer[key, default: []].append(cardName)
    }

    func recordManaSource(_ username: String, sourceID: String) {
        manaSourcesByPlayer[username.lowercased()] = sourceID
    }

    func cardID(for username: String) -> String? {
        cardsByPlayer[username.lowercased()]?.first
    }

    func cardIDs(for username: String) -> [String] {
        cardsByPlayer[username.lowercased()] ?? []
    }

    func diagnostics() -> String {
        let players = Set(cardsByPlayer.keys).union(manaSourcesByPlayer.keys).sorted()
        return players.map { key in
            let ids = cardsByPlayer[key] ?? []
            let names = namesByPlayer[key] ?? []
            let cast = zip(names, ids).map { name, id in "\(name) [\(id)]" }.joined(separator: ", ")
            let mana = manaSourcesByPlayer[key] ?? "no mana source"
            return "\(key)=\(cast.isEmpty ? "no cast" : cast), mana source [\(mana)]"
        }.joined(separator: ", ")
    }
}

private struct LiveSpellTargetSelection: Sendable {
    let auraID: String
    let targetID: String?
}

private actor SpellTargetResponses {
    private var casterName: String?
    private var auraID: String?
    private var targetID: String?
    private var responseFailureMessage: String?

    func claimCast(_ username: String, auraID: String) -> Bool {
        guard self.auraID == nil else { return false }
        casterName = username.lowercased()
        self.auraID = auraID
        return true
    }

    func isAwaitingTarget(for username: String) -> Bool {
        casterName == username.lowercased() && auraID != nil && targetID == nil
    }

    func recordTarget(_ username: String, targetID: String) -> Bool {
        guard casterName == username.lowercased(),
              auraID != nil,
              self.targetID == nil,
              UUID(uuidString: targetID) != nil else {
            return false
        }
        self.targetID = targetID
        return true
    }

    func recordResponseFailure(_ message: String) {
        responseFailureMessage = message
    }

    func responseFailure() -> String? {
        responseFailureMessage
    }

    func selection() -> LiveSpellTargetSelection? {
        guard let auraID else { return nil }
        return LiveSpellTargetSelection(auraID: auraID, targetID: targetID)
    }

    func diagnostics() -> String {
        "caster=\(casterName ?? "none"), aura=\(auraID ?? "none"), target=\(targetID ?? "none")"
    }
}

private enum LivePlayableCardAction {
    case land(String)
    case creature(String, String)
    case aura(String, String)
}

private enum LiveCombatSelectionKind: String, Hashable, Sendable {
    case attackers = "possibleAttackers"
    case blockers = "possibleBlockers"
}

private struct LiveCombatTurnBaseline: Sendable {
    let turn: Int
    let activePlayerName: String
    let lifeByPlayer: [String: Int]
}

private actor CombatSelectionResponses {
    private var selectionsByPlayer: [String: [LiveCombatSelectionKind: String]] = [:]
    private var attackersByPlayer: [String: [String]] = [:]
    private var allAttackPlayers = Set<String>()
    private var blockedAttackerByPlayer: [String: String] = [:]
    private var baseline: LiveCombatTurnBaseline?

    func record(_ username: String, kind: LiveCombatSelectionKind, uuid: String) {
        let key = username.lowercased()
        if kind == .attackers {
            var ids = attackersByPlayer[key] ?? []
            if !ids.contains(where: { $0.caseInsensitiveCompare(uuid) == .orderedSame }) {
                ids.append(uuid)
                attackersByPlayer[key] = ids
            }
        } else {
            selectionsByPlayer[key, default: [:]][kind] = uuid
        }
    }

    func claimAllAttack(_ username: String, attackerIDs: [String]) -> Bool {
        let key = username.lowercased()
        guard !allAttackPlayers.contains(key), attackerIDs.count >= 2 else { return false }
        allAttackPlayers.insert(key)
        attackersByPlayer[key] = attackerIDs
        return true
    }

    func recordBlockedAttacker(_ username: String, attackerID: String) {
        blockedAttackerByPlayer[username.lowercased()] = attackerID
    }

    func recordBaseline(_ value: LiveCombatTurnBaseline) {
        guard baseline == nil else { return }
        baseline = value
    }

    func baselineSnapshot() -> LiveCombatTurnBaseline? {
        baseline
    }

    func allAttackPlayerName() -> String? {
        allAttackPlayers.sorted().first
    }

    func blockedAttackerID() -> String? {
        blockedAttackerByPlayer.values.sorted().first
    }

    func selectedUUIDs(for kind: LiveCombatSelectionKind) -> [String] {
        if kind == .attackers {
            let individual = selectionsByPlayer.values.compactMap { $0[kind] }
            return Array(Set(attackersByPlayer.values.flatMap { $0 } + individual)).sorted()
        }
        return selectionsByPlayer.values.compactMap { $0[kind] }.sorted()
    }

    func diagnostics() -> String {
        let players = Set(selectionsByPlayer.keys).union(attackersByPlayer.keys)
        return players.sorted().map { player in
            let attackers = attackersByPlayer[player] ?? []
            let blocker = selectionsByPlayer[player]?[.blockers] ?? "none"
            let target = blockedAttackerByPlayer[player] ?? "none"
            return "\(player)=attackers[\(attackers.joined(separator: ","))], blocker[\(blocker)], blockedAttacker[\(target)]"
        }.joined(separator: ", ")
    }
}

private actor GameSelectPromptResponses {
    private var responsesByPlayer: [String: Int] = [:]

    func record(_ username: String) {
        let key = username.lowercased()
        responsesByPlayer[key, default: 0] += 1
    }

    func totalCount() -> Int {
        responsesByPlayer.values.reduce(0, +)
    }

    func diagnostics() -> String {
        responsesByPlayer.keys.sorted().map { key in
            "\(key)=\(responsesByPlayer[key] ?? 0)"
        }.joined(separator: ", ")
    }
}

private actor MulliganPromptResponses {
    private var answeredPlayers = Set<String>()
    private var spectatorReady = false
    private var startingPlayerSelectionClaimed = false
    private var startingPlayerSelected = false
    private var callbacksByPlayer: [String: [String]] = [:]

    func recordCallback(_ username: String, summary: String) {
        let key = username.lowercased()
        var callbacks = callbacksByPlayer[key] ?? []
        if callbacks.count < 30 {
            callbacks.append(summary)
            callbacksByPlayer[key] = callbacks
        }
    }

    func callbackDiagnostics() -> String {
        callbacksByPlayer.keys.sorted().map { key in
            "\(key)=[\((callbacksByPlayer[key] ?? []).joined(separator: " | "))]"
        }.joined(separator: "; ")
    }

    func markSpectatorReady() {
        spectatorReady = true
    }

    func isSpectatorReady() -> Bool {
        spectatorReady
    }

    func claimStartingPlayerSelection() -> Bool {
        guard !startingPlayerSelectionClaimed else { return false }
        startingPlayerSelectionClaimed = true
        return true
    }

    func recordStartingPlayerSelection() {
        startingPlayerSelected = true
    }

    func didSelectStartingPlayer() -> Bool {
        startingPlayerSelected
    }

    func record(_ username: String) {
        answeredPlayers.insert(username.lowercased())
    }

    func contains(_ username: String) -> Bool {
        answeredPlayers.contains(username.lowercased())
    }
}

private actor ReconnectPromptMonitor {
    private var active = false
    private var signaturesByPlayer: [String: Set<String>] = [:]
    private var promptCount = 0
    private var staleAnsweredPromptCount = 0
    private var duplicatePromptCount = 0
    private var failure: String?

    func begin() {
        active = true
    }

    func record(
        username: String,
        gameID: String,
        eventGameID: String?,
        methodName: String,
        eventKind: String,
        fingerprint: String,
        isAnsweredInitialPrompt: Bool
    ) -> String? {
        guard active, eventGameID == gameID, eventKind.hasPrefix("prompt.") else {
            return nil
        }

        let player = username.lowercased()
        if isAnsweredInitialPrompt {
            staleAnsweredPromptCount += 1
            let message = "Reconnect replayed an answered starting-player or Mulligan prompt to \(username) (\(methodName))."
            failure = failure ?? message
            return message
        }

        var signatures = signaturesByPlayer[player] ?? []
        guard signatures.insert(fingerprint).inserted else {
            duplicatePromptCount += 1
            let message = "Reconnect delivered a duplicate prompt to \(username) (\(methodName))."
            failure = failure ?? message
            return message
        }
        signaturesByPlayer[player] = signatures
        promptCount += 1
        return nil
    }

    func result() -> (
        promptCount: Int,
        staleAnsweredPromptCount: Int,
        duplicatePromptCount: Int,
        failure: String?
    ) {
        (promptCount, staleAnsweredPromptCount, duplicatePromptCount, failure)
    }
}

private struct SpectatorGameUpdateResult {
    let previousMessageID: Int32?
    let observedCallbacks: [String]
}

private struct GameUpdateFingerprint: Equatable {
    let gameCycle: Int?
    let turn: Int?
    let phase: String?
    let step: String?
    let activePlayerName: String?
    let priorityPlayerName: String?

    init?(payload: [String: Any]) {
        guard payload["type"] as? String == "game_snapshot" else { return nil }
        gameCycle = payload["game_cycle"] as? Int
        turn = payload["turn"] as? Int
        phase = payload["phase"] as? String
        step = payload["step"] as? String
        activePlayerName = payload["active_player_name"] as? String
        priorityPlayerName = payload["priority_player_name"] as? String
        guard gameCycle != nil || turn != nil || phase != nil || step != nil
                || activePlayerName != nil || priorityPlayerName != nil else {
            return nil
        }
    }

    func changedFields(from previous: GameUpdateFingerprint) -> [String] {
        var changed: [String] = []
        if gameCycle != previous.gameCycle { changed.append("game_cycle") }
        if turn != previous.turn { changed.append("turn") }
        if phase != previous.phase { changed.append("phase") }
        if step != previous.step { changed.append("step") }
        if activePlayerName != previous.activePlayerName { changed.append("active_player_name") }
        if priorityPlayerName != previous.priorityPlayerName { changed.append("priority_player_name") }
        return changed
    }
}

private struct LiveActiveGame {
    let peerSession: XMageNativeSession
    let peerEventPump: Task<String?, Never>
    let peerPlayerSessionID: String
    let ownerName: String
    let peerName: String
    let gameID: String
    let tableID: String
}

private final class DeferredSessionShutdowns: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [Task<Void, Never>] = []

    func schedule(_ session: XMageNativeSession) {
        let task = Task.detached(priority: .utility) {
            do {
                try await session.shutdownAsync()
            } catch {
                // The runner drains this task before exiting; cleanup failure
                // is already surfaced by explicit shutdown paths where required.
            }
        }
        lock.lock()
        tasks.append(task)
        lock.unlock()
    }

    private func takePendingTasks() -> [Task<Void, Never>] {
        lock.lock()
        defer { lock.unlock() }
        let pending = tasks
        tasks.removeAll(keepingCapacity: false)
        return pending
    }

    func waitForAll() async {
        for task in takePendingTasks() {
            await task.value
        }
    }
}

@main
struct XMageLiveAcceptance {
    private static let deferredSessionShutdowns = DeferredSessionShutdowns()

    static func main() async {
        do {
            try await run()
        } catch {
            await deferredSessionShutdowns.waitForAll()
            fputs("XMAGE_LIVE_ACCEPTANCE_FAILED: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
        await deferredSessionShutdowns.waitForAll()
    }

    private static func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        let primaryHost = try required("XMAGE_PRIMARY_HOST", in: environment)
        let username = try required("XMAGE_USERNAME", in: environment)
        let password = environment["XMAGE_PASSWORD"] ?? ""
        let callbackHost = environment["XMAGE_CALLBACK_HOST"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let primaryPort = try port("XMAGE_PRIMARY_PORT", defaultValue: 17_171, in: environment)
        let callbackPort = try port("XMAGE_CALLBACK_PORT", defaultValue: 0, in: environment)
        guard primaryPort > 0 else {
            throw AcceptanceFailure(message: "XMAGE_PRIMARY_PORT must be a non-zero TCP port.")
        }
        let idleSeconds = try seconds("XMAGE_LIVE_IDLE_SECONDS", defaultValue: 12, in: environment)
        let callbackTimeout = try seconds(
            "XMAGE_LIVE_CALLBACK_TIMEOUT_SECONDS",
            defaultValue: 30,
            in: environment
        )
        let requireCallback = flag("XMAGE_LIVE_REQUIRE_CALLBACK", in: environment)
        let checkVersionMismatch = flag("XMAGE_LIVE_CHECK_VERSION_MISMATCH", in: environment)
        let checkInvalidCredentials = flag("XMAGE_LIVE_CHECK_INVALID_CREDENTIALS", in: environment)
        guard !checkInvalidCredentials || !password.isEmpty else {
            throw AcceptanceFailure(
                message: "XMAGE_LIVE_CHECK_INVALID_CREDENTIALS requires a non-empty XMAGE_PASSWORD for a password-protected test account; refusing to test credentials against anonymous login."
            )
        }
        let checkTableJoin = flag("XMAGE_LIVE_CHECK_TABLE_JOIN", in: environment)
        let checkCallbackRecovery = flag("XMAGE_LIVE_CHECK_CALLBACK_RECOVERY", in: environment)
        let checkPrimaryReconnect = flag("XMAGE_LIVE_CHECK_PRIMARY_RECONNECT", in: environment)
        let checkActiveGameReconnect = flag("XMAGE_LIVE_CHECK_ACTIVE_GAME_RECONNECT", in: environment)
        let checkSpectatorWatch = flag("XMAGE_LIVE_CHECK_SPECTATOR_WATCH", in: environment)
        let checkSpectatorChat = flag("XMAGE_LIVE_CHECK_SPECTATOR_CHAT", in: environment)
        let checkSpectatorGameUpdates = flag("XMAGE_LIVE_CHECK_SPECTATOR_GAME_UPDATES", in: environment)
        let checkGameSelectProgression = flag("XMAGE_LIVE_CHECK_GAME_SELECT_PROGRESSION", in: environment)
        let checkPlayableCardCast = flag("XMAGE_LIVE_CHECK_PLAYABLE_CARD_CAST", in: environment)
        let checkCombatSelection = flag("XMAGE_LIVE_CHECK_COMBAT_SELECTION", in: environment)
        let checkSpellTargetSelection = flag("XMAGE_LIVE_CHECK_SPELL_TARGET_SELECTION", in: environment)
        let checkFullTurnCombatProgression = flag("XMAGE_LIVE_CHECK_FULL_TURN_COMBAT_PROGRESSION", in: environment)
        let checkPlayerActionPayloads = flag("XMAGE_LIVE_CHECK_PLAYER_ACTION_PAYLOADS", in: environment)
        let checkAIGame = flag("XMAGE_LIVE_CHECK_AI_GAME", in: environment)
        let verifyCombatSelection = checkCombatSelection || checkFullTurnCombatProgression || checkAIGame
        let verifyPlayableCardCasts = checkPlayableCardCast || verifyCombatSelection || checkSpellTargetSelection || checkPlayerActionPayloads
        if checkFullTurnCombatProgression {
            print("XMAGE_LIVE_FULL_TURN_COMBAT_MODE=true")
        }
        if checkPlayerActionPayloads {
            print("XMAGE_LIVE_PLAYER_ACTION_PAYLOAD_MODE=true")
        }
        if checkAIGame {
            print("XMAGE_LIVE_AI_GAME_MODE=true")
        }

        guard idleSeconds >= 6 else {
            throw AcceptanceFailure(message: "XMAGE_LIVE_IDLE_SECONDS must be at least 6 to cross a lease-renewal deadline.")
        }
        guard callbackTimeout > 0, callbackTimeout <= 180 else {
            throw AcceptanceFailure(message: "XMAGE_LIVE_CALLBACK_TIMEOUT_SECONDS must be between 1 and 180.")
        }
        guard !checkCallbackRecovery || callbackTimeout >= 12 else {
            throw AcceptanceFailure(message: "XMAGE_LIVE_CALLBACK_TIMEOUT_SECONDS must be at least 12 for two Bisocket keepalive intervals.")
        }
        let selectionModeCount = [
            checkAIGame,
            checkGameSelectProgression,
            checkPlayableCardCast,
            checkCombatSelection,
            checkSpellTargetSelection,
            checkFullTurnCombatProgression,
            checkPlayerActionPayloads
        ].filter { $0 }.count
        guard selectionModeCount <= 1 else {
            throw AcceptanceFailure(message: "Choose one game-progress acceptance mode; combat, spell-target, full-turn and player-action modes include playable-card casting.")
        }
        let conflictingAIGameMode = [
            checkTableJoin,
            checkCallbackRecovery,
            checkPrimaryReconnect,
            checkActiveGameReconnect,
            checkSpectatorWatch,
            checkSpectatorChat,
            checkSpectatorGameUpdates
        ].contains(true)
        guard !checkAIGame || !conflictingAIGameMode else {
            throw AcceptanceFailure(message: "The AI-game acceptance mode is isolated; do not combine it with another table, reconnect, or spectator mode.")
        }

        let options = XMageNativeConnectionOptions(
            primaryHost: primaryHost,
            primaryPort: primaryPort,
            callbackHost: callbackHost,
            callbackPort: callbackPort,
            username: username,
            password: password,
            clientMajor: 1,
            clientMinor: 4,
            clientRelease: 64,
            clientBuildTime: environment["XMAGE_CLIENT_BUILD_TIME"] ?? "",
            clientReleaseInfo: "V1",
            connectTimeoutMilliseconds: 15_000,
            ioTimeoutMilliseconds: 30_000,
            callbackGapTimeoutMilliseconds: 2_000
        )

        guard XMageNativeSession.apiVersion == 3 else {
            throw AcceptanceFailure(message: "Unexpected native ABI version \(XMageNativeSession.apiVersion); expected 3.")
        }

        print("XMAGE_LIVE_SERVER=\(primaryHost):\(primaryPort)")
        print("XMAGE_LIVE_VERSION=1.4.64-V1")
        print("XMAGE_LIVE_CONNECTING=true")

        let session = try XMageNativeSession(options: options)
        var activeGame: LiveActiveGame?
        var shutdownAttempted = false
        defer {
            if !shutdownAttempted {
                deferredSessionShutdowns.schedule(session)
            }
            if let activeGame {
                activeGame.peerEventPump.cancel()
                deferredSessionShutdowns.schedule(activeGame.peerSession)
            }
        }

        print("XMAGE_LIVE_LOGIN_OK=true")
        var callbacks = 0
        var previousMessageID: Int32?
        if checkCallbackRecovery {
            try session.dropCallbackControlForLiveAcceptance()
            print("XMAGE_LIVE_ACTION2_DISCONNECTED=true")
            let recoveryDeadline = ProcessInfo.processInfo.systemUptime + 15
            var recovered = false
            while ProcessInfo.processInfo.systemUptime < recoveryDeadline {
                let event: XMageNativeEvent?
                do {
                    event = try session.nextEvent()
                } catch {
                    let lifecycle = try session.lifecycle()
                    guard lifecycle == .callbackNeedsRecovery else {
                        throw AcceptanceFailure(message: "Callback control loss produced lifecycle code \(lifecycle), not CallbackNeedsRecovery: \(error.localizedDescription)")
                    }
                    event = nil
                }
                if let event {
                    guard !event.methodName.isEmpty,
                          !event.eventKind.isEmpty,
                          !event.rawWireBytes.isEmpty else {
                        throw AcceptanceFailure(message: "Received an incomplete callback during action-2 recovery.")
                    }
                    if let previousMessageID, event.messageID <= previousMessageID {
                        throw AcceptanceFailure(message: "Callback message IDs were not strictly increasing during action-2 recovery.")
                    }
                    previousMessageID = event.messageID
                    callbacks += 1
                }
                let lifecycle = try session.lifecycle()
                if lifecycle == .active {
                    recovered = true
                    break
                }
                guard lifecycle == .callbackNeedsRecovery else {
                    throw AcceptanceFailure(message: "Callback control recovery entered unexpected lifecycle code \(lifecycle).")
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            guard recovered else {
                throw AcceptanceFailure(message: "Action-2 control loss did not recover and reopen the callback stream within 15 seconds.")
            }
            print("XMAGE_LIVE_ACTION2_RECOVERY_OK=true")
            print("XMAGE_LIVE_CALLBACK_LISTENER_REATTACHED=true")
            print("XMAGE_LIVE_CALLBACK_STREAM_REOPENED=true")
            let playerSessionValid = try await session.liveAcceptancePlayerSessionValid(
                playerSessionID: options.playerSessionID
            )
            print("XMAGE_LIVE_PLAYER_SESSION_AFTER_ACTION2_RECOVERY=\(playerSessionValid)")
            guard playerSessionValid else {
                throw AcceptanceFailure(message: "Action-2 callback recovery completed, but MageServer.ping no longer recognizes the authenticated player session.")
            }
        }
        let reconnectPromptMonitor = ReconnectPromptMonitor()
        let acceptanceRunID = environment["GITHUB_RUN_ID"] ?? "local"
        let aiPlayerName = "Computer " + String(acceptanceRunID.filter { $0.isNumber || $0.isLetter }.suffix(8))
        if checkTableJoin || checkCallbackRecovery || checkActiveGameReconnect || checkSpectatorWatch || checkSpectatorChat || checkSpectatorGameUpdates || checkGameSelectProgression || verifyPlayableCardCasts {
            // Keep the runtime's callback/control polling alive while the
            // asynchronous table-create and join RPCs are waiting for replies.
            let lastRecoveryMessageID = previousMessageID
            let startGameCapture = StartGameCapture()
            let gameJoinResponses = GameJoinResponses()
            let aiGameProgress = AIGameProgress()
            let mulliganResponses = MulliganPromptResponses()
            let gameSelectResponses = GameSelectPromptResponses()
            let playableCardCastResponses = PlayableCardCastResponses()
            let combatSelectionResponses = CombatSelectionResponses()
            let spellTargetResponses = SpellTargetResponses()
            let playerActionPayloadResponses = PlayerActionPayloadResponses()
            let autoKeepInitialHand = checkActiveGameReconnect || checkSpectatorGameUpdates || checkGameSelectProgression || verifyPlayableCardCasts
            let eventPump = Task.detached(priority: .userInitiated) {
                () -> (count: Int, startGameCount: Int, lastMessageID: Int32?, failure: String?) in
                var selectedCombatKinds = Set<LiveCombatSelectionKind>()
                var count = 0
                var startGameCount = 0
                var previous: Int32? = lastRecoveryMessageID
                var joinedGameIDs = Set<String>()
                var answeredPromptIDs = Set<Int32>()
                while !Task.isCancelled {
                    do {
                        if let failure = await spellTargetResponses.responseFailure() {
                            return (count, startGameCount, previous, failure)
                        }
                        if let event = try session.nextEvent() {
                            guard !event.methodName.isEmpty,
                                  !event.eventKind.isEmpty,
                                  !event.rawWireBytes.isEmpty else {
                                return (count, startGameCount, previous, "Received an incomplete callback during table acceptance.")
                            }
                            if let previous, event.messageID <= previous {
                                return (count, startGameCount, previous, "Callback message IDs were not strictly increasing during table acceptance.")
                            }
                            previous = event.messageID
                            count += 1
                            if checkAIGame {
                                await aiGameProgress.record(
                                    eventKind: event.eventKind,
                                    payloadJSON: event.payloadJSON,
                                    aiPlayerName: aiPlayerName
                                )
                            }
                            if autoKeepInitialHand {
                                await mulliganResponses.recordCallback(
                                    options.username,
                                    summary: Self.promptDebugSummary(event)
                                )
                            }
                            if checkPlayerActionPayloads,
                               event.methodName == "VIEW_LIMITED_DECK" {
                                await playerActionPayloadResponses.recordDeckViewCallback(options.username)
                                print("XMAGE_LIVE_UUID_ACTION_DECK_VIEW_CALLBACK=true")
                            }
                            if checkPlayerActionPayloads,
                               event.methodName == "GAME_INFORM_PERSONAL",
                               let payload = try? JSONSerialization.jsonObject(
                                   with: Data(event.payloadJSON.utf8)
                               ) as? [String: Any],
                               payload["message"] as? String == "That turn is not available for rollback." {
                                await playerActionPayloadResponses.recordRollbackUnavailable(options.username)
                                print("XMAGE_LIVE_INTEGER_ACTION_ROLLBACK_REJECTED=true")
                            }
                            if checkPlayerActionPayloads,
                               Self.isTajNarSwordsmithPrompt(event),
                               await playerActionPayloadResponses.hasSwordsmithCast(options.username) {
                                await playerActionPayloadResponses.recordUnexpectedSwordsmithPrompt(options.username)
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Unexpected Taj-Nar GAME_ASK omitted its game UUID.")
                                }
                                try await session.sendPlayerBoolean(
                                    gameID: gameID,
                                    playerSessionID: options.playerSessionID,
                                    value: false
                                )
                                print("XMAGE_LIVE_STRING_ACTION_PROMPT_WAS_NOT_AUTO_ANSWERED=true")
                            }
                            if event.methodName == "START_GAME" {
                                startGameCount += 1
                                if let gameID = event.objectID, !gameID.isEmpty {
                                    if joinedGameIDs.insert(gameID).inserted {
                                        try await session.joinGame(
                                            gameID: gameID,
                                            playerSessionID: options.playerSessionID
                                        )
                                        await gameJoinResponses.record(options.username)
                                        if verifyPlayableCardCasts {
                                            try await session.sendPlayerAction(
                                                .manaAutoPayment(enabled: true),
                                                gameID: gameID,
                                                playerSessionID: options.playerSessionID
                                            )
                                            if checkPlayerActionPayloads {
                                                try await session.sendPlayerAction(
                                                    .autoAnswerByText(
                                                        message: PlayerActionPayloadResponses.swordsmithPrompt,
                                                        yes: false
                                                    ),
                                                    gameID: gameID,
                                                    playerSessionID: options.playerSessionID
                                                )
                                                await playerActionPayloadResponses.recordGameActions(options.username)
                                                print("XMAGE_LIVE_NULL_AND_STRING_ACTIONS_SENT=true")
                                            }
                                        }
                                    }
                                    await startGameCapture.record(gameID)
                                }
                            }
                            if autoKeepInitialHand,
                               Self.isStartingPlayerPrompt(event),
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Starting-player prompt omitted its game UUID.")
                                }
                                guard let targetID = Self.startingPlayerTargetID(event) else {
                                    return (count, startGameCount, previous, "Starting-player prompt did not contain a valid UUID in target_ids.")
                                }
                                while !Task.isCancelled {
                                    if await mulliganResponses.isSpectatorReady() { break }
                                    try? await Task.sleep(nanoseconds: 10_000_000)
                                }
                                guard !Task.isCancelled else {
                                    return (count, startGameCount, previous, nil)
                                }
                                if await mulliganResponses.claimStartingPlayerSelection() {
                                    try await session.sendPlayerUUID(
                                        gameID: gameID,
                                        playerSessionID: options.playerSessionID,
                                        valueUUID: targetID
                                    )
                                    await mulliganResponses.recordStartingPlayerSelection()
                                }
                            }
                            if autoKeepInitialHand,
                               Self.isMulliganPrompt(event),
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Mulligan prompt omitted its game UUID.")
                                }
                                while !Task.isCancelled {
                                    if await mulliganResponses.isSpectatorReady() { break }
                                    try? await Task.sleep(nanoseconds: 10_000_000)
                                }
                                guard !Task.isCancelled else {
                                    return (count, startGameCount, previous, nil)
                                }
                                try await session.sendPlayerBoolean(
                                    gameID: gameID,
                                    playerSessionID: options.playerSessionID,
                                    value: false
                                )
                                await mulliganResponses.record(options.username)
                            }
                            if verifyPlayableCardCasts,
                               event.methodName == "GAME_CHOOSE_ABILITY",
                               event.eventKind == "prompt.choose_ability",
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Ability picker omitted its game UUID.")
                                }
                                guard let abilityID = Self.nextCastAbilityID(event) else {
                                    return (count, startGameCount, previous, "Ability picker did not advertise a valid Cast ability UUID.")
                                }
                                try await session.sendPlayerUUID(
                                    gameID: gameID,
                                    playerSessionID: options.playerSessionID,
                                    valueUUID: abilityID
                                )
                                if await spellTargetResponses.isAwaitingTarget(for: options.username) {
                                    print("XMAGE_LIVE_RANCOR_CAST_ABILITY_SELECTED=true")
                                } else {
                                    print("XMAGE_LIVE_CREATURE_CAST_ABILITY_SELECTED=true")
                                }
                            }
                            if checkFullTurnCombatProgression,
                               Self.isCombatBlockTargetPrompt(event),
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Combat blocker target prompt omitted its game UUID.")
                                }
                                guard let attackerID = Self.nextCombatBlockTargetID(event) else {
                                    return (count, startGameCount, previous, "Blocker target prompt did not advertise a valid attacking creature UUID.")
                                }
                                try await session.sendPlayerUUID(
                                    gameID: gameID,
                                    playerSessionID: options.playerSessionID,
                                    valueUUID: attackerID
                                )
                                await combatSelectionResponses.recordBlockedAttacker(options.username, attackerID: attackerID)
                                print("XMAGE_LIVE_BLOCKED_ATTACKER_UUID_SENT=true")
                            }
                            if checkSpellTargetSelection,
                               event.methodName == "GAME_TARGET",
                               event.eventKind == "prompt.target",
                               !Self.isStartingPlayerPrompt(event),
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Rancor GAME_TARGET omitted its game UUID.")
                                }
                                while !Task.isCancelled {
                                    if await mulliganResponses.isSpectatorReady() { break }
                                    try? await Task.sleep(nanoseconds: 10_000_000)
                                }
                                guard !Task.isCancelled else {
                                    return (count, startGameCount, previous, nil)
                                }
                                if await spellTargetResponses.isAwaitingTarget(for: options.username) {
                                    guard let targetID = Self.nextSpellTargetID(event) else {
                                        return (count, startGameCount, previous, "Rancor GAME_TARGET did not advertise an unchosen valid target UUID.")
                                    }
                                    guard await spellTargetResponses.recordTarget(options.username, targetID: targetID) else {
                                        return (count, startGameCount, previous, "Rancor target response could not be recorded for the active caster.")
                                    }
                                    _ = Task.detached(priority: .userInitiated) {
                                        do {
                                            try await session.sendPlayerUUID(
                                                gameID: gameID,
                                                playerSessionID: options.playerSessionID,
                                                valueUUID: targetID
                                            )
                                            print("XMAGE_LIVE_RANCOR_TARGET_UUID_SENT=true")
                                        } catch {
                                            await spellTargetResponses.recordResponseFailure(
                                                "Rancor target UUID RPC failed: \(error.localizedDescription)"
                                            )
                                        }
                                    }
                                }
                            }
                            if verifyPlayableCardCasts,
                               Self.isCombatSelectionPrompt(event),
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Combat selection omitted its game UUID.")
                                }
                                if checkFullTurnCombatProgression {
                                    if !selectedCombatKinds.contains(.attackers),
                                       let attackerIDs = Self.nextAllAttackIDs(event) {
                                        guard await combatSelectionResponses.claimAllAttack(options.username, attackerIDs: attackerIDs) else {
                                            return (count, startGameCount, previous, "All attack was already claimed or fewer than two attackers were advertised.")
                                        }
                                        try await session.sendPlayerString(
                                            gameID: gameID,
                                            playerSessionID: options.playerSessionID,
                                            value: "special"
                                        )
                                        selectedCombatKinds.insert(.attackers)
                                        print("XMAGE_LIVE_ALL_ATTACK_STRING_SENT=true")
                                    } else if let selection = Self.nextCombatSelection(event, alreadySelected: selectedCombatKinds) {
                                        guard selection.kind == .blockers else {
                                            return (count, startGameCount, previous, "Attackers were advertised without the All attack special button.")
                                        }
                                        try await session.sendPlayerUUID(
                                            gameID: gameID,
                                            playerSessionID: options.playerSessionID,
                                            valueUUID: selection.uuid
                                        )
                                        selectedCombatKinds.insert(.blockers)
                                        await combatSelectionResponses.record(
                                            options.username,
                                            kind: .blockers,
                                            uuid: selection.uuid
                                        )
                                        print("XMAGE_LIVE_BLOCKER_UUID_SENT=true")
                                    } else {
                                        try await session.sendPlayerBoolean(
                                            gameID: gameID,
                                            playerSessionID: options.playerSessionID,
                                            value: true
                                        )
                                    }
                                } else if verifyCombatSelection,
                                          let selection = Self.nextCombatSelection(event, alreadySelected: selectedCombatKinds) {
                                    try await session.sendPlayerUUID(
                                        gameID: gameID,
                                        playerSessionID: options.playerSessionID,
                                        valueUUID: selection.uuid
                                    )
                                    selectedCombatKinds.insert(selection.kind)
                                    await combatSelectionResponses.record(
                                        options.username,
                                        kind: selection.kind,
                                        uuid: selection.uuid
                                    )
                                } else {
                                    try await session.sendPlayerBoolean(
                                        gameID: gameID,
                                        playerSessionID: options.playerSessionID,
                                        value: true
                                    )
                                }
                            }
                            if verifyPlayableCardCasts,
                               Self.isPlayableCardPriorityPrompt(event),
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Playable-card GAME_SELECT omitted its game UUID.")
                                }
                                while !Task.isCancelled {
                                    if await mulliganResponses.isSpectatorReady() { break }
                                    try? await Task.sleep(nanoseconds: 10_000_000)
                                }
                                guard !Task.isCancelled else {
                                    return (count, startGameCount, previous, nil)
                                }
                                if checkPlayerActionPayloads,
                                   let promptData = event.payloadJSON.data(using: .utf8),
                                   let prompt = try? JSONSerialization.jsonObject(with: promptData) as? [String: Any],
                                   let gameView = prompt["game_view"] as? [String: Any],
                                   gameView["turn"] as? Int == 1,
                                   await playerActionPayloadResponses.claimInitialPayloadActions(options.username) {
                                    guard let ownPlayerID = Self.playerIDForPrompt(event, username: options.username) else {
                                        return (count, startGameCount, previous, "Owner first-turn GAME_SELECT omitted the current player's UUID.")
                                    }
                                    try await session.sendPlayerAction(
                                        .rollbackTurns(1),
                                        gameID: gameID,
                                        playerSessionID: options.playerSessionID
                                    )
                                    await playerActionPayloadResponses.recordIntegerAction(options.username)
                                    try await session.sendPlayerAction(
                                        .viewLimitedDeck(ofPlayerID: ownPlayerID),
                                        gameID: gameID,
                                        playerSessionID: options.playerSessionID
                                    )
                                    await playerActionPayloadResponses.recordUUIDAction(options.username)
                                    print("XMAGE_LIVE_INTEGER_AND_UUID_ACTIONS_SENT=true")
                                }
                                if checkPlayerActionPayloads,
                                   await playerActionPayloadResponses.hasSwordsmithCast(options.username),
                                   Self.gameStackIsEmpty(event),
                                   await playerActionPayloadResponses.recordPostResolutionPriority(options.username) {
                                    print("XMAGE_LIVE_STRING_ACTION_POST_RESOLUTION_PRIORITY=true")
                                }
                                let creatureIDs = await playableCardCastResponses.cardIDs(for: options.username)
                                let creaturesOnBattlefield = creatureIDs.filter {
                                    Self.gameViewHasPermanent(event, cardID: $0)
                                }.count
                                let requiredCreatureCount = (checkSpellTargetSelection || checkFullTurnCombatProgression) ? 2 : 1
                                if let action = Self.nextPlayableCardAction(
                                    event,
                                    creaturesAlreadyCast: creatureIDs.count,
                                    creaturesOnBattlefield: creaturesOnBattlefield,
                                    requiredCreatureCount: requiredCreatureCount,
                                    avoidFlyingCreature: verifyCombatSelection || checkSpellTargetSelection,
                                    allowRancor: checkSpellTargetSelection
                                ) {
                                    switch action {
                                    case .land(let cardID):
                                        try await session.sendPlayerUUID(
                                            gameID: gameID,
                                            playerSessionID: options.playerSessionID,
                                            valueUUID: cardID
                                        )
                                    case .creature(let cardID, let cardName):
                                        try await session.sendPlayerUUID(
                                            gameID: gameID,
                                            playerSessionID: options.playerSessionID,
                                            valueUUID: cardID
                                        )
                                        await playableCardCastResponses.record(
                                            options.username,
                                            cardID: cardID,
                                            cardName: cardName
                                        )
                                        if checkPlayerActionPayloads,
                                           cardName.caseInsensitiveCompare("Taj-Nar Swordsmith") == .orderedSame {
                                            await playerActionPayloadResponses.recordSwordsmithCast(options.username, cardID: cardID)
                                            print("XMAGE_LIVE_TAJ_NAR_SWORDSMITH_CAST_REQUESTED=true")
                                        }
                                    case .aura(let auraID, _):
                                        if await spellTargetResponses.claimCast(options.username, auraID: auraID) {
                                            try await session.sendPlayerUUID(
                                                gameID: gameID,
                                                playerSessionID: options.playerSessionID,
                                                valueUUID: auraID
                                            )
                                            print("XMAGE_LIVE_RANCOR_CAST_REQUESTED=true")
                                        } else {
                                            try await session.sendPlayerBoolean(
                                                gameID: gameID,
                                                playerSessionID: options.playerSessionID,
                                                value: false
                                            )
                                        }
                                    }
                                } else {
                                    try await session.sendPlayerBoolean(
                                        gameID: gameID,
                                        playerSessionID: options.playerSessionID,
                                        value: false
                                    )
                                }
                            }
                            if verifyPlayableCardCasts,
                               event.methodName == "GAME_PLAY_MANA",
                               event.eventKind == "prompt.play_mana",
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "Playable-card GAME_PLAY_MANA omitted its game UUID.")
                                }
                                guard let sourceID = Self.nextPlayableManaSource(event) else {
                                    return (count, startGameCount, previous, "GAME_PLAY_MANA did not expose exactly one valid mana-source UUID in game_view.can_play_objects.")
                                }
                                try await session.sendPlayerUUID(
                                    gameID: gameID,
                                    playerSessionID: options.playerSessionID,
                                    valueUUID: sourceID
                                )
                                await playableCardCastResponses.recordManaSource(options.username, sourceID: sourceID)
                            }
                            if checkGameSelectProgression,
                               Self.isStockGameSelectPrompt(event),
                               answeredPromptIDs.insert(event.messageID).inserted {
                                guard let gameID = event.objectID, !gameID.isEmpty else {
                                    return (count, startGameCount, previous, "GAME_SELECT omitted its game UUID.")
                                }
                                while !Task.isCancelled {
                                    if await mulliganResponses.isSpectatorReady() { break }
                                    try? await Task.sleep(nanoseconds: 10_000_000)
                                }
                                guard !Task.isCancelled else {
                                    return (count, startGameCount, previous, nil)
                                }
                                try await session.sendPlayerBoolean(
                                    gameID: gameID,
                                    playerSessionID: options.playerSessionID,
                                    value: false
                                )
                                await gameSelectResponses.record(options.username)
                            }
                        } else {
                            try? await Task.sleep(nanoseconds: 10_000_000)
                        }
                    } catch {
                        // nextEvent() is synchronous, so cancellation cannot
                        // explain a thrown polling error. Preserve it even when
                        // the table workflow is concurrently stopping this task.
                        return (count, startGameCount, previous, error.localizedDescription)
                    }
                }
                return (count, startGameCount, previous, nil)
            }
            do {
                activeGame = try await verifyTableCreateAndJoin(
                    using: session,
                    options: options,
                    runID: acceptanceRunID,
                    aiPlayerName: aiPlayerName,
                    verifyAIGame: checkAIGame,
                    verifyPeerCallback: !checkAIGame && (checkCallbackRecovery || checkActiveGameReconnect || checkSpectatorWatch || checkSpectatorChat || checkSpectatorGameUpdates || checkGameSelectProgression || verifyPlayableCardCasts),
                    verifySpectatorWatch: !checkAIGame && (checkSpectatorWatch || checkSpectatorChat || checkSpectatorGameUpdates || checkGameSelectProgression || verifyPlayableCardCasts),
                    verifySpectatorChat: checkSpectatorChat,
                    verifySpectatorGameUpdates: !checkAIGame && (checkSpectatorGameUpdates || checkGameSelectProgression || verifyPlayableCardCasts),
                    verifyGameSelectProgression: checkGameSelectProgression,
                    verifyPlayableCardCasts: verifyPlayableCardCasts,
                    verifyCombatSelection: verifyCombatSelection,
                    verifySpellTargetSelection: checkSpellTargetSelection,
                    verifyFullTurnCombatProgression: checkFullTurnCombatProgression,
                    verifyPlayerActionPayloads: checkPlayerActionPayloads,
                    autoKeepInitialHand: autoKeepInitialHand,
                    gameJoinResponses: gameJoinResponses,
                    mulliganResponses: mulliganResponses,
                    reconnectPromptMonitor: reconnectPromptMonitor,
                    gameSelectResponses: gameSelectResponses,
                    playableCardCastResponses: playableCardCastResponses,
                    combatSelectionResponses: combatSelectionResponses,
                    spellTargetResponses: spellTargetResponses,
                    playerActionPayloadResponses: playerActionPayloadResponses,
                    keepGameActiveForReconnect: checkActiveGameReconnect,
                    startGameCapture: startGameCapture,
                    aiGameProgress: aiGameProgress
                )
                if checkCallbackRecovery {
                    // matchStart above must have provoked a server push before
                    // player cleanup; keep polling briefly for the event payload.
                    try await Task.sleep(
                        nanoseconds: UInt64(callbackTimeout) * 1_000_000_000
                    )
                }
            } catch {
                eventPump.cancel()
                let pumpResult = await eventPump.value
                if let failure = pumpResult.failure {
                    throw AcceptanceFailure(
                        message: "Callback polling failed during live table acceptance: \(failure). Table workflow also failed: \(error.localizedDescription)"
                    )
                }
                throw error
            }
            eventPump.cancel()
            let pumpResult = await eventPump.value
            if let failure = pumpResult.failure {
                throw AcceptanceFailure(message: "Callback polling failed during live table acceptance: \(failure)")
            }
            callbacks += pumpResult.count
            if let lastMessageID = pumpResult.lastMessageID {
                previousMessageID = lastMessageID
            }
            print("XMAGE_LIVE_TABLE_POLL_CALLBACKS=\(pumpResult.count)")
            print("XMAGE_LIVE_START_GAME_CALLBACKS=\(pumpResult.startGameCount)")
            if checkCallbackRecovery && pumpResult.startGameCount == 0 {
                throw AcceptanceFailure(message: "The listener recovered and MageServer.matchStart completed, but no START_GAME callback enum arrived over action-4.")
            }
            if checkCallbackRecovery {
                print("XMAGE_LIVE_ACTION4_CALLBACK_AFTER_RECOVERY=true")
                let controlPings = try session.liveAcceptanceControlPingCount()
                print("XMAGE_LIVE_CONTROL_PINGS_SENT=\(controlPings)")
                guard controlPings >= 2 else {
                    throw AcceptanceFailure(
                        message: "The recovered Bisocket control socket sent \(controlPings) keepalive PINGs during the idle poll window; expected at least two."
                    )
                }
                print("XMAGE_LIVE_CONTROL_KEEPALIVE_OK=true")
            }
        }
        let pollSeconds = requireCallback ? max(idleSeconds, callbackTimeout) : idleSeconds
        let deadline = ProcessInfo.processInfo.systemUptime + Double(pollSeconds)

        while ProcessInfo.processInfo.systemUptime < deadline {
            if let event = try session.nextEvent() {
                guard !event.methodName.isEmpty, !event.eventKind.isEmpty else {
                    throw AcceptanceFailure(message: "Received a callback without its method or event kind.")
                }
                guard !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Received callback \(event.methodName) without retained wire bytes.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Callback message IDs were not strictly increasing.")
                }
                previousMessageID = event.messageID
                callbacks += 1
                // Do not print callback payloads: they can contain account or game data.
                print("XMAGE_LIVE_CALLBACK=\(event.methodName) kind=\(event.eventKind) id=\(event.messageID) bytes=\(event.rawWireBytes.count)")
            } else {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        if requireCallback && callbacks == 0 {
            throw AcceptanceFailure(
                message: "No server callback arrived within \(pollSeconds) seconds. Set up a peer login or server action, or disable XMAGE_LIVE_REQUIRE_CALLBACK for an idle-server lifecycle check."
            )
        }

        print("XMAGE_LIVE_POLL_OK=true")
        print("XMAGE_LIVE_CALLBACK_COUNT=\(callbacks)")
        print("XMAGE_LIVE_POLL_SECONDS=\(pollSeconds)")

        if checkPrimaryReconnect || checkActiveGameReconnect {
            if checkActiveGameReconnect {
                await reconnectPromptMonitor.begin()
            }
            try session.dropPrimaryConnectionForLiveAcceptance()
            print("XMAGE_LIVE_PRIMARY_RPC_DISCONNECTED=true")
            let reconnectDeadline = ProcessInfo.processInfo.systemUptime + 15
            var reconnectRequired = false
            while ProcessInfo.processInfo.systemUptime < reconnectDeadline {
                do {
                    _ = try session.nextEvent()
                } catch {
                    let lifecycle = try session.lifecycle()
                    guard lifecycle == .reconnectRequired else {
                        throw AcceptanceFailure(message: "Primary loss produced lifecycle code \(lifecycle), not ReconnectRequired: \(error.localizedDescription)")
                    }
                    reconnectRequired = true
                    break
                }
                if try session.lifecycle() == .reconnectRequired {
                    reconnectRequired = true
                    break
                }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            guard reconnectRequired else {
                throw AcceptanceFailure(message: "Primary RPC loss did not transition to ReconnectRequired after the lease renewal deadline.")
            }
            print("XMAGE_LIVE_PRIMARY_RECONNECT_REQUIRED=true")
            // Remote listener/lease cleanup may fail because this test deliberately
            // killed the primary socket. Shutdown still consumes the handle and
            // closes the local callback transport.
            _ = try? await session.shutdownAsync()
            shutdownAttempted = true

            // The beta's negotiated callback lease is 5 seconds. The dead
            // primary cannot send $DISCONNECT$, so allow that holder lease to
            // expire before authenticating the same test user again.
            try await Task.sleep(nanoseconds: 6_000_000_000)
            print("XMAGE_LIVE_OLD_LEASE_EXPIRY_WAITED=true")

            let replacementOptions = XMageNativeConnectionOptions(
                primaryHost: options.primaryHost,
                primaryPort: options.primaryPort,
                callbackHost: options.callbackHost,
                callbackPort: options.callbackPort,
                username: options.username,
                password: options.password,
                restoreSessionID: activeGame == nil ? nil : options.playerSessionID,
                clientMajor: options.clientMajor,
                clientMinor: options.clientMinor,
                clientRelease: options.clientRelease,
                clientBuildTime: options.clientBuildTime,
                clientReleaseInfo: options.clientReleaseInfo,
                connectTimeoutMilliseconds: options.connectTimeoutMilliseconds,
                ioTimeoutMilliseconds: options.ioTimeoutMilliseconds,
                callbackGapTimeoutMilliseconds: options.callbackGapTimeoutMilliseconds
            )
            guard replacementOptions.transportSessionID != options.transportSessionID,
                  replacementOptions.playerSessionID != options.playerSessionID,
                  replacementOptions.leaseSessionID != options.leaseSessionID,
                  replacementOptions.leasePingerID != options.leasePingerID,
                  replacementOptions.listenerID != options.listenerID else {
                throw AcceptanceFailure(message: "Fresh primary reconnect options reused an identifier from the disconnected session.")
            }
            let replacement = try XMageNativeSession(options: replacementOptions)
            defer { deferredSessionShutdowns.schedule(replacement) }
            _ = try await replacement.listTables()
            print("XMAGE_LIVE_FRESH_AUTHENTICATION_OK=true")
            print("XMAGE_LIVE_FRESH_PRIMARY_RPC_OK=true")

            if let activeGame {
                var restoredStartReplay = false
                var restoredInit = false
                var previousMessageID: Int32?
                var promptDrainDeadline: TimeInterval?
                let restoreDeadline = ProcessInfo.processInfo.systemUptime + 30

                // The original START_GAME was required before the primary
                // disconnect to produce activeGame. XMage restores that game
                // with GAME_INIT; it does not promise to replay START_GAME.
                while ProcessInfo.processInfo.systemUptime < restoreDeadline {
                    if restoredInit,
                       let promptDrainDeadline,
                       ProcessInfo.processInfo.systemUptime >= promptDrainDeadline {
                        break
                    }
                    if let event = try replacement.nextEvent() {
                        guard !event.methodName.isEmpty,
                              !event.eventKind.isEmpty,
                              !event.rawWireBytes.isEmpty else {
                            throw AcceptanceFailure(message: "Reconnect delivered an incomplete callback.")
                        }
                        if let previousMessageID, event.messageID <= previousMessageID {
                            throw AcceptanceFailure(message: "Reconnect callback message IDs were not strictly increasing.")
                        }
                        previousMessageID = event.messageID
                        print(
                            "XMAGE_LIVE_RECONNECT_CALLBACK method=\(event.methodName) kind=\(event.eventKind) object=\(event.objectID ?? "nil") id=\(event.messageID)"
                        )

                        if event.eventKind.hasPrefix("prompt."),
                           let failure = await reconnectPromptMonitor.record(
                               username: activeGame.ownerName,
                               gameID: activeGame.gameID,
                               eventGameID: event.objectID,
                               methodName: event.methodName,
                               eventKind: event.eventKind,
                               fingerprint: Self.promptFingerprint(event),
                               isAnsweredInitialPrompt: Self.isStartingPlayerPrompt(event)
                                   || Self.isMulliganPrompt(event)
                           ) {
                            throw AcceptanceFailure(message: failure)
                        }

                        guard event.objectID == activeGame.gameID else {
                            continue
                        }
                        if event.methodName == "START_GAME" {
                            // Some servers may replay this notification, but the
                            // replacement listener is only required to restore GAME_INIT.
                            restoredStartReplay = true
                            print("XMAGE_LIVE_ACTIVE_GAME_START_GAME_REPLAYED=true")
                        } else if event.methodName == "GAME_INIT" {
                            // Match the restored snapshot by game UUID and verify
                            // both players. A replayed START_GAME is not required.
                            guard let payload = try JSONSerialization.jsonObject(
                                with: Data(event.payloadJSON.utf8)
                            ) as? [String: Any] else {
                                throw AcceptanceFailure(message: "GAME_INIT payload was not a JSON object.")
                            }
                            guard payload["type"] as? String == "game_snapshot",
                                  let players = payload["player_views"] as? [[String: Any]],
                                  players.count >= 2 else {
                                let keys = payload.keys.sorted().joined(separator: ",")
                                let payloadType = payload["type"] as? String ?? "missing"
                                let playersType = payload["player_views"].map { String(describing: type(of: $0)) } ?? "missing"
                                throw AcceptanceFailure(
                                    message: "GAME_INIT projection mismatch: eventKind=\(event.eventKind), payloadType=\(payloadType), keys=[\(keys)], playerViewsType=\(playersType)."
                                )
                            }
                            let restoredPlayerNames = Set(
                                players.compactMap { $0["name"] as? String }
                                    .map { $0.lowercased() }
                            )
                            guard restoredPlayerNames.isSuperset(of: [
                                activeGame.ownerName.lowercased(),
                                activeGame.peerName.lowercased()
                            ]) else {
                                throw AcceptanceFailure(message: "Restored GameView did not contain both expected players: \(restoredPlayerNames.sorted()).")
                            }
                            restoredInit = true
                            if promptDrainDeadline == nil {
                                promptDrainDeadline = ProcessInfo.processInfo.systemUptime + 3
                            }
                            print("XMAGE_LIVE_ACTIVE_GAME_SNAPSHOT_RESTORED=true")
                            print("XMAGE_LIVE_ACTIVE_GAME_PLAYER_COUNT=\(players.count)")
                        }
                    } else {
                        try await Task.sleep(nanoseconds: 10_000_000)
                    }
                }

                guard restoredInit else {
                    throw AcceptanceFailure(
                        message: "Reconnect did not restore the original active game \(activeGame.gameID): missing GAME_INIT snapshot within 30 seconds."
                    )
                }
                print("XMAGE_LIVE_ACTIVE_GAME_START_GAME_REPLAYED=\(restoredStartReplay)")
                print("XMAGE_LIVE_ACTIVE_GAME_START_GAME_PRE_DISCONNECT=true")

                try await activeGame.peerSession.quitMatch(
                    gameID: activeGame.gameID,
                    playerSessionID: activeGame.peerPlayerSessionID
                )
                activeGame.peerEventPump.cancel()
                if let failure = await activeGame.peerEventPump.value {
                    throw AcceptanceFailure(message: "Peer callback polling failed during active-game reconnect: \(failure)")
                }
                let reconnectPrompts = await reconnectPromptMonitor.result()
                guard reconnectPrompts.failure == nil,
                      reconnectPrompts.staleAnsweredPromptCount == 0,
                      reconnectPrompts.duplicatePromptCount == 0 else {
                    throw AcceptanceFailure(
                        message: reconnectPrompts.failure
                            ?? "Reconnect prompt monitor found stale or duplicate prompt callbacks."
                    )
                }
                print("XMAGE_LIVE_RECONNECT_PROMPT_COUNT=\(reconnectPrompts.promptCount)")
                print("XMAGE_LIVE_RECONNECT_STALE_ANSWERED_PROMPTS=0")
                print("XMAGE_LIVE_RECONNECT_DUPLICATE_PROMPTS=0")
                print("XMAGE_LIVE_RECONNECT_PROMPT_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_ACTIVE_GAME_PEER_QUIT_OK=true")
                try await replacement.quitMatch(
                    gameID: activeGame.gameID,
                    playerSessionID: replacementOptions.playerSessionID
                )
                print("XMAGE_LIVE_ACTIVE_GAME_OWNER_QUIT_OK=true")

                let gameEndDeadline = ProcessInfo.processInfo.systemUptime + 15
                var gameEnded = false
                while ProcessInfo.processInfo.systemUptime < gameEndDeadline {
                    let tables = try await replacement.listTables()
                    if let table = tables.first(where: { $0.tableId == activeGame.tableID }) {
                        let state = (table.tableState ?? "UNKNOWN").uppercased()
                        if state == "FINISHED" || state == "SIDEBOARDING" {
                            gameEnded = true
                            break
                        }
                    } else {
                        gameEnded = true
                        break
                    }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                guard gameEnded else {
                    throw AcceptanceFailure(message: "The restored game did not leave its active state after both players quit.")
                }
                try await cleanupAcceptedTable(
                    replacement,
                    tableID: activeGame.tableID,
                    playerSessionID: replacementOptions.playerSessionID
                )
                print("XMAGE_LIVE_ACTIVE_GAME_RECONNECT_PASSED=true")
            }
        } else {
            try await session.shutdownAsync()
            shutdownAttempted = true
            try await session.shutdownAsync() // Shutdown is intentionally idempotent.
        }
        await deferredSessionShutdowns.waitForAll()
        print("XMAGE_LIVE_LOGOUT_OK=true")

        if checkVersionMismatch {
            try await verifyVersionMismatch(using: options)
        }
        if checkInvalidCredentials {
            try await verifyInvalidCredentials(using: options)
        }

        print("XMAGE_LIVE_ACCEPTANCE_PASSED=true")
    }

    private static func verifyTableCreateAndJoin(
        using session: XMageNativeSession,
        options: XMageNativeConnectionOptions,
        runID: String,
        aiPlayerName: String,
        verifyAIGame: Bool,
        verifyPeerCallback: Bool,
        verifySpectatorWatch: Bool,
        verifySpectatorChat: Bool,
        verifySpectatorGameUpdates: Bool,
        verifyGameSelectProgression: Bool,
        verifyPlayableCardCasts: Bool,
        verifyCombatSelection: Bool,
        verifySpellTargetSelection: Bool,
        verifyFullTurnCombatProgression: Bool,
        verifyPlayerActionPayloads: Bool,
        autoKeepInitialHand: Bool,
        gameJoinResponses: GameJoinResponses,
        mulliganResponses: MulliganPromptResponses,
        reconnectPromptMonitor: ReconnectPromptMonitor,
        gameSelectResponses: GameSelectPromptResponses,
        playableCardCastResponses: PlayableCardCastResponses,
        combatSelectionResponses: CombatSelectionResponses,
        spellTargetResponses: SpellTargetResponses,
        playerActionPayloadResponses: PlayerActionPayloadResponses,
        keepGameActiveForReconnect: Bool,
        startGameCapture: StartGameCapture,
        aiGameProgress: AIGameProgress
    ) async throws -> LiveActiveGame? {
        let lobby = try session.lobbyOptions()
        guard lobby.playerTypes.contains("HUMAN") else {
            throw AcceptanceFailure(message: "The live server did not advertise the HUMAN player type.")
        }
        let aiPlayerType = ["COMPUTER_MAD", "COMPUTER_MONTE_CARLO"].first {
            lobby.playerTypes.contains($0)
        }
        if verifyAIGame && aiPlayerType == nil {
            throw AcceptanceFailure(
                message: "The live server has no playable AI enabled. Available player types: \(lobby.playerTypes.joined(separator: ", ")). COMPUTER_DRAFT_BOT is draft-only and cannot play a match."
            )
        }
        let selectedAIPlayerType = aiPlayerType ?? "COMPUTER_MAD"

        let gameOptions = lobby.gameTypes.map {
            XMageTableGameType(name: $0.name, minPlayers: $0.minPlayers, maxPlayers: $0.maxPlayers)
        }
        let requiredPlayerCount = 2
        // A real game-start callback is generated only after the owner explicitly
        // starts a fully seated match. Restrict the peer probe to formats that
        // accept two players, then issue MageServer.matchStart after both joins.
        let eligibleGameOptions = (verifyPeerCallback || verifyAIGame)
            ? gameOptions.filter { $0.minPlayers <= requiredPlayerCount && $0.maxPlayers >= requiredPlayerCount }
            : gameOptions
        let advertisedPeerFormats = gameOptions
            .filter { $0.minPlayers <= requiredPlayerCount && $0.maxPlayers >= requiredPlayerCount }
            .map { "\($0.name) [\($0.minPlayers)-\($0.maxPlayers)]" }
            .joined(separator: "; ")
        if verifyPeerCallback {
            print("XMAGE_LIVE_TABLE_PEER_TEST_FORMATS=\(advertisedPeerFormats)")
        }
        if verifyAIGame {
            print("XMAGE_LIVE_AI_TEST_FORMATS=\(advertisedPeerFormats)")
        }
        guard let selection = XMageTableOptionSelection.selectBasicLandTestPair(
            gameTypes: eligibleGameOptions,
            deckTypes: lobby.deckTypes,
            playerCount: requiredPlayerCount
        ) else {
            let reason = verifyPeerCallback
                ? "The live server does not advertise a two-player non-variant game compatible with Constructed - Freeform (available: \(advertisedPeerFormats))."
                : "The live server does not advertise a non-variant two-player game compatible with Constructed - Freeform."
            throw AcceptanceFailure(message: reason + " Refusing to send an invalid table request.")
        }
        let gameType = selection.gameType
        let deckType = selection.deckType

        // Resolve and cache the real main-room UUID before issuing create/join RPCs.
        _ = try await session.listTables()
        let suffix = String(runID.filter { $0.isNumber || $0.isLetter }.suffix(18))
        let tableName = (verifyAIGame ? "CI AI " : "CI Join ") + suffix
        let deckName = "XMage Live Acceptance"
        let deck: [XMageDeckCardEntry]
        if verifyPlayerActionPayloads {
            // Taj-Nar Swordsmith's optional ETB prompt exercises String
            // auto-answer; Plains provide its four-mana {3}{W} casting cost.
            deck = [
                XMageDeckCardEntry(amount: 28, cardName: "Plains", setCode: "MBS", cardNumber: "146"),
                XMageDeckCardEntry(amount: 12, cardName: "Taj-Nar Swordsmith", setCode: "MRD", cardNumber: "27")
            ]
        } else if verifyFullTurnCombatProgression {
            // Memnite is a zero-cost 1/1. A dense 40-card Freeform list makes
            // two creatures available to each player without mana or targets.
            deck = [
                XMageDeckCardEntry(amount: 28, cardName: "Memnite", setCode: "SOM", cardNumber: "174"),
                XMageDeckCardEntry(amount: 12, cardName: "Forest", setCode: "M12", cardNumber: "246")
            ]
        } else if verifySpellTargetSelection {
            // Freeform accepts this 40-card list. Two Memnites force XMage to
            // ask for a target instead of auto-selecting the only legal creature.
            deck = [
                XMageDeckCardEntry(amount: 12, cardName: "Forest", setCode: "M12", cardNumber: "246"),
                XMageDeckCardEntry(amount: 10, cardName: "Rancor", setCode: "M13", cardNumber: "185"),
                XMageDeckCardEntry(amount: 18, cardName: "Memnite", setCode: "SOM", cardNumber: "174")
            ]
        } else if verifyPlayableCardCasts {
            // Four copies each stay within normal constructed copy limits.
            // These uncomplicated green creatures have no cast-time targets.
            deck = [
                XMageDeckCardEntry(amount: 36, cardName: "Forest", setCode: "M12", cardNumber: "246"),
                XMageDeckCardEntry(amount: 4, cardName: "Llanowar Elves", setCode: "M12", cardNumber: "182"),
                XMageDeckCardEntry(amount: 4, cardName: "Birds of Paradise", setCode: "M12", cardNumber: "165"),
                XMageDeckCardEntry(amount: 4, cardName: "Arbor Elf", setCode: "M13", cardNumber: "160"),
                XMageDeckCardEntry(amount: 4, cardName: "Gladecover Scout", setCode: "M12", cardNumber: "178"),
                XMageDeckCardEntry(amount: 4, cardName: "Glistener Elf", setCode: "NPH", cardNumber: "111"),
                XMageDeckCardEntry(amount: 4, cardName: "Elvish Mystic", setCode: "M14", cardNumber: "169")
            ]
        } else {
            deck = [
                XMageDeckCardEntry(
                    amount: 60,
                    cardName: "Forest",
                    setCode: "M21",
                    cardNumber: "277"
                )
            ]
        }

        print("XMAGE_LIVE_TABLE_GAME_TYPE=\(gameType.name)")
        print("XMAGE_LIVE_TABLE_DECK_TYPE=\(deckType)")
        print("XMAGE_LIVE_TABLE_CREATE_REQUESTED=true")

        var mainRoomID: String?
        let tableID: String
        do {
            if verifyAIGame {
                let roomResult = try await session.invokeResult(
                    method: "serverGetMainRoomId",
                    arguments: []
                )
                guard let roomID = try roomResult.decodeUUIDResult() else {
                    throw AcceptanceFailure(message: "serverGetMainRoomId returned no main-room UUID for the AI table.")
                }
                mainRoomID = roomID
                print("XMAGE_LIVE_AI_PLAYER_TYPE=\(selectedAIPlayerType)")
                let matchOptions = XMageRPCMatchOptions(
                    name: tableName,
                    gameType: gameType.name,
                    deckType: deckType,
                    playerTypes: ["HUMAN", selectedAIPlayerType],
                    skillLevel: "CASUAL",
                    matchTimeLimit: "MIN__25",
                    matchBufferTime: "NONE",
                    mulliganType: "GAME_DEFAULT",
                    rated: false,
                    spectatorsAllowed: true,
                    limited: false,
                    multiPlayer: false,
                    winsNeeded: 2
                )
                _ = try await session.invokeResult(
                    method: "roomCreateTable",
                    arguments: [
                        .string(options.playerSessionID),
                        .uuid(roomID),
                        .matchOptions(matchOptions)
                    ]
                )

                let createDeadline = ProcessInfo.processInfo.systemUptime + 12
                var createdTableID: String?
                while ProcessInfo.processInfo.systemUptime < createDeadline {
                    let tables = try await session.listTables()
                    createdTableID = tables.first(where: { $0.tableName == tableName })?.tableId
                    if createdTableID != nil {
                        break
                    }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                guard let createdTableID, !createdTableID.isEmpty else {
                    throw AcceptanceFailure(message: "roomCreateTable was accepted, but the AI table did not appear in the main-room list within 12 seconds.")
                }
                tableID = createdTableID
            } else {
                tableID = try await session.createTable(
                    tableName: tableName,
                    gameType: gameType.name,
                    deckType: deckType,
                    password: nil,
                    playerSessionID: options.playerSessionID
                )
            }
        } catch {
            print("XMAGE_LIVE_TABLE_CREATE_RPC_FAILED=true")
            await inspectAndCleanupUnreportedTable(
                using: session,
                tableName: tableName,
                controllerName: options.username,
                playerSessionID: options.playerSessionID
            )
            throw error
        }
        guard !tableID.isEmpty else {
            throw AcceptanceFailure(message: "The server returned an empty UUID for the live acceptance table.")
        }
        print("XMAGE_LIVE_TABLE_CREATED=true")
        print("XMAGE_LIVE_TABLE_ID=\(tableID)")

        var joinAccepted = false
        var startedAIGameID: String?
        do {
            try await session.joinTable(
                tableID: tableID,
                playerName: options.username,
                deckName: deckName,
                author: options.username,
                cards: deck,
                sideboard: [],
                password: "",
                playerSessionID: options.playerSessionID
            )
            joinAccepted = true
            print("XMAGE_LIVE_TABLE_JOIN_RPC_ACCEPTED=true")

            let deadline = ProcessInfo.processInfo.systemUptime + 12
            var observedOwnerSeat = false
            while ProcessInfo.processInfo.systemUptime < deadline {
                let tables = try await session.listTables()
                if let table = tables.first(where: { $0.tableId == tableID }),
                   table.occupiedSeats.contains(where: {
                       $0.playerName?.caseInsensitiveCompare(options.username) == .orderedSame
                   }) {
                    observedOwnerSeat = true
                    break
                }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
            guard observedOwnerSeat else {
                throw AcceptanceFailure(
                    message: "The join RPC was accepted, but the table list did not show the authenticated player in a seat within 12 seconds (table \(tableID))."
                )
            }
            print("XMAGE_LIVE_TABLE_OWNER_SEAT_VERIFIED=true")

            if verifyAIGame {
                guard let roomID = mainRoomID else {
                    throw AcceptanceFailure(message: "The AI table did not retain its resolved main-room UUID.")
                }
                let aiDeck = XMageRPCDeckCardLists(
                    name: deckName + " AI",
                    author: "XMage Live Acceptance",
                    cards: deck,
                    sideboard: []
                )
                let aiJoin = try await session.invokeResult(
                    method: "roomJoinTable",
                    arguments: [
                        .string(options.playerSessionID),
                        .uuid(roomID),
                        .uuid(tableID),
                        .string(aiPlayerName),
                        .javaEnum(className: "mage.players.PlayerType", value: selectedAIPlayerType),
                        .integer(1),
                        .deckCardLists(aiDeck),
                        .string("")
                    ]
                )
                guard try aiJoin.decodeBooleanResult() == true else {
                    throw AcceptanceFailure(message: "roomJoinTable did not confirm the \(selectedAIPlayerType) seat.")
                }
                print("XMAGE_LIVE_AI_JOIN_RPC_ACCEPTED=true")

                let aiSeatDeadline = ProcessInfo.processInfo.systemUptime + 12
                var observedAISeat = false
                while ProcessInfo.processInfo.systemUptime < aiSeatDeadline {
                    let tables = try await session.listTables()
                    if let table = tables.first(where: { $0.tableId == tableID }),
                       table.occupiedSeats.contains(where: {
                           $0.playerName?.caseInsensitiveCompare(aiPlayerName) == .orderedSame
                       }) {
                        observedAISeat = true
                        break
                    }
                    try await Task.sleep(nanoseconds: 250_000_000)
                }
                guard observedAISeat else {
                    throw AcceptanceFailure(message: "The \(selectedAIPlayerType) join RPC succeeded, but the AI seat did not appear in the table list within 12 seconds.")
                }
                print("XMAGE_LIVE_AI_SEAT_VERIFIED=true")

                // There is no spectator in this flow, so initial prompt
                // automation can proceed as soon as the match starts.
                await mulliganResponses.markSpectatorReady()
                try await session.startMatch(
                    tableID: tableID,
                    playerSessionID: options.playerSessionID
                )
                print("XMAGE_LIVE_AI_MATCH_START_ACCEPTED=true")

                let callbackDeadline = ProcessInfo.processInfo.systemUptime + 15
                var callbackReady = try session.liveAcceptanceCallbackSocketReady()
                while !callbackReady && ProcessInfo.processInfo.systemUptime < callbackDeadline {
                    try await Task.sleep(nanoseconds: 10_000_000)
                    callbackReady = try session.liveAcceptanceCallbackSocketReady()
                }
                guard callbackReady else {
                    throw AcceptanceFailure(message: "The \(selectedAIPlayerType) match started, but the action-4 callback socket was not ready within 15 seconds.")
                }

                let gameDeadline = ProcessInfo.processInfo.systemUptime + 15
                var gameID = await startGameCapture.value()
                while gameID == nil && ProcessInfo.processInfo.systemUptime < gameDeadline {
                    try await Task.sleep(nanoseconds: 10_000_000)
                    gameID = await startGameCapture.value()
                }
                guard let gameID else {
                    throw AcceptanceFailure(message: "The AI match started, but no START_GAME callback with a game UUID was received.")
                }
                startedAIGameID = gameID
                print("XMAGE_LIVE_AI_START_GAME_RECEIVED=true")

                let joinDeadline = ProcessInfo.processInfo.systemUptime + 15
                var ownerJoinedGame = await gameJoinResponses.contains(options.username)
                while !ownerJoinedGame && ProcessInfo.processInfo.systemUptime < joinDeadline {
                    try await Task.sleep(nanoseconds: 10_000_000)
                    ownerJoinedGame = await gameJoinResponses.contains(options.username)
                }
                guard ownerJoinedGame else {
                    throw AcceptanceFailure(message: "START_GAME arrived, but the human owner did not complete MageServer.gameJoin within 15 seconds.")
                }
                print("XMAGE_LIVE_AI_OWNER_GAME_JOINED=true")

                let progressDeadline = ProcessInfo.processInfo.systemUptime + 120
                var progress = await aiGameProgress.snapshot()
                while !(progress.sawAIActivePlayerAtLaterTurn && progress.highestTurn >= 2)
                    && ProcessInfo.processInfo.systemUptime < progressDeadline {
                    try await Task.sleep(nanoseconds: 250_000_000)
                    progress = await aiGameProgress.snapshot()
                }
                print("XMAGE_LIVE_AI_CALLBACK_COUNT=\(progress.callbackCount)")
                print("XMAGE_LIVE_AI_HIGHEST_TURN=\(progress.highestTurn)")
                print("XMAGE_LIVE_AI_ACTIVE_PLAYER_OBSERVED=\(progress.sawAIActivePlayerAtLaterTurn)")
                print("XMAGE_LIVE_AI_PROMPT_KINDS=\(progress.promptKinds.joined(separator: ","))")
                guard progress.sawAIActivePlayer && progress.highestTurn >= 2 else {
                    throw AcceptanceFailure(
                        message: "The AI match did not reach turn 2 with \(selectedAIPlayerType) observed as active player within 120 seconds (callbacks=\(progress.callbackCount), turn=\(progress.highestTurn), ai_active_at_later_turn=\(progress.sawAIActivePlayerAtLaterTurn), prompts=\(progress.promptKinds.joined(separator: ",")))."
                    )
                }
                print("XMAGE_LIVE_AI_TURN_PROGRESS_PASSED=true")

                try await session.quitMatch(
                    gameID: gameID,
                    playerSessionID: options.playerSessionID
                )
                startedAIGameID = nil
                print("XMAGE_LIVE_AI_MATCH_QUIT_OK=true")
            } else if verifyPeerCallback {
                // A second player fills the duel. The owner then invokes the
                // stock matchStart RPC, which sends START_GAME to both users.
                var peerOptions = options
                let peerSuffix = String(runID.filter { $0.isNumber }.suffix(8))
                let peerIdentifier = peerSuffix.isEmpty
                    ? String(UUID().uuidString.prefix(8))
                    : peerSuffix
                peerOptions.username = "peer" + peerIdentifier
                peerOptions.transportSessionID = UUID().uuidString
                peerOptions.playerSessionID = UUID().uuidString
                peerOptions.restoreSessionID = nil
                peerOptions.leaseSessionID = UUID().uuidString
                peerOptions.leasePingerID = UUID().uuidString
                peerOptions.listenerID = UUID().uuidString
                peerOptions.userID = nil

                let peerUsername = peerOptions.username
                let peerPlayerSessionID = peerOptions.playerSessionID
                let peerSession = try XMageNativeSession(options: peerOptions)
                let peerEventPump = Task.detached(priority: .userInitiated) { () -> String? in
                    var selectedCombatKinds = Set<LiveCombatSelectionKind>()
                    var joinedGameIDs = Set<String>()
                    var answeredPromptIDs = Set<Int32>()
                    while !Task.isCancelled {
                        do {
                            if let failure = await spellTargetResponses.responseFailure() {
                                return failure
                            }
                            if let event = try peerSession.nextEvent() {
                                if event.eventKind.hasPrefix("prompt."),
                                   let promptGameID = await startGameCapture.value(),
                                   let failure = await reconnectPromptMonitor.record(
                                       username: peerUsername,
                                       gameID: promptGameID,
                                       eventGameID: event.objectID,
                                       methodName: event.methodName,
                                       eventKind: event.eventKind,
                                       fingerprint: Self.promptFingerprint(event),
                                       isAnsweredInitialPrompt: Self.isStartingPlayerPrompt(event)
                                           || Self.isMulliganPrompt(event)
                                   ) {
                                    return failure
                                }
                                if verifyPlayerActionPayloads,
                                   event.methodName == "VIEW_LIMITED_DECK" {
                                    await playerActionPayloadResponses.recordDeckViewCallback(peerUsername)
                                    print("XMAGE_LIVE_UUID_ACTION_DECK_VIEW_CALLBACK=true")
                                }
                                if verifyPlayerActionPayloads,
                                   event.methodName == "GAME_INFORM_PERSONAL",
                                   let payload = try? JSONSerialization.jsonObject(
                                       with: Data(event.payloadJSON.utf8)
                                   ) as? [String: Any],
                                   payload["message"] as? String == "That turn is not available for rollback." {
                                    await playerActionPayloadResponses.recordRollbackUnavailable(peerUsername)
                                    print("XMAGE_LIVE_INTEGER_ACTION_ROLLBACK_REJECTED=true")
                                }
                                if verifyPlayerActionPayloads,
                                   Self.isTajNarSwordsmithPrompt(event),
                                   await playerActionPayloadResponses.hasSwordsmithCast(peerUsername) {
                                    await playerActionPayloadResponses.recordUnexpectedSwordsmithPrompt(peerUsername)
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "Unexpected peer Taj-Nar GAME_ASK omitted its game UUID."
                                    }
                                    try await peerSession.sendPlayerBoolean(
                                        gameID: promptGameID,
                                        playerSessionID: peerPlayerSessionID,
                                        value: false
                                    )
                                    print("XMAGE_LIVE_STRING_ACTION_PROMPT_WAS_NOT_AUTO_ANSWERED=true")
                                }
                                if event.methodName == "START_GAME",
                                   let gameID = event.objectID,
                                   !gameID.isEmpty,
                                   joinedGameIDs.insert(gameID).inserted {
                                    try await peerSession.joinGame(
                                        gameID: gameID,
                                        playerSessionID: peerPlayerSessionID
                                    )
                                    await gameJoinResponses.record(peerUsername)
                                    if verifyPlayableCardCasts {
                                        try await peerSession.sendPlayerAction(
                                            .manaAutoPayment(enabled: true),
                                            gameID: gameID,
                                            playerSessionID: peerPlayerSessionID
                                        )
                                        if verifyPlayerActionPayloads {
                                            try await peerSession.sendPlayerAction(
                                                .autoAnswerByText(
                                                    message: PlayerActionPayloadResponses.swordsmithPrompt,
                                                    yes: false
                                                ),
                                                gameID: gameID,
                                                playerSessionID: peerPlayerSessionID
                                            )
                                            await playerActionPayloadResponses.recordGameActions(peerUsername)
                                            print("XMAGE_LIVE_NULL_AND_STRING_ACTIONS_SENT=true")
                                        }
                                    }
                                }
                                if autoKeepInitialHand {
                                    await mulliganResponses.recordCallback(
                                        peerUsername,
                                        summary: Self.promptDebugSummary(event)
                                    )
                                }
                                if autoKeepInitialHand,
                                   Self.isStartingPlayerPrompt(event),
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer starting-player prompt omitted its game UUID."
                                    }
                                    guard let targetID = Self.startingPlayerTargetID(event) else {
                                        return "The peer starting-player prompt did not contain a valid UUID in target_ids."
                                    }
                                    while !Task.isCancelled {
                                        if await mulliganResponses.isSpectatorReady() { break }
                                        try? await Task.sleep(nanoseconds: 10_000_000)
                                    }
                                    guard !Task.isCancelled else { return nil }
                                    if await mulliganResponses.claimStartingPlayerSelection() {
                                        try await peerSession.sendPlayerUUID(
                                            gameID: promptGameID,
                                            playerSessionID: peerPlayerSessionID,
                                            valueUUID: targetID
                                        )
                                        await mulliganResponses.recordStartingPlayerSelection()
                                    }
                                }
                                if autoKeepInitialHand,
                                   Self.isMulliganPrompt(event),
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer Mulligan prompt omitted its game UUID."
                                    }
                                    while !Task.isCancelled {
                                        if await mulliganResponses.isSpectatorReady() { break }
                                        try? await Task.sleep(nanoseconds: 10_000_000)
                                    }
                                    guard !Task.isCancelled else { return nil }
                                    try await peerSession.sendPlayerBoolean(
                                        gameID: promptGameID,
                                        playerSessionID: peerPlayerSessionID,
                                        value: false
                                    )
                                    await mulliganResponses.record(peerUsername)
                                }
                                if verifyPlayableCardCasts,
                                   event.methodName == "GAME_CHOOSE_ABILITY",
                                   event.eventKind == "prompt.choose_ability",
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer ability picker omitted its game UUID."
                                    }
                                    guard let abilityID = Self.nextCastAbilityID(event) else {
                                        return "The peer ability picker did not advertise a valid Cast ability UUID."
                                    }
                                    try await peerSession.sendPlayerUUID(
                                        gameID: promptGameID,
                                        playerSessionID: peerPlayerSessionID,
                                        valueUUID: abilityID
                                    )
                                    if await spellTargetResponses.isAwaitingTarget(for: peerUsername) {
                                        print("XMAGE_LIVE_RANCOR_CAST_ABILITY_SELECTED=true")
                                    } else {
                                        print("XMAGE_LIVE_CREATURE_CAST_ABILITY_SELECTED=true")
                                    }
                                }
                                if verifyFullTurnCombatProgression,
                                   Self.isCombatBlockTargetPrompt(event),
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer combat blocker target prompt omitted its game UUID."
                                    }
                                    guard let attackerID = Self.nextCombatBlockTargetID(event) else {
                                        return "The peer blocker target prompt did not advertise a valid attacking creature UUID."
                                    }
                                    try await peerSession.sendPlayerUUID(
                                        gameID: promptGameID,
                                        playerSessionID: peerPlayerSessionID,
                                        valueUUID: attackerID
                                    )
                                    await combatSelectionResponses.recordBlockedAttacker(peerUsername, attackerID: attackerID)
                                    print("XMAGE_LIVE_BLOCKED_ATTACKER_UUID_SENT=true")
                                }
                                if verifySpellTargetSelection,
                                   event.methodName == "GAME_TARGET",
                                   event.eventKind == "prompt.target",
                                   !Self.isStartingPlayerPrompt(event),
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer Rancor GAME_TARGET omitted its game UUID."
                                    }
                                    while !Task.isCancelled {
                                        if await mulliganResponses.isSpectatorReady() { break }
                                        try? await Task.sleep(nanoseconds: 10_000_000)
                                    }
                                    guard !Task.isCancelled else { return nil }
                                    if await spellTargetResponses.isAwaitingTarget(for: peerUsername) {
                                        guard let targetID = Self.nextSpellTargetID(event) else {
                                            return "The peer Rancor GAME_TARGET did not advertise an unchosen valid target UUID."
                                        }
                                        guard await spellTargetResponses.recordTarget(peerUsername, targetID: targetID) else {
                                            return "The peer Rancor target response could not be recorded for the active caster."
                                        }
                                        _ = Task.detached(priority: .userInitiated) {
                                            do {
                                                try await peerSession.sendPlayerUUID(
                                                    gameID: promptGameID,
                                                    playerSessionID: peerPlayerSessionID,
                                                    valueUUID: targetID
                                                )
                                                print("XMAGE_LIVE_RANCOR_TARGET_UUID_SENT=true")
                                            } catch {
                                                await spellTargetResponses.recordResponseFailure(
                                                    "Peer Rancor target UUID RPC failed: \(error.localizedDescription)"
                                                )
                                            }
                                        }
                                    }
                                }
                                if verifyPlayableCardCasts,
                                   Self.isCombatSelectionPrompt(event),
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer combat selection omitted its game UUID."
                                    }
                                    if verifyFullTurnCombatProgression {
                                        if !selectedCombatKinds.contains(.attackers),
                                           let attackerIDs = Self.nextAllAttackIDs(event) {
                                            guard await combatSelectionResponses.claimAllAttack(peerUsername, attackerIDs: attackerIDs) else {
                                                return "The peer All attack was already claimed or fewer than two attackers were advertised."
                                            }
                                            try await peerSession.sendPlayerString(
                                                gameID: promptGameID,
                                                playerSessionID: peerPlayerSessionID,
                                                value: "special"
                                            )
                                            selectedCombatKinds.insert(.attackers)
                                            print("XMAGE_LIVE_ALL_ATTACK_STRING_SENT=true")
                                        } else if let selection = Self.nextCombatSelection(event, alreadySelected: selectedCombatKinds) {
                                            guard selection.kind == .blockers else {
                                                return "The peer attacker prompt omitted the All attack special button."
                                            }
                                            try await peerSession.sendPlayerUUID(
                                                gameID: promptGameID,
                                                playerSessionID: peerPlayerSessionID,
                                                valueUUID: selection.uuid
                                            )
                                            selectedCombatKinds.insert(.blockers)
                                            await combatSelectionResponses.record(
                                                peerUsername,
                                                kind: .blockers,
                                                uuid: selection.uuid
                                            )
                                            print("XMAGE_LIVE_BLOCKER_UUID_SENT=true")
                                        } else {
                                            try await peerSession.sendPlayerBoolean(
                                                gameID: promptGameID,
                                                playerSessionID: peerPlayerSessionID,
                                                value: true
                                            )
                                        }
                                    } else if verifyCombatSelection,
                                              let selection = Self.nextCombatSelection(event, alreadySelected: selectedCombatKinds) {
                                        try await peerSession.sendPlayerUUID(
                                            gameID: promptGameID,
                                            playerSessionID: peerPlayerSessionID,
                                            valueUUID: selection.uuid
                                        )
                                        selectedCombatKinds.insert(selection.kind)
                                        await combatSelectionResponses.record(
                                            peerUsername,
                                            kind: selection.kind,
                                            uuid: selection.uuid
                                        )
                                    } else {
                                        try await peerSession.sendPlayerBoolean(
                                            gameID: promptGameID,
                                            playerSessionID: peerPlayerSessionID,
                                            value: true
                                        )
                                    }
                                }
                                if verifyPlayableCardCasts,
                                   Self.isPlayableCardPriorityPrompt(event),
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer playable-card GAME_SELECT omitted its game UUID."
                                    }
                                    while !Task.isCancelled {
                                        if await mulliganResponses.isSpectatorReady() { break }
                                        try? await Task.sleep(nanoseconds: 10_000_000)
                                    }
                                    guard !Task.isCancelled else { return nil }
                                    if verifyPlayerActionPayloads,
                                       let promptData = event.payloadJSON.data(using: .utf8),
                                       let payload = try? JSONSerialization.jsonObject(with: promptData) as? [String: Any],
                                       let gameView = payload["game_view"] as? [String: Any],
                                       gameView["turn"] as? Int == 1,
                                       await playerActionPayloadResponses.claimInitialPayloadActions(peerUsername) {
                                        guard let ownPlayerID = Self.playerIDForPrompt(event, username: peerUsername) else {
                                            return "The peer first-turn GAME_SELECT omitted the current player's UUID."
                                        }
                                        try await peerSession.sendPlayerAction(
                                            .rollbackTurns(1),
                                            gameID: promptGameID,
                                            playerSessionID: peerPlayerSessionID
                                        )
                                        await playerActionPayloadResponses.recordIntegerAction(peerUsername)
                                        try await peerSession.sendPlayerAction(
                                            .viewLimitedDeck(ofPlayerID: ownPlayerID),
                                            gameID: promptGameID,
                                            playerSessionID: peerPlayerSessionID
                                        )
                                        await playerActionPayloadResponses.recordUUIDAction(peerUsername)
                                        print("XMAGE_LIVE_INTEGER_AND_UUID_ACTIONS_SENT=true")
                                    }
                                    if verifyPlayerActionPayloads,
                                       await playerActionPayloadResponses.hasSwordsmithCast(peerUsername),
                                       Self.gameStackIsEmpty(event),
                                       await playerActionPayloadResponses.recordPostResolutionPriority(peerUsername) {
                                        print("XMAGE_LIVE_STRING_ACTION_POST_RESOLUTION_PRIORITY=true")
                                    }
                                    let creatureIDs = await playableCardCastResponses.cardIDs(for: peerUsername)
                                    let creaturesOnBattlefield = creatureIDs.filter {
                                        Self.gameViewHasPermanent(event, cardID: $0)
                                    }.count
                                    let requiredCreatureCount = (verifySpellTargetSelection || verifyFullTurnCombatProgression) ? 2 : 1
                                    if let action = Self.nextPlayableCardAction(
                                        event,
                                        creaturesAlreadyCast: creatureIDs.count,
                                        creaturesOnBattlefield: creaturesOnBattlefield,
                                        requiredCreatureCount: requiredCreatureCount,
                                        avoidFlyingCreature: verifyCombatSelection || verifySpellTargetSelection,
                                        allowRancor: verifySpellTargetSelection
                                    ) {
                                        switch action {
                                        case .land(let cardID):
                                            try await peerSession.sendPlayerUUID(
                                                gameID: promptGameID,
                                                playerSessionID: peerPlayerSessionID,
                                                valueUUID: cardID
                                            )
                                        case .creature(let cardID, let cardName):
                                            try await peerSession.sendPlayerUUID(
                                                gameID: promptGameID,
                                                playerSessionID: peerPlayerSessionID,
                                                valueUUID: cardID
                                            )
                                            await playableCardCastResponses.record(
                                                peerUsername,
                                                cardID: cardID,
                                                cardName: cardName
                                            )
                                            if verifyPlayerActionPayloads,
                                               cardName.caseInsensitiveCompare("Taj-Nar Swordsmith") == .orderedSame {
                                                await playerActionPayloadResponses.recordSwordsmithCast(peerUsername, cardID: cardID)
                                                print("XMAGE_LIVE_TAJ_NAR_SWORDSMITH_CAST_REQUESTED=true")
                                            }
                                        case .aura(let auraID, _):
                                            if await spellTargetResponses.claimCast(peerUsername, auraID: auraID) {
                                                try await peerSession.sendPlayerUUID(
                                                    gameID: promptGameID,
                                                    playerSessionID: peerPlayerSessionID,
                                                    valueUUID: auraID
                                                )
                                                print("XMAGE_LIVE_RANCOR_CAST_REQUESTED=true")
                                            } else {
                                                try await peerSession.sendPlayerBoolean(
                                                    gameID: promptGameID,
                                                    playerSessionID: peerPlayerSessionID,
                                                    value: false
                                                )
                                            }
                                        }
                                    } else {
                                        try await peerSession.sendPlayerBoolean(
                                            gameID: promptGameID,
                                            playerSessionID: peerPlayerSessionID,
                                            value: false
                                        )
                                    }
                                }
                                if verifyPlayableCardCasts,
                                   event.methodName == "GAME_PLAY_MANA",
                                   event.eventKind == "prompt.play_mana",
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer GAME_PLAY_MANA prompt omitted its game UUID."
                                    }
                                    guard let sourceID = Self.nextPlayableManaSource(event) else {
                                        return "The peer GAME_PLAY_MANA prompt did not expose exactly one valid mana-source UUID."
                                    }
                                    try await peerSession.sendPlayerUUID(
                                        gameID: promptGameID,
                                        playerSessionID: peerPlayerSessionID,
                                        valueUUID: sourceID
                                    )
                                    await playableCardCastResponses.recordManaSource(peerUsername, sourceID: sourceID)
                                }
                                if verifyGameSelectProgression,
                                   Self.isStockGameSelectPrompt(event),
                                   answeredPromptIDs.insert(event.messageID).inserted {
                                    guard let promptGameID = event.objectID, !promptGameID.isEmpty else {
                                        return "The peer GAME_SELECT prompt omitted its game UUID."
                                    }
                                    while !Task.isCancelled {
                                        if await mulliganResponses.isSpectatorReady() { break }
                                        try? await Task.sleep(nanoseconds: 10_000_000)
                                    }
                                    guard !Task.isCancelled else { return nil }
                                    try await peerSession.sendPlayerBoolean(
                                        gameID: promptGameID,
                                        playerSessionID: peerPlayerSessionID,
                                        value: false
                                    )
                                    await gameSelectResponses.record(peerUsername)
                                }
                            }
                        } catch {
                            return error.localizedDescription
                        }
                        try? await Task.sleep(nanoseconds: 10_000_000)
                    }
                    return nil
                }
                var keepPeerSessionAlive = false
                defer {
                    if !keepPeerSessionAlive {
                        peerEventPump.cancel()
                        deferredSessionShutdowns.schedule(peerSession)
                    }
                }
                print("XMAGE_LIVE_TABLE_PEER_LOGIN_OK=true")
                // Each session resolves its own main-room UUID before table RPCs.
                _ = try await peerSession.listTables()
                print("XMAGE_LIVE_TABLE_PEER_LOBBY_READY=true")

                do {
                    try await peerSession.joinTable(
                        tableID: tableID,
                        playerName: peerOptions.username,
                        deckName: deckName + " Peer",
                        author: peerOptions.username,
                        cards: deck,
                        sideboard: [],
                        password: "",
                        playerSessionID: peerOptions.playerSessionID
                    )
                    print("XMAGE_LIVE_TABLE_PEER_JOIN_RPC_ACCEPTED=true")

                    let peerDeadline = ProcessInfo.processInfo.systemUptime + 12
                    var observedPeerSeat = false
                    while ProcessInfo.processInfo.systemUptime < peerDeadline {
                        let tables = try await peerSession.listTables()
                        if let table = tables.first(where: { $0.tableId == tableID }),
                           table.occupiedSeats.contains(where: {
                               $0.playerName?.caseInsensitiveCompare(peerOptions.username) == .orderedSame
                           }) {
                            observedPeerSeat = true
                            break
                        }
                        try await Task.sleep(nanoseconds: 500_000_000)
                    }
                    guard observedPeerSeat else {
                        throw AcceptanceFailure(
                            message: "The peer join RPC was accepted, but the second player did not appear in a seat within 12 seconds (table \(tableID))."
                        )
                    }
                    print("XMAGE_LIVE_TABLE_PEER_SEAT_VERIFIED=true")

                    // Joining fills the seats but does not start an XMage match.
                    // The stock client sends MageServer.matchStart explicitly;
                    // startGame emits START_GAME and creates the real push
                    // callback needed to exercise the recovered action-4 socket.
                    try await session.startMatch(
                        tableID: tableID,
                        playerSessionID: options.playerSessionID
                    )
                    print("XMAGE_LIVE_TABLE_MATCH_START_ACCEPTED=true")

                    let callbackSocketDeadline = ProcessInfo.processInfo.systemUptime + 15
                    var callbackSocketReady = try session.liveAcceptanceCallbackSocketReady()
                    var lastObservedTableState = "NOT_OBSERVED"
                    var nextTableStatePoll = ProcessInfo.processInfo.systemUptime
                    while !callbackSocketReady,
                          ProcessInfo.processInfo.systemUptime < callbackSocketDeadline {
                        let now = ProcessInfo.processInfo.systemUptime
                        if now >= nextTableStatePoll {
                            do {
                                let tables = try await session.listTables()
                                if let liveTable = tables.first(where: { $0.tableId == tableID }) {
                                    lastObservedTableState = liveTable.tableState ?? "UNKNOWN"
                                } else {
                                    lastObservedTableState = "NOT_IN_MAIN_ROOM"
                                }
                                print("XMAGE_LIVE_TABLE_STATE_AFTER_MATCH_START=\(lastObservedTableState)")
                            } catch {
                                lastObservedTableState = "LIST_ERROR: \(error.localizedDescription)"
                                print("XMAGE_LIVE_TABLE_STATE_POLL_ERROR=\(error.localizedDescription)")
                            }
                            nextTableStatePoll = now + 0.5
                        }
                        try await Task.sleep(nanoseconds: 10_000_000)
                        callbackSocketReady = try session.liveAcceptanceCallbackSocketReady()
                    }
                    print("XMAGE_LIVE_TABLE_FINAL_STATE_AFTER_MATCH_START=\(lastObservedTableState)")
                    print("XMAGE_LIVE_ACTION4_SOCKET_READY=\(callbackSocketReady)")
                    guard callbackSocketReady else {
                        throw AcceptanceFailure(message: "MageServer.matchStart was accepted, but action-4 was not established within 15 seconds (last table state: \(lastObservedTableState)).")
                    }

                    let gameIDDeadline = ProcessInfo.processInfo.systemUptime + 15
                    var startedGameID = await startGameCapture.value()
                    while startedGameID == nil,
                          ProcessInfo.processInfo.systemUptime < gameIDDeadline {
                        try await Task.sleep(nanoseconds: 10_000_000)
                        startedGameID = await startGameCapture.value()
                    }
                    guard let startedGameID else {
                        throw AcceptanceFailure(message: "The callback socket opened after matchStart, but no START_GAME event with a game UUID was received.")
                    }
                    print("XMAGE_LIVE_START_GAME_ID=\(startedGameID)")

                    if verifyPeerCallback {
                        let joinDeadline = ProcessInfo.processInfo.systemUptime + 15
                        var ownerGameJoined = false
                        var peerGameJoined = false
                        while ProcessInfo.processInfo.systemUptime < joinDeadline {
                            ownerGameJoined = await gameJoinResponses.contains(options.username)
                            peerGameJoined = await gameJoinResponses.contains(peerOptions.username)
                            if ownerGameJoined && peerGameJoined { break }
                            try await Task.sleep(nanoseconds: 10_000_000)
                        }
                        guard ownerGameJoined && peerGameJoined else {
                            throw AcceptanceFailure(
                                message: "START_GAME was received, but gameJoin did not complete for both seated players (owner=\(ownerGameJoined), peer=\(peerGameJoined))."
                            )
                        }
                        print("XMAGE_LIVE_OWNER_GAME_JOIN_ACCEPTED=true")
                        print("XMAGE_LIVE_PEER_GAME_JOIN_ACCEPTED=true")
                    }

                    if autoKeepInitialHand && !verifySpectatorWatch {
                        await mulliganResponses.markSpectatorReady()
                    }

                    if verifySpectatorWatch {
                        try await verifyLiveSpectatorWatch(
                            tableID: tableID,
                            gameID: startedGameID,
                            ownerOptions: options,
                            peerName: peerOptions.username,
                            runID: runID,
                            verifyChat: verifySpectatorChat,
                            verifyGameUpdates: verifySpectatorGameUpdates,
                            verifyGameSelectProgression: verifyGameSelectProgression,
                            verifyPlayableCardCasts: verifyPlayableCardCasts,
                            verifyCombatSelection: verifyCombatSelection,
                            verifySpellTargetSelection: verifySpellTargetSelection,
                            verifyFullTurnCombatProgression: verifyFullTurnCombatProgression,
                            mulliganResponses: mulliganResponses,
                            gameSelectResponses: gameSelectResponses,
                            playableCardCastResponses: playableCardCastResponses,
                            combatSelectionResponses: combatSelectionResponses,
                            spellTargetResponses: spellTargetResponses,
                            chatSenderSession: peerSession
                        )
                    }
                    if verifyPlayerActionPayloads {
                        try await verifyLivePlayerActionPayloads(
                            playerActionPayloadResponses,
                            ownerName: options.username,
                            peerName: peerOptions.username
                        )
                    }

                    if keepGameActiveForReconnect {
                        let promptDeadline = ProcessInfo.processInfo.systemUptime + 25
                        var startingPlayerSelected = false
                        var ownerMulliganKept = false
                        var peerMulliganKept = false
                        while ProcessInfo.processInfo.systemUptime < promptDeadline {
                            startingPlayerSelected = await mulliganResponses.didSelectStartingPlayer()
                            ownerMulliganKept = await mulliganResponses.contains(options.username)
                            peerMulliganKept = await mulliganResponses.contains(peerOptions.username)
                            if startingPlayerSelected && ownerMulliganKept && peerMulliganKept {
                                break
                            }
                            try await Task.sleep(nanoseconds: 10_000_000)
                        }
                        guard startingPlayerSelected && ownerMulliganKept && peerMulliganKept else {
                            let diagnostics = await mulliganResponses.callbackDiagnostics()
                            throw AcceptanceFailure(
                                message: "Active-game reconnect setup did not resolve initial prompts before disconnect (starting_player=\(startingPlayerSelected), owner_mulligan=\(ownerMulliganKept), peer_mulligan=\(peerMulliganKept)). Player callbacks: \(diagnostics)"
                            )
                        }
                        print("XMAGE_LIVE_RECONNECT_INITIAL_PROMPTS_ANSWERED=true")
                        print("XMAGE_LIVE_STARTING_PLAYER_SELECTION_ACCEPTED=true")
                        print("XMAGE_LIVE_OWNER_MULLIGAN_KEPT=true")
                        print("XMAGE_LIVE_PEER_MULLIGAN_KEPT=true")
                        keepPeerSessionAlive = true
                        print("XMAGE_LIVE_ACTIVE_GAME_READY_FOR_RECONNECT=true")
                        return LiveActiveGame(
                            peerSession: peerSession,
                            peerEventPump: peerEventPump,
                            peerPlayerSessionID: peerOptions.playerSessionID,
                            ownerName: options.username,
                            peerName: peerOptions.username,
                            gameID: startedGameID,
                            tableID: tableID
                        )
                    }

                    // A running match must be left with MageServer.matchQuit;
                    // roomLeaveTableOrTournament is invalid after match start.
                    try await peerSession.quitMatch(
                        gameID: startedGameID,
                        playerSessionID: peerOptions.playerSessionID
                    )
                    print("XMAGE_LIVE_TABLE_PEER_MATCH_QUIT_OK=true")
                    try await session.quitMatch(
                        gameID: startedGameID,
                        playerSessionID: options.playerSessionID
                    )
                    print("XMAGE_LIVE_TABLE_OWNER_MATCH_QUIT_OK=true")

                    let gameEndDeadline = ProcessInfo.processInfo.systemUptime + 15
                    var gameEnded = false
                    while ProcessInfo.processInfo.systemUptime < gameEndDeadline {
                        let tables = try await session.listTables()
                        if let table = tables.first(where: { $0.tableId == tableID }) {
                            let state = (table.tableState ?? "UNKNOWN").uppercased()
                            print("XMAGE_LIVE_TABLE_STATE_AFTER_MATCH_QUIT=\(state)")
                            // XMage moves a best-of match into SIDEBOARDING
                            // after both players quit its current game. This is a
                            // valid completed-game state, not a failed quit.
                            if state == "FINISHED" || state == "SIDEBOARDING" {
                                gameEnded = true
                                break
                            }
                        } else {
                            print("XMAGE_LIVE_TABLE_STATE_AFTER_MATCH_QUIT=NOT_IN_MAIN_ROOM")
                            gameEnded = true
                            break
                        }
                        try await Task.sleep(nanoseconds: 250_000_000)
                    }
                    guard gameEnded else {
                        throw AcceptanceFailure(
                            message: "Both matchQuit RPCs returned, but table \(tableID) did not reach SIDEBOARDING, FINISHED, or leave the main-room list."
                        )
                    }
                    print("XMAGE_LIVE_MATCH_QUIT_STATE_VERIFIED=true")
                } catch {
                    // The owner created this table and owns cleanup. Avoid the
                    // lobby-only leave RPC after a match-start attempt.
                    throw AcceptanceFailure(
                        message: "Peer callback probe failed: \(error.localizedDescription). The owner will remove test table \(tableID)."
                    )
                }
            }
        } catch let error as XMageNativeSessionError {
            let primaryFailure = error.localizedDescription
            var cleanupFailure: String?
            if joinAccepted {
                if let startedAIGameID {
                    try? await session.quitMatch(
                        gameID: startedAIGameID,
                        playerSessionID: options.playerSessionID
                    )
                }
                // This is the table created by this acceptance run. Use the
                // authenticated owner's tableRemove to clean up its waiting or
                // active state; the lobby-only leave RPC is invalid after start.
                do {
                    try await cleanupAcceptedTable(session, tableID: tableID, playerSessionID: options.playerSessionID)
                } catch {
                    cleanupFailure = error.localizedDescription
                }
            } else if case .rpcRejected = error {
                do {
                    try await session.removeTable(
                        tableID: tableID,
                        playerSessionID: options.playerSessionID
                    )
                    print("XMAGE_LIVE_TABLE_REJECTED_CLEANUP_OK=true")
                } catch {
                    cleanupFailure = error.localizedDescription
                }
            } else {
                // Transport/server exceptions are ambiguous. Do not remove a
                // table whose join may already have succeeded on the server.
                print("XMAGE_LIVE_TABLE_JOIN_OUTCOME_AMBIGUOUS=true")
                print("XMAGE_LIVE_TABLE_REQUIRES_MANUAL_CLEANUP=\(tableID)")
            }
            if let cleanupFailure {
                throw AcceptanceFailure(
                    message: "Table workflow failed: \(primaryFailure). Cleanup also failed: \(cleanupFailure). Table \(tableID) may need manual cleanup."
                )
            }
            throw error
        } catch {
            let primaryFailure = error.localizedDescription
            var cleanupFailure: String?
            if joinAccepted {
                if let startedAIGameID {
                    try? await session.quitMatch(
                        gameID: startedAIGameID,
                        playerSessionID: options.playerSessionID
                    )
                }
                do {
                    try await cleanupAcceptedTable(session, tableID: tableID, playerSessionID: options.playerSessionID)
                } catch {
                    cleanupFailure = error.localizedDescription
                }
            } else {
                print("XMAGE_LIVE_TABLE_REQUIRES_MANUAL_CLEANUP=\(tableID)")
            }
            if let cleanupFailure {
                throw AcceptanceFailure(
                    message: "Table workflow failed: \(primaryFailure). Cleanup also failed: \(cleanupFailure). Table \(tableID) may need manual cleanup."
                )
            }
            throw error
        }

        try await cleanupAcceptedTable(
            session,
            tableID: tableID,
            playerSessionID: options.playerSessionID
        )
        print("XMAGE_LIVE_TABLE_ACCEPTANCE_PASSED=true")
        return nil
    }

    private static func verifyLiveSpectatorWatch(
        tableID: String,
        gameID: String,
        ownerOptions: XMageNativeConnectionOptions,
        peerName: String,
        runID: String,
        verifyChat: Bool,
        verifyGameUpdates: Bool,
        verifyGameSelectProgression: Bool,
        verifyPlayableCardCasts: Bool,
        verifyCombatSelection: Bool,
        verifySpellTargetSelection: Bool,
        verifyFullTurnCombatProgression: Bool,
        mulliganResponses: MulliganPromptResponses,
        gameSelectResponses: GameSelectPromptResponses,
        playableCardCastResponses: PlayableCardCastResponses,
        combatSelectionResponses: CombatSelectionResponses,
        spellTargetResponses: SpellTargetResponses,
        chatSenderSession: XMageNativeSession
    ) async throws {
        var watcherOptions = ownerOptions
        let suffix = String(runID.filter { $0.isNumber || $0.isLetter }.suffix(8))
        let identifier = suffix.isEmpty ? String(UUID().uuidString.prefix(8)) : suffix
        watcherOptions.username = "watch" + identifier
        watcherOptions.transportSessionID = UUID().uuidString
        watcherOptions.playerSessionID = UUID().uuidString
        watcherOptions.restoreSessionID = nil
        watcherOptions.leaseSessionID = UUID().uuidString
        watcherOptions.leasePingerID = UUID().uuidString
        watcherOptions.listenerID = UUID().uuidString
        watcherOptions.userID = nil

        let watcherSession = try XMageNativeSession(options: watcherOptions)
        var watcherShutdown = false
        defer {
            if !watcherShutdown {
                deferredSessionShutdowns.schedule(watcherSession)
            }
        }

        // Resolve the spectator's own room UUID before issuing roomWatchTable.
        _ = try await watcherSession.listTables()
        try await watcherSession.watchTable(
            tableID: tableID,
            playerSessionID: watcherOptions.playerSessionID
        )
        print("XMAGE_LIVE_SPECTATOR_WATCH_RPC_ACCEPTED=true")

        var previousMessageID: Int32?
        var observedCallbacks: [String] = []
        var watchGameID: String?
        let watchDeadline = ProcessInfo.processInfo.systemUptime + 15
        while watchGameID == nil, ProcessInfo.processInfo.systemUptime < watchDeadline {
            if let event = try watcherSession.nextEvent() {
                guard !event.methodName.isEmpty,
                      !event.eventKind.isEmpty,
                      !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Spectator watch delivered an incomplete callback.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Spectator callback message IDs were not strictly increasing.")
                }
                previousMessageID = event.messageID
                if observedCallbacks.count < 12 {
                    observedCallbacks.append("\(event.methodName)#\(event.messageID) object=\(event.objectID ?? "nil")")
                }
                if event.eventKind == "table.watch_game" || event.methodName == "WATCH_GAME" {
                    watchGameID = event.objectID
                }
            } else {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        guard let watchGameID else {
            throw AcceptanceFailure(
                message: "roomWatchTable was accepted, but no WATCH_GAME callback arrived within 15 seconds. Callbacks: \(observedCallbacks)."
            )
        }
        guard watchGameID == gameID else {
            throw AcceptanceFailure(
                message: "The spectator was directed to game \(watchGameID), not the active table's game \(gameID)."
            )
        }
        print("XMAGE_LIVE_SPECTATOR_WATCH_GAME_CALLBACK_RECEIVED=true")
        try await watcherSession.watchGame(
            gameID: watchGameID,
            playerSessionID: watcherOptions.playerSessionID
        )
        print("XMAGE_LIVE_SPECTATOR_GAME_WATCH_START_ACCEPTED=true")

        let snapshotDeadline = ProcessInfo.processInfo.systemUptime + 30
        var restoredGame = false
        while !restoredGame, ProcessInfo.processInfo.systemUptime < snapshotDeadline {
            if let event = try watcherSession.nextEvent() {
                guard !event.methodName.isEmpty,
                      !event.eventKind.isEmpty,
                      !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Spectator game watch delivered an incomplete callback.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Spectator callback message IDs were not strictly increasing.")
                }
                previousMessageID = event.messageID
                if observedCallbacks.count < 12 {
                    observedCallbacks.append("\(event.methodName)#\(event.messageID) object=\(event.objectID ?? "nil")")
                }
                guard event.methodName == "GAME_INIT", event.objectID == gameID else {
                    continue
                }
                guard let payload = try JSONSerialization.jsonObject(
                    with: Data(event.payloadJSON.utf8)
                ) as? [String: Any],
                      let initialFingerprint = GameUpdateFingerprint(payload: payload),
                      let players = payload["player_views"] as? [[String: Any]],
                      players.count >= 2 else {
                    throw AcceptanceFailure(message: "Spectator GAME_INIT did not contain a typed game snapshot with both player views.")
                }
                let playerNames = Set(
                    players.compactMap { $0["name"] as? String }
                        .map { $0.lowercased() }
                )
                guard playerNames.isSuperset(of: [
                    ownerOptions.username.lowercased(),
                    peerName.lowercased()
                ]) else {
                    throw AcceptanceFailure(message: "Spectator GAME_INIT did not restore both match participants: \(playerNames.sorted()).")
                }
                if verifyFullTurnCombatProgression {
                    guard let baseline = Self.liveCombatTurnBaseline(payload) else {
                        throw AcceptanceFailure(message: "Spectator GAME_INIT omitted turn, active player or player life values.")
                    }
                    await combatSelectionResponses.recordBaseline(baseline)
                }
                restoredGame = true
                print("XMAGE_LIVE_SPECTATOR_GAME_INIT_RECEIVED=true")
                print("XMAGE_LIVE_SPECTATOR_PLAYER_COUNT=\(players.count)")
                if verifyGameUpdates {
                    let updateResult = try await verifySpectatorGameUpdate(
                        watcherSession: watcherSession,
                        gameID: gameID,
                        ownerName: ownerOptions.username,
                        peerName: peerName,
                        initialFingerprint: initialFingerprint,
                        initialMessageID: event.messageID,
                        mulliganResponses: mulliganResponses,
                        verifyGameSelectProgression: verifyGameSelectProgression,
                        gameSelectResponses: gameSelectResponses,
                        verifyPlayableCardCasts: verifyPlayableCardCasts,
                        verifyCombatSelection: verifyCombatSelection,
                        verifySpellTargetSelection: verifySpellTargetSelection,
                        verifyFullTurnCombatProgression: verifyFullTurnCombatProgression,
                        playableCardCastResponses: playableCardCastResponses,
                        combatSelectionResponses: combatSelectionResponses,
                        spellTargetResponses: spellTargetResponses,
                        observedCallbacks: observedCallbacks
                    )
                    observedCallbacks = updateResult.observedCallbacks
                    previousMessageID = updateResult.previousMessageID
                }
            } else {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        guard restoredGame else {
            throw AcceptanceFailure(
                message: "gameWatchStart was accepted, but the spectator did not receive GAME_INIT for active game \(gameID) within 30 seconds. Callbacks: \(observedCallbacks)."
            )
        }
        print("XMAGE_LIVE_SPECTATOR_WATCH_ACCEPTANCE_PASSED=true")

        if verifyChat {
            let watcherChatID = try await watcherSession.gameChatID(gameID: gameID)
            let senderChatID = try await chatSenderSession.gameChatID(gameID: gameID)
            guard watcherChatID == senderChatID else {
                throw AcceptanceFailure(
                    message: "The spectator and seated player resolved different game chat UUIDs."
                )
            }
            print("XMAGE_LIVE_SPECTATOR_GAME_CHAT_LOOKUP_OK=true")

            try await watcherSession.joinChat(chatID: watcherChatID)
            print("XMAGE_LIVE_SPECTATOR_CHAT_JOIN_ACCEPTED=true")
            // chatJoin is dispatched on the server call executor. Give that
            // independent task a brief head start before the sender broadcasts.
            try await Task.sleep(nanoseconds: 250_000_000)

            let marker = "XMAGE_SPECTATOR_CHAT_" + identifier
            try await chatSenderSession.sendChatMessage(chatID: senderChatID, message: marker)
            print("XMAGE_LIVE_SPECTATOR_CHAT_MESSAGE_SENT=true")

            let chatDeadline = ProcessInfo.processInfo.systemUptime + 20
            var receivedChat = false
            while !receivedChat, ProcessInfo.processInfo.systemUptime < chatDeadline {
                if let event = try watcherSession.nextEvent() {
                    guard !event.methodName.isEmpty,
                          !event.eventKind.isEmpty,
                          !event.rawWireBytes.isEmpty else {
                        throw AcceptanceFailure(message: "Spectator chat delivered an incomplete callback.")
                    }
                    if let previousMessageID, event.messageID <= previousMessageID {
                        throw AcceptanceFailure(message: "Spectator callback message IDs were not strictly increasing during chat acceptance.")
                    }
                    previousMessageID = event.messageID
                    if observedCallbacks.count < 16 {
                        observedCallbacks.append("\(event.methodName)#\(event.messageID) object=\(event.objectID ?? "nil")")
                    }
                    guard event.methodName == "CHATMESSAGE",
                          event.eventKind == "message.chat" else {
                        continue
                    }
                    guard let payload = try JSONSerialization.jsonObject(
                        with: Data(event.payloadJSON.utf8)
                    ) as? [String: Any],
                          payload["type"] as? String == "chat_message" else {
                        throw AcceptanceFailure(message: "CHATMESSAGE did not contain the typed chat-message projection.")
                    }
                    guard payload["message"] as? String == marker else {
                        continue
                    }
                    let sender = (payload["username"] as? String ?? "").lowercased()
                    guard sender == peerName.lowercased() else {
                        throw AcceptanceFailure(
                            message: "Spectator received the marker from unexpected chat user \(sender)."
                        )
                    }
                    receivedChat = true
                    print("XMAGE_LIVE_SPECTATOR_CHAT_MESSAGE_RECEIVED=true")
                } else {
                    try await Task.sleep(nanoseconds: 10_000_000)
                }
            }

            guard receivedChat else {
                throw AcceptanceFailure(
                    message: "The spectator joined the game chat, but did not receive the seated player's marker message within 20 seconds. Callbacks: \(observedCallbacks)."
                )
            }
            try await watcherSession.leaveChat(chatID: watcherChatID)
            print("XMAGE_LIVE_SPECTATOR_CHAT_LEAVE_ACCEPTED=true")
            print("XMAGE_LIVE_SPECTATOR_CHAT_ACCEPTANCE_PASSED=true")
        }

        try await watcherSession.shutdownAsync()
        watcherShutdown = true
        print("XMAGE_LIVE_SPECTATOR_LOGOUT_OK=true")
    }

    private static func verifySpectatorGameUpdate(
        watcherSession: XMageNativeSession,
        gameID: String,
        ownerName: String,
        peerName: String,
        initialFingerprint: GameUpdateFingerprint,
        initialMessageID: Int32,
        mulliganResponses: MulliganPromptResponses,
        verifyGameSelectProgression: Bool,
        gameSelectResponses: GameSelectPromptResponses,
        verifyPlayableCardCasts: Bool,
        verifyCombatSelection: Bool,
        verifySpellTargetSelection: Bool,
        verifyFullTurnCombatProgression: Bool,
        playableCardCastResponses: PlayableCardCastResponses,
        combatSelectionResponses: CombatSelectionResponses,
        spellTargetResponses: SpellTargetResponses,
        observedCallbacks initialCallbacks: [String]
    ) async throws -> SpectatorGameUpdateResult {
        var observedCallbacks = initialCallbacks
        var previousMessageID: Int32? = initialMessageID
        await mulliganResponses.markSpectatorReady()
        print("XMAGE_LIVE_SPECTATOR_BASELINE_CAPTURED_BEFORE_MULLIGAN=true")
        let promptDeadline = ProcessInfo.processInfo.systemUptime + 25
        var ownerAnswered = false
        var peerAnswered = false
        while ProcessInfo.processInfo.systemUptime < promptDeadline {
            ownerAnswered = await mulliganResponses.contains(ownerName)
            peerAnswered = await mulliganResponses.contains(peerName)
            if ownerAnswered && peerAnswered { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard ownerAnswered && peerAnswered else {
            let startingPlayerSelected = await mulliganResponses.didSelectStartingPlayer()
            let diagnostics = await mulliganResponses.callbackDiagnostics()
            throw AcceptanceFailure(
                message: "Did not receive and answer the initial Mulligan GAME_ASK from both seated players (owner=\(ownerAnswered), peer=\(peerAnswered), starting_player_selected=\(startingPlayerSelected)). Player callbacks: \(diagnostics)"
            )
        }
        let startingPlayerSelected = await mulliganResponses.didSelectStartingPlayer()
        print("XMAGE_LIVE_STARTING_PLAYER_SELECTION_ACCEPTED=\(startingPlayerSelected)")
        print("XMAGE_LIVE_OWNER_MULLIGAN_KEPT=true")
        print("XMAGE_LIVE_PEER_MULLIGAN_KEPT=true")

        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let event = try watcherSession.nextEvent() {
                guard !event.methodName.isEmpty,
                      !event.eventKind.isEmpty,
                      !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Spectator game update delivered an incomplete callback.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Spectator callback message IDs were not strictly increasing during game-update acceptance.")
                }
                previousMessageID = event.messageID
                if observedCallbacks.count < 24 {
                    observedCallbacks.append("\(event.methodName)#\(event.messageID) object=\(event.objectID ?? "nil")")
                }
                guard event.methodName == "GAME_UPDATE",
                      event.eventKind == "update.game_snapshot",
                      event.objectID == gameID else {
                    continue
                }
                guard let payload = try JSONSerialization.jsonObject(
                    with: Data(event.payloadJSON.utf8)
                ) as? [String: Any],
                      let updated = GameUpdateFingerprint(payload: payload) else {
                    throw AcceptanceFailure(message: "Spectator GAME_UPDATE did not contain a typed game snapshot.")
                }
                let changedFields = updated.changedFields(from: initialFingerprint)
                guard !changedFields.isEmpty else {
                    continue
                }
                guard event.messageID > initialMessageID else {
                    throw AcceptanceFailure(message: "Spectator GAME_UPDATE did not follow the GAME_INIT callback.")
                }
                print("XMAGE_LIVE_SPECTATOR_GAME_UPDATE_RECEIVED=true")
                print("XMAGE_LIVE_SPECTATOR_GAME_UPDATE_FIELDS_CHANGED=\(changedFields.joined(separator: ","))")
                print("XMAGE_LIVE_SPECTATOR_GAME_UPDATE_ACCEPTANCE_PASSED=true")
                if verifyGameSelectProgression {
                    return try await verifySpectatorGameSelectProgression(
                        watcherSession: watcherSession,
                        gameID: gameID,
                        baseline: updated,
                        initialMessageID: event.messageID,
                        gameSelectResponses: gameSelectResponses,
                        observedCallbacks: observedCallbacks,
                        previousMessageID: previousMessageID
                    )
                }
                if verifyPlayableCardCasts {
                    let castResult = try await verifySpectatorPlayableCardCasts(
                        watcherSession: watcherSession,
                        gameID: gameID,
                        ownerName: ownerName,
                        peerName: peerName,
                        playableCardCastResponses: playableCardCastResponses,
                        mulliganResponses: mulliganResponses,
                        verifySpellTargetSelection: verifySpellTargetSelection,
                        verifyFullTurnCombatProgression: verifyFullTurnCombatProgression,
                        spellTargetResponses: spellTargetResponses,
                        observedCallbacks: observedCallbacks,
                        previousMessageID: previousMessageID
                    )
                    if verifyFullTurnCombatProgression {
                        return try await verifySpectatorFullTurnCombat(
                            watcherSession: watcherSession,
                            gameID: gameID,
                            ownerName: ownerName,
                            peerName: peerName,
                            combatSelectionResponses: combatSelectionResponses,
                            observedCallbacks: castResult.observedCallbacks,
                            previousMessageID: castResult.previousMessageID
                        )
                    }
                    if verifyFullTurnCombatProgression {
                        return try await verifySpectatorFullTurnCombat(
                            watcherSession: watcherSession,
                            gameID: gameID,
                            ownerName: ownerName,
                            peerName: peerName,
                            combatSelectionResponses: combatSelectionResponses,
                            observedCallbacks: castResult.observedCallbacks,
                            previousMessageID: castResult.previousMessageID
                        )
                    }
                    if verifyCombatSelection {
                        return try await verifySpectatorCombatSelection(
                            watcherSession: watcherSession,
                            gameID: gameID,
                            combatSelectionResponses: combatSelectionResponses,
                            observedCallbacks: castResult.observedCallbacks,
                            previousMessageID: castResult.previousMessageID
                        )
                    }
                    return castResult
                }
                return SpectatorGameUpdateResult(
                    previousMessageID: previousMessageID,
                    observedCallbacks: observedCallbacks
                )
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw AcceptanceFailure(
            message: "Both seated players kept their initial hands, but the spectator did not receive a changed GAME_UPDATE snapshot for game \(gameID) within 30 seconds."
        )
    }

    private static func verifySpectatorGameSelectProgression(
        watcherSession: XMageNativeSession,
        gameID: String,
        baseline initialFingerprint: GameUpdateFingerprint,
        initialMessageID: Int32,
        gameSelectResponses: GameSelectPromptResponses,
        observedCallbacks initialCallbacks: [String],
        previousMessageID initialPreviousMessageID: Int32?
    ) async throws -> SpectatorGameUpdateResult {
        var observedCallbacks = initialCallbacks
        var previousMessageID = initialPreviousMessageID
        let responseDeadline = ProcessInfo.processInfo.systemUptime + 30
        var responseCount = await gameSelectResponses.totalCount()
        while responseCount == 0, ProcessInfo.processInfo.systemUptime < responseDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
            responseCount = await gameSelectResponses.totalCount()
        }
        guard responseCount > 0 else {
            let diagnostics = await gameSelectResponses.diagnostics()
            throw AcceptanceFailure(
                message: "No seated player received a GAME_SELECT prompt after Mulligan. Prompt responses: \(diagnostics)."
            )
        }
        print("XMAGE_LIVE_GAME_SELECT_FALSE_RESPONSES=\(responseCount)")
        let baseline = initialFingerprint
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let event = try watcherSession.nextEvent() {
                guard !event.methodName.isEmpty,
                      !event.eventKind.isEmpty,
                      !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Spectator GAME_SELECT progression delivered an incomplete callback.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Spectator callback message IDs were not strictly increasing during GAME_SELECT progression.")
                }
                previousMessageID = event.messageID
                if observedCallbacks.count < 36 {
                    observedCallbacks.append("\(event.methodName)#\(event.messageID) object=\(event.objectID ?? "nil")")
                }
                guard event.methodName == "GAME_UPDATE",
                      event.eventKind == "update.game_snapshot",
                      event.objectID == gameID,
                      let payload = try JSONSerialization.jsonObject(
                        with: Data(event.payloadJSON.utf8)
                      ) as? [String: Any],
                      let updated = GameUpdateFingerprint(payload: payload) else {
                    continue
                }
                let changedFields = updated.changedFields(from: baseline)
                guard !changedFields.isEmpty else { continue }
                guard event.messageID > initialMessageID else {
                    throw AcceptanceFailure(message: "Post-GAME_SELECT update did not follow the initial spectator update.")
                }
                print("XMAGE_LIVE_SPECTATOR_POST_GAME_SELECT_UPDATE=true")
                print("XMAGE_LIVE_SPECTATOR_POST_GAME_SELECT_FIELDS_CHANGED=\(changedFields.joined(separator: ","))")
                print("XMAGE_LIVE_GAME_SELECT_PROGRESSION_ACCEPTANCE_PASSED=true")
                return SpectatorGameUpdateResult(
                    previousMessageID: previousMessageID,
                    observedCallbacks: observedCallbacks
                )
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw AcceptanceFailure(
            message: "Players sent GAME_SELECT Boolean-false responses, but the spectator did not receive a subsequent changed same-game GAME_UPDATE within 45 seconds."
        )
    }

    private static func isStockGameSelectPrompt(_ event: XMageNativeEvent) -> Bool {
        guard event.methodName == "GAME_SELECT",
              event.eventKind == "prompt.select",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return payload["type"] as? String == "game_message"
    }

    private static func isPlayableCardPriorityPrompt(_ event: XMageNativeEvent) -> Bool {
        guard event.methodName == "GAME_SELECT",
              event.eventKind == "prompt.select",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message",
              let gameView = payload["game_view"] as? [String: Any],
              gameView["phase"] as? String != nil else {
            return false
        }
        let message = payload["message"] as? String ?? ""
        guard message == "Play spells and abilities"
                || message == "Play instants and activated abilities" else {
            return false
        }
        let options = payload["options_entries"] as? [[String: Any]] ?? []
        return !options.contains { entry in
            let key = entry["key_text"] as? String
            return key == "possibleAttackers" || key == "possibleBlockers"
        }
    }

    private static func playerIDForPrompt(
        _ event: XMageNativeEvent,
        username: String
    ) -> String? {
        guard event.methodName == "GAME_SELECT",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let gameView = payload["game_view"] as? [String: Any],
              let players = gameView["player_views"] as? [[String: Any]],
              let player = players.first(where: {
                  ($0["name"] as? String)?.caseInsensitiveCompare(username) == .orderedSame
              }),
              let id = player["player_id"] as? String,
              UUID(uuidString: id) != nil else {
            return nil
        }
        return id
    }

    private static func isTajNarSwordsmithPrompt(_ event: XMageNativeEvent) -> Bool {
        guard event.methodName == "GAME_ASK",
              event.eventKind == "prompt.ask",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return payload["message"] as? String == PlayerActionPayloadResponses.swordsmithPrompt
    }

    private static func gameStackIsEmpty(_ event: XMageNativeEvent) -> Bool {
        guard let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let gameView = payload["game_view"] as? [String: Any],
              let stack = gameView["stack_cards"] as? [String: Any],
              let entries = stack["entries"] as? [[String: Any]] else {
            return false
        }
        return entries.isEmpty
    }

    private static func nextCombatSelection(
        _ event: XMageNativeEvent,
        alreadySelected: Set<LiveCombatSelectionKind>
    ) -> (kind: LiveCombatSelectionKind, uuid: String)? {
        guard event.methodName == "GAME_SELECT",
              event.eventKind == "prompt.select",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message",
              let options = payload["options_entries"] as? [[String: Any]] else {
            return nil
        }

        let candidates = options.compactMap { entry -> (LiveCombatSelectionKind, [Any])? in
            guard let key = entry["key_text"] as? String,
                  let kind = LiveCombatSelectionKind(rawValue: key),
                  let values = entry["value_uuids"] as? [Any] else {
                return nil
            }
            return (kind, values)
        }
        guard candidates.count == 1,
              let (kind, values) = candidates.first,
              !alreadySelected.contains(kind) else {
            return nil
        }

        var selectedIDs = Set<String>()
        let players = (payload["game_view"] as? [String: Any])?["player_views"] as? [[String: Any]] ?? []
        for player in players {
            for permanent in player["battlefield_permanents"] as? [[String: Any]] ?? [] {
                guard let id = permanent["key_uuid"] as? String,
                      let card = permanent["card"] as? [String: Any],
                      card["is_selected"] as? Bool == true else {
                    continue
                }
                selectedIDs.insert(id.lowercased())
            }
        }

        var seen = Set<String>()
        for rawValue in values {
            guard let uuid = rawValue as? String,
                  UUID(uuidString: uuid) != nil else {
                continue
            }
            let normalized = uuid.lowercased()
            guard seen.insert(normalized).inserted,
                  !selectedIDs.contains(normalized) else {
                continue
            }
            return (kind, uuid)
        }
        return nil
    }

    private static func nextAllAttackIDs(_ event: XMageNativeEvent) -> [String]? {
        guard event.methodName == "GAME_SELECT",
              event.eventKind == "prompt.select",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message",
              let options = payload["options_entries"] as? [[String: Any]] else {
            return nil
        }
        let specialButton = options.first(where: { $0["key_text"] as? String == "specialButton" })?["value_string"] as? String
        guard specialButton?.caseInsensitiveCompare("All attack") == .orderedSame,
              let rawIDs = options.first(where: { $0["key_text"] as? String == "possibleAttackers" })?["value_uuids"] as? [Any] else {
            return nil
        }
        var seen = Set<String>()
        let ids = rawIDs.compactMap { value -> String? in
            guard let id = value as? String, UUID(uuidString: id) != nil,
                  seen.insert(id.lowercased()).inserted else {
                return nil
            }
            return id
        }
        return ids.count >= 2 ? ids : nil
    }

    private static func isCombatBlockTargetPrompt(_ event: XMageNativeEvent) -> Bool {
        guard event.methodName == "GAME_TARGET",
              event.eventKind == "prompt.target",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = payload["message"] as? String else {
            return false
        }
        return message.lowercased().hasPrefix("select attacker to block")
    }

    private static func nextCombatBlockTargetID(_ event: XMageNativeEvent) -> String? {
        guard isCombatBlockTargetPrompt(event) else { return nil }
        return nextSpellTargetID(event)
    }

    private static func liveCombatTurnBaseline(_ payload: [String: Any]) -> LiveCombatTurnBaseline? {
        guard let turn = payload["turn"] as? Int,
              let activePlayerName = payload["active_player_name"] as? String,
              let players = payload["player_views"] as? [[String: Any]] else {
            return nil
        }
        let lifeByPlayer = Dictionary(
            uniqueKeysWithValues: players.compactMap { player -> (String, Int)? in
                guard let name = player["name"] as? String,
                      let life = player["life"] as? Int else {
                    return nil
                }
                return (name.lowercased(), life)
            }
        )
        guard lifeByPlayer.count >= 2 else { return nil }
        return LiveCombatTurnBaseline(
            turn: turn,
            activePlayerName: activePlayerName,
            lifeByPlayer: lifeByPlayer
        )
    }

    private static func isCombatSelectionPrompt(_ event: XMageNativeEvent) -> Bool {
        guard event.methodName == "GAME_SELECT",
              event.eventKind == "prompt.select",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message",
              let options = payload["options_entries"] as? [[String: Any]] else {
            return false
        }
        let selectionCount = options.filter { entry in
            let key = entry["key_text"] as? String
            return key == "possibleAttackers" || key == "possibleBlockers"
        }.count
        return selectionCount == 1
    }

    private static func nextPlayableManaSource(_ event: XMageNativeEvent) -> String? {
        guard event.methodName == "GAME_PLAY_MANA",
              event.eventKind == "prompt.play_mana",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message",
              let gameView = payload["game_view"] as? [String: Any],
              let playable = gameView["can_play_objects"] as? [String: Any],
              let entries = playable["entries"] as? [[String: Any]] else {
            return nil
        }

        var seen = Set<String>()
        let sources = entries.compactMap { entry -> String? in
            guard let id = entry["key_uuid"] as? String,
                  UUID(uuidString: id) != nil,
                  seen.insert(id.lowercased()).inserted,
                  let stats = entry["stats"] as? [String: Any],
                  let abilities = stats["basic_mana_abilities"] as? [Any],
                  abilities.contains(where: { $0 is [String: Any] }) else {
                return nil
            }
            return id
        }
        // The server has already restricted this map to sources legal for
        // the current payment. Any one of them is a valid next choice.
        return sources.first
    }

    private static func nextPlayableCardAction(
        _ event: XMageNativeEvent,
        creaturesAlreadyCast: Int,
        creaturesOnBattlefield: Int,
        requiredCreatureCount: Int,
        avoidFlyingCreature: Bool = false,
        allowRancor: Bool = false
    ) -> LivePlayableCardAction? {
        guard event.methodName == "GAME_SELECT",
              event.eventKind == "prompt.select",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message",
              let gameView = payload["game_view"] as? [String: Any],
              gameView["phase"] as? String == "PRECOMBAT_MAIN",
              let hand = gameView["my_hand"] as? [String: Any],
              let handEntries = hand["entries"] as? [[String: Any]],
              let playable = gameView["can_play_objects"] as? [String: Any],
              let playableEntries = playable["entries"] as? [[String: Any]] else {
            return nil
        }

        var handNames: [String: String] = [:]
        var creatureIDs = Set<String>()
        for entry in handEntries {
            guard let id = entry["key_uuid"] as? String,
                  UUID(uuidString: id) != nil,
                  let card = entry["card"] as? [String: Any] else {
                continue
            }
            let normalizedID = id.lowercased()
            let name = (card["display_name"] as? String)
                ?? (card["display_full_name"] as? String)
                ?? (card["name"] as? String)
            if let name, !name.isEmpty {
                handNames[normalizedID] = name
            }
            let cardTypes = card["card_types"] as? [Any] ?? []
            if cardTypes.contains(where: {
                ($0 as? String)?.caseInsensitiveCompare("CREATURE") == .orderedSame
            }) {
                creatureIDs.insert(normalizedID)
            }
        }
        guard !handNames.isEmpty else { return nil }

        var landID: String?
        var creature: (id: String, name: String)?
        var aura: (id: String, name: String)?
        for entry in playableEntries {
            guard let id = entry["key_uuid"] as? String,
                  UUID(uuidString: id) != nil,
                  handNames[id.lowercased()] != nil,
                  let stats = entry["stats"] as? [String: Any] else {
                continue
            }
            let playAbilities = stats["basic_play_abilities"] as? [Any] ?? []
            if !playAbilities.isEmpty {
                landID = id
                break
            }
            let castAbilities = stats["basic_cast_abilities"] as? [Any] ?? []
            guard !castAbilities.isEmpty, let name = handNames[id.lowercased()] else {
                continue
            }
            if creaturesAlreadyCast < requiredCreatureCount,
               creaturesOnBattlefield == creaturesAlreadyCast,
               creature == nil,
               creatureIDs.contains(id.lowercased()),
               !(avoidFlyingCreature && name == "Birds of Paradise") {
                creature = (id, name)
            } else if allowRancor,
                      creaturesAlreadyCast >= requiredCreatureCount,
                      creaturesOnBattlefield >= requiredCreatureCount,
                      aura == nil,
                      name.caseInsensitiveCompare("Rancor") == .orderedSame {
                aura = (id, name)
            }
        }
        if let landID { return .land(landID) }
        if let creature { return .creature(creature.id, creature.name) }
        if let aura { return .aura(aura.id, aura.name) }
        return nil
    }

    private static func verifySpectatorCombatSelection(
        watcherSession: XMageNativeSession,
        gameID: String,
        combatSelectionResponses: CombatSelectionResponses,
        observedCallbacks initialCallbacks: [String],
        previousMessageID initialPreviousMessageID: Int32?
    ) async throws -> SpectatorGameUpdateResult {
        var observedCallbacks = initialCallbacks
        var previousMessageID = initialPreviousMessageID
        let deadline = ProcessInfo.processInfo.systemUptime + 90

        while ProcessInfo.processInfo.systemUptime < deadline {
            let attackerID = await combatSelectionResponses.selectedUUIDs(for: .attackers).first
            let blockerID = await combatSelectionResponses.selectedUUIDs(for: .blockers).first
            if let event = try watcherSession.nextEvent() {
                guard !event.methodName.isEmpty,
                      !event.eventKind.isEmpty,
                      !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Spectator combat verification received an incomplete callback.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Spectator callback message IDs were not strictly increasing during combat verification.")
                }
                previousMessageID = event.messageID
                if observedCallbacks.count < 64 {
                    observedCallbacks.append("\(event.methodName)#\(event.messageID) object=\(event.objectID ?? "nil")")
                }
                guard event.methodName == "GAME_UPDATE",
                      event.eventKind == "update.game_snapshot",
                      event.objectID == gameID,
                      let attackerID,
                      let blockerID,
                      let payload = try JSONSerialization.jsonObject(
                        with: Data(event.payloadJSON.utf8)
                      ) as? [String: Any],
                      payload["type"] as? String == "game_snapshot" else {
                    continue
                }
                if Self.spectatorCombatGroupContains(payload, attackerID: attackerID, blockerID: blockerID) {
                    print("XMAGE_LIVE_ATTACKER_UUID_SELECTED=true")
                    print("XMAGE_LIVE_BLOCKER_UUID_SELECTED=true")
                    print("XMAGE_LIVE_SPECTATOR_COMBAT_GROUP_VERIFIED=true")
                    print("XMAGE_LIVE_COMBAT_SELECTION_ACCEPTANCE_PASSED=true")
                    return SpectatorGameUpdateResult(
                        previousMessageID: previousMessageID,
                        observedCallbacks: observedCallbacks
                    )
                }
            } else {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        throw AcceptanceFailure(
            message: "Live combat did not expose a spectator combat group containing the exact selected attacker and blocker UUIDs within 90 seconds. Selections: \(await combatSelectionResponses.diagnostics())."
        )
    }

    private static func spectatorCombatGroupContains(
        _ payload: [String: Any],
        attackerID: String,
        blockerID: String
    ) -> Bool {
        guard let rawGroups = payload["combat_groups"] as? [Any] else { return false }
        return rawGroups.compactMap { $0 as? [String: Any] }.contains { group in
            func contains(_ id: String, in key: String) -> Bool {
                let entries = (group[key] as? [String: Any])?["entries"] as? [[String: Any]] ?? []
                return entries.contains {
                    ($0["key_uuid"] as? String)?.caseInsensitiveCompare(id) == .orderedSame
                }
            }
            return contains(attackerID, in: "attackers") && contains(blockerID, in: "blockers")
        }
    }

    private static func verifyPlayerActionPayloads(
        _ responses: PlayerActionPayloadResponses,
        ownerName: String,
        peerName: String
    ) async throws {
        let names = [ownerName, peerName]
        let deadline = ProcessInfo.processInfo.systemUptime + 180
        while ProcessInfo.processInfo.systemUptime < deadline {
            if await responses.hasUnexpectedPrompt() {
                throw AcceptanceFailure(
                    message: "Taj-Nar Swordsmith's optional ETB prompt reached GAME_ASK despite the configured String auto-answer. Actions: \(await responses.diagnostics())."
                )
            }
            if await responses.isComplete(for: names) {
                print("XMAGE_LIVE_NULL_PLAYER_ACTION_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_INTEGER_PLAYER_ACTION_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_UUID_PLAYER_ACTION_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_STRING_PLAYER_ACTION_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_PLAYER_ACTION_PAYLOAD_ACCEPTANCE_PASSED=true")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw AcceptanceFailure(
            message: "Live sendPlayerAction payloads did not all complete within 180 seconds. Actions: \(await responses.diagnostics())."
        )
    }

    private static func verifyLivePlayerActionPayloads(
        _ responses: PlayerActionPayloadResponses,
        ownerName: String,
        peerName: String
    ) async throws {
        let names = [ownerName, peerName]
        let deadline = ProcessInfo.processInfo.systemUptime + 180
        while ProcessInfo.processInfo.systemUptime < deadline {
            if await responses.hasUnexpectedPrompt() {
                throw AcceptanceFailure(
                    message: "Taj-Nar Swordsmith's optional ETB prompt reached GAME_ASK despite the configured String auto-answer. Actions: \(await responses.diagnostics())."
                )
            }
            if await responses.isComplete(for: names) {
                print("XMAGE_LIVE_NULL_PLAYER_ACTION_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_INTEGER_PLAYER_ACTION_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_UUID_PLAYER_ACTION_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_STRING_PLAYER_ACTION_ACCEPTANCE_PASSED=true")
                print("XMAGE_LIVE_PLAYER_ACTION_PAYLOAD_ACCEPTANCE_PASSED=true")
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw AcceptanceFailure(
            message: "Live sendPlayerAction payloads did not all complete within 180 seconds. Actions: \(await responses.diagnostics())."
        )
    }

    private static func verifySpectatorFullTurnCombat(
        watcherSession: XMageNativeSession,
        gameID: String,
        ownerName: String,
        peerName: String,
        combatSelectionResponses: CombatSelectionResponses,
        observedCallbacks initialCallbacks: [String],
        previousMessageID initialPreviousMessageID: Int32?
    ) async throws -> SpectatorGameUpdateResult {
        var observedCallbacks = initialCallbacks
        var previousMessageID = initialPreviousMessageID
        guard let baseline = await combatSelectionResponses.baselineSnapshot() else {
            throw AcceptanceFailure(message: "The original spectator turn/life baseline was not recorded.")
        }

        // Callback delivery and spectator updates are independent streams.
        // Keep the spectator verifier alive while the seated-player pumps answer
        // attacker, blocker and blocker-target prompts.
        let responseDeadline = ProcessInfo.processInfo.systemUptime + 120
        var attackerName = await combatSelectionResponses.allAttackPlayerName()
        var blockerID = await combatSelectionResponses.selectedUUIDs(for: .blockers).first
        var blockedAttackerID = await combatSelectionResponses.blockedAttackerID()
        while (attackerName == nil || blockerID == nil || blockedAttackerID == nil),
              ProcessInfo.processInfo.systemUptime < responseDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
            attackerName = await combatSelectionResponses.allAttackPlayerName()
            blockerID = await combatSelectionResponses.selectedUUIDs(for: .blockers).first
            blockedAttackerID = await combatSelectionResponses.blockedAttackerID()
        }
        guard let attackerName, let blockerID, let blockedAttackerID else {
            throw AcceptanceFailure(
                message: "All attack, blocker selection or attacker-target response did not arrive within 120 seconds. Selections: \(await combatSelectionResponses.diagnostics())."
            )
        }

        let attackerIDs = await combatSelectionResponses.selectedUUIDs(for: .attackers)
        guard attackerIDs.count >= 2,
              let defenderName = [ownerName, peerName].first(where: { $0.caseInsensitiveCompare(attackerName) != .orderedSame }),
              let startingDefenderLife = baseline.lifeByPlayer[defenderName.lowercased()] else {
            throw AcceptanceFailure(
                message: "Full-turn combat did not retain two attackers and the defending player's original life total. Selections: \(await combatSelectionResponses.diagnostics())."
            )
        }

        print("XMAGE_LIVE_ALL_ATTACK_ATTACKER_COUNT=\(attackerIDs.count)")
        print("XMAGE_LIVE_ALL_ATTACK_PLAYER=\(attackerName)")
        print("XMAGE_LIVE_BLOCKER_SELECTED=true")
        print("XMAGE_LIVE_BLOCKED_ATTACKER_SELECTED=true")

        let deadline = ProcessInfo.processInfo.systemUptime + 240
        var combatGroupVerified = false
        var damageVerified = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let event = try watcherSession.nextEvent() {
                guard !event.methodName.isEmpty,
                      !event.eventKind.isEmpty,
                      !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Spectator full-turn combat verification received an incomplete callback.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Spectator callback message IDs were not strictly increasing during full-turn combat verification.")
                }
                previousMessageID = event.messageID
                if observedCallbacks.count < 96 {
                    observedCallbacks.append("\(event.methodName)#\(event.messageID) object=\(event.objectID ?? "nil")")
                }
                guard event.methodName == "GAME_UPDATE",
                      event.eventKind == "update.game_snapshot",
                      event.objectID == gameID,
                      let payload = try JSONSerialization.jsonObject(
                        with: Data(event.payloadJSON.utf8)
                      ) as? [String: Any],
                      payload["type"] as? String == "game_snapshot" else {
                    continue
                }

                if !combatGroupVerified,
                   Self.spectatorCombatGroupsContain(
                       payload,
                       attackerIDs: attackerIDs,
                       blockerID: blockerID,
                       blockedAttackerID: blockedAttackerID
                   ) {
                    continue
                } else if !combatGroupVerified {
                    combatGroupVerified = true
                    print("XMAGE_LIVE_SPECTATOR_ALL_ATTACK_COMBAT_GROUP_VERIFIED=true")
                    print("XMAGE_LIVE_SPECTATOR_EXPLICIT_BLOCK_ASSIGNMENT_VERIFIED=true")
                }

                if !damageVerified,
                   let players = payload["player_views"] as? [[String: Any]],
                   let defender = players.first(where: {
                       ($0["name"] as? String)?.caseInsensitiveCompare(defenderName) == .orderedSame
                   }),
                   let life = defender["life"] as? Int,
                   life < startingDefenderLife {
                    damageVerified = true
                    print("XMAGE_LIVE_UNBLOCKED_COMBAT_DAMAGE_VERIFIED=true")
                    print("XMAGE_LIVE_DEFENDER_LIFE_DELTA=\(startingDefenderLife - life)")
                }

                if damageVerified,
                   let turn = payload["turn"] as? Int,
                   let activePlayerName = payload["active_player_name"] as? String,
                   turn > baseline.turn,
                   activePlayerName.caseInsensitiveCompare(attackerName) != .orderedSame {
                    print("XMAGE_LIVE_NEXT_TURN_VERIFIED=true")
                    print("XMAGE_LIVE_FULL_TURN_COMBAT_ACCEPTANCE_PASSED=true")
                    return SpectatorGameUpdateResult(
                        previousMessageID: previousMessageID,
                        observedCallbacks: observedCallbacks
                    )
                }
            } else {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        throw AcceptanceFailure(
            message: "Full-turn combat did not complete all required spectator checks within 240 seconds (combatGroup=\(combatGroupVerified), damage=\(damageVerified)). Baseline turn=\(baseline.turn), active=\(baseline.activePlayerName), defender=\(defenderName), startingLife=\(startingDefenderLife). Selections: \(await combatSelectionResponses.diagnostics())."
        )
    }

    private static func spectatorCombatGroupsContain(
        _ payload: [String: Any],
        attackerIDs: [String],
        blockerID: String,
        blockedAttackerID: String
    ) -> Bool {
        guard let rawGroups = payload["combat_groups"] as? [Any] else { return false }
        let groups = rawGroups.compactMap { $0 as? [String: Any] }
        let allAttackers = Set(groups.flatMap { group -> [String] in
            let entries = (group["attackers"] as? [String: Any])?["entries"] as? [[String: Any]] ?? []
            return entries.compactMap { $0["key_uuid"] as? String }.map { $0.lowercased() }
        })
        guard attackerIDs.allSatisfy({ allAttackers.contains($0.lowercased()) }) else {
            return false
        }
        return groups.contains { group in
            let attackers = (group["attackers"] as? [String: Any])?["entries"] as? [[String: Any]] ?? []
            let blockers = (group["blockers"] as? [String: Any])?["entries"] as? [[String: Any]] ?? []
            let containsBlockedAttacker = attackers.contains {
                ($0["key_uuid"] as? String)?.caseInsensitiveCompare(blockedAttackerID) == .orderedSame
            }
            let containsBlocker = blockers.contains {
                ($0["key_uuid"] as? String)?.caseInsensitiveCompare(blockerID) == .orderedSame
            }
            return containsBlockedAttacker && containsBlocker
        }
    }

    private static func verifySpectatorPlayableCardCasts(
        watcherSession: XMageNativeSession,
        gameID: String,
        ownerName: String,
        peerName: String,
        playableCardCastResponses: PlayableCardCastResponses,
        mulliganResponses: MulliganPromptResponses,
        verifySpellTargetSelection: Bool,
        verifyFullTurnCombatProgression: Bool,
        spellTargetResponses: SpellTargetResponses,
        observedCallbacks initialCallbacks: [String],
        previousMessageID initialPreviousMessageID: Int32?
    ) async throws -> SpectatorGameUpdateResult {
        var observedCallbacks = initialCallbacks
        var previousMessageID = initialPreviousMessageID
        let deadline = ProcessInfo.processInfo.systemUptime + (verifyFullTurnCombatProgression ? 180 : (verifySpellTargetSelection ? 150 : 180))
        let requiredCreatureCount = verifyFullTurnCombatProgression ? 2 : 1
        var ownerCardIDs = await playableCardCastResponses.cardIDs(for: ownerName)
        var peerCardIDs = await playableCardCastResponses.cardIDs(for: peerName)
        var ownerCardID = ownerCardIDs.first
        var peerCardID = peerCardIDs.first
        while ProcessInfo.processInfo.systemUptime < deadline {
            ownerCardIDs = await playableCardCastResponses.cardIDs(for: ownerName)
            peerCardIDs = await playableCardCastResponses.cardIDs(for: peerName)
            ownerCardID = ownerCardIDs.first
            peerCardID = peerCardIDs.first
            if let event = try watcherSession.nextEvent() {
                guard !event.methodName.isEmpty,
                      !event.eventKind.isEmpty,
                      !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Spectator playable-card verification received an incomplete callback.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Spectator callback message IDs were not strictly increasing during playable-card verification.")
                }
                previousMessageID = event.messageID
                if observedCallbacks.count < 48 {
                    observedCallbacks.append("\(event.methodName)#\(event.messageID) object=\(event.objectID ?? "nil")")
                }
                guard event.methodName == "GAME_UPDATE",
                      event.eventKind == "update.game_snapshot",
                      event.objectID == gameID,
                      let payload = try JSONSerialization.jsonObject(
                        with: Data(event.payloadJSON.utf8)
                      ) as? [String: Any],
                      payload["type"] as? String == "game_snapshot" else {
                    continue
                }
                if verifySpellTargetSelection {
                    guard let selection = await spellTargetResponses.selection(),
                          let targetID = selection.targetID else {
                        continue
                    }
                    if Self.spectatorAuraIsAttached(
                        payload,
                        auraID: selection.auraID,
                        targetID: targetID
                    ) {
                        print("XMAGE_LIVE_RANCOR_TARGET_UUID_SELECTED=true")
                        print("XMAGE_LIVE_SPECTATOR_RANCOR_ON_BATTLEFIELD=true")
                        print("XMAGE_LIVE_SPECTATOR_RANCOR_ATTACHED_TO_TARGET=true")
                        print("XMAGE_LIVE_SPELL_TARGET_ACCEPTANCE_PASSED=true")
                        return SpectatorGameUpdateResult(
                            previousMessageID: previousMessageID,
                            observedCallbacks: observedCallbacks
                        )
                    }
                    continue
                }

                guard ownerCardIDs.count >= requiredCreatureCount,
                      peerCardIDs.count >= requiredCreatureCount else {
                    continue
                }
                let ownerCardsPresent = Self.spectatorPlayerHasCards(
                    payload,
                    playerName: ownerName,
                    cardIDs: Array(ownerCardIDs.prefix(requiredCreatureCount))
                )
                let peerCardsPresent = Self.spectatorPlayerHasCards(
                    payload,
                    playerName: peerName,
                    cardIDs: Array(peerCardIDs.prefix(requiredCreatureCount))
                )
                guard ownerCardsPresent && peerCardsPresent else { continue }
                print("XMAGE_LIVE_OWNER_CREATURE_CAST_REQUESTED=true")
                print("XMAGE_LIVE_PEER_CREATURE_CAST_REQUESTED=true")
                print("XMAGE_LIVE_SPECTATOR_OWNER_CREATURES_ON_BATTLEFIELD=\(requiredCreatureCount)")
                print("XMAGE_LIVE_SPECTATOR_PEER_CREATURES_ON_BATTLEFIELD=\(requiredCreatureCount)")
                print("XMAGE_LIVE_PLAYABLE_CARD_CAST_ACCEPTANCE_PASSED=true")
                return SpectatorGameUpdateResult(
                    previousMessageID: previousMessageID,
                    observedCallbacks: observedCallbacks
                )
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let diagnostics = await playableCardCastResponses.diagnostics()
        let promptDiagnostics = await mulliganResponses.callbackDiagnostics()
        let targetDiagnostics = verifySpellTargetSelection
            ? " Rancor target: \(await spellTargetResponses.diagnostics())."
            : ""
        throw AcceptanceFailure(
            message: "Both seated players did not complete the requested spectator verification within the acceptance window (owner=\(ownerCardID ?? "missing"), peer=\(peerCardID ?? "missing")). Cast requests: \(diagnostics). Player callbacks: \(promptDiagnostics).\(targetDiagnostics)"
        )
    }

    private static func spectatorAuraIsAttached(
        _ payload: [String: Any],
        auraID: String,
        targetID: String
    ) -> Bool {
        guard let players = payload["player_views"] as? [[String: Any]] else {
            return false
        }
        var targetIsOnBattlefield = false
        var auraIsAttached = false
        for player in players {
            for permanent in player["battlefield_permanents"] as? [[String: Any]] ?? [] {
                guard let key = permanent["key_uuid"] as? String else { continue }
                if key.caseInsensitiveCompare(targetID) == .orderedSame {
                    targetIsOnBattlefield = true
                }
                guard key.caseInsensitiveCompare(auraID) == .orderedSame,
                      let card = permanent["card"] as? [String: Any],
                      let permanentView = card["permanent"] as? [String: Any],
                      let attachedTo = permanentView["attached_to_uuid"] as? String else {
                    continue
                }
                if attachedTo.caseInsensitiveCompare(targetID) == .orderedSame {
                    auraIsAttached = true
                }
            }
        }
        return targetIsOnBattlefield && auraIsAttached
    }

    private static func gameViewHasPermanent(
        _ event: XMageNativeEvent,
        cardID: String
    ) -> Bool {
        guard let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let gameView = payload["game_view"] as? [String: Any],
              let players = gameView["player_views"] as? [[String: Any]] else {
            return false
        }
        return players.contains { player in
            (player["battlefield_permanents"] as? [[String: Any]] ?? []).contains {
                ($0["key_uuid"] as? String)?.caseInsensitiveCompare(cardID) == .orderedSame
            }
        }
    }

    private static func spectatorPlayerHasCards(
        _ payload: [String: Any],
        playerName: String,
        cardIDs: [String]
    ) -> Bool {
        cardIDs.allSatisfy { spectatorPlayerHasCard(payload, playerName: playerName, cardID: $0) }
    }

    private static func spectatorPlayerHasCard(
        _ payload: [String: Any],
        playerName: String,
        cardID: String
    ) -> Bool {
        guard let players = payload["player_views"] as? [[String: Any]] else {
            return false
        }
        for player in players {
            guard let name = player["name"] as? String,
                  name.caseInsensitiveCompare(playerName) == .orderedSame,
                  let permanents = player["battlefield_permanents"] as? [[String: Any]] else {
                continue
            }
            return permanents.contains {
                ($0["key_uuid"] as? String)?.caseInsensitiveCompare(cardID) == .orderedSame
            }
        }
        return false
    }

    private static func promptDebugSummary(_ event: XMageNativeEvent) -> String {
        let payload = event.payloadJSON.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let gameView = payload?["game_view"] as? [String: Any]
        let handEntries = (gameView?["my_hand"] as? [String: Any])?["entries"] as? [[String: Any]]
        let playableEntries = (gameView?["can_play_objects"] as? [String: Any])?["entries"] as? [[String: Any]]
        let manaSourceIDs = playableEntries?.compactMap { entry -> String? in
            guard let id = entry["key_uuid"] as? String,
                  let stats = entry["stats"] as? [String: Any],
                  let abilities = stats["basic_mana_abilities"] as? [Any],
                  abilities.contains(where: { $0 is [String: Any] }) else {
                return nil
            }
            return id
        }.prefix(4).joined(separator: ",") ?? ""
        let optionKeys = (payload?["options_entries"] as? [[String: Any]])?
            .compactMap { $0["key_text"] as? String }
            .prefix(8)
            .joined(separator: ",") ?? ""
        let message = (payload?["message"] as? String)
            ?? (payload?["title"] as? String)
            ?? ""
        let targets = (payload?["target_ids"] as? [Any])?
            .prefix(4)
            .map { String(describing: $0) }
            .joined(separator: ",") ?? ""
        let compactMessage = String(message.prefix(100))
        return "id=\(event.messageID) \(event.methodName)/\(event.eventKind) object=\(event.objectID ?? "nil") type=\(payload?["type"] as? String ?? "nil") phase=\(gameView?["phase"] as? String ?? "nil") hand=\(handEntries?.count ?? -1) playable=\(playableEntries?.count ?? -1) manaSources=[\(manaSourceIDs)] options=[\(optionKeys)] message=\(compactMessage) targets=[\(targets)]"
    }

    private static func promptFingerprint(_ event: XMageNativeEvent) -> String {
        let payload = event.payloadJSON.data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        let gameView = payload["game_view"] as? [String: Any]
        let message = (payload["message"] as? String)
            ?? (payload["title"] as? String)
            ?? ""
        let phase = gameView?["phase"] as? String ?? ""
        let step = gameView?["step"] as? String ?? ""
        let optionKeys = (payload["options_entries"] as? [[String: Any]])?
            .compactMap { $0["key_text"] as? String }
            .sorted()
            .joined(separator: ",") ?? ""
        let targetIDs = (payload["target_ids"] as? [Any])?
            .compactMap { $0 as? String }
            .sorted()
            .joined(separator: ",") ?? ""
        return [
            event.methodName,
            event.eventKind,
            event.objectID ?? "",
            message,
            phase,
            step,
            optionKeys,
            targetIDs
        ].joined(separator: "|")
    }

    private static func nextCastAbilityID(_ event: XMageNativeEvent) -> String? {
        guard event.methodName == "GAME_CHOOSE_ABILITY",
              event.eventKind == "prompt.choose_ability",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "ability_picker",
              let choices = payload["choices"] as? [[String: Any]] else {
            return nil
        }

        for choice in choices {
            guard let id = choice["id"] as? String,
                  UUID(uuidString: id) != nil,
                  let label = choice["label"] as? String,
                  label.range(of: "Cast ", options: .caseInsensitive) != nil else {
                continue
            }
            return id
        }
        return nil
    }

    private static func nextSpellTargetID(_ event: XMageNativeEvent) -> String? {
        guard event.methodName == "GAME_TARGET",
              event.eventKind == "prompt.target",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message" else {
            return nil
        }
        let options = payload["options_entries"] as? [[String: Any]] ?? []
        let possible = options.first(where: { $0["key_text"] as? String == "possibleTargets" })?["value_uuids"] as? [Any] ?? []
        let chosen = options.first(where: { $0["key_text"] as? String == "chosenTargets" })?["value_uuids"] as? [Any] ?? []
        let candidates = (payload["target_ids"] as? [Any] ?? []) + possible
        let chosenIDs = Set(chosen.compactMap { ($0 as? String)?.lowercased() })
        var seen = Set<String>()
        for value in candidates {
            guard let id = value as? String, UUID(uuidString: id) != nil else { continue }
            let normalized = id.lowercased()
            guard seen.insert(normalized).inserted, !chosenIDs.contains(normalized) else { continue }
            return id
        }
        return nil
    }

    private static func isStartingPlayerPrompt(_ event: XMageNativeEvent) -> Bool {
        guard event.methodName == "GAME_TARGET",
              event.eventKind == "prompt.target",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message",
              let message = payload["message"] as? String else {
            return false
        }
        return message.lowercased().hasPrefix("select a starting player")
    }

    private static func startingPlayerTargetID(_ event: XMageNativeEvent) -> String? {
        guard isStartingPlayerPrompt(event),
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let targetIDs = payload["target_ids"] as? [Any] else {
            return nil
        }
        return targetIDs
            .compactMap { $0 as? String }
            .first { UUID(uuidString: $0) != nil }
    }

    private static func isMulliganPrompt(_ event: XMageNativeEvent) -> Bool {
        guard event.methodName == "GAME_ASK",
              event.eventKind == "prompt.ask",
              let data = event.payloadJSON.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              payload["type"] as? String == "game_message",
              let message = payload["message"] as? String else {
            return false
        }
        return message.lowercased().hasPrefix("mulligan")
    }

    private static func inspectAndCleanupUnreportedTable(
        using session: XMageNativeSession,
        tableName: String,
        controllerName: String,
        playerSessionID: String
    ) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        var matchingTable: XMageLobbyTable?
        while ProcessInfo.processInfo.systemUptime < deadline {
            do {
                let tables = try await session.listTables()
                matchingTable = tables.first { $0.tableName == tableName }
                if matchingTable != nil {
                    break
                }
            } catch {
                print("XMAGE_LIVE_UNREPORTED_TABLE_INSPECTION_FAILED=\(error.localizedDescription)")
                return
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        guard let table = matchingTable else {
            print("XMAGE_LIVE_UNREPORTED_TABLE_FOUND=false")
            return
        }
        guard let tableID = table.tableId, !tableID.isEmpty else {
            print("XMAGE_LIVE_UNREPORTED_TABLE_FOUND=true")
            print("XMAGE_LIVE_UNREPORTED_TABLE_ID_MISSING=true")
            return
        }

        print("XMAGE_LIVE_UNREPORTED_TABLE_FOUND=true")
        print("XMAGE_LIVE_UNREPORTED_TABLE_ID=\(tableID)")
        let isController = table.controllerName?.caseInsensitiveCompare(controllerName) == .orderedSame
        guard isController, table.occupiedSeats.isEmpty else {
            print("XMAGE_LIVE_UNREPORTED_TABLE_AUTO_CLEANUP=skipped")
            print("XMAGE_LIVE_UNREPORTED_TABLE_REQUIRES_MANUAL_CLEANUP=\(tableID)")
            return
        }

        do {
            try await session.removeTable(tableID: tableID, playerSessionID: playerSessionID)
            print("XMAGE_LIVE_UNREPORTED_TABLE_AUTO_CLEANUP=passed")
        } catch {
            print("XMAGE_LIVE_UNREPORTED_TABLE_AUTO_CLEANUP=failed")
            print("XMAGE_LIVE_UNREPORTED_TABLE_REQUIRES_MANUAL_CLEANUP=\(tableID)")
            print("XMAGE_LIVE_UNREPORTED_TABLE_CLEANUP_ERROR=\(error.localizedDescription)")
        }
    }

    private static func cleanupAcceptedTable(
        _ session: XMageNativeSession,
        tableID: String,
        playerSessionID: String
    ) async throws {
        // This table was created by this acceptance run and is owned by its
        // authenticated creator. A finished table may already have disappeared
        // from the main room, in which case there is nothing left to remove.
        let beforeRemoval = try await session.listTables()
        guard beforeRemoval.contains(where: { $0.tableId == tableID }) else {
            print("XMAGE_LIVE_TABLE_CLEANUP_ALREADY_ABSENT=true")
            return
        }
        try await session.removeTable(
            tableID: tableID,
            playerSessionID: playerSessionID
        )
        print("XMAGE_LIVE_TABLE_OWNER_REMOVE_REQUESTED=true")

        let deadline = ProcessInfo.processInfo.systemUptime + 15
        while ProcessInfo.processInfo.systemUptime < deadline {
            let remaining = try await session.listTables()
            if !remaining.contains(where: { $0.tableId == tableID }) {
                print("XMAGE_LIVE_TABLE_CLEANUP_OK=true")
                return
            }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        throw AcceptanceFailure(
            message: "The owner removed test table \(tableID), but it remained visible in the main-room table list."
        )
    }
    private static func verifyVersionMismatch(
        using baseOptions: XMageNativeConnectionOptions
    ) async throws {
        var options = baseOptions
        options.clientRelease = 63
        do {
            let unexpectedSession = try XMageNativeSession(options: options)
            try? await unexpectedSession.shutdownAsync()
            throw AcceptanceFailure(message: "The server accepted client 1.4.63; strict 1.4.64-V1 version validation did not reject it.")
        } catch let failure as AcceptanceFailure {
            throw failure
        } catch {
            let message = error.localizedDescription.lowercased()
            // XMage 1.4.64 reports MageVersionException as "Wrong client version";
            // other server builds may format the same rejection as "version mismatch".
            guard message.contains("version mismatch")
                || message.contains("wrong client version")
                || message.contains("mageversionexception") else {
                throw AcceptanceFailure(message: "Expected a version-mismatch rejection, received: \(error.localizedDescription)")
            }
            guard !XMageNativeSessionError.isRetryableStartupError(error) else {
                throw AcceptanceFailure(message: "Version mismatch was incorrectly classified as retryable.")
            }
            print("XMAGE_LIVE_VERSION_MISMATCH_REJECTED=true")
        }
    }

    private static func verifyInvalidCredentials(
        using baseOptions: XMageNativeConnectionOptions
    ) async throws {
        var options = baseOptions
        options.password += ".xmage-invalid-acceptance-password"
        do {
            let unexpectedSession = try XMageNativeSession(options: options)
            try? await unexpectedSession.shutdownAsync()
            throw AcceptanceFailure(message: "XMage accepted the deliberately invalid password; the server may have authentication disabled.")
        } catch let failure as AcceptanceFailure {
            throw failure
        } catch {
            let message = error.localizedDescription.lowercased()
            guard message.contains("rejected the login credentials") else {
                throw AcceptanceFailure(message: "Expected an invalid-credentials rejection, received: \(error.localizedDescription)")
            }
            guard !XMageNativeSessionError.isRetryableStartupError(error) else {
                throw AcceptanceFailure(message: "Invalid credentials were incorrectly classified as retryable.")
            }
            print("XMAGE_LIVE_INVALID_CREDENTIALS_REJECTED=true")
        }
    }

    private static func required(
        _ key: String,
        in environment: [String: String]
    ) throws -> String {
        guard let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            throw AcceptanceFailure(message: "Required environment variable \(key) is missing.")
        }
        return value
    }

    private static func port(
        _ key: String,
        defaultValue: UInt16,
        in environment: [String: String]
    ) throws -> UInt16 {
        guard let raw = environment[key], !raw.isEmpty else { return defaultValue }
        guard let value = UInt16(raw) else {
            throw AcceptanceFailure(message: "\(key) must be a valid TCP port.")
        }
        return value
    }

    private static func seconds(
        _ key: String,
        defaultValue: Int,
        in environment: [String: String]
    ) throws -> Int {
        guard let raw = environment[key], !raw.isEmpty else { return defaultValue }
        guard let value = Int(raw), value > 0 else {
            throw AcceptanceFailure(message: "\(key) must be a positive integer.")
        }
        return value
    }

    private static func flag(
        _ key: String,
        in environment: [String: String]
    ) -> Bool {
        ["1", "true", "yes", "on"].contains(
            (environment[key] ?? "").lowercased()
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
