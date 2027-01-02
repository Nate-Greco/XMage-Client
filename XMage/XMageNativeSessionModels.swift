#if os(macOS)
import Dispatch
import Foundation

/// Swift-owned connection settings. Session credentials are copied into Rust
/// at start and should not be retained longer than the app requires.
public struct XMageNativeConnectionOptions: Sendable {
    public var primaryHost: String
    public var primaryPort: UInt16
    public var callbackHost: String
    public var callbackPort: UInt16
    public var username: String
    public var password: String
    public var userFlag: String
    public var transportSessionID: String
    public var playerSessionID: String
    /// Prior player-session ID used by XMage to restore the same user and active games.
    /// This is distinct from the fresh playerSessionID assigned to the replacement connection.
    public var restoreSessionID: String?
    public var leaseSessionID: String
    public var leasePingerID: String
    public var listenerID: String
    public var userID: String?
    public var clientMajor: Int32
    public var clientMinor: Int32
    public var clientRelease: Int32
    public var clientBuildTime: String
    public var clientReleaseInfo: String
    public var connectTimeoutMilliseconds: UInt32
    public var ioTimeoutMilliseconds: UInt32
    public var callbackGapTimeoutMilliseconds: UInt32

    public init(
        primaryHost: String,
        primaryPort: UInt16,
        callbackHost: String,
        callbackPort: UInt16,
        username: String,
        password: String,
        userFlag: String = "world",
        transportSessionID: String = UUID().uuidString,
        playerSessionID: String = UUID().uuidString,
        restoreSessionID: String? = nil,
        leaseSessionID: String = UUID().uuidString,
        leasePingerID: String = UUID().uuidString,
        listenerID: String = UUID().uuidString,
        userID: String? = nil,
        clientMajor: Int32,
        clientMinor: Int32,
        clientRelease: Int32,
        clientBuildTime: String,
        clientReleaseInfo: String,
        connectTimeoutMilliseconds: UInt32 = 10_000,
        ioTimeoutMilliseconds: UInt32 = 30_000,
        callbackGapTimeoutMilliseconds: UInt32 = 2_000
    ) {
        self.primaryHost = primaryHost
        self.primaryPort = primaryPort
        self.callbackHost = callbackHost
        self.callbackPort = callbackPort
        self.username = username
        self.password = password
        self.userFlag = userFlag
        self.transportSessionID = transportSessionID
        self.playerSessionID = playerSessionID
        self.restoreSessionID = restoreSessionID
        self.leaseSessionID = leaseSessionID
        self.leasePingerID = leasePingerID
        self.listenerID = listenerID
        self.userID = userID
        self.clientMajor = clientMajor
        self.clientMinor = clientMinor
        self.clientRelease = clientRelease
        self.clientBuildTime = clientBuildTime
        self.clientReleaseInfo = clientReleaseInfo
        self.connectTimeoutMilliseconds = connectTimeoutMilliseconds
        self.ioTimeoutMilliseconds = ioTimeoutMilliseconds
        self.callbackGapTimeoutMilliseconds = callbackGapTimeoutMilliseconds
    }
}

/// JSON envelope returned by a schema-catalogued MageServer RPC.
public struct XMageRPCResult: Sendable {
    /// Bounded JSON containing sessionId, result and payload projections.
    public let json: String

    public init(json: String) {
        self.json = json
    }

    /// Decode the complete sessionId/result/payload JSON envelope.
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    /// Decode only the server's result value, preserving null as nil.
    public func decodeResult<T: Decodable>(_ type: T.Type) throws -> T? {
        try JSONDecoder()
            .decode(XMageRPCResultEnvelope<T>.self, from: Data(json.utf8))
            .result
    }

    /// Decode Java's boxed Boolean result from the bounded object-graph projection.
    /// Primitive fields are projected as {type: "boolean", value: ...}.
    public func decodeBooleanResult() throws -> Bool? {
        let data = Data(json.utf8)
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "RPC result envelope is not a JSON object"
            ))
        }
        guard let result = envelope["result"], !(result is NSNull) else {
            return nil
        }
        if let boolean = result as? Bool {
            return boolean
        }
        guard let object = result as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "RPC Boolean result is not a projected object"
            ))
        }
        if let primitive = object["type"] as? String,
           primitive == "boolean",
           let value = object["value"] as? Bool {
            return value
        }
        guard object["kind"] as? String == "object",
              let classes = object["classes"] as? [[String: Any]] else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "RPC Boolean result is not a Java object projection"
            ))
        }
        for javaClass in classes where javaClass["class"] as? String == "java.lang.Boolean" {
            let fields = javaClass["fields"] as? [[String: Any]] ?? []
            guard let valueField = fields.first(where: { $0["name"] as? String == "value" }),
                  let primitive = valueField["value"] as? [String: Any],
                  primitive["type"] as? String == "boolean",
                  let value = primitive["value"] as? Bool else {
                continue
            }
            return value
        }
        throw DecodingError.dataCorrupted(.init(
            codingPath: [],
            debugDescription: "RPC result did not contain java.lang.Boolean.value"
        ))
    }

    /// Decode a serialized java.util.UUID from the bounded object-graph projection.
    /// UUID fields are signed Java longs; preserve their raw 64-bit patterns.
    public func decodeUUIDResult() throws -> String? {
        let data = Data(json.utf8)
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "RPC result envelope is not a JSON object"
            ))
        }
        guard let result = envelope["result"], !(result is NSNull) else {
            return nil
        }
        guard let object = result as? [String: Any],
              object["kind"] as? String == "object",
              let classes = object["classes"] as? [[String: Any]] else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "RPC UUID result is not a projected Java object"
            ))
        }

        func longField(_ name: String, in fields: [[String: Any]]) throws -> UInt64 {
            guard let field = fields.first(where: { $0["name"] as? String == name }),
                  let primitive = field["value"] as? [String: Any],
                  primitive["type"] as? String == "long" else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: [],
                    debugDescription: "RPC UUID is missing java.util.UUID.\(name)"
                ))
            }
            let value: Int64?
            if let string = primitive["value"] as? String {
                value = Int64(string)
            } else if let number = primitive["value"] as? NSNumber {
                value = number.int64Value
            } else {
                value = nil
            }
            guard let value else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: [],
                    debugDescription: "RPC UUID field \(name) is not a signed 64-bit integer"
                ))
            }
            return UInt64(bitPattern: value)
        }

        guard let uuidClass = classes.first(where: { $0["class"] as? String == "java.util.UUID" }),
              let fields = uuidClass["fields"] as? [[String: Any]] else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: [],
                debugDescription: "RPC result did not contain java.util.UUID"
            ))
        }
        let most = try longField("mostSigBits", in: fields)
        let least = try longField("leastSigBits", in: fields)
        let hex = String(most, radix: 16).leftPadded(to: 16)
            + String(least, radix: 16).leftPadded(to: 16)
        return "\(hex.prefix(8))-\(hex.dropFirst(8).prefix(4))-\(hex.dropFirst(12).prefix(4))-\(hex.dropFirst(16).prefix(4))-\(hex.dropFirst(20))"
    }

    /// Decode only the server's payload value, preserving null as nil.
    public func decodePayload<T: Decodable>(_ type: T.Type) throws -> T? {
        try JSONDecoder()
            .decode(XMageRPCResultEnvelope<T>.self, from: Data(json.utf8))
            .payload
    }

    /// Decode the optional schema-typed view emitted for supported MageServer results.
    public func decodeTypedResult<T: Decodable>(_ type: T.Type) throws -> T? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder
            .decode(XMageTypedRPCResultEnvelope<T>.self, from: Data(json.utf8))
            .typedResult
    }
}

private extension String {
    func leftPadded(to width: Int) -> String {
        guard count < width else { return self }
        return String(repeating: "0", count: width - count) + self
    }
}

private struct XMageRPCResultEnvelope<Value: Decodable>: Decodable {
    let sessionId: String?
    let result: Value?
    let payload: Value?
}

private struct XMageTypedRPCResultEnvelope<Value: Decodable>: Decodable {
    let typedResult: Value?
}

public struct XMageDraftPickSuggestionResultSnapshot: Decodable, Equatable, Sendable {
    public let rank: Int?
    public let cardIdNode: String?
    public let cardId: String?
    public let info: String?
    public let source: String?
}

public struct XMageDraftPlayableObjectRecordResultSnapshot: Decodable, Equatable, Sendable {
    public let idNode: String?
    public let id: String?
    public let value: String?
}

public struct XMageDraftPlayableObjectStatsResultSnapshot: Decodable, Equatable, Sendable {
    public let basicCastAbilities: [XMageDraftPlayableObjectRecordResultSnapshot?]?
    public let basicManaAbilities: [XMageDraftPlayableObjectRecordResultSnapshot?]?
    public let basicPlayAbilities: [XMageDraftPlayableObjectRecordResultSnapshot?]?
    public let other: [XMageDraftPlayableObjectRecordResultSnapshot?]?
}

public struct XMageDraftSimpleCardResultSnapshot: Decodable, Equatable, Sendable {
    public let gameObject: Bool?
    public let isChoosable: Bool?
    public let isSelected: Bool?
    public let usesVariousArt: Bool?
    public let cardNumber: String?
    public let expansionSetCode: String?
    public let idNode: String?
    public let id: String?
    public let playableStatsNode: String?
    public let playableStats: XMageDraftPlayableObjectStatsResultSnapshot?
}

public struct XMageDraftSimpleCardEntryResultSnapshot: Decodable, Equatable, Sendable {
    public let keyNode: String?
    public let keyUuid: String?
    public let cardNode: String?
    public let card: XMageDraftSimpleCardResultSnapshot?
}

public struct XMageDraftSimpleCardsResultSnapshot: Decodable, Equatable, Sendable {
    public let entries: [XMageDraftSimpleCardEntryResultSnapshot]?
}

public struct XMageDraftPickResultSnapshot: Decodable, Equatable, Sendable {
    public let picking: Bool?
    public let timeout: Int?
    public let boosterNode: String?
    public let booster: XMageDraftSimpleCardsResultSnapshot?
    public let pickSuggestsNode: String?
    public let pickSuggests: [XMageDraftPickSuggestionResultSnapshot?]?
    public let picksNode: String?
    public let picks: XMageDraftSimpleCardsResultSnapshot?
}

public struct XMageRoomUserSnapshot: Decodable, Equatable, Sendable {
    public let constructedRating: Int?
    public let generalRating: Int?
    public let limitedRating: Int?
    public let matchQuitRatio: Int?
    public let tourneyQuitRatio: Int?
    public let flagName: String?
    public let infoGames: String?
    public let infoPing: String?
    public let matchHistory: String?
    public let tourneyHistory: String?
    public let userName: String?
}

public struct XMageRoomUsersSnapshot: Decodable, Equatable, Sendable {
    public let numberActiveGames: Int?
    public let numberGameThreads: Int?
    public let numberMaxGames: Int?
    public let usersViewNode: String?
    public let users: [XMageRoomUserSnapshot?]?
}

public struct XMageMatchSnapshot: Decodable, Equatable, Sendable {
    public let isTournament: Bool?
    public let rated: Bool?
    public let replayAvailable: Bool?
    public let deckType: String?
    public let gameType: String?
    public let games: [String?]?
    public let matchId: String?
    public let matchName: String?
    public let players: String?
    public let result: String?
    public let tableId: String?
}

public struct XMageTournamentGameSnapshot: Decodable, Equatable, Sendable {
    public let roundNum: Int?
    public let gameId: String?
    public let gameIdNode: String?
    public let matchId: String?
    public let matchIdNode: String?
    public let players: String?
    public let result: String?
    public let state: String?
    public let tableId: String?
    public let tableIdNode: String?
}

public struct XMageTournamentRoundSnapshot: Decodable, Equatable, Sendable {
    public let gamesNode: String?
    public let games: [XMageTournamentGameSnapshot?]?
}

public struct XMageTournamentPlayerSnapshot: Decodable, Equatable, Sendable {
    public let points: Int?
    public let quit: Bool?
    public let flagName: String?
    public let history: String?
    public let name: String?
    public let results: String?
    public let state: String?
}

public struct XMageTournamentSnapshot: Decodable, Equatable, Sendable {
    public let constructionTime: Int?
    public let watchingAllowed: Bool?
    public let endTimeNode: String?
    public let playersNode: String?
    public let players: [XMageTournamentPlayerSnapshot?]?
    public let roundsNode: String?
    public let rounds: [XMageTournamentRoundSnapshot?]?
    public let runningInfo: String?
    public let serverTimeNode: String?
    public let startTimeNode: String?
    public let stepStartTimeNode: String?
    public let tournamentName: String?
    public let tournamentState: String?
    public let tournamentType: String?
}

public struct XMageRPCMageVersion: Encodable, Sendable, Equatable {
    public let major: Int32
    public let minor: Int32
    public let release: Int32
    public let buildTime: String
    public let releaseInfo: String

    public init(
        major: Int32,
        minor: Int32,
        release: Int32,
        buildTime: String,
        releaseInfo: String
    ) {
        self.major = major
        self.minor = minor
        self.release = release
        self.buildTime = buildTime
        self.releaseInfo = releaseInfo
    }
}

/// A typed argument for a schema-catalogued MageServer RPC.
public struct XMageRPCDeckCardLists: Encodable, Sendable, Equatable {
    public let name: String
    public let author: String
    public let cards: [XMageDeckCardEntry]
    public let sideboard: [XMageDeckCardEntry]

    public init(
        name: String,
        author: String,
        cards: [XMageDeckCardEntry],
        sideboard: [XMageDeckCardEntry]
    ) {
        self.name = name
        self.author = author
        self.cards = cards
        self.sideboard = sideboard
    }
}

public struct XMageRPCSkipPrioritySteps: Encodable, Sendable, Equatable {
    public let upkeep: Bool
    public let draw: Bool
    public let main1: Bool
    public let beforeCombat: Bool
    public let endOfCombat: Bool
    public let main2: Bool
    public let endOfTurn: Bool

    public init(
        upkeep: Bool = false,
        draw: Bool = false,
        main1: Bool = true,
        beforeCombat: Bool = false,
        endOfCombat: Bool = false,
        main2: Bool = true,
        endOfTurn: Bool = false
    ) {
        self.upkeep = upkeep
        self.draw = draw
        self.main1 = main1
        self.beforeCombat = beforeCombat
        self.endOfCombat = endOfCombat
        self.main2 = main2
        self.endOfTurn = endOfTurn
    }
}

public struct XMageRPCUserSkipPrioritySteps: Encodable, Sendable, Equatable {
    public let stopOnDeclareAttackers: Bool
    public let stopOnDeclareBlockersWithZeroPermanents: Bool
    public let stopOnDeclareBlockersWithAnyPermanents: Bool
    public let stopOnAllMainPhases: Bool
    public let stopOnAllEndPhases: Bool
    public let stopOnStackNewObjects: Bool
    public let opponentTurn: XMageRPCSkipPrioritySteps
    public let yourTurn: XMageRPCSkipPrioritySteps

    public init(
        stopOnDeclareAttackers: Bool = true,
        stopOnDeclareBlockersWithZeroPermanents: Bool = false,
        stopOnDeclareBlockersWithAnyPermanents: Bool = true,
        stopOnAllMainPhases: Bool = true,
        stopOnAllEndPhases: Bool = true,
        stopOnStackNewObjects: Bool = true,
        opponentTurn: XMageRPCSkipPrioritySteps = .init(),
        yourTurn: XMageRPCSkipPrioritySteps = .init()
    ) {
        self.stopOnDeclareAttackers = stopOnDeclareAttackers
        self.stopOnDeclareBlockersWithZeroPermanents = stopOnDeclareBlockersWithZeroPermanents
        self.stopOnDeclareBlockersWithAnyPermanents = stopOnDeclareBlockersWithAnyPermanents
        self.stopOnAllMainPhases = stopOnAllMainPhases
        self.stopOnAllEndPhases = stopOnAllEndPhases
        self.stopOnStackNewObjects = stopOnStackNewObjects
        self.opponentTurn = opponentTurn
        self.yourTurn = yourTurn
    }
}

public struct XMageRPCUserData: Encodable, Sendable, Equatable {
    public let avatarId: Int32
    public let allowRequestShowHandCards: Bool
    public let confirmEmptyManaPool: Bool
    public let userSkipPrioritySteps: XMageRPCUserSkipPrioritySteps
    public let flagName: String
    public let askMoveToGraveOrder: Bool
    public let manaPoolAutomatic: Bool
    public let manaPoolAutomaticRestricted: Bool
    public let passPriorityCast: Bool
    public let passPriorityActivation: Bool
    public let autoOrderTrigger: Bool
    public let autoTargetLevel: Int32
    public let useSameSettingsForReplacementEffects: Bool
    public let useFirstManaAbility: Bool
    public let userIDStr: String

    private enum CodingKeys: String, CodingKey {
        case avatarId, allowRequestShowHandCards, confirmEmptyManaPool
        case userSkipPrioritySteps, flagName, askMoveToGraveOrder
        case manaPoolAutomatic, manaPoolAutomaticRestricted
        case passPriorityCast, passPriorityActivation, autoOrderTrigger
        case autoTargetLevel, useSameSettingsForReplacementEffects, useFirstManaAbility
        case userIDStr = "userIdStr"
    }

    public init(
        avatarId: Int32 = 0,
        allowRequestShowHandCards: Bool = false,
        confirmEmptyManaPool: Bool = true,
        userSkipPrioritySteps: XMageRPCUserSkipPrioritySteps = .init(),
        flagName: String = "world.png",
        askMoveToGraveOrder: Bool = false,
        manaPoolAutomatic: Bool = true,
        manaPoolAutomaticRestricted: Bool = true,
        passPriorityCast: Bool = false,
        passPriorityActivation: Bool = false,
        autoOrderTrigger: Bool = true,
        autoTargetLevel: Int32 = 1,
        useSameSettingsForReplacementEffects: Bool = true,
        useFirstManaAbility: Bool = false,
        userIDStr: String = ""
    ) {
        self.avatarId = avatarId
        self.allowRequestShowHandCards = allowRequestShowHandCards
        self.confirmEmptyManaPool = confirmEmptyManaPool
        self.userSkipPrioritySteps = userSkipPrioritySteps
        self.flagName = flagName
        self.askMoveToGraveOrder = askMoveToGraveOrder
        self.manaPoolAutomatic = manaPoolAutomatic
        self.manaPoolAutomaticRestricted = manaPoolAutomaticRestricted
        self.passPriorityCast = passPriorityCast
        self.passPriorityActivation = passPriorityActivation
        self.autoOrderTrigger = autoOrderTrigger
        self.autoTargetLevel = autoTargetLevel
        self.useSameSettingsForReplacementEffects = useSameSettingsForReplacementEffects
        self.useFirstManaAbility = useFirstManaAbility
        self.userIDStr = userIDStr
    }
}

public struct XMageRPCMatchOptions: Encodable, Sendable, Equatable {
    public let name: String
    public let password: String?
    public let gameType: String
    public let deckType: String
    public let playerTypes: [String]
    public let skillLevel: String
    public let matchTimeLimit: String
    public let matchBufferTime: String
    public let mulliganType: String
    public let rated: Bool
    public let spectatorsAllowed: Bool
    public let limited: Bool
    public let multiPlayer: Bool
    public let winsNeeded: Int32

    public init(
        name: String = "Untitled",
        password: String? = nil,
        gameType: String = "Two Player Duel",
        deckType: String = "Constructed - Freeform",
        playerTypes: [String] = ["HUMAN", "HUMAN"],
        skillLevel: String = "CASUAL",
        matchTimeLimit: String = "MIN__25",
        matchBufferTime: String = "NONE",
        mulliganType: String = "GAME_DEFAULT",
        rated: Bool = false,
        spectatorsAllowed: Bool = true,
        limited: Bool = false,
        multiPlayer: Bool = false,
        winsNeeded: Int32 = 2
    ) {
        self.name = name
        self.password = password
        self.gameType = gameType
        self.deckType = deckType
        self.playerTypes = playerTypes
        self.skillLevel = skillLevel
        self.matchTimeLimit = matchTimeLimit
        self.matchBufferTime = matchBufferTime
        self.mulliganType = mulliganType
        self.rated = rated
        self.spectatorsAllowed = spectatorsAllowed
        self.limited = limited
        self.multiPlayer = multiPlayer
        self.winsNeeded = winsNeeded
    }
}

public struct XMageRPCLimitedOptions: Encodable, Sendable, Equatable {
    public let constructionTime: Int32
    public let isJumpstart: Bool
    public let isRandom: Bool
    public let isReshuffled: Bool
    public let isRichMan: Bool
    public let numberBoosters: Int32
    public let draftCubeName: String?
    public let jumpstartPacks: String?
    public let sets: [String]

    public init(
        constructionTime: Int32 = 0,
        isJumpstart: Bool = false,
        isRandom: Bool = false,
        isReshuffled: Bool = false,
        isRichMan: Bool = false,
        numberBoosters: Int32 = 0,
        draftCubeName: String? = nil,
        jumpstartPacks: String? = nil,
        sets: [String] = []
    ) {
        self.constructionTime = constructionTime
        self.isJumpstart = isJumpstart
        self.isRandom = isRandom
        self.isReshuffled = isReshuffled
        self.isRichMan = isRichMan
        self.numberBoosters = numberBoosters
        self.draftCubeName = draftCubeName
        self.jumpstartPacks = jumpstartPacks
        self.sets = sets
    }
}

public struct XMageRPCTournamentOptions: Encodable, Sendable, Equatable {
    public let minimumRating: Int32
    public let numberRounds: Int32
    public let planeChase: Bool
    public let quitRatio: Int32
    public let watchingAllowed: Bool
    public let limitedOptions: XMageRPCLimitedOptions?
    public let matchOptions: XMageRPCMatchOptions
    public let name: String
    public let password: String?
    public let playerTypes: [String]
    public let tournamentType: String

    public init(
        minimumRating: Int32 = 0,
        numberRounds: Int32 = 0,
        planeChase: Bool = false,
        quitRatio: Int32 = 0,
        watchingAllowed: Bool = true,
        limitedOptions: XMageRPCLimitedOptions? = nil,
        matchOptions: XMageRPCMatchOptions,
        name: String,
        password: String? = nil,
        playerTypes: [String],
        tournamentType: String
    ) {
        self.minimumRating = minimumRating
        self.numberRounds = numberRounds
        self.planeChase = planeChase
        self.quitRatio = quitRatio
        self.watchingAllowed = watchingAllowed
        self.limitedOptions = limitedOptions
        self.matchOptions = matchOptions
        self.name = name
        self.password = password
        self.playerTypes = playerTypes
        self.tournamentType = tournamentType
    }
}

public enum XMagePassPriorityAction: Sendable {
    case untilMyNextTurn
    case untilTurnEndStep
    case untilNextMainPhase
    case untilNextTurn
    case untilNextTurnSkipStack
    case untilStackResolved
    case untilEndStepBeforeMyNextTurn
    case cancelAllActions
}

public enum XMagePlayerAction: Sendable {
    case passPriority(XMagePassPriorityAction)
    case undo
    case rollbackTurns(Int32)
    case approveRollback
    case denyRollback
    case concede

    case manaAutoPayment(enabled: Bool)
    case restrictedManaAutoPayment(enabled: Bool)
    case useFirstManaAbility(enabled: Bool)
    case holdPriority(enabled: Bool)
    case permissionRequestsAllowed(enabled: Bool)

    case grantHandVisibility(toPlayerID: String)
    case revokeHandVisibility
    case requestHandVisibility(ofPlayerID: String)
    case viewLimitedDeck(ofPlayerID: String)
    case viewSideboard(ofPlayerID: String)

    case resetAutoSelectReplacementEffects
    case resetTriggerOrder
    case triggerOrderByAbility(abilityID: String, first: Bool)
    case triggerOrderByName(name: String, first: Bool)

    case resetAutoAnswers
    case autoAnswerByAbility(abilityID: String, message: String, yes: Bool)
    case autoAnswerByText(message: String, yes: Bool)
}

public enum XMageRPCArgument: Encodable, Sendable {
    case null
    case string(String)
    case boolean(Bool)
    case integer(Int32)
    case long(Int64)
    case uuid(String)
    case uuidSet([String])
    case mageVersion(XMageRPCMageVersion)
    case deckCardLists(XMageRPCDeckCardLists)
    case userData(XMageRPCUserData)
    case matchOptions(XMageRPCMatchOptions)
    case tournamentOptions(XMageRPCTournamentOptions)
    case javaEnum(className: String, value: String)

    private enum CodingKeys: String, CodingKey {
        case type
        case value
        case javaClass = "class"
        case major
        case minor
        case release
        case buildTime
        case releaseInfo
        case name
        case author
        case cards
        case sideboard
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .null:
            try container.encode("null", forKey: .type)
        case .string(let value):
            try container.encode("string", forKey: .type)
            try container.encode(value, forKey: .value)
        case .boolean(let value):
            try container.encode("boolean", forKey: .type)
            try container.encode(value, forKey: .value)
        case .integer(let value):
            try container.encode("integer", forKey: .type)
            try container.encode(value, forKey: .value)
        case .long(let value):
            try container.encode("long", forKey: .type)
            try container.encode(value, forKey: .value)
        case .uuid(let value):
            try container.encode("uuid", forKey: .type)
            try container.encode(value, forKey: .value)
        case .uuidSet(let values):
            try container.encode("uuidSet", forKey: .type)
            try container.encode(values, forKey: .value)
        case .mageVersion(let version):
            try container.encode("mageVersion", forKey: .type)
            try container.encode(version.major, forKey: .major)
            try container.encode(version.minor, forKey: .minor)
            try container.encode(version.release, forKey: .release)
            try container.encode(version.buildTime, forKey: .buildTime)
            try container.encode(version.releaseInfo, forKey: .releaseInfo)
        case .deckCardLists(let deck):
            try container.encode("deckCardLists", forKey: .type)
            try container.encode(deck.name, forKey: .name)
            try container.encode(deck.author, forKey: .author)
            try container.encode(deck.cards, forKey: .cards)
            try container.encode(deck.sideboard, forKey: .sideboard)
        case .userData(let userData):
            try container.encode("userData", forKey: .type)
            try container.encode(userData, forKey: .value)
        case .matchOptions(let options):
            try container.encode("matchOptions", forKey: .type)
            try container.encode(options, forKey: .value)
        case .tournamentOptions(let options):
            try container.encode("tournamentOptions", forKey: .type)
            try container.encode(options, forKey: .value)
        case .javaEnum(let className, let value):
            try container.encode("enum", forKey: .type)
            try container.encode(className, forKey: .javaClass)
            try container.encode(value, forKey: .value)
        }
    }
}

extension XMagePlayerAction {
    func rpcFields() throws -> (name: String, data: XMageRPCArgument) {
        switch self {
        case .passPriority(let action):
            let name: String
            switch action {
            case .untilMyNextTurn: name = "PASS_PRIORITY_UNTIL_MY_NEXT_TURN"
            case .untilTurnEndStep: name = "PASS_PRIORITY_UNTIL_TURN_END_STEP"
            case .untilNextMainPhase: name = "PASS_PRIORITY_UNTIL_NEXT_MAIN_PHASE"
            case .untilNextTurn: name = "PASS_PRIORITY_UNTIL_NEXT_TURN"
            case .untilNextTurnSkipStack: name = "PASS_PRIORITY_UNTIL_NEXT_TURN_SKIP_STACK"
            case .untilStackResolved: name = "PASS_PRIORITY_UNTIL_STACK_RESOLVED"
            case .untilEndStepBeforeMyNextTurn: name = "PASS_PRIORITY_UNTIL_END_STEP_BEFORE_MY_NEXT_TURN"
            case .cancelAllActions: name = "PASS_PRIORITY_CANCEL_ALL_ACTIONS"
            }
            return (name, .null)
        case .undo:
            return ("UNDO", .null)
        case .rollbackTurns(let turns):
            guard turns >= 0 else {
                throw XMageNativeSessionError.rpc("rollback turn count cannot be negative")
            }
            return ("ROLLBACK_TURNS", .integer(turns))
        case .approveRollback:
            return ("ADD_PERMISSION_TO_ROLLBACK_TURN", .null)
        case .denyRollback:
            return ("DENY_PERMISSION_TO_ROLLBACK_TURN", .null)
        case .concede:
            return ("CONCEDE", .null)
        case .manaAutoPayment(let enabled):
            return (enabled ? "MANA_AUTO_PAYMENT_ON" : "MANA_AUTO_PAYMENT_OFF", .null)
        case .restrictedManaAutoPayment(let enabled):
            return (
                enabled ? "MANA_AUTO_PAYMENT_RESTRICTED_ON" : "MANA_AUTO_PAYMENT_RESTRICTED_OFF",
                .null
            )
        case .useFirstManaAbility(let enabled):
            return (enabled ? "USE_FIRST_MANA_ABILITY_ON" : "USE_FIRST_MANA_ABILITY_OFF", .null)
        case .holdPriority(let enabled):
            return (enabled ? "HOLD_PRIORITY" : "UNHOLD_PRIORITY", .null)
        case .permissionRequestsAllowed(let enabled):
            return (enabled ? "PERMISSION_REQUESTS_ALLOWED_ON" : "PERMISSION_REQUESTS_ALLOWED_OFF", .null)
        case .grantHandVisibility(let playerID):
            return try ("ADD_PERMISSION_TO_SEE_HAND_CARDS", .uuid(Self.validUUID(playerID)))
        case .revokeHandVisibility:
            return ("REVOKE_PERMISSIONS_TO_SEE_HAND_CARDS", .null)
        case .requestHandVisibility(let playerID):
            return try ("REQUEST_PERMISSION_TO_SEE_HAND_CARDS", .uuid(Self.validUUID(playerID)))
        case .viewLimitedDeck(let playerID):
            return try ("VIEW_LIMITED_DECK", .uuid(Self.validUUID(playerID)))
        case .viewSideboard(let playerID):
            return try ("VIEW_SIDEBOARD", .uuid(Self.validUUID(playerID)))
        case .resetAutoSelectReplacementEffects:
            return ("RESET_AUTO_SELECT_REPLACEMENT_EFFECTS", .null)
        case .resetTriggerOrder:
            return ("TRIGGER_AUTO_ORDER_RESET_ALL", .null)
        case .triggerOrderByAbility(let abilityID, let first):
            return try (
                first ? "TRIGGER_AUTO_ORDER_ABILITY_FIRST" : "TRIGGER_AUTO_ORDER_ABILITY_LAST",
                .uuid(Self.validUUID(abilityID))
            )
        case .triggerOrderByName(let name, let first):
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !name.contains("{this}") else {
                throw XMageNativeSessionError.rpc("trigger name must be a complete rules name without {this}")
            }
            return (first ? "TRIGGER_AUTO_ORDER_NAME_FIRST" : "TRIGGER_AUTO_ORDER_NAME_LAST", .string(name))
        case .resetAutoAnswers:
            return ("REQUEST_AUTO_ANSWER_RESET_ALL", .null)
        case .autoAnswerByAbility(let abilityID, let message, let yes):
            let key = try Self.validUUID(abilityID).lowercased() + "#" + message
            return (yes ? "REQUEST_AUTO_ANSWER_ID_YES" : "REQUEST_AUTO_ANSWER_ID_NO", .string(key))
        case .autoAnswerByText(let message, let yes):
            return (yes ? "REQUEST_AUTO_ANSWER_TEXT_YES" : "REQUEST_AUTO_ANSWER_TEXT_NO", .string(message))
        }
    }

    private static func validUUID(_ value: String) throws -> String {
        guard let uuid = UUID(uuidString: value) else {
            throw XMageNativeSessionError.rpc("player action requires a valid UUID")
        }
        return uuid.uuidString
    }
}

public enum XMageManaType: String, CaseIterable, Sendable {
    case black = "BLACK"
    case blue = "BLUE"
    case green = "GREEN"
    case red = "RED"
    case white = "WHITE"
    case generic = "GENERIC"
    case colorless = "COLORLESS"
}

public struct XMageNativeEvent: Sendable {
    public let messageID: Int32
    public let methodName: String
    public let eventKind: String
    public let objectID: String?
    public let payloadJSON: String
    public let rawWireBytes: Data
}

public struct XMageDeckCardEntry: Encodable, Equatable, Sendable {
    public let amount: Int
    public let cardName: String
    public let setCode: String
    public let cardNumber: String

    private enum CodingKeys: String, CodingKey {
        case amount
        case cardName = "card_name"
        case setCode = "set_code"
        case cardNumber = "card_number"
    }

    public init(amount: Int, cardName: String, setCode: String, cardNumber: String) {
        self.amount = amount
        self.cardName = cardName
        self.setCode = setCode
        self.cardNumber = cardNumber
    }
}

public struct XMageServerGameType: Decodable, Equatable, Sendable, Identifiable {
    public let name: String
    public let minPlayers: Int
    public let maxPlayers: Int
    public let numTeams: Int
    public let playersPerTeam: Int
    public let useAttackOption: Bool
    public let useRange: Bool

    public var id: String { name }
}

public struct XMageServerLobbyOptions: Decodable, Equatable, Sendable {
    public let deckTypes: [String]
    public let draftCubes: [String]
    public let gameTypes: [XMageServerGameType]
    public let playerTypes: [String]
    public let testMode: Bool
}

public struct XMageLobbySeat: Decodable, Equatable, Sendable, Identifiable {
    public let playerId: String?
    public let playerIdNode: String?
    public let playerName: String?
    public let playerType: String?
    public let flagName: String?
    public let history: String?
    public let generalRating: Int?
    public let limitedRating: Int?
    public let constructedRating: Int?

    public var id: String {
        playerId ?? playerName ?? "unknown-seat"
    }
}

public struct XMageLobbyTable: Decodable, Equatable, Sendable, Identifiable {
    public let tableId: String?
    public let tableIdNode: String?
    public let tableName: String?
    public let tableState: String?
    public let tableStateText: String?
    public let gameType: String?
    public let deckType: String?
    public let controllerName: String?
    public let additionalInfoFull: String?
    public let additionalInfoShort: String?
    public let createTimeNode: String?
    public let gamesNode: String?
    public let games: [String?]?
    public let minimumRating: String?
    public let quitRatio: String?
    public let seatsInfo: String?
    public let skillLevel: String?
    public let isTournament: Bool?
    public let limited: Bool?
    public let passworded: Bool?
    public let rated: Bool?
    public let spectatorsAllowed: Bool?
    public let seats: [XMageLobbySeat?]?

    public var id: String {
        tableId ?? tableName ?? "unknown-table"
    }

    public var occupiedSeats: [XMageLobbySeat] {
        seats?.compactMap { $0 } ?? []
    }
}

public enum XMageNativeStartFailureKind: Int32, Sendable {
    case retryableTransport = 1
    case nonRetryable = 2
}

/// Stable state reported by the Rust session runtime.
public enum XMageNativeSessionLifecycle: UInt32, Equatable, Sendable {
    case active = 0
    case callbackNeedsRecovery = 1
    case reconnectRequired = 2
    case failed = 3
    case shuttingDown = 4
    case closed = 5
}

public enum XMageNativeSessionError: Error, LocalizedError {
    case start(String)
    case classifiedStart(String, XMageNativeStartFailureKind)
    case poll(String)
    case shutdown(String)
    case rpc(String)
    case rpcRejected(String)
    case invalidEvent

    public var errorDescription: String? {
        switch self {
        case .start(let message), .classifiedStart(let message, _):
            return "XMage session start failed: \(message)"
        case .poll(let message): return "XMage session poll failed: \(message)"
        case .shutdown(let message): return "XMage session shutdown failed: \(message)"
        case .rpc(let message): return "XMage RPC failed: \(message)"
        case .rpcRejected(let message): return "XMage rejected the requested operation: \(message)"
        case .invalidEvent: return "The Rust networking core returned an invalid event."
        }
    }

    public static func isRetryableStartupError(_ error: Error) -> Bool {
        guard let sessionError = error as? XMageNativeSessionError,
              case .classifiedStart(_, .retryableTransport) = sessionError else {
            return false
        }
        return true
    }
}

/// App-facing session contract. The app controller depends on this boundary,
/// allowing its callback/lifecycle integration to be tested without a server.
public protocol XMageSessionDriving: Sendable {
    func nextEvent() throws -> XMageNativeEvent?
    func lifecycle() throws -> XMageNativeSessionLifecycle
    func lobbyOptions() throws -> XMageServerLobbyOptions
    func shutdown() throws
    func listTables() async throws -> [XMageLobbyTable]
    func watchTable(tableID: String, playerSessionID: String) async throws
    func watchGame(gameID: String, playerSessionID: String) async throws
    func joinGame(gameID: String, playerSessionID: String) async throws
    func gameChatID(gameID: String) async throws -> String
    func joinChat(chatID: String) async throws
    func leaveChat(chatID: String) async throws
    func sendChatMessage(chatID: String, message: String) async throws
    func startMatch(tableID: String, playerSessionID: String) async throws
    func quitMatch(gameID: String, playerSessionID: String) async throws
    func createTable(
        tableName: String,
        gameType: String,
        deckType: String,
        password: String?,
        playerSessionID: String
    ) async throws -> String
    func createTournament(
        roomID: String,
        playerSessionID: String,
        options: XMageRPCTournamentOptions
    ) async throws -> XMageLobbyTable?
    func removeTable(tableID: String, playerSessionID: String) async throws
    func joinTable(
        tableID: String,
        playerName: String,
        deckName: String,
        author: String,
        cards: [XMageDeckCardEntry],
        sideboard: [XMageDeckCardEntry],
        password: String,
        playerSessionID: String
    ) async throws
    func invoke(method: String, arguments: [XMageRPCArgument]) async throws
    func invokeResult(method: String, arguments: [XMageRPCArgument]) async throws -> XMageRPCResult
    func sendPlayerAction(
        _ action: XMagePlayerAction,
        gameID: String,
        playerSessionID: String
    ) async throws
    func sendPlayerBoolean(gameID: String, playerSessionID: String, value: Bool) async throws
    func sendPlayerInteger(gameID: String, playerSessionID: String, value: Int32) async throws
    func sendPlayerString(gameID: String, playerSessionID: String, value: String) async throws
    func sendPlayerManaType(
        firstUUID: String,
        secondUUID: String,
        playerSessionID: String,
        manaType: XMageManaType
    ) async throws
    func sendPlayerUUID(gameID: String, playerSessionID: String, valueUUID: String) async throws
}

public extension XMageSessionDriving {
    /// Runs synchronous session teardown away from interactive executors.
    ///
    /// Rust shutdown drains queued RPCs and joins its dedicated worker. Blocking
    /// a user-initiated callback task on that default-QoS worker can trigger a
    /// Darwin priority-inversion warning, so async owners should use this method.
    /// The worker keeps its natural QoS; only the blocking cleanup moves to utility.
    func shutdownAsync() async throws {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                do {
                    try self.shutdown()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func invoke(method: String, arguments: [XMageRPCArgument]) async throws {
        throw XMageNativeSessionError.rpc("generic catalog RPCs are unavailable on this session driver")
    }

    func invokeResult(method: String, arguments: [XMageRPCArgument]) async throws -> XMageRPCResult {
        throw XMageNativeSessionError.rpc("generic catalog RPC result polling is unavailable on this session driver")
    }

    /// Build the schema-pinned PlayerAction enum and its action-specific payload
    /// at the session boundary. Callers never construct the arbitrary Java Object.
    func sendPlayerAction(
        _ action: XMagePlayerAction,
        gameID: String,
        playerSessionID: String
    ) async throws {
        guard UUID(uuidString: gameID) != nil,
              !playerSessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw XMageNativeSessionError.rpc("player action requires a valid game UUID and player session ID")
        }
        let (name, data) = try action.rpcFields()
        try await invoke(
            method: "sendPlayerAction",
            arguments: [
                .javaEnum(className: "mage.constants.PlayerAction", value: name),
                .uuid(gameID),
                .string(playerSessionID),
                data
            ]
        )
    }

    /// Legacy/test drivers without a lifecycle source are treated as terminal.
    func lifecycle() throws -> XMageNativeSessionLifecycle { .failed }

    func listTables() async throws -> [XMageLobbyTable] {
        throw XMageNativeSessionError.rpc("table listing is unavailable on this session driver")
    }

    func watchTable(tableID: String, playerSessionID: String) async throws {
        throw XMageNativeSessionError.rpc("table watching is unavailable on this session driver")
    }

    func watchGame(gameID: String, playerSessionID: String) async throws {
        throw XMageNativeSessionError.rpc("game spectating is unavailable on this session driver")
    }

    func joinGame(gameID: String, playerSessionID: String) async throws {
        throw XMageNativeSessionError.rpc("joining a started game is unavailable on this session driver")
    }

    func gameChatID(gameID: String) async throws -> String {
        throw XMageNativeSessionError.rpc("game chat lookup is unavailable on this session driver")
    }

    func joinChat(chatID: String) async throws {
        throw XMageNativeSessionError.rpc("chat joining is unavailable on this session driver")
    }

    func leaveChat(chatID: String) async throws {
        throw XMageNativeSessionError.rpc("chat leaving is unavailable on this session driver")
    }

    func sendChatMessage(chatID: String, message: String) async throws {
        throw XMageNativeSessionError.rpc("chat messaging is unavailable on this session driver")
    }

    func startMatch(tableID: String, playerSessionID: String) async throws {
        throw XMageNativeSessionError.rpc("match starting is unavailable on this session driver")
    }

    func quitMatch(gameID: String, playerSessionID: String) async throws {
        throw XMageNativeSessionError.rpc("match quitting is unavailable on this session driver")
    }

    func createTable(
        tableName: String,
        gameType: String,
        deckType: String,
        password: String?,
        playerSessionID: String
    ) async throws -> String {
        throw XMageNativeSessionError.rpc("table creation is unavailable on this session driver")
    }

    func createTournament(
        roomID: String,
        playerSessionID: String,
        options: XMageRPCTournamentOptions
    ) async throws -> XMageLobbyTable? {
        let result = try await invokeResult(
            method: "roomCreateTournament",
            arguments: [
                .string(playerSessionID),
                .uuid(roomID),
                .tournamentOptions(options)
            ]
        )
        return try result.decodeTypedResult(XMageLobbyTable.self)
    }

    func removeTable(tableID: String, playerSessionID: String) async throws {
        throw XMageNativeSessionError.rpc("table removal is unavailable on this session driver")
    }

    func joinTable(
        tableID: String,
        playerName: String,
        deckName: String,
        author: String,
        cards: [XMageDeckCardEntry],
        sideboard: [XMageDeckCardEntry],
        password: String,
        playerSessionID: String
    ) async throws {
        throw XMageNativeSessionError.rpc("table joining is unavailable on this session driver")
    }

    func sendPlayerBoolean(gameID: String, playerSessionID: String, value: Bool) async throws {
        throw XMageNativeSessionError.rpc("Boolean prompt responses are unavailable on this session driver")
    }

    func sendPlayerInteger(gameID: String, playerSessionID: String, value: Int32) async throws {
        throw XMageNativeSessionError.rpc("Integer prompt responses are unavailable on this session driver")
    }

    func sendPlayerString(gameID: String, playerSessionID: String, value: String) async throws {
        throw XMageNativeSessionError.rpc("String prompt responses are unavailable on this session driver")
    }

    /// Send a stock Choice response, preserving Java null for cancellation or
    /// an explicitly empty special choice. Empty String is not equivalent.
    func sendPlayerStringResponse(
        gameID: String,
        playerSessionID: String,
        value: String?
    ) async throws {
        if let value {
            try await sendPlayerString(
                gameID: gameID,
                playerSessionID: playerSessionID,
                value: value
            )
        } else {
            try await invoke(
                method: "sendPlayerString",
                arguments: [.uuid(gameID), .string(playerSessionID), .null]
            )
        }
    }

    func sendPlayerManaType(
        firstUUID: String,
        secondUUID: String,
        playerSessionID: String,
        manaType: XMageManaType
    ) async throws {
        throw XMageNativeSessionError.rpc("Mana prompt responses are unavailable on this session driver")
    }

    func sendPlayerUUID(gameID: String, playerSessionID: String, valueUUID: String) async throws {
        throw XMageNativeSessionError.rpc("UUID prompt responses are unavailable on this session driver")
    }
}

public typealias XMageSessionFactory = @Sendable (XMageNativeConnectionOptions) throws -> any XMageSessionDriving
#endif
