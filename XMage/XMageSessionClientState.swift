import Foundation

/// Small app-level interpretation of one native callback. The lossless native
/// event remains available to diagnostics; this model exposes only fields the
/// Rust schema projection currently guarantees.
public struct XMageApplicationEvent: Equatable, Sendable {
    public let messageID: Int32
    public let methodName: String
    public let eventKind: String
    public let objectID: String?
    public let payloadJSON: String

    public init(
        messageID: Int32,
        methodName: String,
        eventKind: String,
        objectID: String?,
        payloadJSON: String
    ) {
        self.messageID = messageID
        self.methodName = methodName
        self.eventKind = eventKind
        self.objectID = objectID
        self.payloadJSON = payloadJSON
    }

    public var payloadType: String? {
        guard let data = payloadJSON.data(using: .utf8),
              let value = try? JSONDecoder().decode(XMagePayloadDiscriminator.self, from: data) else {
            return nil
        }
        return value.type
    }

    func decodePayload<Value: Decodable>(_ type: Value.Type) -> Value? {
        guard let data = payloadJSON.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }
}

private struct XMagePayloadDiscriminator: Decodable {
    let type: String?
}

public enum XMageClientActivityPhase: String, Equatable, Sendable {
    case idle
    case lobby
    case draft
    case startingGame
    case game
    case gameOver
    case replay

    public var title: String {
        switch self {
        case .idle: return "Waiting for session activity"
        case .lobby: return "Lobby / table"
        case .draft: return "Draft"
        case .startingGame: return "Starting game"
        case .game: return "Game in progress"
        case .gameOver: return "Game finished"
        case .replay: return "Replay"
        }
    }
}

public struct XMageCardCounterSnapshot: Decodable, Equatable, Sendable {
    public let count: Int?
    public let name: String?
}

public struct XMagePermanentStateSnapshot: Decodable, Equatable, Sendable {
    public let tapped: Bool?
    public let damage: Int?
    public let phasedIn: Bool?
    public let summoningSickness: Bool?
    public let nameController: String?
    public let nameOwner: String?
}

public struct XMageGameCardSnapshot: Decodable, Equatable, Sendable {
    public let name: String?
    public let displayName: String?
    public let displayFullName: String?
    public let manaCostLeft: [String?]?
    public let manaCostRight: [String?]?
    public let power: String?
    public let toughness: String?
    public let loyalty: String?
    public let defense: String?
    public let faceDown: Bool?
    public let hideInfo: Bool?
    public let rules: [String?]?
    public let cardTypes: [String?]?
    public let superTypes: [String?]?
    public let permanent: XMagePermanentStateSnapshot?
    public let counters: [XMageCardCounterSnapshot?]?
}

public struct XMageCardMapEntrySnapshot: Decodable, Equatable, Sendable {
    public let keyUUID: String?
    public let card: XMageGameCardSnapshot?
}

public struct XMageCardsViewSnapshot: Decodable, Equatable, Sendable {
    public let entries: [XMageCardMapEntrySnapshot?]?
}

public struct XMageManaPoolSnapshot: Decodable, Equatable, Sendable {
    public let black: Int?
    public let blue: Int?
    public let colorless: Int?
    public let green: Int?
    public let red: Int?
    public let white: Int?
}

public struct XMageGamePlayerSnapshot: Decodable, Equatable, Sendable, Identifiable {
    public let name: String?
    public let life: Int?
    public let isActive: Bool?
    public let isHuman: Bool?
    public let hasPriority: Bool?
    public let hasLeft: Bool?
    public let handCount: Int?
    public let libraryCount: Int?
    public let wins: Int?
    public let winsNeeded: Int?
    public let battlefieldPermanents: XMageCardsViewSnapshot?
    public let graveyard: XMageCardsViewSnapshot?
    public let exile: XMageCardsViewSnapshot?
    public let commandList: XMageCardsViewSnapshot?
    public let manaPool: XMageManaPoolSnapshot?
    public let counters: [XMageCardCounterSnapshot?]?

    public var id: String {
        name ?? "unknown-player"
    }
}

public struct XMageGameSnapshot: Decodable, Equatable, Sendable {
    public let turn: Int?
    public let phase: String?
    public let step: String?
    public let activePlayerName: String?
    public let priorityPlayerName: String?
    public let playerViews: [XMageGamePlayerSnapshot?]?
    public let stack: XMageCardsViewSnapshot?
}

public struct XMageDraftViewSnapshot: Decodable, Equatable, Sendable {
    public let boosterNum: Int?
    public let cardNum: Int?
    public let isCube: Bool?
    public let players: [String?]?
    public let setCodes: [String?]?
    public let setNames: [String?]?
}

public struct XMageDraftPickSnapshot: Decodable, Equatable, Sendable {
    public let picking: Bool?
    public let timeout: Int?
}

public struct XMageDraftSnapshot: Decodable, Equatable, Sendable {
    public let draftView: XMageDraftViewSnapshot?
    public let draftPickView: XMageDraftPickSnapshot?
}

public struct XMageChatSnapshot: Decodable, Equatable, Sendable {
    public let username: String?
    public let message: String?
    public let turnInfo: String?
    public let messageType: String?
}

public struct XMageGameEndSnapshot: Decodable, Equatable, Sendable {
    public let loses: Int?
    public let wins: Int?
    public let winsNeeded: Int?
    public let won: Bool?
    public let additionalInfo: String?
    public let gameInfo: String?
    public let matchInfo: String?
}

public struct XMageGamePromptSnapshot: Equatable, Sendable {
    public let messageID: Int32
    /// XMage's ClientCallback.objectId is the game UUID for GAME_* dialog callbacks.
    public let gameID: String?
    public let kind: String
    public let title: String?
    public let message: String?
    public let minimum: Int?
    public let maximum: Int?
    public let buttons: [String]

    public var supportsAmountResponse: Bool {
        guard kind == "prompt.get_amount",
              gameID != nil,
              let minimum,
              let maximum else {
            return false
        }
        return minimum <= maximum
    }

    public var supportsBooleanResponse: Bool {
        kind == "prompt.ask" && gameID != nil
    }

    init?(event: XMageApplicationEvent) {
        guard event.eventKind.hasPrefix("prompt.") else { return nil }
        guard let data = event.payloadJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        messageID = event.messageID
        gameID = event.objectID
        kind = event.eventKind
        title = root["title"] as? String
        message = root["message"] as? String
        minimum = root["min"] as? Int
        maximum = root["max"] as? Int

        let buttonKeys = ["button1_text", "button2_text", "button3_text"]
        buttons = buttonKeys.compactMap { root[$0] as? String }.filter { !$0.isEmpty }
    }
}

public struct XMageClientEventSummary: Equatable, Sendable, Identifiable {
    public let messageID: Int32
    public let methodName: String
    public let eventKind: String
    public let objectID: String?
    public let payloadType: String?

    public var id: String {
        "\(messageID):\(methodName)"
    }
}

public struct XMageSessionClientState: Equatable, Sendable {
    public private(set) var phase: XMageClientActivityPhase = .idle
    public private(set) var gameSnapshot: XMageGameSnapshot?
    public private(set) var draftSnapshot: XMageDraftSnapshot?
    public private(set) var gameResult: XMageGameEndSnapshot?
    public private(set) var latestPrompt: XMageGamePromptSnapshot?
    public private(set) var latestChat: XMageChatSnapshot?
    public private(set) var recentChats: [XMageChatSnapshot] = []
    public private(set) var latestTableEvent: XMageClientEventSummary?
    public private(set) var recentEvents: [XMageClientEventSummary] = []

    public init() {}

    public mutating func beginWatchingGame() {
        gameSnapshot = nil
        draftSnapshot = nil
        gameResult = nil
        latestPrompt = nil
        latestChat = nil
        recentChats = []
        latestTableEvent = nil
        recentEvents = []
        phase = .startingGame
    }

    /// Clear callback IDs and prompts when a replacement session starts.
    /// Keep the last known game, draft and chat projections visible until the
    /// server's restored callbacks replace them.
    mutating func prepareForRestoredSession() {
        latestPrompt = nil
        latestTableEvent = nil
        recentEvents.removeAll(keepingCapacity: false)
    }

    public mutating func dismissPrompt(messageID: Int32) {
        guard latestPrompt?.messageID == messageID else { return }
        latestPrompt = nil
    }

    public mutating func consume(_ event: XMageApplicationEvent) {
        let payloadType = event.payloadType
        let summary = XMageClientEventSummary(
            messageID: event.messageID,
            methodName: event.methodName,
            eventKind: event.eventKind,
            objectID: event.objectID,
            payloadType: payloadType
        )
        recentEvents.append(summary)
        if recentEvents.count > 100 {
            recentEvents.removeFirst(recentEvents.count - 100)
        }

        if event.eventKind.hasPrefix("table.") {
            latestTableEvent = summary
        }

        if event.eventKind == "message.chat",
           let chat = event.decodePayload(XMageChatSnapshot.self) {
            latestChat = chat
            recentChats.append(chat)
            if recentChats.count > 100 {
                recentChats.removeFirst(recentChats.count - 100)
            }
        }

        if event.eventKind.hasPrefix("prompt.") {
            latestPrompt = XMageGamePromptSnapshot(event: event)
        }

        if payloadType == "draft_message",
           let draft = event.decodePayload(XMageDraftSnapshot.self) {
            draftSnapshot = draft
            gameSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            phase = .draft
        }

        if payloadType == "game_snapshot",
           let game = event.decodePayload(XMageGameSnapshot.self) {
            gameSnapshot = game
            draftSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            phase = .game
        }

        if payloadType == "game_end",
           let result = event.decodePayload(XMageGameEndSnapshot.self) {
            gameSnapshot = nil
            draftSnapshot = nil
            gameResult = result
            latestPrompt = nil
            phase = .gameOver
        }

        switch event.eventKind {
        case "table.joined", "table.start_tournament", "table.tournament_init",
             "table.show_tournament":
            gameSnapshot = nil
            draftSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            phase = .lobby
        case "table.start_draft":
            gameSnapshot = nil
            draftSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            phase = .draft
        case "table.draft_init", "table.draft_pick", "update.draft":
            gameSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            if payloadType != "draft_message" {
                draftSnapshot = nil
            }
            phase = .draft
        case "table.start_game":
            let restoredSnapshotArrivedFirst = phase == .game && gameSnapshot != nil
            draftSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            if restoredSnapshotArrivedFirst {
                phase = .game
            } else {
                gameSnapshot = nil
                phase = .startingGame
            }
        case "table.watch_game":
            if payloadType == "game_snapshot" {
                phase = .game
            } else {
                draftSnapshot = nil
                gameSnapshot = nil
                gameResult = nil
                latestPrompt = nil
                phase = .startingGame
            }
        case "table.game_init":
            if payloadType == "game_snapshot" {
                phase = .game
            } else {
                gameSnapshot = nil
                gameResult = nil
                phase = .startingGame
            }
        case "update.game_snapshot", "update.game_snapshot_with_inform":
            if gameSnapshot != nil {
                phase = .game
            }
        case "table.game_over", "table.end_game_info":
            latestPrompt = nil
            phase = .gameOver
        case "table.replay_game", "table.replay_init", "update.replay_snapshot":
            phase = .replay
        case "table.replay_done":
            gameSnapshot = nil
            draftSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            phase = .lobby
        default:
            break
        }
    }
}
