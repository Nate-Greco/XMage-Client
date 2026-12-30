import Foundation

public enum XMageDeckListsValidationError: Error, LocalizedError, Equatable {
    case emptyMainDeck
    case tooManyEntries
    case tooManyCards
    case invalidAmount
    case emptyCardIdentity

    public var errorDescription: String? {
        switch self {
        case .emptyMainDeck:
            return "The main deck must contain at least one card."
        case .tooManyEntries:
            return "The deck contains too many distinct card entries."
        case .tooManyCards:
            return "XMage accepts at most 2,000 cards in a deck."
        case .invalidAmount:
            return "Every deck entry must have a quantity between 1 and 10,000."
        case .emptyCardIdentity:
            return "Every deck entry needs a card name, set code, and collector number."
        }
    }
}

/// One exact card printing in an XMage deck list. Set code and collector
/// number are preserved independently; entries are never collapsed by name.
public struct XMageDeckCardEntry: Codable, Equatable, Sendable {
    public let amount: Int
    public let cardName: String
    public let setCode: String
    public let cardNumber: String

    public init(amount: Int, cardName: String, setCode: String, cardNumber: String) {
        self.amount = amount
        self.cardName = cardName
        self.setCode = setCode
        self.cardNumber = cardNumber
    }

    enum CodingKeys: String, CodingKey {
        case amount
        case cardName = "card_name"
        case setCode = "set_code"
        case cardNumber = "card_number"
    }
}

/// The main-deck and sideboard arrays consumed by the Rust DeckCardLists
/// builder. Encoding is deterministic and mirrors the narrow C ABI contract.
public struct XMageDeckListsPayload: Codable, Equatable, Sendable {
    public let cards: [XMageDeckCardEntry]
    public let sideboard: [XMageDeckCardEntry]

    public init(cards: [XMageDeckCardEntry], sideboard: [XMageDeckCardEntry]) throws {
        guard !cards.isEmpty else {
            throw XMageDeckListsValidationError.emptyMainDeck
        }
        guard cards.count + sideboard.count <= 1_000 else {
            throw XMageDeckListsValidationError.tooManyEntries
        }
        for entry in cards + sideboard {
            guard (1...2_000).contains(entry.amount) else {
                throw XMageDeckListsValidationError.invalidAmount
            }
            guard !entry.cardName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !entry.setCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !entry.cardNumber.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw XMageDeckListsValidationError.emptyCardIdentity
            }
        }
        let totalCards = (cards + sideboard).reduce(0) { $0 + $1.amount }
        guard totalCards <= 2_000 else {
            throw XMageDeckListsValidationError.tooManyCards
        }
        self.cards = cards
        self.sideboard = sideboard
    }

    public func encodedJSON() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard let value = String(data: data, encoding: .utf8) else {
            throw XMageDeckListsValidationError.emptyCardIdentity
        }
        return value
    }
}
