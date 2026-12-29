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


struct CommanderDeckCard: Equatable {
    let name: String
    let quantity: Int
    let typeLine: String
    let rulesText: String
    let colorIdentity: Set<String>?
    let isCommander: Bool
    let isSideboard: Bool
}

struct CommanderDeckValidationResult: Equatable {
    let issues: [String]
    let colorIdentityVerified: Bool
}

enum CommanderDeckValidator {
    static func validate(
        _ cards: [CommanderDeckCard]
    ) -> CommanderDeckValidationResult {
        var issues: [String] = []
        var colorIdentityVerified = true

        let mainDeck = cards.filter { !$0.isSideboard && $0.quantity > 0 }
        let sideboard = cards.filter { $0.isSideboard && $0.quantity > 0 }
        let mainDeckCount = mainDeck.reduce(0) { $0 + $1.quantity }
        let sideboardCount = sideboard.reduce(0) { $0 + $1.quantity }

        if mainDeckCount != 100 {
            issues.append(
                "Commander decks must contain exactly 100 cards including the commander(s). Main deck: \(mainDeckCount)."
            )
        }

        if sideboardCount > 0 {
            issues.append("Commander decks cannot contain a sideboard.")
        }

        let commanders = cards.filter { $0.isCommander && $0.quantity > 0 }

        if commanders.isEmpty {
            issues.append("Select at least one commander.")
        } else if commanders.count > 2 {
            issues.append("A Commander deck can have one commander or a legal pair of two.")
        }

        for commander in commanders {
            if commander.isSideboard {
                issues.append("\(commander.name) must be in the main deck, not the sideboard.")
            }

            if commander.quantity != 1 {
                issues.append("\(commander.name) must have a quantity of exactly one.")
            }
        }

        let hasLegalPair = commanders.count == 2
            && areLegalPartners(commanders[0], commanders[1])

        if commanders.count == 2 && !hasLegalPair {
            issues.append("The two selected commanders do not have a valid partner ability.")
        }

        if commanders.count <= 2 {
            for commander in commanders {
                let isIndividuallyEligible = canBeSingleCommander(commander)
                let isPairOnlyEligible = hasLegalPair
                    && (isBackground(commander) || hasDoctorsCompanion(commander))

                if !isIndividuallyEligible && !isPairOnlyEligible {
                    issues.append(
                        "\(commander.name) is not a card that can be your commander."
                    )
                }
            }
        }

        let groupedCards = Dictionary(
            grouping: mainDeck,
            by: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )

        for entries in groupedCards.values {
            guard let first = entries.first else {
                continue
            }

            let quantity = entries.reduce(0) { $0 + $1.quantity }
            guard quantity > 1,
                  !isBasicLand(first.typeLine),
                  !allowsAnyNumberOfCopies(first.rulesText) else {
                continue
            }

            issues.append(
                "\(first.name): \(quantity) copies, but Commander is singleton."
            )
        }

        if !commanders.isEmpty && commanders.count <= 2 {
            var commanderIdentity: Set<String> = []

            for commander in commanders {
                guard let identity = commander.colorIdentity else {
                    colorIdentityVerified = false
                    issues.append(
                        "Colour identity could not be verified for commander \(commander.name)."
                    )
                    continue
                }

                commanderIdentity.formUnion(normalizedIdentity(identity))
            }

            if colorIdentityVerified {
                for card in mainDeck where !card.isCommander {
                    guard let identity = card.colorIdentity else {
                        colorIdentityVerified = false
                        issues.append(
                            "Colour identity could not be verified for \(card.name)."
                        )
                        continue
                    }

                    let cardIdentity = normalizedIdentity(identity)
                    let incompatibleColors = cardIdentity.subtracting(commanderIdentity)

                    if !incompatibleColors.isEmpty {
                        let colors = incompatibleColors.sorted().joined(separator: ", ")
                        issues.append(
                            "\(card.name) has colour identity outside the commander identity (\(colors))."
                        )
                    }
                }
            }
        }

        return CommanderDeckValidationResult(
            issues: issues,
            colorIdentityVerified: colorIdentityVerified
        )
    }

    private static func normalizedIdentity(_ identity: Set<String>) -> Set<String> {
        Set(identity.compactMap { color in
            switch color.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "w", "white": return "W"
            case "u", "blue": return "U"
            case "b", "black": return "B"
            case "r", "red": return "R"
            case "g", "green": return "G"
            default: return nil
            }
        })
    }

    private static func isBasicLand(_ typeLine: String) -> Bool {
        let normalized = typeLine.lowercased()
        return normalized.contains("basic") && normalized.contains("land")
    }

    private static func allowsAnyNumberOfCopies(_ rulesText: String) -> Bool {
        rulesText.localizedCaseInsensitiveContains(
            "a deck can have any number of cards named"
        )
    }

    private static func canBeSingleCommander(_ card: CommanderDeckCard) -> Bool {
        card.typeLine.localizedCaseInsensitiveContains("legendary creature")
            || card.rulesText.localizedCaseInsensitiveContains("can be your commander")
    }

    private static func isBackground(_ card: CommanderDeckCard) -> Bool {
        let typeLine = card.typeLine.lowercased()
        return typeLine.contains("legendary enchantment")
            && typeLine.contains("background")
    }

    private static func hasDoctorsCompanion(_ card: CommanderDeckCard) -> Bool {
        card.rulesText
            .replacingOccurrences(of: "’", with: "'")
            .localizedCaseInsensitiveContains("doctor's companion")
    }

    private static func isDoctor(_ card: CommanderDeckCard) -> Bool {
        card.typeLine.localizedCaseInsensitiveContains("doctor")
    }

    private static func hasChooseABackground(_ card: CommanderDeckCard) -> Bool {
        card.rulesText.localizedCaseInsensitiveContains("choose a background")
    }

    private static func hasFriendsForever(_ card: CommanderDeckCard) -> Bool {
        card.rulesText.localizedCaseInsensitiveContains("friends forever")
    }

    private static func hasGenericPartner(_ card: CommanderDeckCard) -> Bool {
        let text = card.rulesText.lowercased()
        return text.contains("partner") && !text.contains("partner with")
    }

    private static func partnerWithName(_ card: CommanderDeckCard) -> String? {
        let text = card.rulesText.lowercased()
        guard let range = text.range(of: "partner with ") else {
            return nil
        }

        let remainder = text[range.upperBound...]
        guard let rawName = remainder
            .split(whereSeparator: { $0 == "." || $0 == "(" || $0 == "\n" || $0 == "\r" })
            .first else {
            return nil
        }

        let name = String(rawName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static func areLegalPartners(
        _ first: CommanderDeckCard,
        _ second: CommanderDeckCard
    ) -> Bool {
        if hasGenericPartner(first) && hasGenericPartner(second) {
            return true
        }

        if hasFriendsForever(first) && hasFriendsForever(second) {
            return true
        }

        if hasChooseABackground(first) && isBackground(second)
            || hasChooseABackground(second) && isBackground(first) {
            return true
        }

        if hasDoctorsCompanion(first) && isDoctor(second)
            || hasDoctorsCompanion(second) && isDoctor(first) {
            return true
        }

        let firstPartnerName = partnerWithName(first)
        let secondPartnerName = partnerWithName(second)

        if let firstPartnerName,
           firstPartnerName.caseInsensitiveCompare(second.name) == .orderedSame,
           let secondPartnerName,
           secondPartnerName.caseInsensitiveCompare(first.name) == .orderedSame {
            return true
        }

        return false
    }
}

struct ParsedDCKLine: Equatable {
    let quantity: Int
    let setCode: String
    let cardNumber: String?
    let rawReference: String
    let name: String
    let isSideboard: Bool
    let isCommander: Bool
}

enum DCKLineParser {
    static func parse(_ rawLine: String) -> ParsedDCKLine? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return nil }

        let uppercasedLine = line.uppercased()
        let isCommander = uppercasedLine.hasPrefix("CMDR:")
        let isSideboard = uppercasedLine.hasPrefix("SB:")
        let prefixLength = isCommander ? 5 : (isSideboard ? 3 : 0)
        let workingLine = prefixLength == 0
            ? line
            : String(line.dropFirst(prefixLength)).trimmingCharacters(in: .whitespaces)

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

        guard !setCode.isEmpty, !name.isEmpty else { return nil }

        return ParsedDCKLine(
            quantity: quantity,
            setCode: setCode,
            cardNumber: cardNumber,
            rawReference: rawReference,
            name: name,
            isSideboard: isSideboard,
            isCommander: isCommander
        )
    }
}
