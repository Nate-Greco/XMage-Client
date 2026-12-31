#if os(macOS)
import SwiftUI

enum BattlefieldInspectorTab: String, CaseIterable, Identifiable {
    case card = "Card"
    case stack = "Stack"
    case log = "Game Log"
    case chat = "Chat"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .card: return "rectangle.portrait"
        case .stack: return "square.stack.3d.up"
        case .log: return "clock.arrow.circlepath"
        case .chat: return "bubble.left.and.bubble.right"
        }
    }
}

struct BattlefieldPreviewPermanent: Identifiable {
    let id: String
    let name: String
    let manaCost: String
    let typeLine: String
    let rulesText: String
    let powerToughness: String?
    let counters: String?
    let symbol: String
    let accent: Color
    let isTapped: Bool
}

struct BattlefieldPreviewPlayer {
    let id: String
    let name: String
    let subtitle: String
    let life: Int
    let handCount: Int
    let libraryCount: Int
    let graveyardCount: Int
    let exileCount: Int
    let commandCount: Int
    let mana: [(symbol: String, count: Int, color: Color)]
    let permanents: [BattlefieldPreviewPermanent]
    let isActive: Bool
    let hasPriority: Bool
    let isLocalPlayer: Bool
}

struct BattlefieldPreviewStackItem: Identifiable {
    let id: String
    let name: String
    let kind: String
    let controller: String
    let target: String
    let manaCost: String
}

struct BattlefieldPreviewLogEntry: Identifiable {
    let id: Int
    let time: String
    let message: String
    let detail: String
    let symbol: String
}

enum BattlefieldPreviewFixture {
    static let opponent = BattlefieldPreviewPlayer(
        id: "opponent",
        name: "Player Two",
        subtitle: "Opponent · Seat 2",
        life: 24,
        handCount: 5,
        libraryCount: 31,
        graveyardCount: 7,
        exileCount: 2,
        commandCount: 0,
        mana: [
            ("U", 1, Color.blue),
            ("B", 2, Color.purple),
            ("C", 1, Color.gray)
        ],
        permanents: [
            BattlefieldPreviewPermanent(
                id: "sheoldred",
                name: "Sheoldred, the Apocalypse",
                manaCost: "2BB",
                typeLine: "Legendary Creature · Phyrexian Praetor",
                rulesText: "Deathtouch. Whenever you draw a card, you gain 2 life. Whenever an opponent draws a card, they lose 2 life.",
                powerToughness: "4/5",
                counters: nil,
                symbol: "crown.fill",
                accent: Color(red: 0.34, green: 0.26, blue: 0.42),
                isTapped: false
            ),
            BattlefieldPreviewPermanent(
                id: "one-ring",
                name: "The One Ring",
                manaCost: "4",
                typeLine: "Legendary Artifact",
                rulesText: "Indestructible. When The One Ring enters, you gain protection from everything until your next turn.",
                powerToughness: nil,
                counters: "2 burden",
                symbol: "circle.hexagongrid.fill",
                accent: Color(red: 0.52, green: 0.39, blue: 0.19),
                isTapped: true
            ),
            BattlefieldPreviewPermanent(
                id: "bowmasters",
                name: "Orcish Bowmasters",
                manaCost: "1B",
                typeLine: "Creature · Orc Archer",
                rulesText: "Flash. When it enters and whenever an opponent draws an extra card, it deals 1 damage to any target.",
                powerToughness: "2/1",
                counters: nil,
                symbol: "target",
                accent: Color(red: 0.36, green: 0.25, blue: 0.25),
                isTapped: false
            ),
            BattlefieldPreviewPermanent(
                id: "swamp",
                name: "Swamp",
                manaCost: "",
                typeLine: "Basic Land · Swamp",
                rulesText: "Tap: Add B.",
                powerToughness: nil,
                counters: nil,
                symbol: "mountain.2.fill",
                accent: Color(red: 0.30, green: 0.27, blue: 0.34),
                isTapped: true
            )
        ],
        isActive: false,
        hasPriority: false,
        isLocalPlayer: false
    )

    static let localPlayer = BattlefieldPreviewPlayer(
        id: "local",
        name: "Player One",
        subtitle: "Seat 1 · Bottom perspective · Spectator",
        life: 18,
        handCount: 6,
        libraryCount: 27,
        graveyardCount: 4,
        exileCount: 1,
        commandCount: 1,
        mana: [
            ("G", 2, Color.green),
            ("U", 1, Color.blue),
            ("W", 1, Color.cyan)
        ],
        permanents: [
            BattlefieldPreviewPermanent(
                id: "rhystic",
                name: "Rhystic Study",
                manaCost: "2U",
                typeLine: "Enchantment",
                rulesText: "Whenever an opponent casts a spell, you may draw a card unless that player pays 1.",
                powerToughness: nil,
                counters: nil,
                symbol: "book.closed.fill",
                accent: Color(red: 0.22, green: 0.37, blue: 0.55),
                isTapped: false
            ),
            BattlefieldPreviewPermanent(
                id: "sol-ring",
                name: "Sol Ring",
                manaCost: "1",
                typeLine: "Artifact",
                rulesText: "Tap: Add CC.",
                powerToughness: nil,
                counters: nil,
                symbol: "sun.max.fill",
                accent: Color(red: 0.55, green: 0.43, blue: 0.20),
                isTapped: true
            ),
            BattlefieldPreviewPermanent(
                id: "birds",
                name: "Birds of Paradise",
                manaCost: "G",
                typeLine: "Creature · Bird",
                rulesText: "Flying. Tap: Add one mana of any colour.",
                powerToughness: "0/1",
                counters: nil,
                symbol: "bird.fill",
                accent: Color(red: 0.26, green: 0.43, blue: 0.32),
                isTapped: false
            ),
            BattlefieldPreviewPermanent(
                id: "arcane",
                name: "Arcane Signet",
                manaCost: "2",
                typeLine: "Artifact",
                rulesText: "Tap: Add one mana of any colour in your commander's colour identity.",
                powerToughness: nil,
                counters: nil,
                symbol: "seal.fill",
                accent: Color(red: 0.40, green: 0.39, blue: 0.48),
                isTapped: false
            ),
            BattlefieldPreviewPermanent(
                id: "command-tower",
                name: "Command Tower",
                manaCost: "",
                typeLine: "Land",
                rulesText: "Tap: Add one mana of any colour in your commander's colour identity.",
                powerToughness: nil,
                counters: nil,
                symbol: "building.2.fill",
                accent: Color(red: 0.32, green: 0.39, blue: 0.42),
                isTapped: false
            )
        ],
        isActive: true,
        hasPriority: true,
        isLocalPlayer: true
    )

    static let stack = [
        BattlefieldPreviewStackItem(
            id: "stack-2",
            name: "Counterspell",
            kind: "Instant",
            controller: "Player Two",
            target: "Rhystic Study",
            manaCost: "UU"
        ),
        BattlefieldPreviewStackItem(
            id: "stack-1",
            name: "Growth Spiral",
            kind: "Instant",
            controller: "Player One",
            target: "No target",
            manaCost: "GU"
        )
    ]

    static let log = [
        BattlefieldPreviewLogEntry(id: 1, time: "10:42:18", message: "Player Two cast Counterspell", detail: "Targeting Rhystic Study", symbol: "sparkles"),
        BattlefieldPreviewLogEntry(id: 2, time: "10:42:12", message: "Player One cast Growth Spiral", detail: "Draw a card, then put a land onto the battlefield", symbol: "sparkles"),
        BattlefieldPreviewLogEntry(id: 3, time: "10:41:58", message: "Player One drew a card", detail: "Draw step", symbol: "rectangle.portrait"),
        BattlefieldPreviewLogEntry(id: 4, time: "10:41:43", message: "Player Two's life total changed", detail: "20 → 24", symbol: "heart.fill"),
        BattlefieldPreviewLogEntry(id: 5, time: "10:41:25", message: "Player Two played Swamp", detail: "Land for turn", symbol: "mountain.2.fill")
    ]

    static let chat = [
        ("Player Two", "Nice, let's see if this resolves."),
        ("Player One", "Response."),
        ("Player Two", "Your turn after this.")
    ]
}

#endif
