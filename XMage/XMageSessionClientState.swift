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

public struct XMageMutateViewSnapshot: Decodable, Equatable, Sendable {
    public let id: String?
    public let name: String?
}

public struct XMageAbilitySourceCardSnapshot: Decodable, Equatable, Sendable {
    public let className: String?
    public let id: String?
    public let name: String?
    public let displayName: String?
    public let imageFileName: String?
    public let faceDown: Bool?
}

public struct XMagePermanentStateSnapshot: Decodable, Equatable, Sendable {
    public let attachedControllerDiffers: Bool?
    public let attachedToPermanent: Bool?
    public let cloaked: Bool?
    public let controlled: Bool?
    public let copy: Bool?
    public let damage: Int?
    public let disguised: Bool?
    public let flipped: Bool?
    public let manifested: Bool?
    public let morphed: Bool?
    public let mutated: Bool?
    public let phasedIn: Bool?
    public let summoningSickness: Bool?
    public let tapped: Bool?
    public let attachedToUUID: String?
    public let attachmentUUIDs: [String?]?
    public let mutateView: XMageMutateViewSnapshot?
    public let nameController: String?
    public let nameOwner: String?

    private enum CodingKeys: String, CodingKey {
        case attachedControllerDiffers
        case attachedToPermanent
        case cloaked
        case controlled
        case copy
        case damage
        case disguised
        case flipped
        case manifested
        case morphed
        case mutated
        case phasedIn
        case summoningSickness
        case tapped
        case attachedToUUID = "attachedToUuid"
        case attachmentUUIDs = "attachmentUuids"
        case mutateView
        case nameController
        case nameOwner
    }
}

public struct XMageSubTypesSnapshot: Decodable, Equatable, Sendable {
    public let isAllCreatureTypes: Bool?
    public let isAllNonbasicLandTypes: Bool?
}

public struct XMageGameCardSnapshot: Decodable, Equatable, Sendable {
    public let className: String?
    public let name: String?
    public let displayName: String?
    public let displayFullName: String?
    public let alternateName: String?
    public let manaValue: Int?
    public let manaCostLeft: [String?]?
    public let manaCostRight: [String?]?
    public let manaCostLeftStr: [String?]?
    public let manaCostRightStr: [String?]?
    public let power: String?
    public let toughness: String?
    public let loyalty: String?
    public let defense: String?
    public let zone: String?
    public let rarity: String?
    public let abilityType: String?
    public let mageObjectType: String?
    public let frameStyle: String?
    public let cardNumber: String?
    public let expansionSetCode: String?
    public let imageFileName: String?
    public let imageNumber: Int?
    public let gameObject: Bool?
    public let isChoosable: Bool?
    public let isSelected: Bool?
    public let usesVariousArt: Bool?
    public let canAttack: Bool?
    public let canBlock: Bool?
    public let isToken: Bool?
    public let isAbility: Bool?
    public let controlledByOwner: Bool?
    public let extraDeckCard: Bool?
    public let faceDown: Bool?
    public let flipCard: Bool?
    public let hideInfo: Bool?
    public let inViewerOnly: Bool?
    public let isDoubleFacedCard: Bool?
    public let isSplitCard: Bool?
    public let originalIsCopy: Bool?
    public let paid: Bool?
    public let rotate: Bool?
    public let transformable: Bool?
    public let transformed: Bool?
    public let originalColorIdentity: String?
    public let pairedCardUUID: String?
    public let parentIdUUID: String?
    public let bandedCardUUIDs: [String?]?
    public let targetUUIDs: [String?]?
    public let startingDefense: String?
    public let startingLoyalty: String?
    public let leftSplitCostsStr: [String?]?
    public let leftSplitName: String?
    public let leftSplitRules: [String?]?
    public let leftSplitTypeLine: String?
    public let rightSplitCostsStr: [String?]?
    public let rightSplitName: String?
    public let rightSplitRules: [String?]?
    public let rightSplitSpellType: String?
    public let rightSplitTypeLine: String?
    public let rules: [String?]?
    public let cardTypes: [String?]?
    public let superTypes: [String?]?
    public let abilitySourceName: String?
    public let abilitySourceCard: XMageAbilitySourceCardSnapshot?
    public let playableStats: XMagePlayableObjectStatsSnapshot?
    public let permanent: XMagePermanentStateSnapshot?
    public let counters: [XMageCardCounterSnapshot?]?
    public let subTypes: XMageSubTypesSnapshot?

    private enum CodingKeys: String, CodingKey {
        case className
        case name
        case displayName
        case displayFullName
        case alternateName
        case manaValue
        case manaCostLeft
        case manaCostRight
        case manaCostLeftStr
        case manaCostRightStr
        case power
        case toughness
        case loyalty
        case defense
        case zone
        case rarity
        case abilityType
        case mageObjectType
        case frameStyle
        case cardNumber
        case expansionSetCode
        case imageFileName
        case imageNumber
        case gameObject
        case isChoosable
        case isSelected
        case usesVariousArt
        case canAttack
        case canBlock
        case isToken
        case isAbility
        case controlledByOwner
        case extraDeckCard
        case faceDown
        case flipCard
        case hideInfo
        case inViewerOnly
        case isDoubleFacedCard
        case isSplitCard
        case originalIsCopy
        case paid
        case rotate
        case transformable
        case transformed
        case originalColorIdentity
        case pairedCardUUID = "pairedCardUuid"
        case parentIdUUID = "parentIdUuid"
        case bandedCardUUIDs = "bandedCardUuids"
        case targetUUIDs = "targetUuids"
        case startingDefense
        case startingLoyalty
        case leftSplitCostsStr
        case leftSplitName
        case leftSplitRules
        case leftSplitTypeLine
        case rightSplitCostsStr
        case rightSplitName
        case rightSplitRules
        case rightSplitSpellType
        case rightSplitTypeLine
        case rules
        case cardTypes
        case superTypes
        case abilitySourceName
        case abilitySourceCard
        case playableStats
        case permanent
        case counters
        case subTypes
    }
}

public struct XMageCardMapEntrySnapshot: Decodable, Equatable, Sendable {
    public let keyUUID: String?
    public let card: XMageGameCardSnapshot?

    private enum CodingKeys: String, CodingKey {
        case keyUUID = "keyUuid"
        case card
    }
}

public struct XMageCardsViewSnapshot: Decodable, Equatable, Sendable {
    public let entries: [XMageCardMapEntrySnapshot?]?

    private enum CodingKeys: String, CodingKey {
        case entries
    }

    public init(entries: [XMageCardMapEntrySnapshot?]?) {
        self.entries = entries
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            entries = try container.decodeIfPresent([XMageCardMapEntrySnapshot?].self, forKey: .entries)
            return
        }

        var container = try decoder.unkeyedContainer()
        var values: [XMageCardMapEntrySnapshot?] = []
        while !container.isAtEnd {
            values.append(try container.decode(XMageCardMapEntrySnapshot?.self))
        }
        entries = values
    }
}

public struct XMageManaPoolSnapshot: Decodable, Equatable, Sendable {
    public let black: Int?
    public let blue: Int?
    public let colorless: Int?
    public let green: Int?
    public let red: Int?
    public let white: Int?
}

public struct XMageRequestedHandPlayersSnapshot: Decodable, Equatable, Sendable {
    public let playerId: String?

    public let requestedPlayerIds: [String?]?

}

public struct XMagePlayerUserDataSnapshot: Decodable, Equatable, Sendable {
    public let allowRequestShowHandCards: Bool?
    public let askMoveToGraveOrder: Bool?
    public let autoOrderTrigger: Bool?
    public let autoTargetLevel: Int?
    public let avatarId: Int?
    public let confirmEmptyManaPool: Bool?
    public let constructedRating: Int?
    public let generalRating: Int?
    public let groupId: Int?
    public let limitedRating: Int?
    public let matchQuitRatio: Int?
    public let tourneyQuitRatio: Int?
    public let flagName: String?
    public let matchHistory: String?

    public let requestedHandPlayers: [XMageRequestedHandPlayersSnapshot]?
    public let tourneyHistory: String?
    public let userIdStr: String?
    public let manaPoolAutomatic: Bool?
    public let manaPoolAutomaticRestricted: Bool?
    public let passPriorityActivation: Bool?
    public let passPriorityCast: Bool?
    public let useFirstManaAbility: Bool?
    public let useSameSettingsForReplacementEffects: Bool?

    public let userSkipPrioritySteps: XMageUserSkipPriorityStepsSnapshot?
}

public struct XMageUserSkipPriorityStepsSnapshot: Decodable, Equatable, Sendable {
    public let stopOnAllEndPhases: Bool?
    public let stopOnAllMainPhases: Bool?
    public let stopOnDeclareAttackers: Bool?
    public let stopOnDeclareBlockersWithAnyPermanents: Bool?
    public let stopOnDeclareBlockersWithZeroPermanents: Bool?
    public let stopOnStackNewObjects: Bool?
    public let opponentTurn: XMageSkipPriorityStepsSnapshot?
    public let yourTurn: XMageSkipPriorityStepsSnapshot?
}

public struct XMageSkipPriorityStepsSnapshot: Decodable, Equatable, Sendable {
    public let beforeCombat: Bool?
    public let draw: Bool?
    public let endOfCombat: Bool?
    public let endOfTurn: Bool?
    public let main1: Bool?
    public let main2: Bool?
    public let upkeep: Bool?
}

public struct XMageCommandObjectSnapshot: Decodable, Equatable, Sendable {

    public let className: String?

    public let id: String?
    public let name: String?
    public let expansionSetCode: String?
    public let imageFileName: String?
    public let imageNumber: Int?
    public let cardNumber: String?
    public let usesVariousArt: Bool?

    public let rules: [String?]?

    public let playableStats: XMagePlayableObjectStatsSnapshot?
    public let cardView: XMageGameCardSnapshot?
}

public struct XMageCommandListSnapshot: Decodable, Equatable, Sendable {
    public let entries: [XMageCommandObjectSnapshot?]?
}

public struct XMageGamePlayerSnapshot: Decodable, Equatable, Sendable, Identifiable {
    public let playerId: String?
    public let name: String?
    public let life: Int?
    public let isActive: Bool?
    public let isHuman: Bool?
    public let hasPriority: Bool?
    public let hasLeft: Bool?
    public let controlled: Bool?
    public let initiative: Bool?
    public let monarch: Bool?
    public let passedAllTurns: Bool?
    public let passedTurn: Bool?
    public let passedUntilEndOfTurn: Bool?
    public let passedUntilEndStepBeforeMyTurn: Bool?
    public let passedUntilNextMain: Bool?
    public let passedUntilStackResolved: Bool?
    public let bufferTimeLeft: Int?
    public let priorityTimeLeftSecs: Int?
    public let priorityTimeSavedTimeMs: Int64?
    public let statesSavedSize: Int?
    public let timerActive: Bool?
    public let handCount: Int?
    public let libraryCount: Int?
    public let wins: Int?
    public let winsNeeded: Int?
    public let attachments: [String?]?
    public let designationNames: [String?]?
    public let battlefieldCards: XMageCardsViewSnapshot?
    public let battlefieldPermanents: [XMageCardMapEntrySnapshot?]?
    public let graveyard: XMageCardsViewSnapshot?
    public let exile: XMageCardsViewSnapshot?
    public let helperCards: XMageCardsViewSnapshot?
    public let sideboardCards: XMageCardsViewSnapshot?
    public let topCard: XMageGameCardSnapshot?
    public let commandList: XMageCommandListSnapshot?
    public let manaPool: XMageManaPoolSnapshot?
    public let counters: [XMageCardCounterSnapshot?]?
    public let userData: XMagePlayerUserDataSnapshot?

    public var id: String {
        playerId ?? name ?? "unknown-player"
    }
}

public struct XMageCombatGroupSnapshot: Decodable, Equatable, Sendable {
    public let isBlocked: Bool?
    public let attackers: XMageCardsViewSnapshot?
    public let blockers: XMageCardsViewSnapshot?
    public let defenderId: String?
    public let defenderName: String?
}

public struct XMagePlayableObjectRecordSnapshot: Decodable, Equatable, Sendable {
    public let id: String?
    public let value: String?
}

public struct XMagePlayableObjectStatsSnapshot: Decodable, Equatable, Sendable {
    public let basicCastAbilities: [XMagePlayableObjectRecordSnapshot?]?
    public let basicManaAbilities: [XMagePlayableObjectRecordSnapshot?]?
    public let basicPlayAbilities: [XMagePlayableObjectRecordSnapshot?]?
    public let other: [XMagePlayableObjectRecordSnapshot?]?
}

public struct XMagePlayableObjectEntrySnapshot: Decodable, Equatable, Sendable {
    public let keyUUID: String?
    public let stats: XMagePlayableObjectStatsSnapshot?

    private enum CodingKeys: String, CodingKey {
        case keyUUID = "keyUuid"
        case stats
    }
}

public struct XMagePlayableObjectsSnapshot: Decodable, Equatable, Sendable {
    public let entries: [XMagePlayableObjectEntrySnapshot?]?
}

public struct XMageSimpleCardSnapshot: Decodable, Equatable, Sendable {
    public let id: String?
    public let gameObject: Bool?
    public let isChoosable: Bool?
    public let isSelected: Bool?
    public let usesVariousArt: Bool?
    public let cardNumber: String?
    public let expansionSetCode: String?
    public let playableStats: XMagePlayableObjectStatsSnapshot?
}

public struct XMageSimpleCardMapEntrySnapshot: Decodable, Equatable, Sendable {
    public let keyUUID: String?
    public let card: XMageSimpleCardSnapshot?

    private enum CodingKeys: String, CodingKey {
        case keyUUID = "keyUuid"
        case card
    }
}

public struct XMageSimpleCardsViewSnapshot: Decodable, Equatable, Sendable {
    public let entries: [XMageSimpleCardMapEntrySnapshot?]?
}

public struct XMageRevealedCardsSnapshot: Decodable, Equatable, Sendable {
    public let name: String?
    public let cards: XMageCardsViewSnapshot?
}

public struct XMageExileSnapshot: Decodable, Equatable, Sendable {
    public let id: String?
    public let name: String?
    public let cards: XMageCardsViewSnapshot?
}

public struct XMageLookedAtCardsSnapshot: Decodable, Equatable, Sendable {
    public let name: String?
    public let cards: XMageSimpleCardsViewSnapshot?
}

public struct XMageNamedSimpleCardsEntrySnapshot: Decodable, Equatable, Sendable {
    public let playerName: String?
    public let cards: XMageSimpleCardsViewSnapshot?
}

public struct XMageNamedSimpleCardsMapSnapshot: Decodable, Equatable, Sendable {
    public let entries: [XMageNamedSimpleCardsEntrySnapshot?]?
}

public struct XMageGameSnapshot: Decodable, Equatable, Sendable {
    public let bufferTime: Int?
    public let gameCycle: Int?
    public let priorityTime: Int?
    public let rollbackTurnsAllowed: Bool?
    public let special: Bool?
    public let totalEffectsCount: Int?
    public let totalErrorsCount: Int?
    public let turn: Int?
    public let phase: String?
    public let step: String?
    public let activePlayerName: String?
    public let priorityPlayerName: String?
    public let playerViews: [XMageGamePlayerSnapshot?]?
    public let myHand: XMageCardsViewSnapshot?
    public let canPlayObjects: XMagePlayableObjectsSnapshot?
    public let stack: XMageCardsViewSnapshot?
    public let revealedCards: XMageCardsViewSnapshot?
    public let revealedViews: [XMageRevealedCardsSnapshot?]?
    public let companionViews: [XMageRevealedCardsSnapshot?]?
    public let exileViews: [XMageExileSnapshot?]?
    public let lookedAtViews: [XMageLookedAtCardsSnapshot?]?
    public let myHelperEmblems: XMageCardsViewSnapshot?
    public let opponentHands: XMageNamedSimpleCardsMapSnapshot?
    public let watchedHands: XMageNamedSimpleCardsMapSnapshot?
    public let combatGroups: [XMageCombatGroupSnapshot?]?
}

public struct XMageDraftViewSnapshot: Decodable, Equatable, Sendable {
    public let boosterNum: Int?
    public let cardNum: Int?
    public let isCube: Bool?
    public let players: [String?]?
    public let setCodes: [String?]?
    public let setNames: [String?]?
}

public struct XMageDraftPickSuggestionSnapshot: Decodable, Equatable, Sendable {
    public let rank: Int?
    public let cardId: String?
    public let info: String?
    public let source: String?
}

public struct XMageDraftPickSnapshot: Decodable, Equatable, Sendable {
    public let picking: Bool?
    public let timeout: Int?
    public let booster: XMageSimpleCardsViewSnapshot?
    public let pickSuggests: [XMageDraftPickSuggestionSnapshot?]?
    public let picks: XMageSimpleCardsViewSnapshot?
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

private struct XMagePersonalGameMessagePayload: Decodable {
    let message: String?
    let gameView: XMageGameSnapshot?
}

private struct XMageAbilityPickerMessagePayload: Decodable {
    let gameView: XMageGameSnapshot?
}

public struct XMagePersonalGameInformationSnapshot: Equatable, Sendable {
    public let messageID: Int32
    public let gameID: String?
    public let message: String?
    public let gameView: XMageGameSnapshot?

    fileprivate init(event: XMageApplicationEvent) {
        messageID = event.messageID
        gameID = event.objectID
        let payload = event.decodePayload(XMagePersonalGameMessagePayload.self)
        message = payload?.message
        gameView = payload?.gameView
    }
}

public struct XMageReplayGameReferenceSnapshot: Equatable, Sendable {
    public let gameID: String
}

public struct XMageGameEndSnapshot: Decodable, Equatable, Sendable {
    public let loses: Int?
    public let wins: Int?
    public let winsNeeded: Int?
    public let won: Bool?
    public let additionalInfo: String?
    public let gameInfo: String?
    public let matchInfo: String?
    public let clientPlayer: XMageGamePlayerSnapshot?
    public let matchView: XMageMatchSnapshot?
    public let players: [XMageGamePlayerSnapshot?]?
}

public struct XMageAbilityChoiceSnapshot: Equatable, Sendable, Identifiable {
    /// The UUID key from AbilityPickerView.choices and the response sent to XMage.
    public let id: String
    public let label: String

}

public struct XMageMultiAmountMessageSnapshot: Equatable, Sendable, Identifiable {
    public let index: Int
    public let message: String?
    public let minimum: Int
    public let maximum: Int
    public let defaultValue: Int?

    public var id: Int { index }
}

public struct XMagePileCardSnapshot: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String?
    public let cardNumber: String?
    public let expansionSetCode: String?
    public let faceDown: Bool
    public let hideInfo: Bool

    public var displayName: String {
        if hideInfo { return "Hidden card" }
        if faceDown { return "Face-down card" }
        return name ?? "Unknown card"
    }
}

public struct XMageChoiceOptionSnapshot: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    /// Exact value/key submitted to MageServer.sendPlayerString.
    public let responseValue: String
}

public struct XMageChoiceMetadataEntrySnapshot: Equatable, Sendable, Identifiable {
    public let key: String
    public let integerValue: Int?
    public let stringValues: [String?]?

    public var id: String { key }
}

public struct XMageChoicePromptSnapshot: Equatable, Sendable {
    public let className: String?
    public let message: String?
    public let subMessage: String?
    public let required: Bool?
    public let chosenNormal: Bool?
    public let chosenSpecial: Bool?
    public let selectedChoice: String?
    public let selectedChoiceKey: String?
    public let sortData: [XMageChoiceMetadataEntrySnapshot]
    public let hintData: [XMageChoiceMetadataEntrySnapshot]
    public let options: [XMageChoiceOptionSnapshot]
    public let isKeyChoice: Bool
    public let searchEnabled: Bool
    public let searchText: String?
    public let hintType: String?
    public let specialEnabled: Bool
    public let specialCanBeEmpty: Bool
    public let specialText: String?
    public let specialHint: String?
    public let manaColorChoice: Bool?

    init?(json: [String: Any]) {
        className = json["class_name"] as? String
        message = json["message"] as? String
        subMessage = json["sub_message"] as? String
        required = json["required"] as? Bool
        chosenNormal = json["chosen_normal"] as? Bool
        chosenSpecial = json["chosen_special"] as? Bool
        selectedChoice = json["selected_choice"] as? String
        selectedChoiceKey = json["selected_choice_key"] as? String
        sortData = Self.parseMetadataEntries(json["sort_data"], valueKind: .integer)
        hintData = Self.parseMetadataEntries(json["hint_data"], valueKind: .strings)
        searchEnabled = json["search_enabled"] as? Bool ?? false
        searchText = json["search_text"] as? String
        hintType = json["hint_type"] as? String
        specialEnabled = json["special_enabled"] as? Bool ?? false
        specialCanBeEmpty = json["special_can_be_empty"] as? Bool ?? false
        specialText = json["special_text"] as? String
        specialHint = json["special_hint"] as? String
        manaColorChoice = json["mana_color_choice"] as? Bool

        let keyedEntries = json["key_choices"] as? [[String: Any]] ?? []
        let keyedOptions = keyedEntries.compactMap { entry -> XMageChoiceOptionSnapshot? in
            guard let key = entry["key_text"] as? String,
                  let label = entry["value_string"] as? String,
                  !key.isEmpty else {
                return nil
            }
            return XMageChoiceOptionSnapshot(
                id: "key:\(key)",
                label: label,
                responseValue: key
            )
        }

        if !keyedOptions.isEmpty {
            options = keyedOptions
            isKeyChoice = true
        } else {
            let values = (json["choices"] as? [Any] ?? []).compactMap { $0 as? String }
            options = values.enumerated().map { index, value in
                XMageChoiceOptionSnapshot(
                    id: "choice:\(index):\(value)",
                    label: value,
                    responseValue: value
                )
            }
            isKeyChoice = false
        }
    }

    private enum MetadataValueKind {
        case integer
        case strings
    }

    private static func parseMetadataEntries(
        _ raw: Any?,
        valueKind: MetadataValueKind
    ) -> [XMageChoiceMetadataEntrySnapshot] {
        (raw as? [[String: Any]] ?? []).compactMap { entry in
            guard let key = entry["key_text"] as? String, !key.isEmpty else {
                return nil
            }
            switch valueKind {
            case .integer:
                return XMageChoiceMetadataEntrySnapshot(
                    key: key,
                    integerValue: entry["value_integer"] as? Int,
                    stringValues: nil
                )
            case .strings:
                let values = (entry["value_strings"] as? [Any])?.map { value in
                    value as? String
                }
                return XMageChoiceMetadataEntrySnapshot(
                    key: key,
                    integerValue: nil,
                    stringValues: values
                )
            }
        }
    }

    public var canCancel: Bool { required == false }
    public var supportsResponse: Bool {
        !options.isEmpty || canCancel || (specialEnabled && specialCanBeEmpty)
    }
}

public struct XMageSelectableObjectSnapshot: Equatable, Sendable, Identifiable {
    /// UUID advertised by the active server prompt.
    public let id: String
    public let label: String
    public let isSelected: Bool
}

public typealias XMageTargetOptionSnapshot = XMageSelectableObjectSnapshot

public enum XMageGameSelectionKind: String, Equatable, Sendable {
    case attackers
    case blockers
}

public struct XMagePromptButtonSnapshot: Equatable, Sendable, Identifiable {
    public let index: Int
    public let action: String?
    public let text: String?

    public var id: Int { index }
}

public struct XMagePromptOptionSnapshot: Equatable, Sendable, Identifiable {
    public let key: String
    public let valueClassName: String?
    public let stringValue: String?
    public let booleanValue: Bool?
    public let integerValue: Int?
    public let stringValues: [String?]?
    public let uuidValues: [String?]?

    public var id: String { key }
}

public struct XMageGamePromptSnapshot: Equatable, Sendable {
    public let messageID: Int32
    /// Local connection epoch; callback message IDs restart after reconnect.
    public let sessionGeneration: UInt64
    /// XMage's ClientCallback.objectId is the game UUID for GAME_* dialog callbacks.
    public let gameID: String?
    public let matchID: String?
    public let relatedUserID: String?
    public let roomID: String?
    public let tableID: String?
    public let tournamentID: String?
    public let kind: String
    public let title: String?
    public let message: String?
    public let minimum: Int?
    public let maximum: Int?
    public let flag: Bool?
    public let windowSizeRatio: Double?
    public let relatedUserName: String?
    public let buttons: [String]
    public let actionButtons: [XMagePromptButtonSnapshot]
    public let optionEntries: [XMagePromptOptionSnapshot]
    public let abilityChoices: [XMageAbilityChoiceSnapshot]
    /// Current game context attached to the AbilityPickerView, when supplied.
    public let gameView: XMageGameSnapshot?
    public let multiAmountMessages: [XMageMultiAmountMessageSnapshot]
    public let header: String?
    public let canCancel: Bool?
    public let pile1: [XMagePileCardSnapshot]?
    public let pile2: [XMagePileCardSnapshot]?
    public let choice: XMageChoicePromptSnapshot?
    public let targetOptions: [XMageTargetOptionSnapshot]
    public let targetOptionsComplete: Bool
    public let targetCanFinishSelection: Bool
    public let targetFinishLabel: String?
    public let selectionKind: XMageGameSelectionKind?
    public let selectionOptions: [XMageSelectableObjectSnapshot]
    public let selectionOptionsComplete: Bool
    public let selectionSpecialLabel: String?

    public var supportsAmountResponse: Bool {
        guard kind == "prompt.get_amount",
              gameID != nil,
              let minimum,
              let maximum else {
            return false
        }
        return minimum <= maximum
    }

    public var supportsMultiAmountResponse: Bool {
        guard kind == "prompt.get_multi_amount",
              let gameID, UUID(uuidString: gameID) != nil,
              let minimum, let maximum,
              minimum <= maximum,
              Int32(exactly: minimum) != nil,
              Int32(exactly: maximum) != nil,
              !multiAmountMessages.isEmpty else {
            return false
        }
        return multiAmountMessages.allSatisfy { item in
            item.minimum <= item.maximum
                && Int32(exactly: item.minimum) != nil
                && Int32(exactly: item.maximum) != nil
                && (item.defaultValue.map { $0 >= item.minimum && $0 <= item.maximum && Int32(exactly: $0) != nil } ?? true)
        }
    }

    public var supportsPileResponse: Bool {
        guard kind == "prompt.choose_pile",
              let gameID,
              UUID(uuidString: gameID) != nil else {
            return false
        }
        return pile1 != nil && pile2 != nil
    }

    public var supportsChoiceResponse: Bool {
        guard kind == "prompt.choose_choice",
              let gameID,
              UUID(uuidString: gameID) != nil,
              let choice else {
            return false
        }
        return choice.supportsResponse
    }

    public var supportsTargetResponse: Bool {
        guard kind == "prompt.target",
              let gameID,
              UUID(uuidString: gameID) != nil else {
            return false
        }
        return (targetOptionsComplete && !targetOptions.isEmpty) || targetCanFinishSelection
    }

    public var supportsSelectionResponse: Bool {
        guard kind == "prompt.select",
              let gameID,
              UUID(uuidString: gameID) != nil,
              selectionKind != nil else {
            return false
        }
        return true
    }

    public var supportsBooleanResponse: Bool {
        kind == "prompt.ask" && gameID != nil
    }

    public var supportsAbilityResponse: Bool {
        guard kind == "prompt.choose_ability",
              let gameID,
              UUID(uuidString: gameID) != nil else {
            return false
        }
        return !abilityChoices.isEmpty
    }

    init?(event: XMageApplicationEvent, sessionGeneration: UInt64) {
        guard event.eventKind.hasPrefix("prompt.") else { return nil }
        guard let data = event.payloadJSON.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        messageID = event.messageID
        self.sessionGeneration = sessionGeneration
        gameID = root["game_id"] as? String ?? event.objectID
        matchID = root["match_id"] as? String
        relatedUserID = root["related_user_id"] as? String
        roomID = root["room_id"] as? String
        tableID = root["table_id"] as? String
        tournamentID = root["tournament_id"] as? String
        kind = event.eventKind
        let rawOptionEntries = root["options_entries"] as? [[String: Any]] ?? []
        let optionTitle = rawOptionEntries.first(where: { $0["key_text"] as? String == "title" })?["value_string"] as? String
        title = (root["title"] as? String) ?? optionTitle
        header = rawOptionEntries.first(where: { $0["key_text"] as? String == "header" })?["value_string"] as? String
        canCancel = rawOptionEntries.first(where: { $0["key_text"] as? String == "canCancel" })?["value_boolean"] as? Bool
        message = root["message"] as? String
        minimum = root["min"] as? Int
        maximum = root["max"] as? Int
        flag = root["flag"] as? Bool
        windowSizeRatio = root["window_size_ratio"] as? Double
        relatedUserName = root["related_user_name"] as? String
        actionButtons = Self.parseButtons(root)
        buttons = actionButtons.compactMap(\.text).filter { !$0.isEmpty }
        optionEntries = Self.parseOptionEntries(rawOptionEntries)
        abilityChoices = Self.parseAbilityChoices(root["choices"])
        gameView = kind == "prompt.choose_ability"
            ? event.decodePayload(XMageAbilityPickerMessagePayload.self)?.gameView
            : nil
        multiAmountMessages = Self.parseMultiAmountMessages(root["multi_amount_messages"])
        pile1 = Self.parsePile(root["cards_view1"], idPrefix: "pile1")
        pile2 = Self.parsePile(root["cards_view2"], idPrefix: "pile2")
        choice = (root["choice"] as? [String: Any]).flatMap(XMageChoicePromptSnapshot.init(json:))
        let targetData = Self.parseTargetOptions(root: root, optionEntries: rawOptionEntries)
        targetOptions = targetData.options
        targetOptionsComplete = targetData.complete
        targetCanFinishSelection = flag == false
        targetFinishLabel = rawOptionEntries.first(where: {
            $0["key_text"] as? String == "UI.right.btn.text"
        })?["value_string"] as? String
        let selection = Self.parseSelectionOptions(root: root, optionEntries: rawOptionEntries)
        selectionKind = selection.kind
        selectionOptions = selection.options
        selectionOptionsComplete = selection.complete
        selectionSpecialLabel = selection.specialLabel
    }

    private static func parseButtons(_ root: [String: Any]) -> [XMagePromptButtonSnapshot] {
        (1...3).compactMap { index in
            let action = root["button\(index)_action"] as? String
            let text = root["button\(index)_text"] as? String
            guard action?.isEmpty == false || text?.isEmpty == false else { return nil }
            return XMagePromptButtonSnapshot(index: index, action: action, text: text)
        }
    }

    private static func parseOptionEntries(_ entries: [[String: Any]]) -> [XMagePromptOptionSnapshot] {
        entries.compactMap { entry in
            guard let key = entry["key_text"] as? String, !key.isEmpty else { return nil }
            let strings = (entry["value_strings"] as? [Any])?.map { $0 as? String }
            let uuids = (entry["value_uuids"] as? [Any])?.map { $0 as? String }
            return XMagePromptOptionSnapshot(
                key: key,
                valueClassName: entry["value_class_name"] as? String,
                stringValue: entry["value_string"] as? String,
                booleanValue: entry["value_boolean"] as? Bool,
                integerValue: entry["value_integer"] as? Int,
                stringValues: strings,
                uuidValues: uuids
            )
        }
    }

    private static func parsePile(_ value: Any?, idPrefix: String) -> [XMagePileCardSnapshot]? {
        guard let cardsView = value as? [String: Any],
              let entries = cardsView["entries"] as? [[String: Any]] else {
            return nil
        }
        return entries.enumerated().map { index, entry in
            let card = entry["card"] as? [String: Any] ?? [:]
            let faceDown = card["face_down"] as? Bool ?? false
            let hideInfo = card["hide_info"] as? Bool ?? false
            let hidden = faceDown || hideInfo
            return XMagePileCardSnapshot(
                id: (entry["key_uuid"] as? String) ?? "\(idPrefix)-\(index)",
                name: hidden ? nil : (
                    (card["display_name"] as? String)
                        ?? (card["display_full_name"] as? String)
                        ?? (card["name"] as? String)
                ),
                cardNumber: hidden ? nil : card["card_number"] as? String,
                expansionSetCode: hidden ? nil : card["expansion_set_code"] as? String,
                faceDown: faceDown,
                hideInfo: hideInfo
            )
        }
    }

    private static func parseMultiAmountMessages(_ value: Any?) -> [XMageMultiAmountMessageSnapshot] {
        guard let entries = value as? [Any], !entries.isEmpty else { return [] }
        var messages: [XMageMultiAmountMessageSnapshot] = []
        messages.reserveCapacity(entries.count)
        for (index, rawEntry) in entries.enumerated() {
            guard let entry = rawEntry as? [String: Any],
                  let minimum = entry["min"] as? Int,
                  let maximum = entry["max"] as? Int,
                  minimum <= maximum else {
                return []
            }
            let defaultValue = entry["default_value"] as? Int
            if let defaultValue, (defaultValue < minimum || defaultValue > maximum) {
                return []
            }
            messages.append(XMageMultiAmountMessageSnapshot(
                index: index,
                message: entry["message"] as? String,
                minimum: minimum,
                maximum: maximum,
                defaultValue: defaultValue
            ))
        }
        return messages
    }

    private static func parseAbilityChoices(_ value: Any?) -> [XMageAbilityChoiceSnapshot] {
        guard let entries = value as? [[String: Any]], !entries.isEmpty else { return [] }

        var seen = Set<String>()
        var choices: [XMageAbilityChoiceSnapshot] = []
        choices.reserveCapacity(entries.count)

        for entry in entries {
            guard let id = entry["id"] as? String,
                  UUID(uuidString: id) != nil,
                  let label = entry["label"] as? String,
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return []
            }
            guard seen.insert(id.lowercased()).inserted else { return [] }
            choices.append(XMageAbilityChoiceSnapshot(
                id: id,
                label: label
            ))
        }
        return choices
    }

    private static func parseSelectionOptions(
        root: [String: Any],
        optionEntries: [[String: Any]]
    ) -> (
        kind: XMageGameSelectionKind?,
        options: [XMageSelectableObjectSnapshot],
        complete: Bool,
        specialLabel: String?
    ) {
        let attackersEntry = optionEntries.first(where: {
            $0["key_text"] as? String == "possibleAttackers"
        })
        let blockersEntry = optionEntries.first(where: {
            $0["key_text"] as? String == "possibleBlockers"
        })
        guard (attackersEntry == nil) != (blockersEntry == nil) else {
            return (nil, [], false, nil)
        }

        let kind: XMageGameSelectionKind = attackersEntry != nil ? .attackers : .blockers
        let candidateEntry = attackersEntry ?? blockersEntry
        guard let rawIDs = candidateEntry?["value_uuids"] as? [Any] else {
            return (kind, [], false, nil)
        }

        var ids: [String] = []
        var seen = Set<String>()
        var candidatesValid = true
        for raw in rawIDs {
            guard let id = raw as? String,
                  UUID(uuidString: id) != nil else {
                candidatesValid = false
                continue
            }
            guard seen.insert(id.lowercased()).inserted else { continue }
            ids.append(id)
        }

        var labels: [String: String] = [:]
        var selectedIDs = Set<String>()
        let players = (root["game_view_typed"] as? [String: Any])?["player_views"] as? [Any] ?? []
        for rawPlayer in players {
            guard let player = rawPlayer as? [String: Any] else { continue }
            let permanents = player["battlefield_permanents"] as? [[String: Any]] ?? []
            for permanent in permanents {
                guard let id = permanent["key_uuid"] as? String,
                      UUID(uuidString: id) != nil,
                      let card = permanent["card"] as? [String: Any] else {
                    continue
                }
                let label: String?
                if card["hide_info"] as? Bool == true {
                    label = "Hidden card"
                } else if card["face_down"] as? Bool == true {
                    label = "Face-down card"
                } else {
                    label = (card["display_name"] as? String)
                        ?? (card["display_full_name"] as? String)
                        ?? (card["name"] as? String)
                }
                if let label, !label.isEmpty {
                    labels[id.lowercased()] = label
                }
                if card["is_selected"] as? Bool == true {
                    selectedIDs.insert(id.lowercased())
                }
            }
        }

        let options = ids.compactMap { id -> XMageSelectableObjectSnapshot? in
            guard let label = labels[id.lowercased()] else { return nil }
            return XMageSelectableObjectSnapshot(
                id: id,
                label: label,
                isSelected: selectedIDs.contains(id.lowercased())
            )
        }
        let specialLabel = kind == .attackers
            ? optionEntries.first(where: {
                $0["key_text"] as? String == "specialButton"
            })?["value_string"] as? String
            : nil
        return (kind, options, candidatesValid && options.count == ids.count, specialLabel)
    }

    private static func parseTargetOptions(
        root: [String: Any],
        optionEntries: [[String: Any]]
    ) -> (options: [XMageTargetOptionSnapshot], complete: Bool) {
        func decodeUUIDs(_ raw: Any?) -> (ids: [String], valid: Bool) {
            guard let values = raw as? [Any] else { return ([], raw == nil) }
            var ids: [String] = []
            var seen = Set<String>()
            var valid = true
            for value in values {
                guard let id = value as? String, UUID(uuidString: id) != nil else {
                    valid = false
                    continue
                }
                if seen.insert(id.lowercased()).inserted {
                    ids.append(id)
                }
            }
            return (ids, valid)
        }

        let possibleEntry = optionEntries.first(where: {
            $0["key_text"] as? String == "possibleTargets"
        })
        let chosenEntry = optionEntries.first(where: {
            $0["key_text"] as? String == "chosenTargets"
        })
        let direct = decodeUUIDs(root["target_ids"])
        let possible = decodeUUIDs(possibleEntry?["value_uuids"])
        let chosen = decodeUUIDs(chosenEntry?["value_uuids"])
        var ids: [String] = []
        var seen = Set<String>()
        for id in direct.ids + possible.ids + chosen.ids where seen.insert(id.lowercased()).inserted {
            ids.append(id)
        }
        let candidatesValid = direct.valid && possible.valid && chosen.valid
        guard !ids.isEmpty else { return ([], false) }

        var labels: [String: String] = [:]
        let cardsView = root["cards_view1_typed"] as? [String: Any]
        for entry in cardsView?["entries"] as? [[String: Any]] ?? [] {
            guard let id = entry["key_uuid"] as? String,
                  let card = entry["card"] as? [String: Any] else {
                continue
            }
            let label: String?
            if card["hide_info"] as? Bool == true {
                label = "Hidden card"
            } else if card["face_down"] as? Bool == true {
                label = "Face-down card"
            } else {
                label = (card["display_name"] as? String)
                    ?? (card["display_full_name"] as? String)
                    ?? (card["name"] as? String)
            }
            if let label, !label.isEmpty {
                labels[id.lowercased()] = label
            }
        }

        let players = (root["game_view_typed"] as? [String: Any])?["player_views"] as? [Any] ?? []
        for rawPlayer in players {
            guard let player = rawPlayer as? [String: Any],
                  let id = player["player_id_uuid"] as? String,
                  let name = player["name"] as? String,
                  !name.isEmpty else {
                continue
            }
            labels[id.lowercased()] = "Player: \(name)"
        }

        let selected = Set(chosen.ids.map { $0.lowercased() })
        let options = ids.compactMap { id -> XMageTargetOptionSnapshot? in
            guard let label = labels[id.lowercased()] else { return nil }
            return XMageTargetOptionSnapshot(
                id: id,
                label: label,
                isSelected: selected.contains(id.lowercased())
            )
        }
        return (options, candidatesValid && options.count == ids.count)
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
    private var activeGameID: String?
    public private(set) var draftSnapshot: XMageDraftSnapshot?
    public private(set) var gameResult: XMageGameEndSnapshot?
    public private(set) var replayGameReference: XMageReplayGameReferenceSnapshot?
    public private(set) var latestPrompt: XMageGamePromptSnapshot?
    public private(set) var latestChat: XMageChatSnapshot?
    public private(set) var recentChats: [XMageChatSnapshot] = []
    public private(set) var latestPersonalGameInformation: XMagePersonalGameInformationSnapshot?
    public private(set) var latestTableEvent: XMageClientEventSummary?
    public private(set) var recentEvents: [XMageClientEventSummary] = []

    public init() {}

    public mutating func beginWatchingGame() {
        gameSnapshot = nil
        draftSnapshot = nil
        gameResult = nil
        replayGameReference = nil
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
        latestPersonalGameInformation = nil
        latestTableEvent = nil
        recentEvents.removeAll(keepingCapacity: false)
    }

    public mutating func dismissPrompt(_ prompt: XMageGamePromptSnapshot) {
        guard latestPrompt == prompt else { return }
        latestPrompt = nil
    }

    public mutating func consume(
        _ event: XMageApplicationEvent,
        sessionGeneration: UInt64
    ) {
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

        if event.eventKind == "message.personal_game_information" {
            latestPersonalGameInformation = XMagePersonalGameInformationSnapshot(event: event)
        }

        if event.eventKind.hasPrefix("prompt.") {
            latestPrompt = XMageGamePromptSnapshot(
                event: event,
                sessionGeneration: sessionGeneration
            )
        }

        if event.eventKind == "table.replay_game",
           let gameID = event.objectID {
            replayGameReference = XMageReplayGameReferenceSnapshot(gameID: gameID)
        }

        if payloadType == "draft_message",
           let draft = event.decodePayload(XMageDraftSnapshot.self) {
            draftSnapshot = draft
            gameSnapshot = nil
            activeGameID = nil
            gameResult = nil
            latestPrompt = nil
            phase = .draft
        }

        if payloadType == "game_snapshot",
           let game = event.decodePayload(XMageGameSnapshot.self) {
            gameSnapshot = game
            activeGameID = event.objectID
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
            activeGameID = nil
            draftSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            phase = .lobby
        case "table.start_draft":
            gameSnapshot = nil
            activeGameID = nil
            draftSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            phase = .draft
        case "table.draft_init", "table.draft_pick", "update.draft":
            gameSnapshot = nil
            activeGameID = nil
            gameResult = nil
            latestPrompt = nil
            if payloadType != "draft_message" {
                draftSnapshot = nil
            }
            phase = .draft
        case "table.start_game":
            let restoredSnapshotArrivedFirst =
                phase == .game
                && gameSnapshot != nil
                && event.objectID != nil
                && event.objectID == activeGameID
            activeGameID = event.objectID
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
                activeGameID = event.objectID
                gameResult = nil
                latestPrompt = nil
                phase = .startingGame
            }
        case "table.game_init":
            if payloadType == "game_snapshot" {
                phase = .game
            } else {
                gameSnapshot = nil
                activeGameID = event.objectID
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
            activeGameID = nil
            replayGameReference = nil
            draftSnapshot = nil
            gameResult = nil
            latestPrompt = nil
            phase = .lobby
        default:
            break
        }
    }
}
