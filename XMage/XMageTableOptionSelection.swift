import Foundation

public struct XMageTableGameType: Equatable, Sendable {
    public let name: String
    public let minPlayers: Int
    public let maxPlayers: Int

    public init(name: String, minPlayers: Int, maxPlayers: Int) {
        self.name = name
        self.minPlayers = minPlayers
        self.maxPlayers = maxPlayers
    }
}

public struct XMageTableOptionPair: Equatable, Sendable {
    public let gameType: XMageTableGameType
    public let deckType: String

    public init(gameType: XMageTableGameType, deckType: String) {
        self.gameType = gameType
        self.deckType = deckType
    }
}

/// Chooses a stock-client-compatible format for the live basic-land acceptance deck.
public enum XMageTableOptionSelection {
    public static let basicLandDeckType = "Constructed - Freeform"

    private static let restrictedGameTypeMarkers = [
        "commander",
        "brawl",
        "tiny leaders",
        "oathbreaker",
        "momir basic",
        "penny dreadful",
        "centurion"
    ]

    public static func selectBasicLandTestPair(
        gameTypes: [XMageTableGameType],
        deckTypes: [String],
        playerCount: Int = 2
    ) -> XMageTableOptionPair? {
        guard deckTypes.contains(basicLandDeckType), playerCount >= 2 else {
            return nil
        }

        let candidates = gameTypes
            .filter {
                $0.minPlayers <= playerCount
                    && $0.maxPlayers >= playerCount
                    && isCompatibleWithBasicLandDeck($0.name)
            }
            .sorted {
                score($0.name) < score($1.name)
            }

        guard let gameType = candidates.first else { return nil }
        return XMageTableOptionPair(gameType: gameType, deckType: basicLandDeckType)
    }

    private static func isCompatibleWithBasicLandDeck(_ name: String) -> Bool {
        let normalized = name.lowercased()
        return !restrictedGameTypeMarkers.contains { normalized.contains($0) }
    }

    private static func score(_ name: String) -> Int {
        let normalized = name.lowercased()
        let isFreeform = normalized.contains("freeform")
        let isDuel = normalized.contains("two player duel")
        return (isFreeform ? 0 : 2) + (isDuel ? 0 : 1)
    }
}
