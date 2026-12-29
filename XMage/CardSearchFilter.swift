import Foundation

struct CardSearchPrinting: Equatable {
    let setCode: String
    let cardNumber: String
    let rarity: String
}

struct CardSearchFilter {
    let query: String
    let selectedSet: String?
    let selectedTypes: Set<String>
    let selectedRarities: Set<String>
    let selectedColors: Set<String>
    let selectedColorIdentity: Set<String>

    init(
        query: String = "",
        selectedSet: String? = nil,
        selectedTypes: Set<String> = [],
        selectedRarities: Set<String> = [],
        selectedColors: Set<String> = [],
        selectedColorIdentity: Set<String> = []
    ) {
        self.query = query
        self.selectedSet = selectedSet
        self.selectedTypes = selectedTypes
        self.selectedRarities = selectedRarities
        self.selectedColors = selectedColors
        self.selectedColorIdentity = selectedColorIdentity
    }

    static func isCompatible(legality: String?) -> Bool {
        switch legality?.lowercased() {
        case "legal", "restricted":
            return true
        default:
            return false
        }
    }

    static func isCompatible(
        legalities: [String: String],
        formatKeys: [String]
    ) -> Bool {
        formatKeys.contains { formatKey in
            isCompatible(legality: legalities[formatKey])
        }
    }

    static func normalizedRarity(_ rawRarity: String) -> String {
        switch rawRarity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "common":
            return "Common"
        case "uncommon":
            return "Uncommon"
        case "rare":
            return "Rare"
        case "mythic", "mythic rare", "mythicrare":
            return "Mythic Rare"
        case "special", "bonus", "timeshifted":
            return "Special"
        default:
            return rawRarity.trimmingCharacters(in: .whitespacesAndNewlines).capitalized
        }
    }

    func matchingPrintings(_ printings: [CardSearchPrinting]) -> [CardSearchPrinting] {
        printings.filter { printing in
            let setMatches = selectedSet == nil || printing.setCode == selectedSet
            let rarityMatches = selectedRarities.isEmpty
                || selectedRarities.contains(Self.normalizedRarity(printing.rarity))

            return setMatches && rarityMatches
        }
    }

    func matchesCard(
        name: String,
        types: [String],
        colors: [String] = [],
        colorIdentity: [String] = [],
        printings: [CardSearchPrinting]
    ) -> Bool {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let nameMatches = trimmedQuery.isEmpty
            || name.localizedCaseInsensitiveContains(trimmedQuery)

        let typeMatches = selectedTypes.isEmpty
            || types.contains { cardType in
                selectedTypes.contains {
                    $0.caseInsensitiveCompare(cardType) == .orderedSame
                }
            }

        let selectedColoredColors = selectedColors.subtracting(["Colorless"])
        let colorlessSelected = selectedColors.contains("Colorless")
        let cardIsColorless = colors.isEmpty
        let colorMatches = selectedColors.isEmpty
            || (cardIsColorless && colorlessSelected)
            || (!cardIsColorless && colors.contains { selectedColoredColors.contains($0) })

        let selectedIdentityColors = selectedColorIdentity.subtracting(["Colorless"])
        let colorlessIdentitySelected = selectedColorIdentity.contains("Colorless")
        let cardHasColorIdentity = !colorIdentity.isEmpty
        let colorIdentityMatches = selectedColorIdentity.isEmpty
            || (colorlessIdentitySelected && !cardHasColorIdentity)
            || (cardHasColorIdentity && colorIdentity.contains {
                selectedIdentityColors.contains($0)
            })

        return nameMatches
            && typeMatches
            && colorMatches
            && colorIdentityMatches
            && !matchingPrintings(printings).isEmpty
    }
}


struct ParsedDCKLine: Equatable {
    let quantity: Int
    let setCode: String
    let cardNumber: String?
    let rawReference: String
    let name: String
    let isSideboard: Bool
}

enum DCKLineParser {
    static func parse(_ rawLine: String) -> ParsedDCKLine? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }

        let isSideboard = line.uppercased().hasPrefix("SB:")
        let workingLine = isSideboard
            ? String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            : line

        let parts = workingLine.split(
            separator: " ",
            maxSplits: 1,
            omittingEmptySubsequences: true
        )

        guard parts.count == 2, let quantity = Int(parts[0]) else {
            return nil
        }

        let remaining = String(parts[1])
        guard remaining.first == "[",
              let closingBracket = remaining.firstIndex(of: "]") else {
            return nil
        }

        let referenceStart = remaining.index(after: remaining.startIndex)
        let rawReference = String(remaining[referenceStart..<closingBracket])
        guard !rawReference.isEmpty else { return nil }
        let referenceParts = rawReference.split(separator: ":", maxSplits: 1)
        guard let firstReferencePart = referenceParts.first else { return nil }

        let setCode = String(firstReferencePart)
            .trimmingCharacters(in: .whitespaces)
        let cardNumber = referenceParts.count > 1
            ? String(referenceParts[1]).trimmingCharacters(in: .whitespaces)
            : nil

        let nameStart = remaining.index(after: closingBracket)
        let name = String(remaining[nameStart...])
            .trimmingCharacters(in: .whitespaces)

        guard !setCode.isEmpty, !name.isEmpty else {
            return nil
        }

        return ParsedDCKLine(
            quantity: quantity,
            setCode: setCode,
            cardNumber: cardNumber,
            rawReference: rawReference,
            name: name,
            isSideboard: isSideboard
        )
    }
}
