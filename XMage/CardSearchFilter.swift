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
