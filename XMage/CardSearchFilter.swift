import Foundation

struct CollectionCardSelection: Codable, Hashable, Identifiable, Sendable {
    var cardName: String
    var quantity: Int
    var setCode: String
    var cardNumber: String

    var id: String {
        "\(CardCollection.normalizedCardName(cardName))|\(setCode.lowercased())|\(cardNumber.lowercased())"
    }

    init(cardName: String, quantity: Int = 1, setCode: String = "", cardNumber: String = "") {
        self.cardName = cardName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.quantity = max(1, quantity)
        self.setCode = setCode.trimmingCharacters(in: .whitespacesAndNewlines)
        self.cardNumber = cardNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct CardCollection: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var cardNames: [String]
    var cardSelections: [CollectionCardSelection]

    init(
        id: UUID = UUID(),
        name: String,
        cardNames: [String] = [],
        cardSelections: [CollectionCardSelection] = []
    ) {
        self.id = id
        self.name = name
        self.cardSelections = cardSelections
        self.cardNames = Self.uniqueNames(cardNames + cardSelections.map(\.cardName))
    }

    var cardCount: Int { cardNames.count }

    var totalQuantity: Int {
        let selectedNames = Set(cardSelections.map { Self.normalizedCardName($0.cardName) })
        let legacyNameCount = cardNames.filter {
            !selectedNames.contains(Self.normalizedCardName($0))
        }.count
        return cardSelections.reduce(0) { $0 + $1.quantity } + legacyNameCount
    }

    func contains(cardNamed name: String) -> Bool {
        let key = Self.normalizedCardName(name)
        guard !key.isEmpty else { return false }
        return cardNames.contains { Self.normalizedCardName($0) == key }
            || cardSelections.contains { Self.normalizedCardName($0.cardName) == key }
    }

    mutating func add(cardNamed name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !contains(cardNamed: trimmed) else { return }
        cardNames = Self.uniqueNames(cardNames + [trimmed])
    }

    mutating func remove(cardNamed name: String) {
        let key = Self.normalizedCardName(name)
        cardNames.removeAll { Self.normalizedCardName($0) == key }
        cardSelections.removeAll { Self.normalizedCardName($0.cardName) == key }
    }

    mutating func setCardSelections(
        _ selections: [CollectionCardSelection],
        preservingCardNames: [String] = []
    ) {
        cardSelections = selections.filter { $0.quantity > 0 }
        cardNames = Self.uniqueNames(
            preservingCardNames + cardSelections.map(\.cardName)
        )
    }

    static func normalizedCardName(_ name: String) -> String {
        let folded = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .lowercased()
        let alphanumericWords = folded.unicodeScalars.map { scalar in
            CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : " "
        }
        return alphanumericWords
            .joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func uniqueNames(_ names: [String]) -> [String] {
        var namesByKey: [String: String] = [:]
        for name in names {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = normalizedCardName(trimmed)
            guard !key.isEmpty, namesByKey[key] == nil else { continue }
            namesByKey[key] = trimmed
        }
        return namesByKey.values.sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, cardNames, cardSelections
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let storedNames = try container.decodeIfPresent([String].self, forKey: .cardNames) ?? []
        cardSelections = try container.decodeIfPresent([CollectionCardSelection].self, forKey: .cardSelections) ?? []
        cardNames = Self.uniqueNames(storedNames + cardSelections.map(\.cardName))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(cardNames, forKey: .cardNames)
        try container.encode(cardSelections, forKey: .cardSelections)
    }
}

struct CardSearchPrinting: Equatable {
    let setCode: String
    let cardNumber: String
    let rarity: String
}

struct CanonicalCardPrinting: Equatable {
    let setCode: String
    let cardNumber: String
}

enum CardPrintingVisibility {
    private static let canonicalCardName = "Hulking Raptor"
    private static let canonicalSetCode = "PMEI"
    private static let canonicalCollectorNumber = "2026-7"
    private static let canonicalImageURL = URL(
        string: "https://cards.scryfall.io/normal/front/f/2/f2e5c81f-1c82-4378-bfd0-db35796f7390.jpg"
    )!

    static func canonicalReference(
        cardName: String,
        setCode: String,
        cardNumber: String?
    ) -> CanonicalCardPrinting? {
        let normalizedName = cardName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedSet = setCode.trimmingCharacters(in: .whitespacesAndNewlines)

        guard normalizedName.caseInsensitiveCompare(canonicalCardName) == .orderedSame,
              normalizedSet.caseInsensitiveCompare(canonicalSetCode) == .orderedSame else {
            return nil
        }

        return CanonicalCardPrinting(
            setCode: canonicalSetCode,
            cardNumber: canonicalCollectorNumber
        )
    }

    static func isSelectable(
        cardName: String,
        setCode: String,
        cardNumber: String
    ) -> Bool {
        guard let canonical = canonicalReference(
            cardName: cardName,
            setCode: setCode,
            cardNumber: cardNumber
        ) else {
            return true
        }

        return cardNumber.caseInsensitiveCompare(canonical.cardNumber) == .orderedSame
    }

    static func imageURL(
        cardName: String,
        setCode: String,
        cardNumber: String
    ) -> URL? {
        guard canonicalReference(
            cardName: cardName,
            setCode: setCode,
            cardNumber: cardNumber
        ) != nil,
        isSelectable(cardName: cardName, setCode: setCode, cardNumber: cardNumber) else {
            return nil
        }

        return canonicalImageURL
    }

    /// A canonical card image must outrank artwork returned by a potentially
    /// mismatched printing lookup. Other cards retain their verified URL first.
    static func preferredImageURL(
        cardName: String,
        setCode: String,
        cardNumber: String,
        verifiedURL: URL?,
        fallbackURL: URL?
    ) -> URL? {
        imageURL(
            cardName: cardName,
            setCode: setCode,
            cardNumber: cardNumber
        ) ?? verifiedURL ?? fallbackURL
    }
}

enum ScryfallCardImageURLBuilder {
    private static let pathSegmentCharacters = CharacterSet.alphanumerics
        .union(CharacterSet(charactersIn: "-._~"))

    static func imageURL(
        setCode: String,
        collectorNumber: String,
        isBackFace: Bool
    ) -> URL? {
        let normalizedSetCode = setCode.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedCollectorNumber = collectorNumber
            .replacingOccurrences(of: "*", with: "★")
            .replacingOccurrences(of: "†", with: "")

        guard !normalizedSetCode.isEmpty,
              !normalizedCollectorNumber.isEmpty,
              let encodedSetCode = normalizedSetCode.addingPercentEncoding(
                withAllowedCharacters: pathSegmentCharacters
              ),
              let encodedCollectorNumber = normalizedCollectorNumber.addingPercentEncoding(
                withAllowedCharacters: pathSegmentCharacters
              ),
              var components = URLComponents(
                string: "https://api.scryfall.com/cards/\(encodedSetCode)/\(encodedCollectorNumber)/en"
              ) else {
            return nil
        }

        var queryItems = [
            URLQueryItem(name: "format", value: "image"),
            URLQueryItem(name: "version", value: "normal")
        ]
        if isBackFace {
            queryItems.append(URLQueryItem(name: "face", value: "back"))
        }
        components.queryItems = queryItems
        return components.url
    }
}

enum ScryfallPrintingMatcher {
    static func cardNameMatches(
        _ requestedName: String,
        combinedName: String,
        faceNames: [String]
    ) -> Bool {
        if namesMatch(requestedName, combinedName) {
            return true
        }
        if faceNames.contains(where: { namesMatch(requestedName, $0) }) {
            return true
        }
        return combinedName
            .components(separatedBy: "//")
            .contains { namesMatch(requestedName, $0) }
    }

    static func collectorNumbersMatch(_ actual: String, requested: String) -> Bool {
        func normalized(_ value: String) -> String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "*", with: "★")
                .lowercased()
            let digits = trimmed.prefix(while: { $0.isNumber })
            guard !digits.isEmpty else { return trimmed }
            let suffix = trimmed.dropFirst(digits.count)
            let significantDigits = String(digits.drop(while: { $0 == "0" }))
            return (significantDigits.isEmpty ? "0" : significantDigits) + suffix
        }

        let actualNumber = normalized(actual)
        let requestedNumber = normalized(requested)
        if actualNumber == requestedNumber {
            return true
        }

        // XMage's legacy database can omit the "a" suffix on a front face.
        // Never apply this compatibility rule to the back-face "b" suffix.
        return actualNumber == requestedNumber + "a"
    }

    private static func namesMatch(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines).compare(
            rhs.trimmingCharacters(in: .whitespacesAndNewlines),
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        ) == .orderedSame
    }
}


enum ScryfallSearchExpression: Sendable {
    indirect case term(ScryfallSearchTerm)
    indirect case and([ScryfallSearchExpression])
    indirect case or([ScryfallSearchExpression])
    indirect case not(ScryfallSearchExpression)
}

struct ScryfallSearchTerm: Equatable, Sendable {
    let field: String
    let comparison: String
    let value: String
    var isNegated = false

    func negated(_ value: Bool) -> ScryfallSearchTerm {
        ScryfallSearchTerm(
            field: field,
            comparison: comparison,
            value: self.value,
            isNegated: value
        )
    }
}

enum ScryfallSearchQueryParser {
    static func normalizedQuery(_ query: String) -> String {
        var normalized = query
        let patterns: [(String, String)] = [
            (#"(?i)\b(?:mana\s+value|manavalue|mv|cmc)\s*:\s*(<=|>=|!=|=|<|>)\s*"#, "mv$1"),
            (#"(?i)\bmana\s+value\s*:\s*(<=|>=|!=|=|<|>)?\s*"#, "mv:"),
            (#"(?i)\bmana\s+value\s*(<=|>=|!=|=|<|>)\s*"#, "mv$1")
        ]

        for (pattern, fallbackReplacement) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let source = normalized as NSString
            let matches = regex.matches(
                in: normalized,
                range: NSRange(location: 0, length: source.length)
            )

            for match in matches.reversed() {
                guard let range = Range(match.range, in: normalized),
                      !isInsideQuotedString(before: range.lowerBound, in: normalized) else {
                    continue
                }
                let comparatorRange = match.range(at: 1)
                let replacement = comparatorRange.location == NSNotFound
                    ? fallbackReplacement
                    : "mv" + source.substring(with: comparatorRange)
                normalized.replaceSubrange(range, with: replacement)
            }
        }

        return normalized
    }

    private static func isInsideQuotedString(
        before index: String.Index,
        in query: String
    ) -> Bool {
        var isQuoted = false
        var isEscaped = false
        for character in query[..<index] {
            if isEscaped {
                isEscaped = false
                continue
            }
            if character == "\\" && isQuoted {
                isEscaped = true
            } else if character == "\"" {
                isQuoted.toggle()
            }
        }
        return isQuoted
    }

    static func parse(_ query: String) -> ScryfallSearchExpression? {
        let tokens = tokenize(normalizedQuery(query))
        guard !tokens.isEmpty else { return nil }
        var parser = Parser(tokens: tokens)
        return parser.parse()
    }

    static func terms(in query: String) -> [ScryfallSearchTerm] {
        guard let expression = parse(query) else { return [] }
        return collectTerms(expression)
    }

    static func containsDisjunction(in query: String) -> Bool {
        tokenize(query).contains { $0.caseInsensitiveCompare("or") == .orderedSame }
    }

    static func containsNegatedGroup(in query: String) -> Bool {
        let tokens = tokenize(query)
        return tokens.indices.contains { index in
            tokens[index] == "-"
                && tokens.index(after: index) < tokens.endIndex
                && tokens[tokens.index(after: index)] == "("
        }
    }

    static func legalityTerms(in query: String) -> [ScryfallSearchTerm] {
        terms(in: query).filter {
            ["legal", "banned", "restricted"].contains($0.field)
        }
    }

    static func unsupportedTerms(in query: String) -> [ScryfallSearchTerm] {
        let supported: Set<String> = [
            "name", "type", "oracle", "flavor", "keyword", "artist",
            "color", "identity", "mana", "mv", "power",
            "toughness", "loyalty", "set", "rarity", "number",
            "legal", "banned", "restricted", "is", "has",
            "produces", "settype", "year", "date", "lang", "game", "layout",
            "in", "otag", "atag", "border", "frame", "watermark",
            "usd", "eur", "tix", "edhrec", "salt", "order", "dir"
        ]
        let supportedIsValues: Set<String> = [
            "legendary", "creature", "instant", "sorcery", "artifact",
            "enchantment", "planeswalker", "land", "battle", "permanent",
            "spell", "split", "dfc", "mdfc", "transform", "adventure",
            "token", "commander", "vanilla", "historic"
        ]
        let supportedHasValues: Set<String> = ["image", "art", "flavor", "watermark"]

        return terms(in: query).filter { term in
            guard supported.contains(term.field) else { return true }
            if term.field == "is" {
                return !supportedIsValues.contains(term.value.lowercased())
            }
            if term.field == "has" {
                return !supportedHasValues.contains(term.value.lowercased())
            }
            return false
        }
    }

    private static func collectTerms(
        _ expression: ScryfallSearchExpression,
        negated: Bool = false
    ) -> [ScryfallSearchTerm] {
        switch expression {
        case .term(let term):
            return [term.negated(negated)]
        case .and(let expressions), .or(let expressions):
            return expressions.flatMap { collectTerms($0, negated: negated) }
        case .not(let child):
            return collectTerms(child, negated: !negated)
        }
    }

    private static func tokenize(_ query: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quoted = false
        var escaped = false

        func appendCurrent() {
            guard !current.isEmpty else { return }
            result.append(current)
            current = ""
        }

        for character in query {
            if escaped {
                current.append(character)
                escaped = false
                continue
            }
            if character == "\\" && quoted {
                current.append(character)
                escaped = true
                continue
            }
            if character == "\"" {
                quoted.toggle()
                current.append(character)
                continue
            }
            if !quoted && (character == "(" || character == ")") {
                appendCurrent()
                result.append(String(character))
            } else if !quoted && character.isWhitespace {
                appendCurrent()
            } else {
                current.append(character)
            }
        }
        appendCurrent()
        return result
    }

    private static func makeTerm(_ rawValue: String) -> ScryfallSearchTerm {
        let raw = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let delimiters = ["<=", ">=", "!=", ":", "=", "<", ">"]
        var selected: (offset: Int, delimiter: String)?

        for delimiter in delimiters {
            guard let range = raw.range(of: delimiter) else { continue }
            let offset = raw.distance(from: raw.startIndex, to: range.lowerBound)
            if selected == nil || offset < selected!.offset
                || (offset == selected!.offset && delimiter.count > selected!.delimiter.count) {
                selected = (offset, delimiter)
            }
        }

        guard let selected else {
            if raw.hasPrefix("!") {
                return ScryfallSearchTerm(
                    field: "name",
                    comparison: "!",
                    value: unquoted(String(raw.dropFirst()))
                )
            }
            return ScryfallSearchTerm(
                field: "name",
                comparison: ":",
                value: unquoted(raw)
            )
        }

        let splitIndex = raw.index(raw.startIndex, offsetBy: selected.offset)
        let rawField = String(raw[..<splitIndex]).lowercased()
        let rawValue = String(raw[raw.index(splitIndex, offsetBy: selected.delimiter.count)...])
        let aliases: [String: String] = [
            "n": "name", "name": "name",
            "t": "type", "type": "type",
            "o": "oracle", "oracle": "oracle", "fo": "oracle",
            "ft": "flavor", "flavor": "flavor", "flavour": "flavor",
            "s": "set", "set": "set", "e": "set", "edition": "set",
            "r": "rarity", "rarity": "rarity",
            "c": "color", "color": "color", "colors": "color",
            "id": "identity", "ci": "identity", "identity": "identity", "commander": "identity",
            "mv": "mv", "cmc": "mv", "manavalue": "mv",
            "m": "mana", "mana": "mana",
            "pow": "power", "power": "power",
            "tou": "toughness", "tough": "toughness", "toughness": "toughness",
            "loy": "loyalty", "loyalty": "loyalty",
            "f": "legal", "format": "legal", "legal": "legal",
            "ban": "banned", "banned": "banned",
            "restricted": "restricted",
            "st": "settype", "settype": "settype",
            "produced": "produces", "produces": "produces",

            "a": "artist", "artist": "artist",
            "kw": "keyword", "keyword": "keyword", "keywords": "keyword",
            "num": "number", "number": "number", "cn": "number",
            "is": "is", "has": "has"
        ]

        let field = aliases[rawField] ?? rawField

        return ScryfallSearchTerm(
            field: field,
            comparison: selected.delimiter,
            value: unquoted(rawValue)
        )
    }

    private static func unquoted(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.count >= 2, result.first == "\"", result.last == "\"" {
            result.removeFirst()
            result.removeLast()
        }
        return result.replacingOccurrences(of: "\\\"", with: "\"")
    }

    private struct Parser {
        let tokens: [String]
        var index = 0

        mutating func parse() -> ScryfallSearchExpression? {
            let expression = parseOr()
            return index == tokens.count ? expression : nil
        }

        private var current: String? {
            index < tokens.count ? tokens[index] : nil
        }

        private mutating func parseOr() -> ScryfallSearchExpression? {
            guard let first = parseAnd() else { return nil }
            var expressions = [first]
            while current?.caseInsensitiveCompare("or") == .orderedSame {
                index += 1
                guard let next = parseAnd() else { return nil }
                expressions.append(next)
            }
            return expressions.count == 1 ? first : .or(expressions)
        }

        private mutating func parseAnd() -> ScryfallSearchExpression? {
            var expressions: [ScryfallSearchExpression] = []
            while let token = current, token != ")", token.caseInsensitiveCompare("or") != .orderedSame {
                guard let next = parseUnary() else { return nil }
                expressions.append(next)
            }
            guard !expressions.isEmpty else { return nil }
            return expressions.count == 1 ? expressions[0] : .and(expressions)
        }

        private mutating func parseUnary() -> ScryfallSearchExpression? {
            guard let token = current else { return nil }
            if token == "-" {
                index += 1
                guard let child = parseUnary() else { return nil }
                return .not(child)
            }
            if token.hasPrefix("-"), token.count > 1 {
                index += 1
                return .not(.term(ScryfallSearchQueryParser.makeTerm(String(token.dropFirst()))))
            }
            return parsePrimary()
        }

        private mutating func parsePrimary() -> ScryfallSearchExpression? {
            guard let token = current else { return nil }
            if token == "(" {
                index += 1
                guard let expression = parseOr(), current == ")" else { return nil }
                index += 1
                return expression
            }
            guard token != ")" else { return nil }
            index += 1
            return .term(ScryfallSearchQueryParser.makeTerm(token))
        }
    }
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
        case "special":
            return "Special"
        case "bonus":
            return "Bonus"
        case "timeshifted":
            return "Timeshifted"
        default:
            return rawRarity.trimmingCharacters(in: .whitespacesAndNewlines).capitalized
        }
    }

    func matchingPrintings(_ printings: [CardSearchPrinting]) -> [CardSearchPrinting] {
        let expression = ScryfallSearchQueryParser.parse(query)

        return printings.filter { printing in
            let selectedSetMatches = selectedSet.map {
                printing.setCode.caseInsensitiveCompare($0) == .orderedSame
            } ?? true
            let normalizedRarity = Self.normalizedRarity(printing.rarity)
            let selectedRarityMatches = selectedRarities.isEmpty
                || selectedRarities.contains {
                    $0.caseInsensitiveCompare(normalizedRarity) == .orderedSame
                }
            let queryMatches = expression.flatMap {
                Self.matchesPrintingConstraints($0, printing: printing)
            } ?? true

            return selectedSetMatches && selectedRarityMatches && queryMatches
        }
    }

    private static func matchesPrintingConstraints(
        _ expression: ScryfallSearchExpression,
        printing: CardSearchPrinting
    ) -> Bool? {
        switch expression {
        case .term(let term):
            let result: Bool?
            switch term.field {
            case "set":
                result = printing.setCode.caseInsensitiveCompare(term.value) == .orderedSame
            case "rarity":
                result = normalizedRarity(printing.rarity)
                    .caseInsensitiveCompare(normalizedRarity(term.value)) == .orderedSame
            case "number":
                result = printing.cardNumber.caseInsensitiveCompare(term.value) == .orderedSame
            default:
                result = nil
            }
            guard let result else { return nil }
            return term.isNegated ? !result : result

        case .not(let child):
            return matchesPrintingConstraints(child, printing: printing).map { !$0 }

        case .and(let expressions):
            let results = expressions.compactMap {
                matchesPrintingConstraints($0, printing: printing)
            }
            if results.contains(false) { return false }
            return results.contains(true) ? true : nil

        case .or(let expressions):
            let results = expressions.map {
                matchesPrintingConstraints($0, printing: printing)
            }
            if results.contains(where: { $0 == true }) { return true }
            if results.contains(where: { $0 == nil }) { return nil }
            return results.contains(false) ? false : nil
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


enum CommanderZoneRules {
    static func normalizedQuantity(_ quantity: Int, isCommander: Bool) -> Int {
        guard quantity > 0 else {
            return 0
        }
        return isCommander ? 1 : quantity
    }

    static func belongsInMainDeck(isSideboard: Bool, isCommander: Bool) -> Bool {
        !isSideboard && !isCommander
    }

    static func belongsInCommanderZone(isSideboard: Bool, isCommander: Bool) -> Bool {
        !isSideboard && isCommander
    }
}

struct CommanderDeckCard: Equatable {
    let name: String
    let quantity: Int
    let typeLine: String
    let rulesText: String
    let colorIdentity: Set<String>?
    let hasPowerToughness: Bool
    let isCommander: Bool
    let isSideboard: Bool

    init(
        name: String,
        quantity: Int,
        typeLine: String,
        rulesText: String,
        colorIdentity: Set<String>?,
        hasPowerToughness: Bool = false,
        isCommander: Bool,
        isSideboard: Bool
    ) {
        self.name = name
        self.quantity = quantity
        self.typeLine = typeLine
        self.rulesText = rulesText
        self.colorIdentity = colorIdentity
        self.hasPowerToughness = hasPowerToughness
        self.isCommander = isCommander
        self.isSideboard = isSideboard
    }
}

struct CommanderDeckValidationResult: Equatable {
    let issues: [String]
    let constructionRulesVerified: Bool
}

enum CommanderDeckValidator {
    static func validate(
        _ cards: [CommanderDeckCard]
    ) -> CommanderDeckValidationResult {
        var issues: [String] = []
        var constructionRulesVerified = true
        var commanderIdentityVerified = true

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

        let commanderEntries = cards.filter { $0.isCommander && $0.quantity > 0 }
        let groupedCommanders = Dictionary(
            grouping: commanderEntries,
            by: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        let commanders = groupedCommanders.values.compactMap { entries -> CommanderDeckCard? in
            guard let first = entries.first else {
                return nil
            }

            return CommanderDeckCard(
                name: first.name,
                quantity: entries.reduce(0) { $0 + $1.quantity },
                typeLine: first.typeLine,
                rulesText: first.rulesText,
                colorIdentity: first.colorIdentity,
                hasPowerToughness: first.hasPowerToughness,
                isCommander: true,
                isSideboard: entries.contains(where: \.isSideboard)
            )
        }.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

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

        let commanderRuleTexts = commanders.map { $0.rulesText.lowercased() }
        let hasCommanderDeckRuleText = commanderRuleTexts.contains {
            $0.contains("a deck with this commander")
        }
        let allowsAnyColorIdentity = commanderRuleTexts.contains {
            $0.contains("a deck with this commander")
                && $0.contains("any color identity")
        }
        let allowsAnyBasicLandCards = commanderRuleTexts.contains {
            $0.contains("a deck with this commander")
                && $0.contains("any basic land cards")
        }
        let hasUnsupportedCommanderRule = hasCommanderDeckRuleText
            && !(allowsAnyColorIdentity && allowsAnyBasicLandCards)

        if hasUnsupportedCommanderRule {
            constructionRulesVerified = false
            for commander in commanders where commander.rulesText
                .localizedCaseInsensitiveContains("a deck with this commander") {
                issues.append(
                    "Commander-specific deck construction text on \(commander.name) is not implemented."
                )
            }
        }

        let groupedCards = Dictionary(
            grouping: mainDeck,
            by: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )

        if !hasUnsupportedCommanderRule {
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
        }

        if !hasUnsupportedCommanderRule
            && !commanders.isEmpty
            && commanders.count <= 2 {
            var commanderIdentity: Set<String> = []

            for commander in commanders {
                guard let identity = commander.colorIdentity else {
                    constructionRulesVerified = false
                    commanderIdentityVerified = false
                    issues.append(
                        "Colour identity could not be verified for commander \(commander.name)."
                    )
                    continue
                }

                commanderIdentity.formUnion(normalizedIdentity(identity))
            }

            if commanderIdentityVerified {
                let commanderNames = Set(commanders.map {
                    $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                })

                for card in mainDeck where !commanderNames.contains(
                    card.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                ) {
                    let cardIdentity: Set<String>
                    if allowsAnyColorIdentity {
                        cardIdentity = []
                    } else {
                        guard let identity = card.colorIdentity else {
                            constructionRulesVerified = false
                            issues.append(
                                "Colour identity could not be verified for \(card.name)."
                            )
                            continue
                        }
                        cardIdentity = normalizedIdentity(identity)
                    }

                    let basicLandColors = (
                        allowsAnyBasicLandCards && isBasicLand(card.typeLine)
                    ) ? [] : basicLandTypeColors(card.typeLine)
                    let incompatibleColors = cardIdentity
                        .union(basicLandColors)
                        .subtracting(commanderIdentity)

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
            constructionRulesVerified: constructionRulesVerified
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

    private static func basicLandTypeColors(_ typeLine: String) -> Set<String> {
        let typeLineParts = typeLine.components(separatedBy: "—")
        guard typeLineParts.first?.localizedCaseInsensitiveContains("land") == true,
              typeLineParts.count > 1 else {
            return []
        }

        let landSubtypes = typeLineParts.dropFirst().joined(separator: " ").lowercased()
        var colors: Set<String> = []

        if landSubtypes.range(of: "\\bplains\\b", options: .regularExpression) != nil {
            colors.insert("W")
        }
        if landSubtypes.range(of: "\\bisland\\b", options: .regularExpression) != nil {
            colors.insert("U")
        }
        if landSubtypes.range(of: "\\bswamp\\b", options: .regularExpression) != nil {
            colors.insert("B")
        }
        if landSubtypes.range(of: "\\bmountain\\b", options: .regularExpression) != nil {
            colors.insert("R")
        }
        if landSubtypes.range(of: "\\bforest\\b", options: .regularExpression) != nil {
            colors.insert("G")
        }

        return colors
    }

    private static func allowsAnyNumberOfCopies(_ rulesText: String) -> Bool {
        rulesText.localizedCaseInsensitiveContains(
            "a deck can have any number of cards named"
        )
    }

    private static func canBeSingleCommander(_ card: CommanderDeckCard) -> Bool {
        let isLegendary = card.typeLine.localizedCaseInsensitiveContains("legendary")
        let canLeadAsCreature = card.typeLine.localizedCaseInsensitiveContains("creature")
        let canLeadAsVehicle = card.typeLine.localizedCaseInsensitiveContains("vehicle")
        let canLeadAsSpacecraft = card.typeLine.localizedCaseInsensitiveContains("spacecraft")
            && card.hasPowerToughness

        return (isLegendary && (canLeadAsCreature || canLeadAsVehicle || canLeadAsSpacecraft))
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
        let parts = card.typeLine.components(separatedBy: "—")
        guard parts.first?.localizedCaseInsensitiveContains("legendary creature") == true,
              parts.count > 1 else {
            return false
        }

        let creatureSubtypes = Set(
            parts[1].lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        )
        return creatureSubtypes == Set(["time", "lord", "doctor"])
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


struct TinyLeadersDeckCard: Equatable {
    let name: String
    let quantity: Int
    let typeLine: String
    let rulesText: String
    let manaValue: Int?
    let colorIdentity: Set<String>?
    let isLeader: Bool
    let isSideboard: Bool
    let requiresFaceManaValueCheck: Bool

    init(
        name: String,
        quantity: Int,
        typeLine: String,
        rulesText: String,
        manaValue: Int?,
        colorIdentity: Set<String>?,
        isLeader: Bool,
        isSideboard: Bool,
        requiresFaceManaValueCheck: Bool = false
    ) {
        self.name = name
        self.quantity = quantity
        self.typeLine = typeLine
        self.rulesText = rulesText
        self.manaValue = manaValue
        self.colorIdentity = colorIdentity
        self.isLeader = isLeader
        self.isSideboard = isSideboard
        self.requiresFaceManaValueCheck = requiresFaceManaValueCheck
    }
}

struct TinyLeadersDeckValidationResult: Equatable {
    let issues: [String]
    let constructionRulesVerified: Bool
    let illegalCardNames: Set<String>
    let copyLimitViolationNames: Set<String>
    let unverifiedCardNames: Set<String>
}

enum TinyLeadersDeckValidator {
    // Mirrors the Tiny Leaders ban list in XMage's TinyLeaders deck validator.
    private static let bannedCards: Set<String> = Set([
        "Ancestral Recall", "Balance", "Black Lotus", "Black Vise", "Channel",
        "Codie, Vociferous Codex", "Counterbalance", "Demonic Tutor", "Earthcraft",
        "Edric, Spymaster of Trest", "Fastbond", "Goblin Recruiter", "Grindstone",
        "Hermit Druid", "High Tide", "Imperial Seal", "Library of Alexandria",
        "Karakas", "Mana Crypt", "Mana Drain", "Mana Vault", "Metalworker",
        "Mind Twist", "Mishra's Workshop", "Mox Emerald", "Mox Jet", "Mox Pearl",
        "Mox Ruby", "Mox Sapphire", "Najeela, the Blade-Blossom", "Necropotence",
        "Sisay, Weatherlight Captain", "Skullclamp", "Sol Ring", "Strip Mine",
        "Survival of the Fittest", "Sword of Body and Mind", "Thassa's Oracle",
        "The Tabernacle at Pendrell Vale", "Time Vault", "Time Walk", "Timetwister",
        "Tolarian Academy", "Umezawa's Jitte", "Vampiric Tutor", "Wheel of Fortune",
        "Yawgmoth's Will", "Karn Liberated"
    ].map(normalizedName))

    // These cards may be in the deck, but XMage does not allow them to be the leader.
    private static let bannedLeaders: Set<String> = Set([
        "Erayo, Soratami Ascendant",
        "Rofellos, Llanowar Emissary",
        "Derevi, Empyrial Tactician",
        // Keep the misspelling used by older XMage data imports harmless.
        "Derevi, Empyrical Tactician"
    ].map(normalizedName))

    static func validate(
        _ cards: [TinyLeadersDeckCard]
    ) -> TinyLeadersDeckValidationResult {
        let includedCards = cards.filter { $0.quantity > 0 }
        let mainDeck = includedCards.filter { !$0.isLeader && !$0.isSideboard }
        let leaders = includedCards.filter { $0.isLeader && !$0.isSideboard }
        let sideboard = includedCards.filter(\.isSideboard)
        let mainDeckCount = mainDeck.reduce(0) { $0 + $1.quantity }
        let sideboardCount = sideboard.reduce(0) { $0 + $1.quantity }
        var issues: [String] = []
        var isVerified = true
        var illegalNames = Set<String>()
        var copyLimitNames = Set<String>()
        var unverifiedNames = Set<String>()

        if mainDeckCount != 49 {
            issues.append(
                "Tiny Leaders requires exactly 49 Main Deck cards, excluding the leader. Currently: \(mainDeckCount)."
            )
        }

        if leaders.isEmpty {
            issues.append("Select exactly one Tiny Leader in the Commander zone.")
        } else if leaders.count != 1 {
            issues.append("Tiny Leaders allows exactly one designated leader.")
        }

        if let leader = leaders.first {
            let leaderName = normalizedName(leader.name)
            if leader.quantity != 1 {
                issues.append("\(leader.name) must have a quantity of exactly one.")
            }
            if !isEligibleLeader(leader) {
                issues.append(
                    "\(leader.name) is not an eligible Tiny Leader. The leader must be a legendary creature or a planeswalker."
                )
                illegalNames.insert(leaderName)
            }
            if bannedLeaders.contains(leaderName) {
                issues.append("\(leader.name) is banned as a Tiny Leader.")
                illegalNames.insert(leaderName)
            }
        }

        if sideboardCount > 10 {
            issues.append(
                "Tiny Leaders sideboard has \(sideboardCount) cards, maximum 10."
            )
        }

        for card in includedCards {
            let name = normalizedName(card.name)

            if bannedCards.contains(name) {
                issues.append("\(card.name) is banned in Tiny Leaders.")
                illegalNames.insert(name)
            }

            if card.requiresFaceManaValueCheck {
                isVerified = false
                unverifiedNames.insert(name)
                issues.append(
                    "Both face mana values could not be verified for split or double-faced card \(card.name)."
                )
                continue
            }

            guard let manaValue = card.manaValue else {
                isVerified = false
                unverifiedNames.insert(name)
                issues.append("Mana value could not be verified for \(card.name).")
                continue
            }

            if manaValue > 3 {
                issues.append(
                    "\(card.name) has mana value \(manaValue), maximum 3 in Tiny Leaders."
                )
                illegalNames.insert(name)
            }
        }

        // Tiny Leaders applies singleton construction to the deck and sideboard together,
        // and the leader's name is included in that count.
        let groupedCards = Dictionary(
            grouping: includedCards,
            by: { normalizedName($0.name) }
        )

        for (name, entries) in groupedCards {
            guard let first = entries.first else { continue }
            let quantity = entries.reduce(0) { $0 + $1.quantity }
            guard quantity > 1,
                  !isBasicLand(first.typeLine),
                  !allowsAnyNumberOfCopies(first.rulesText) else {
                continue
            }

            copyLimitNames.insert(name)
            issues.append(
                "\(first.name): \(quantity) copies, but Tiny Leaders is singleton except for basic lands and cards that allow any number of copies."
            )
        }

        if let leader = leaders.first {
            guard let leaderIdentity = leader.colorIdentity else {
                isVerified = false
                unverifiedNames.insert(normalizedName(leader.name))
                issues.append(
                    "Colour identity could not be verified for Tiny Leader \(leader.name)."
                )
                return TinyLeadersDeckValidationResult(
                    issues: issues,
                    constructionRulesVerified: isVerified,
                    illegalCardNames: illegalNames,
                    copyLimitViolationNames: copyLimitNames,
                    unverifiedCardNames: unverifiedNames
                )
            }

            let normalizedLeaderIdentity = normalizedIdentity(leaderIdentity)
            for card in includedCards where !card.isLeader {
                let name = normalizedName(card.name)
                guard let cardIdentity = card.colorIdentity else {
                    isVerified = false
                    unverifiedNames.insert(name)
                    issues.append("Colour identity could not be verified for \(card.name).")
                    continue
                }

                let incompatibleColors = normalizedIdentity(cardIdentity)
                    .subtracting(normalizedLeaderIdentity)
                if !incompatibleColors.isEmpty {
                    issues.append(
                        "\(card.name) has colour identity outside Tiny Leader \(leader.name)'s identity (\(incompatibleColors.sorted().joined(separator: ", ")))."
                    )
                    illegalNames.insert(name)
                }
            }
        }

        return TinyLeadersDeckValidationResult(
            issues: issues,
            constructionRulesVerified: isVerified,
            illegalCardNames: illegalNames,
            copyLimitViolationNames: copyLimitNames,
            unverifiedCardNames: unverifiedNames
        )
    }

    // Returns nil when the available card data is insufficient to decide.
    static func isCardCompatible(
        name: String,
        manaValue: Int?,
        colorIdentity: Set<String>?,
        leaderColorIdentity: Set<String>?,
        requiresFaceManaValueCheck: Bool = false
    ) -> Bool? {
        let normalized = normalizedName(name)
        guard !bannedCards.contains(normalized) else {
            return false
        }

        guard !requiresFaceManaValueCheck else { return nil }
        guard let manaValue else { return nil }
        guard manaValue <= 3 else { return false }

        guard let leaderColorIdentity else {
            return true
        }
        guard let colorIdentity else { return nil }

        return normalizedIdentity(colorIdentity)
            .isSubset(of: normalizedIdentity(leaderColorIdentity))
    }

    private static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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

    private static func isEligibleLeader(_ card: TinyLeadersDeckCard) -> Bool {
        let typeLine = card.typeLine.lowercased()
        return (typeLine.contains("legendary") && typeLine.contains("creature"))
            || typeLine.contains("planeswalker")
    }
}

enum OpenDeckFormatValidator {
    static func validate(
        mainDeckCount: Int,
        minimumCards: Int,
        formatName: String
    ) -> [String] {
        guard mainDeckCount >= minimumCards else {
            return [
                "\(formatName) requires at least \(minimumCards) Main Deck cards. Currently: \(mainDeckCount)."
            ]
        }
        return []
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


struct BoosterPackCandidate: Equatable, Hashable, Identifiable, Sendable {
    let id: String
    let rarity: String
    let typeLine: String
    let setCode: String
    let availableFinishes: Set<String>
    let isBoosterFun: Bool
    var isFoil: Bool
    var pullProbability: Double?
    var probabilityIsApproximate: Bool

    init(
        id: String,
        rarity: String,
        typeLine: String,
        setCode: String = "",
        availableFinishes: Set<String> = ["nonfoil", "foil"],
        isBoosterFun: Bool = false,
        isFoil: Bool = false,
        pullProbability: Double? = nil,
        probabilityIsApproximate: Bool = false
    ) {
        self.id = id
        self.rarity = rarity
        self.typeLine = typeLine
        self.setCode = setCode.uppercased()
        self.availableFinishes = availableFinishes
        self.isBoosterFun = isBoosterFun
        self.isFoil = isFoil
        self.pullProbability = pullProbability
        self.probabilityIsApproximate = probabilityIsApproximate
    }

    var isBasicLand: Bool {
        typeLine.localizedCaseInsensitiveContains("Basic Land")
    }

    var normalizedRarity: String {
        switch rarity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mythic", "mythic rare", "mythicrare": return "mythic"
        case "rare": return "rare"
        case "uncommon": return "uncommon"
        case "common": return "common"
        default: return rarity.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    var isRareOrMythic: Bool {
        normalizedRarity == "rare" || normalizedRarity == "mythic"
    }
}

enum BoosterPackCollator {
    // Weighted wildcard rarity baseline aggregated from Wizards' published
    // Foundations guide. Individual products can have different rates.
    private static let wildcardWeights: [(rarity: String, weight: Double)] = [
        ("common", 18.5), ("uncommon", 60.7), ("rare", 17.9), ("mythic", 2.9)
    ]
    private static let uncommonRareMythicWeights: [(rarity: String, weight: Double)] = [
        ("uncommon", 60.7), ("rare", 17.9), ("mythic", 2.9)
    ]
    private static let rareMythicWeights: [(rarity: String, weight: Double)] = [
        ("rare", 6.0), ("mythic", 1.0)
    ]
    // The 2027 odds are not published. These are disclosed estimates.
    private static let specialGuestsSlotChance = 0.0156
    private static let estimated2027FoilRareMythicSlotChance = 0.25

    static func canMakeStandardDraftBooster(from candidates: [BoosterPackCandidate]) -> Bool {
        let pool = uniqueCandidates(candidates)
        return pool.filter { $0.normalizedRarity == "common" && !$0.isBasicLand && $0.availableFinishes.contains("nonfoil") }.count >= 10
            && pool.filter { $0.normalizedRarity == "uncommon" && $0.availableFinishes.contains("nonfoil") }.count >= 3
            && pool.contains { $0.isRareOrMythic && $0.availableFinishes.contains("nonfoil") }
            && pool.contains { $0.isBasicLand && $0.availableFinishes.contains("nonfoil") }
    }

    static func canMakePlayBooster(from candidates: [BoosterPackCandidate]) -> Bool {
        !viablePlayBoosterFoilCandidates(from: uniqueCandidates(candidates)).isEmpty
    }

    private static func viablePlayBoosterFoilCandidates(from pool: [BoosterPackCandidate]) -> [BoosterPackCandidate] {
        let commons = pool.filter {
            $0.normalizedRarity == "common" && !$0.isBasicLand && $0.availableFinishes.contains("nonfoil")
        }.count
        let uncommons = pool.filter {
            $0.normalizedRarity == "uncommon" && $0.availableFinishes.contains("nonfoil")
        }.count
        let rares = pool.filter {
            $0.isRareOrMythic && $0.availableFinishes.contains("nonfoil")
        }.count
        let otherNonlands = pool.filter {
            !$0.isBasicLand && $0.availableFinishes.contains("nonfoil")
        }.count
        let basicLands = pool.filter {
            $0.isBasicLand && $0.availableFinishes.contains("nonfoil")
        }.count

        return pool.filter { candidate in
            guard !candidate.isBasicLand, candidate.availableFinishes.contains("foil") else { return false }
            var remainingCommons = commons
            var remainingUncommons = uncommons
            var remainingRares = rares
            var remainingOtherNonlands = otherNonlands
            if candidate.availableFinishes.contains("nonfoil") {
                if candidate.normalizedRarity == "common" && !candidate.isBasicLand { remainingCommons -= 1 }
                if candidate.normalizedRarity == "uncommon" { remainingUncommons -= 1 }
                if candidate.isRareOrMythic { remainingRares -= 1 }
                if !candidate.isBasicLand { remainingOtherNonlands -= 1 }
            }
            return remainingCommons >= 7 && remainingUncommons >= 3 && remainingRares >= 1
                && remainingOtherNonlands >= 12 && basicLands >= 1
        }
    }

    static func canMake2027BoosterPack(
        from candidates: [BoosterPackCandidate],
        mainSetCode: String = "NAU"
    ) -> Bool {
        let pool = uniqueCandidates(candidates).filter {
            $0.setCode.caseInsensitiveCompare(mainSetCode) == .orderedSame
        }
        return pool.filter { $0.normalizedRarity == "common" && !$0.isBasicLand && $0.availableFinishes.contains("nonfoil") }.count >= 8
            && pool.filter { $0.normalizedRarity == "uncommon" && $0.availableFinishes.contains("nonfoil") }.count >= 3
            && pool.filter { $0.isRareOrMythic && $0.availableFinishes.contains("nonfoil") }.count >= 3
            && pool.contains { $0.isRareOrMythic && $0.availableFinishes.contains("foil") }
            && pool.contains { $0.isBasicLand && $0.availableFinishes.contains("nonfoil") }
    }

    static func canMakeCollectorBooster(
        from candidates: [BoosterPackCandidate],
        is2027Product: Bool = false
    ) -> Bool {
        let pool = uniqueCandidates(candidates)
        let basicLand = pool.contains { $0.isBasicLand && !$0.availableFinishes.isEmpty }
        if is2027Product {
            let boosterFunRareFoil = pool.filter { $0.isRareOrMythic && $0.isBoosterFun && $0.availableFinishes.contains("foil") }.count
            let boosterFunRareNonfoil = pool.filter { $0.isRareOrMythic && $0.isBoosterFun && $0.availableFinishes.contains("nonfoil") }.count
            return pool.filter { $0.normalizedRarity == "common" && !$0.isBasicLand && $0.availableFinishes.contains("foil") }.count >= 3
                && pool.filter { $0.normalizedRarity == "uncommon" && $0.availableFinishes.contains("foil") }.count >= 3
                && basicLand
                && pool.contains { $0.isRareOrMythic && $0.setCode == "NAU" && !$0.isBoosterFun && $0.availableFinishes.contains("foil") }
                && pool.contains { $0.isRareOrMythic && $0.setCode == "NAC" && !$0.isBoosterFun && $0.availableFinishes.contains("nonfoil") }
                && boosterFunRareNonfoil >= 2 && boosterFunRareFoil >= 1
        }
        return pool.filter { $0.isRareOrMythic && $0.availableFinishes.contains("foil") }.count >= 4
            && pool.filter { $0.isRareOrMythic && $0.availableFinishes.contains("nonfoil") }.count >= 1
            && pool.filter { $0.normalizedRarity == "uncommon" && $0.availableFinishes.contains("foil") }.count >= 4
            && pool.filter { $0.normalizedRarity == "common" && !$0.isBasicLand && $0.availableFinishes.contains("foil") }.count >= 4
            && pool.filter { $0.normalizedRarity == "common" && !$0.isBasicLand && $0.availableFinishes.contains("nonfoil") }.count >= 1
            && pool.contains { $0.isBasicLand && $0.availableFinishes.contains("nonfoil") }
    }

    static func makePack<Generator: RandomNumberGenerator>(
        from candidates: [BoosterPackCandidate],
        using generator: inout Generator
    ) -> [BoosterPackCandidate] {
        guard canMakeStandardDraftBooster(from: candidates) else { return [] }
        var remaining = uniqueCandidates(candidates)
        var pulls: [BoosterPackCandidate] = []
        draw(count: 10, matching: { $0.normalizedRarity == "common" && !$0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        draw(count: 3, matching: { $0.normalizedRarity == "uncommon" }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        let hasMythics = remaining.contains { $0.normalizedRarity == "mythic" && $0.availableFinishes.contains("nonfoil") }
        let hasRares = remaining.contains { $0.normalizedRarity == "rare" && $0.availableFinishes.contains("nonfoil") }
        let chooseMythic = hasMythics && (!hasRares || Int.random(in: 0..<8, using: &generator) == 0)
        draw(count: 1, matching: { $0.normalizedRarity == (chooseMythic ? "mythic" : "rare") }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        draw(count: 1, matching: { $0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        pulls.shuffle(using: &generator)
        return pulls
    }

    static func makePlayBooster<Generator: RandomNumberGenerator>(
        from candidates: [BoosterPackCandidate],
        using generator: inout Generator
    ) -> [BoosterPackCandidate] {
        let pool = uniqueCandidates(candidates)
        let viableFoilCandidates = viablePlayBoosterFoilCandidates(from: pool)
        guard !viableFoilCandidates.isEmpty else { return [] }
        let viableFoilIDs = Set(viableFoilCandidates.map { $0.id })
        var remaining = pool
        var pulls: [BoosterPackCandidate] = []
        drawWeightedRarity(count: 1, weights: wildcardWeights,
                           matching: { viableFoilIDs.contains($0.id) }, finish: "foil",
                           from: &remaining, into: &pulls, using: &generator)
        guard pulls.count == 1 else { return [] }
        draw(count: 7, matching: { $0.normalizedRarity == "common" && !$0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        draw(count: 3, matching: { $0.normalizedRarity == "uncommon" }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        drawWeightedRarity(count: 1, weights: rareMythicWeights, matching: { _ in true },
                           finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        drawWeightedRarity(count: 1, weights: wildcardWeights, matching: { !$0.isBasicLand },
                           finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        draw(count: 1, matching: { $0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        guard pulls.count == 14 else { return [] }
        pulls.shuffle(using: &generator)
        return pulls
    }

    static func make2027BoosterPack<Generator: RandomNumberGenerator>(
        from candidates: [BoosterPackCandidate],
        mainSetCode: String = "NAU",
        using generator: inout Generator
    ) -> [BoosterPackCandidate] {
        guard canMake2027BoosterPack(from: candidates, mainSetCode: mainSetCode) else { return [] }
        let normalizedMainSetCode = mainSetCode.uppercased()
        var remaining = uniqueCandidates(candidates)
        var pulls: [BoosterPackCandidate] = []
        // The seventh common slot may instead contain a Special Guests card.
        // The exact 2027 rate is unpublished; use the historic 1.56% rate.
        draw(count: 6, matching: { $0.setCode.uppercased() == normalizedMainSetCode && $0.normalizedRarity == "common" && !$0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        let hasSpecialGuests = remaining.contains {
            $0.setCode == "SPG" && $0.isRareOrMythic && $0.availableFinishes.contains("nonfoil")
        }
        if hasSpecialGuests && Double.random(in: 0..<1, using: &generator) < specialGuestsSlotChance {
            drawWeightedRarity(count: 1, weights: rareMythicWeights, matching: { $0.setCode == "SPG" },
                               finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        } else {
            draw(count: 1, matching: { $0.setCode.uppercased() == normalizedMainSetCode && $0.normalizedRarity == "common" && !$0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        }

        // 2027 foil rare/mythic flex-slot odds are unpublished; 25% is a
        // provisional estimate, not an official product probability.
        let foilFlex = Double.random(in: 0..<1, using: &generator) < estimated2027FoilRareMythicSlotChance
        if foilFlex {
            drawWeightedRarity(count: 1, weights: rareMythicWeights, matching: { $0.setCode.uppercased() == normalizedMainSetCode },
                               finish: "foil", from: &remaining, into: &pulls, using: &generator)
        }
        draw(count: 3, matching: { $0.setCode.uppercased() == normalizedMainSetCode && $0.normalizedRarity == "uncommon" }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        drawWeightedRarity(count: 1, weights: rareMythicWeights, matching: { $0.setCode.uppercased() == normalizedMainSetCode },
                           finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        drawWeightedRarity(count: 1, weights: uncommonRareMythicWeights, matching: { $0.setCode.uppercased() == normalizedMainSetCode },
                           finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        if !foilFlex {
            draw(count: 1, matching: { $0.setCode.uppercased() == normalizedMainSetCode && $0.normalizedRarity == "common" && !$0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        }
        draw(count: 1, matching: { $0.setCode.uppercased() == normalizedMainSetCode && $0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        guard pulls.count == 14 else { return [] }
        pulls.shuffle(using: &generator)
        return pulls
    }

    static func makeCollectorBooster<Generator: RandomNumberGenerator>(
        from candidates: [BoosterPackCandidate],
        is2027Product: Bool = false,
        using generator: inout Generator
    ) -> [BoosterPackCandidate] {
        guard canMakeCollectorBooster(from: candidates, is2027Product: is2027Product) else { return [] }
        var remaining = uniqueCandidates(candidates)
        var pulls: [BoosterPackCandidate] = []

        if is2027Product {
            draw(count: 3, matching: { $0.normalizedRarity == "common" && !$0.isBasicLand }, finish: "foil", from: &remaining, into: &pulls, using: &generator)
            draw(count: 3, matching: { $0.normalizedRarity == "uncommon" }, finish: "foil", from: &remaining, into: &pulls, using: &generator)
            draw(count: 1, matching: { $0.isBasicLand }, finish: nil, from: &remaining, into: &pulls, using: &generator)
            drawWeightedRarity(count: 1, weights: rareMythicWeights, matching: { $0.setCode == "NAU" && !$0.isBoosterFun }, finish: "foil", from: &remaining, into: &pulls, using: &generator)
            drawWeightedRarity(count: 1, weights: rareMythicWeights, matching: { $0.setCode == "NAC" && !$0.isBoosterFun }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
            drawWeightedRarity(count: 2, weights: rareMythicWeights, matching: { $0.isBoosterFun }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
            drawWeightedRarity(count: 1, weights: rareMythicWeights, matching: { $0.isBoosterFun }, finish: "foil", from: &remaining, into: &pulls, using: &generator)
        } else {
            // Generic published Collector Booster baseline: 5 rare/mythic,
            // 4 uncommon, 5 common, 1 land, with 12–13 foil finishes.
            drawWeightedRarity(count: 4, weights: rareMythicWeights, matching: { _ in true }, finish: "foil", from: &remaining, into: &pulls, using: &generator)
            drawWeightedRarity(count: 1, weights: rareMythicWeights, matching: { _ in true }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
            draw(count: 4, matching: { $0.normalizedRarity == "uncommon" }, finish: "foil", from: &remaining, into: &pulls, using: &generator)
            draw(count: 4, matching: { $0.normalizedRarity == "common" && !$0.isBasicLand }, finish: "foil", from: &remaining, into: &pulls, using: &generator)
            draw(count: 1, matching: { $0.normalizedRarity == "common" && !$0.isBasicLand }, finish: "any", from: &remaining, into: &pulls, using: &generator)
            draw(count: 1, matching: { $0.isBasicLand }, finish: "nonfoil", from: &remaining, into: &pulls, using: &generator)
        }
        guard pulls.count == (is2027Product ? 12 : 15) else { return [] }
        pulls.shuffle(using: &generator)
        return pulls
    }

    private static func uniqueCandidates(_ candidates: [BoosterPackCandidate]) -> [BoosterPackCandidate] {
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.id).inserted }
    }

    private static func drawWeightedRarity<Generator: RandomNumberGenerator>(
        count: Int,
        weights: [(rarity: String, weight: Double)],
        matching predicate: (BoosterPackCandidate) -> Bool,
        finish: String?,
        from remaining: inout [BoosterPackCandidate],
        into pulls: inout [BoosterPackCandidate],
        using generator: inout Generator
    ) {
        guard count > 0 else { return }
        for _ in 0..<count {
            let weightedPools: [([Int], Double)] = weights.compactMap { option in
                guard option.weight > 0 else { return nil }
                let indices = remaining.indices.filter { index in
                    let candidate = remaining[index]
                    let finishMatches: Bool
                    if let finish, finish != "any" {
                        finishMatches = candidate.availableFinishes.contains(finish)
                    } else {
                        finishMatches = !candidate.availableFinishes.isEmpty
                    }
                    return predicate(candidate)
                        && candidate.normalizedRarity == option.rarity
                        && finishMatches
                }
                return indices.isEmpty ? nil : (indices, option.weight)
            }
            guard !weightedPools.isEmpty else { return }
            let totalWeight = weightedPools.reduce(0.0) { $0 + $1.1 }
            guard totalWeight > 0 else { return }
            var target = Double.random(in: 0..<totalWeight, using: &generator)
            var selectedIndices = weightedPools[0].0
            for (indices, weight) in weightedPools {
                if target < weight {
                    selectedIndices = indices
                    break
                }
                target -= weight
            }
            guard let selectedIndex = selectedIndices.randomElement(using: &generator) else { return }
            var selected = remaining.remove(at: selectedIndex)
            if finish == "foil" {
                selected.isFoil = true
            } else if finish == nil || finish == "any" {
                selected.isFoil = selected.availableFinishes.contains("foil")
                    && Bool.random(using: &generator)
            } else {
                selected.isFoil = false
            }
            pulls.append(selected)
        }
    }

    private static func draw<Generator: RandomNumberGenerator>(
        count: Int,
        matching predicate: (BoosterPackCandidate) -> Bool,
        finish: String?,
        from remaining: inout [BoosterPackCandidate],
        into pulls: inout [BoosterPackCandidate],
        using generator: inout Generator
    ) {
        guard count > 0 else { return }
        for _ in 0..<count {
            let matchingIndices = remaining.indices.filter {
                predicate(remaining[$0])
                    && (finish == nil || finish == "any"
                        ? !(remaining[$0].availableFinishes.isEmpty)
                        : remaining[$0].availableFinishes.contains(finish!))
            }
            guard let selectedIndex = matchingIndices.randomElement(using: &generator) else { return }
            var selected = remaining.remove(at: selectedIndex)
            if finish == "foil" {
                selected.isFoil = true
            } else if finish == nil || finish == "any" {
                selected.isFoil = selected.availableFinishes.contains("foil")
                    && Bool.random(using: &generator)
            } else {
                selected.isFoil = false
            }
            pulls.append(selected)
        }
    }
}


// MARK: - MTGJSON booster collation

/// One MTGJSON printing, joined to the application's exact-printing candidate.
struct MTGJSONBoosterCard: Hashable, Sendable {
    let uuid: String
    let name: String
    let candidate: BoosterPackCandidate
    let colors: Set<String>

    init(uuid: String, name: String, candidate: BoosterPackCandidate, colors: Set<String> = []) {
        self.uuid = uuid
        self.name = name
        self.candidate = candidate
        self.colors = colors
    }
}

struct MTGJSONBoosterPackConfiguration: Decodable, Sendable {
    let contents: [String: Int]
    let weight: Int
}

struct MTGJSONBoosterSheet: Decodable, Sendable {
    let allowDuplicates: Bool?
    let balanceColors: Bool?
    let cards: [String: Int]
    let fixed: Bool?
    let foil: Bool
    let totalWeight: Int
}

struct MTGJSONBoosterConfiguration: Decodable, Sendable {
    let boosters: [MTGJSONBoosterPackConfiguration]
    let boostersTotalWeight: Int
    let name: String?
    let sheets: [String: MTGJSONBoosterSheet]
    let sourceSetCodes: [String]

    var totalBoosterWeight: Int { boostersTotalWeight }

    var computedBoosterWeight: Int {
        boosters.reduce(0) { $0 + max(0, $1.weight) }
    }

    var referencedSetCodes: [String] {
        Array(Set(sourceSetCodes.map { $0.uppercased() })).sorted()
    }

    func isStructurallyOpenable(cardsByUUID: [String: MTGJSONBoosterCard]) -> Bool {
        let viablePacks = boosters.filter { $0.weight > 0 && !$0.contents.isEmpty }
        guard !viablePacks.isEmpty,
              boosters.allSatisfy({ $0.weight >= 0 }),
              totalBoosterWeight > 0,
              computedBoosterWeight == totalBoosterWeight,
              viablePacks.allSatisfy({
                  $0.contents.values.allSatisfy { $0 >= 0 }
                      && $0.contents.values.reduce(0, +) > 0
              }) else { return false }

        for pack in viablePacks {
            for (sheetName, rawCount) in pack.contents where rawCount > 0 {
                guard let sheet = sheets[sheetName],
                      sheet.totalWeight > 0,
                      !sheet.cards.isEmpty else {
                    return false
                }

                guard sheet.cards.values.allSatisfy({ $0 >= 0 }) else { return false }
                let positiveSheetWeight = sheet.cards.values.filter { $0 > 0 }.reduce(0, +)
                guard positiveSheetWeight == sheet.totalWeight else { return false }

                let entries = sheet.cards.compactMap { uuid, weight -> MTGJSONBoosterCard? in
                    guard weight > 0, let card = cardsByUUID[uuid] else { return nil }
                    let requiredFinish = sheet.foil ? "foil" : "nonfoil"
                    guard card.candidate.availableFinishes.contains(requiredFinish) else { return nil }
                    return card
                }
                guard entries.count == sheet.cards.filter({ $0.value > 0 }).count else {
                    return false
                }

                if sheet.fixed == true {
                    guard rawCount == sheet.cards.values.filter({ $0 > 0 }).reduce(0, +) else {
                        return false
                    }
                } else if sheet.allowDuplicates != true {
                    let distinctNames = Set(entries.map {
                        $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                    })
                    guard distinctNames.count >= rawCount else { return false }
                }
            }
        }
        return true
    }
}

struct MTGJSONBoosterCatalog: Decodable, Sendable {
    let configurations: [String: MTGJSONBoosterConfiguration]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: MTGJSONDynamicCodingKey.self)
        var decoded: [String: MTGJSONBoosterConfiguration] = [:]

        for key in container.allKeys {
            if let configuration = try? container.decode(MTGJSONBoosterConfiguration.self, forKey: key) {
                decoded[key.stringValue] = configuration
                continue
            }

            // Some MTGJSON clients expose named alternatives under "boosters";
            // accept that shape as well as the flat keyed form documented by MTGJSON.
            if key.stringValue.caseInsensitiveCompare("boosters") == .orderedSame,
               let named = try? container.decode([String: MTGJSONBoosterConfiguration].self, forKey: key) {
                for (name, configuration) in named {
                    decoded[name] = configuration
                }
            }
        }

        configurations = decoded
    }

    func productOptions(defaultProductName: String) -> [MTGJSONBoosterProductOption] {
        configurations.keys.sorted { lhs, rhs in
            let left = productDisplayName(for: lhs, defaultProductName: defaultProductName)
            let right = productDisplayName(for: rhs, defaultProductName: defaultProductName)
            return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
        }.compactMap { key in
            guard let configuration = configurations[key],
                  configuration.totalBoosterWeight > 0,
                  !configuration.boosters.isEmpty else { return nil }
            let cardCounts = Set(configuration.boosters.map {
                $0.contents.values.reduce(0, +)
            })
            let cardCountLabel = cardCounts.count == 1
                ? "\(cardCounts.first ?? 0) cards"
                : "Variable card count"
            return MTGJSONBoosterProductOption(
                key: key,
                displayName: productDisplayName(for: key, defaultProductName: defaultProductName),
                cardCountLabel: cardCountLabel
            )
        }
    }

    private func productDisplayName(for key: String, defaultProductName: String) -> String {
        if let configuredName = configurations[key]?.name?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !configuredName.isEmpty {
            return configuredName
        }
        if key.caseInsensitiveCompare("default") == .orderedSame {
            return defaultProductName
        }
        let readable = key
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        return readable.localizedCapitalized
    }
}

struct MTGJSONBoosterProductOption: Hashable, Identifiable, Sendable {
    let key: String
    let displayName: String
    let cardCountLabel: String
    let sealedProductUUID: String?

    init(
        key: String,
        displayName: String,
        cardCountLabel: String,
        sealedProductUUID: String? = nil
    ) {
        self.key = key
        self.displayName = displayName
        self.cardCountLabel = cardCountLabel
        self.sealedProductUUID = sealedProductUUID
    }

    var id: String { key }
}

// MARK: - MTGJSON sealed product contents

struct MTGJSONSealedProductCard: Decodable, Hashable, Sendable {
    let uuid: String?
    let name: String
    let number: String
    let set: String
    let foil: Bool?
    let etched: Bool?
    let token: Bool?
}

struct MTGJSONSealedProductDeck: Decodable, Hashable, Sendable {
    let name: String
    let set: String
}

struct MTGJSONSealedProductPack: Decodable, Hashable, Sendable {
    let code: String
    let set: String
}

struct MTGJSONSealedProductSealed: Decodable, Hashable, Sendable {
    let count: Int
    let name: String
    let set: String
    let uuid: String?
}

struct MTGJSONVariableConfig: Decodable, Hashable, Sendable {
    let chance: Double?
    let weight: Double?
}

struct MTGJSONSealedProductVariable: Decodable, Hashable, Sendable {
    let configs: [MTGJSONSealedProductContents]
}

struct MTGJSONSealedProductOther: Decodable, Hashable, Sendable {
    let name: String
}

struct MTGJSONSealedProductContents: Decodable, Hashable, Sendable {
    let card: [MTGJSONSealedProductCard]?
    let deck: [MTGJSONSealedProductDeck]?
    let pack: [MTGJSONSealedProductPack]?
    let sealed: [MTGJSONSealedProductSealed]?
    let variable: [MTGJSONSealedProductVariable]?
    let variableConfig: [MTGJSONVariableConfig]?
    let other: [MTGJSONSealedProductOther]?

    enum CodingKeys: String, CodingKey {
        case card, deck, pack, sealed, variable, other
        case variableConfig = "variable_config"
    }

    var variableSelectionWeight: Double {
        guard let metadata = variableConfig?.first else { return 1 }
        let chance = max(0, metadata.chance ?? 1)
        let weight = metadata.weight ?? 0
        return weight > 0 ? chance / weight : chance
    }

    var hasOpenableEntries: Bool {
        !(card ?? []).isEmpty
            || !(deck ?? []).isEmpty
            || !(pack ?? []).isEmpty
            || !(sealed ?? []).isEmpty
            || !(variable ?? []).isEmpty
    }

    var referencedSetCodes: Set<String> {
        var codes = Set<String>()
        codes.formUnion((card ?? []).map { $0.set.uppercased() })
        codes.formUnion((deck ?? []).map { $0.set.uppercased() })
        codes.formUnion((pack ?? []).map { $0.set.uppercased() })
        codes.formUnion((sealed ?? []).map { $0.set.uppercased() })
        for group in variable ?? [] {
            for config in group.configs {
                codes.formUnion(config.referencedSetCodes)
            }
        }
        return codes
    }
}

struct MTGJSONSealedProduct: Decodable, Hashable, Sendable, Identifiable {
    let uuid: String
    let name: String
    let category: String?
    let subtype: String?
    let cardCount: Int?
    let contents: MTGJSONSealedProductContents?

    var id: String { uuid }
}

struct MTGJSONDeckCard: Decodable, Hashable, Sendable {
    let count: Int
    let uuid: String?
    let isFoil: Bool?
    let isEtched: Bool?
}

struct MTGJSONDeckSet: Decodable, Hashable, Sendable {
    let code: String
    let name: String
    let mainBoard: [MTGJSONDeckCard]?
    let sideBoard: [MTGJSONDeckCard]?
    let commander: [MTGJSONDeckCard]?
    let displayCommander: [MTGJSONDeckCard]?
    let tokens: [MTGJSONDeckCard]?
    let planes: [MTGJSONDeckCard]?
    let schemes: [MTGJSONDeckCard]?
    let schemeDeck: [MTGJSONDeckCard]?
    let planarDeck: [MTGJSONDeckCard]?
    let sourceSetCodes: [String]?

    var allCards: [MTGJSONDeckCard] {
        (mainBoard ?? [])
            + (sideBoard ?? [])
            + (commander ?? [])
            + (displayCommander ?? [])
            + (tokens ?? [])
            + (planes ?? [])
            + (schemes ?? [])
            + (schemeDeck ?? [])
            + (planarDeck ?? [])
    }

    var referencedSetCodes: Set<String> {
        let sourceCodes = sourceSetCodes?.isEmpty == false ? sourceSetCodes! : [code]
        return Set(sourceCodes.map { $0.uppercased() })
    }
}

struct MTGJSONCardIdentifiers: Decodable, Sendable {
    let scryfallId: String?

    enum CodingKeys: String, CodingKey {
        case scryfallId
    }
}

struct MTGJSONCardRecord: Decodable, Sendable {
    let uuid: String
    let name: String
    let number: String
    let rarity: String
    let setCode: String
    let type: String?
    let types: [String]?
    let colors: [String]?
    let manaCost: String?
    let manaValue: Double?
    let convertedManaCost: Double?
    let power: String?
    let toughness: String?
    let loyalty: String?
    let defense: String?
    let text: String?
    let layout: String?
    let finishes: [String]?
    let frameEffects: [String]?
    let promoTypes: [String]?
    let identifiers: MTGJSONCardIdentifiers?

    enum CodingKeys: String, CodingKey {
        case uuid, name, number, rarity, setCode, type, types, colors
        case manaCost, manaValue, convertedManaCost, power, toughness, loyalty, defense
        case text, layout, finishes, frameEffects, promoTypes, identifiers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        uuid = try container.decode(String.self, forKey: .uuid)
        name = try container.decode(String.self, forKey: .name)
        number = try container.decode(String.self, forKey: .number)
        // MTGJSON token records share most card fields but intentionally do not
        // publish rarity. Keep them decodable and label them explicitly as tokens.
        rarity = try container.decodeIfPresent(String.self, forKey: .rarity) ?? "token"
        setCode = try container.decode(String.self, forKey: .setCode)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        types = try container.decodeIfPresent([String].self, forKey: .types)
        colors = try container.decodeIfPresent([String].self, forKey: .colors)
        manaCost = try container.decodeIfPresent(String.self, forKey: .manaCost)
        manaValue = try container.decodeIfPresent(Double.self, forKey: .manaValue)
        convertedManaCost = try container.decodeIfPresent(Double.self, forKey: .convertedManaCost)
        power = try container.decodeIfPresent(String.self, forKey: .power)
        toughness = try container.decodeIfPresent(String.self, forKey: .toughness)
        loyalty = try container.decodeIfPresent(String.self, forKey: .loyalty)
        defense = try container.decodeIfPresent(String.self, forKey: .defense)
        text = try container.decodeIfPresent(String.self, forKey: .text)
        layout = try container.decodeIfPresent(String.self, forKey: .layout)
        finishes = try container.decodeIfPresent([String].self, forKey: .finishes)
        frameEffects = try container.decodeIfPresent([String].self, forKey: .frameEffects)
        promoTypes = try container.decodeIfPresent([String].self, forKey: .promoTypes)
        identifiers = try container.decodeIfPresent(MTGJSONCardIdentifiers.self, forKey: .identifiers)
    }
}

struct MTGJSONSetData: Decodable, Sendable {
    let code: String
    let name: String
    let cards: [MTGJSONCardRecord]
    let booster: MTGJSONBoosterCatalog?
    let decks: [MTGJSONDeckSet]?
    let sealedProduct: [MTGJSONSealedProduct]?
    let tokens: [MTGJSONCardRecord]?

    enum CodingKeys: String, CodingKey {
        case code, name, cards, booster, decks, sealedProduct, tokens
    }

    func merged(with setListEntry: MTGJSONSetListEntry) -> MTGJSONSetData {
        var mergedDecks = decks ?? []
        for listedDeck in setListEntry.decks ?? [] {
            if let index = mergedDecks.firstIndex(where: {
                $0.code.caseInsensitiveCompare(listedDeck.code) == .orderedSame
                    && $0.name.localizedCaseInsensitiveCompare(listedDeck.name) == .orderedSame
            }) {
                mergedDecks[index] = listedDeck
            } else {
                mergedDecks.append(listedDeck)
            }
        }
        var mergedProducts = sealedProduct ?? []
        for listedProduct in setListEntry.sealedProduct ?? [] {
            if let index = mergedProducts.firstIndex(where: { $0.uuid == listedProduct.uuid }) {
                if mergedProducts[index].contents == nil, listedProduct.contents != nil {
                    mergedProducts[index] = listedProduct
                } else if listedProduct.contents != nil {
                    mergedProducts[index] = listedProduct
                }
            } else {
                mergedProducts.append(listedProduct)
            }
        }
        return MTGJSONSetData(
            code: code, name: name, cards: cards, booster: booster,
            decks: mergedDecks.isEmpty ? nil : mergedDecks,
            sealedProduct: mergedProducts.isEmpty ? nil : mergedProducts,
            tokens: tokens
        )
    }

    var referencedSetCodes: Set<String> {
        var codes = Set<String>()
        if let booster {
            for configuration in booster.configurations.values {
                let references = configuration.referencedSetCodes.isEmpty
                    ? [code]
                    : configuration.referencedSetCodes
                codes.formUnion(references.map { $0.uppercased() })
            }
        }
        for deck in decks ?? [] {
            codes.formUnion(deck.referencedSetCodes)
        }
        for product in sealedProduct ?? [] {
            codes.formUnion(product.contents?.referencedSetCodes ?? [])
        }
        return codes
    }
}

struct MTGJSONSetListEntry: Decodable, Hashable, Identifiable, Sendable {
    let code: String
    let name: String
    let type: String
    let releaseDate: String
    let totalSetSize: Int
    // MTGJSON 5.3+ publishes product and preconstructed-deck data in SetList.
    let sealedProduct: [MTGJSONSealedProduct]?
    let decks: [MTGJSONDeckSet]?

    var id: String { code }
    var setType: String { type }
    var releasedAt: String? { releaseDate }
    var cardCount: Int { totalSetSize }

    var releaseYear: Int? {
        guard releaseDate.count >= 4 else { return nil }
        return Int(releaseDate.prefix(4))
    }

    private var is2027BoosterProduct: Bool {
        releaseDate >= "2027-02-05"
    }

    private var isPlayBoosterEra: Bool {
        releaseDate >= "2024-02-09"
    }

    var playProductName: String {
        if is2027BoosterProduct { return "Booster Pack" }
        return isPlayBoosterEra ? "Play Booster" : "Draft Booster"
    }
}

struct MTGJSONSetListFile: Decodable, Sendable {
    let data: [MTGJSONSetListEntry]
}

struct MTGJSONSetFile: Decodable, Sendable {
    let data: MTGJSONSetData
}

struct MTGJSONDynamicCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        self.intValue = nil
    }

    init?(intValue: Int) {
        self.stringValue = String(intValue)
        self.intValue = intValue
    }
}

enum MTGJSONBoosterCollator {
    static func makePack<Generator: RandomNumberGenerator>(
        from configuration: MTGJSONBoosterConfiguration,
        cardsByUUID: [String: MTGJSONBoosterCard],
        using generator: inout Generator
    ) -> [BoosterPackCandidate] {
        guard configuration.isStructurallyOpenable(cardsByUUID: cardsByUUID),
              let packConfiguration = weightedElement(
                configuration.boosters,
                weight: { $0.weight },
                using: &generator
              ) else {
            return []
        }

        var pulls: [BoosterPackCandidate] = []
        for sheetName in packConfiguration.contents.keys.sorted() {
            guard let count = packConfiguration.contents[sheetName],
                  count > 0,
                  let sheet = configuration.sheets[sheetName] else {
                continue
            }

            if sheet.fixed == true {
                for (uuid, copies) in sheet.cards.sorted(by: { $0.key < $1.key }) where copies > 0 {
                    guard let selectedCard = cardsByUUID[uuid] else { return [] }
                    var candidate = selectedCard.candidate
                    candidate.isFoil = sheet.foil
                    let probability = pullProbability(
                        for: uuid,
                        finish: sheet.foil ? "foil" : "nonfoil",
                        in: configuration,
                        cardsByUUID: cardsByUUID
                    )
                    candidate.pullProbability = probability?.value
                    candidate.probabilityIsApproximate = probability?.isApproximate ?? false
                    pulls.append(contentsOf: repeatElement(candidate, count: copies))
                }
                continue
            }

            var sheetPulls = drawRandomSheet(
                sheet,
                count: count,
                configuration: configuration,
                cardsByUUID: cardsByUUID,
                using: &generator
            )
            if sheet.balanceColors == true && count >= 5 {
                let requiredColors: Set<String> = ["W", "U", "B", "R", "G"]
                func hasAllColors(_ candidates: [BoosterPackCandidate]) -> Bool {
                    let pulledColors = Set(candidates.flatMap { candidate -> [String] in
                        guard let colors = cardsByUUID[candidate.id]?.colors,
                              colors.count == 1,
                              let color = colors.first,
                              requiredColors.contains(color) else {
                            return []
                        }
                        return [color]
                    })
                    return requiredColors.isSubset(of: pulledColors)
                }

                // Bounded redraw approximates color-balanced collation, not the actual print collation.
                var attempts = 0
                while !hasAllColors(sheetPulls) && attempts < 31 {
                    sheetPulls = drawRandomSheet(
                        sheet,
                        count: count,
                        configuration: configuration,
                        cardsByUUID: cardsByUUID,
                        using: &generator
                    )
                    attempts += 1
                }
                if !hasAllColors(sheetPulls) {
                    sheetPulls = drawRandomSheet(
                        sheet,
                        count: count,
                        configuration: configuration,
                        cardsByUUID: cardsByUUID,
                        using: &generator
                    )
                }
            }
            guard sheetPulls.count == count else { return [] }
            pulls.append(contentsOf: sheetPulls)
        }

        guard pulls.count == packConfiguration.contents.values.reduce(0, +) else {
            return []
        }
        pulls.shuffle(using: &generator)
        return pulls
    }

    private static func drawRandomSheet<Generator: RandomNumberGenerator>(
        _ sheet: MTGJSONBoosterSheet,
        count: Int,
        configuration: MTGJSONBoosterConfiguration,
        cardsByUUID: [String: MTGJSONBoosterCard],
        using generator: inout Generator
    ) -> [BoosterPackCandidate] {
        var remaining = sheet.cards.compactMap { uuid, weight -> (MTGJSONBoosterCard, Int)? in
            guard weight > 0, let card = cardsByUUID[uuid] else { return nil }
            return (card, weight)
        }
        var pulls: [BoosterPackCandidate] = []
        for _ in 0..<count {
            guard let selectedIndex = weightedIndex(
                weights: remaining.map { $0.1 },
                using: &generator
            ) else {
                return []
            }
            let (selectedCard, _) = remaining[selectedIndex]
            var candidate = selectedCard.candidate
            candidate.isFoil = sheet.foil
            let probability = pullProbability(
                for: selectedCard.uuid,
                finish: sheet.foil ? "foil" : "nonfoil",
                in: configuration,
                cardsByUUID: cardsByUUID
            )
            candidate.pullProbability = probability?.value
            candidate.probabilityIsApproximate = probability?.isApproximate ?? false
            pulls.append(candidate)
            if sheet.allowDuplicates != true {
                let selectedName = normalizedName(selectedCard.name)
                remaining.removeAll { normalizedName($0.0.name) == selectedName }
            }
        }
        return pulls
    }

    static func pullProbability(
        for cardUUID: String,
        finish: String,
        in configuration: MTGJSONBoosterConfiguration,
        cardsByUUID: [String: MTGJSONBoosterCard]
    ) -> (value: Double, isApproximate: Bool)? {
        let validPackOptions = configuration.boosters.filter { $0.weight > 0 && !$0.contents.isEmpty }
        let totalPackWeight = validPackOptions.reduce(0) { $0 + $1.weight }
        guard totalPackWeight > 0 else { return nil }

        var weightedProbability = 0.0
        var approximate = false

        for pack in validPackOptions {
            var probabilityAbsentFromPack = 1.0
            var packApproximate = false

            for (sheetName, drawCount) in pack.contents where drawCount > 0 {
                guard let sheet = configuration.sheets[sheetName],
                      (sheet.foil ? "foil" : "nonfoil") == finish,
                      let targetWeight = sheet.cards[cardUUID],
                      targetWeight > 0 else {
                    continue
                }

                let totalWeight = sheet.cards.values.filter { $0 > 0 }.reduce(0, +)
                guard totalWeight > 0 else { continue }

                let sheetProbability: Double
                if sheet.fixed == true {
                    sheetProbability = 1
                } else if sheet.allowDuplicates == true {
                    let singleDrawProbability = Double(targetWeight) / Double(totalWeight)
                    sheetProbability = 1 - pow(1 - singleDrawProbability, Double(drawCount))
                } else {
                    let target = cardsByUUID[cardUUID]
                    let targetName = target.map { normalizedName($0.name) }
                    let sameNameWeight = sheet.cards.reduce(0) { partial, entry in
                        guard entry.value > 0,
                              let card = cardsByUUID[entry.key],
                              targetName == normalizedName(card.name) else {
                            return partial
                        }
                        return partial + entry.value
                    }
                    guard sameNameWeight > 0 else { continue }

                    // Approximate the no-duplicate sheet draw as weighted sampling
                    // without replacement across virtual card copies. The exact
                    // group-removal distribution is flagged as approximate below.
                    let draws = min(drawCount, totalWeight)
                    var absentProbability = 1.0
                    if draws > 0 {
                        for drawIndex in 0..<draws {
                            let remainingTotal = totalWeight - drawIndex
                            let remainingOther = totalWeight - sameNameWeight - drawIndex
                            if remainingOther <= 0 {
                                absentProbability = 0
                                break
                            }
                            absentProbability *= Double(remainingOther) / Double(remainingTotal)
                        }
                    }
                    let nameInclusionProbability = 1 - absentProbability
                    sheetProbability = nameInclusionProbability
                        * Double(targetWeight) / Double(sameNameWeight)
                    // MTGJSON does not publish a full conditional distribution for
                    // weighted, duplicate-restricted draws. The marginal uses the
                    // weighted without-replacement approximation above.
                    packApproximate = packApproximate || drawCount > 1
                }

                probabilityAbsentFromPack *= max(0, 1 - min(1, sheetProbability))
                packApproximate = packApproximate || (sheet.balanceColors == true)
            }

            let probabilityInPack = 1 - probabilityAbsentFromPack
            weightedProbability += Double(pack.weight) / Double(totalPackWeight) * probabilityInPack
            approximate = approximate || packApproximate
        }

        return (
            value: max(0, min(1, weightedProbability)),
            isApproximate: approximate
        )
    }

    private static func normalizedName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
    }

    private static func weightedElement<Element, Generator: RandomNumberGenerator>(
        _ values: [Element],
        weight: (Element) -> Int,
        using generator: inout Generator
    ) -> Element? {
        guard let index = weightedIndex(weights: values.map(weight), using: &generator) else {
            return nil
        }
        return values[index]
    }

    private static func weightedIndex<Generator: RandomNumberGenerator>(
        weights: [Int],
        using generator: inout Generator
    ) -> Int? {
        let positiveWeights = weights.map { max(0, $0) }
        let total = positiveWeights.reduce(0, +)
        guard total > 0 else { return nil }

        var target = Int.random(in: 0..<total, using: &generator)
        for (index, weight) in positiveWeights.enumerated() where weight > 0 {
            if target < weight { return index }
            target -= weight
        }
        return nil
    }
}
