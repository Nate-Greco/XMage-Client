import Foundation
import SQLite3

struct CardDatabaseSearch: Sendable {
    let query: String
    let selectedSet: String?
    let selectedTypes: [String]
    let selectedRarities: [String]
    let selectedColors: [String]
    let selectedColorIdentity: [String]

    init(filter: CardSearchFilter) {
        query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        selectedSet = filter.selectedSet
        selectedTypes = filter.selectedTypes.sorted()
        selectedRarities = filter.selectedRarities.sorted()
        selectedColors = filter.selectedColors.sorted()
        selectedColorIdentity = filter.selectedColorIdentity.sorted()
    }
}

struct CardDatabaseRecord: Sendable {
    let rawJSON: String
    let printings: [CardPrinting]
}

actor CardDatabase {
    private enum Value {
        case text(String)
        case integer(Int)
    }

    private var handle: OpaquePointer?

    init(url: URL) throws {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        let result = url.path.withCString {
            sqlite3_open_v2($0, &database, flags, nil)
        }

        guard result == SQLITE_OK, let database else {
            let message = database.map { String(cString: sqlite3_errmsg($0)) }
                ?? "SQLite could not open the bundled card database."
            if let database {
                sqlite3_close(database)
            }
            throw Self.makeError(message)
        }

        handle = database
        try execute("PRAGMA query_only = ON")
        try execute("PRAGMA temp_store = MEMORY")
        try execute("PRAGMA cache_size = -32768")
        try execute("PRAGMA mmap_size = 268435456")

        let schemaVersion = try scalarInt("PRAGMA user_version")
        guard schemaVersion == 3 else {
            throw Self.makeError(
                "The bundled card database uses schema version \(schemaVersion), but version 3 is required. Rebuild the app to regenerate cards.sqlite."
            )
        }
    }

    deinit {
        if let handle {
            sqlite3_close(handle)
        }
    }

    func cardCount() throws -> Int {
        try scalarInt("SELECT COUNT(*) FROM cards")
    }

    func setCodes() throws -> [String] {
        let statement = try prepare(
            "SELECT DISTINCT set_code FROM printings ORDER BY set_code COLLATE NOCASE"
        )
        defer { sqlite3_finalize(statement) }

        var values: [String] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE {
                break
            }
            guard result == SQLITE_ROW else {
                throw databaseError()
            }
            values.append(textColumn(statement, index: 0))
        }
        return values
    }

    func card(named name: String) throws -> CardDatabaseRecord? {
        let statement = try prepare(
            "SELECT id, raw_json FROM cards WHERE name = ? COLLATE NOCASE LIMIT 1"
        )
        defer { sqlite3_finalize(statement) }
        try bind([.text(name)], to: statement)

        let result = sqlite3_step(statement)
        if result == SQLITE_DONE {
            return nil
        }
        guard result == SQLITE_ROW else {
            throw databaseError()
        }

        let cardID = textColumn(statement, index: 0)
        let rawJSON = textColumn(statement, index: 1)
        let printingStatement = try prepare(
            """
            SELECT set_code, card_number, rarity, is_night_card
            FROM printings
            WHERE card_id = ?
            ORDER BY id
            """
        )
        defer { sqlite3_finalize(printingStatement) }
        try bind([.text(cardID)], to: printingStatement)

        var printings: [CardPrinting] = []
        while true {
            let printingResult = sqlite3_step(printingStatement)
            if printingResult == SQLITE_DONE {
                break
            }
            guard printingResult == SQLITE_ROW else {
                throw databaseError()
            }

            printings.append(
                CardPrinting(
                    setCode: textColumn(printingStatement, index: 0),
                    cardNumber: textColumn(printingStatement, index: 1),
                    rarity: textColumn(printingStatement, index: 2),
                    isNightCard: sqlite3_column_int(printingStatement, 3) != 0
                )
            )
        }

        return CardDatabaseRecord(rawJSON: rawJSON, printings: printings)
    }

    func countMatches(_ filter: CardDatabaseSearch) throws -> Int {
        let whereClause = makeWhereClause(filter)
        return try scalarInt(
            "SELECT COUNT(*) FROM cards c WHERE \(whereClause.sql)",
            values: whereClause.values
        )
    }

    func search(
        _ filter: CardDatabaseSearch,
        limit: Int,
        offset: Int = 0
    ) throws -> [CardDatabaseRecord] {
        let safeLimit = max(1, min(limit, 300))
        let safeOffset = max(0, offset)
        let whereClause = makeWhereClause(filter)

        let statement = try prepare(
            """
            SELECT c.id, c.raw_json
            FROM cards c
            WHERE \(whereClause.sql)
            ORDER BY c.name COLLATE NOCASE, c.id
            LIMIT ? OFFSET ?
            """
        )
        defer { sqlite3_finalize(statement) }

        var values = whereClause.values
        values.append(.integer(safeLimit))
        values.append(.integer(safeOffset))
        try bind(values, to: statement)

        var cardIDs: [String] = []
        var rawJSONByID: [String: String] = [:]

        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE {
                break
            }
            guard result == SQLITE_ROW else {
                throw databaseError()
            }

            let cardID = textColumn(statement, index: 0)
            cardIDs.append(cardID)
            rawJSONByID[cardID] = textColumn(statement, index: 1)
        }

        guard !cardIDs.isEmpty else {
            return []
        }

        let placeholders = Array(repeating: "?", count: cardIDs.count)
            .joined(separator: ", ")
        let printingStatement = try prepare(
            """
            SELECT card_id, set_code, card_number, rarity, is_night_card
            FROM printings
            WHERE card_id IN (\(placeholders))
            ORDER BY id
            """
        )
        defer { sqlite3_finalize(printingStatement) }
        try bind(cardIDs.map(Value.text), to: printingStatement)

        var printingsByCard: [String: [CardPrinting]] = [:]
        while true {
            let result = sqlite3_step(printingStatement)
            if result == SQLITE_DONE {
                break
            }
            guard result == SQLITE_ROW else {
                throw databaseError()
            }

            let cardID = textColumn(printingStatement, index: 0)
            let printing = CardPrinting(
                setCode: textColumn(printingStatement, index: 1),
                cardNumber: textColumn(printingStatement, index: 2),
                rarity: textColumn(printingStatement, index: 3),
                isNightCard: sqlite3_column_int(printingStatement, 4) != 0
            )
            printingsByCard[cardID, default: []].append(printing)
        }

        return cardIDs.compactMap { cardID in
            guard let rawJSON = rawJSONByID[cardID] else {
                return nil
            }
            return CardDatabaseRecord(
                rawJSON: rawJSON,
                printings: printingsByCard[cardID] ?? []
            )
        }
    }

    private func makeWhereClause(
        _ filter: CardDatabaseSearch
    ) -> (sql: String, values: [Value]) {
        var clauses: [String] = []
        var values: [Value] = []

        let foldedQuery = Self.normalizedSearchText(filter.query)
        if !foldedQuery.isEmpty {
            let grams = Self.trigrams(foldedQuery)
            if grams.isEmpty {
                clauses.append("instr(c.name_folded, ?) > 0")
                values.append(.text(foldedQuery))
            } else {
                let placeholders = Array(repeating: "?", count: grams.count)
                    .joined(separator: ", ")
                clauses.append(
                    """
                    c.id IN (
                        SELECT card_id
                        FROM card_name_trigrams
                        WHERE trigram IN (\(placeholders))
                        GROUP BY card_id
                        HAVING COUNT(DISTINCT trigram) = ?
                    )
                    AND instr(c.name_folded, ?) > 0
                    """
                )
                values.append(contentsOf: grams.map(Value.text))
                values.append(.integer(grams.count))
                values.append(.text(foldedQuery))
            }
        }

        if filter.selectedSet != nil || !filter.selectedRarities.isEmpty {
            var printingConditions = ["p.card_id = c.id"]

            if let selectedSet = filter.selectedSet, !selectedSet.isEmpty {
                printingConditions.append("p.set_code = ?")
                values.append(.text(selectedSet))
            }

            if !filter.selectedRarities.isEmpty {
                let placeholders = Array(
                    repeating: "?", count: filter.selectedRarities.count
                ).joined(separator: ", ")
                printingConditions.append(
                    "p.rarity_normalized COLLATE NOCASE IN (\(placeholders))"
                )
                values.append(contentsOf: filter.selectedRarities.map {
                    .text(Self.normalizedRarity($0))
                })
            }

            clauses.append(
                "EXISTS (SELECT 1 FROM printings p WHERE "
                    + printingConditions.joined(separator: " AND ")
                    + ")"
            )
        }

        if !filter.selectedTypes.isEmpty {
            let placeholders = Array(
                repeating: "?", count: filter.selectedTypes.count
            ).joined(separator: ", ")
            clauses.append(
                """
                EXISTS (
                    SELECT 1 FROM card_types ct
                    WHERE ct.card_id = c.id
                    AND ct.type COLLATE NOCASE IN (\(placeholders))
                )
                """
            )
            values.append(contentsOf: filter.selectedTypes.map(Value.text))
        }

        if !filter.selectedColors.isEmpty {
            let selectedColoredColors = filter.selectedColors.filter {
                $0.caseInsensitiveCompare("Colorless") != .orderedSame
            }
            let includesColorless = filter.selectedColors.contains {
                $0.caseInsensitiveCompare("Colorless") == .orderedSame
            }

            var colorConditions: [String] = []
            if !selectedColoredColors.isEmpty {
                let placeholders = Array(
                    repeating: "?", count: selectedColoredColors.count
                ).joined(separator: ", ")
                colorConditions.append(
                    """
                    EXISTS (
                        SELECT 1 FROM card_colors cc
                        WHERE cc.card_id = c.id
                        AND cc.color COLLATE NOCASE IN (\(placeholders))
                    )
                    """
                )
                values.append(contentsOf: selectedColoredColors.map(Value.text))
            }

            if includesColorless {
                colorConditions.append(
                    "NOT EXISTS (SELECT 1 FROM card_colors cc WHERE cc.card_id = c.id)"
                )
            }

            clauses.append("(" + colorConditions.joined(separator: " OR ") + ")")
        }

        if !filter.selectedColorIdentity.isEmpty {
            let selectedIdentityColors = filter.selectedColorIdentity.filter {
                $0.caseInsensitiveCompare("Colorless") != .orderedSame
            }
            let includesColorlessIdentity = filter.selectedColorIdentity.contains {
                $0.caseInsensitiveCompare("Colorless") == .orderedSame
            }

            var identityConditions: [String] = []
            if !selectedIdentityColors.isEmpty {
                let placeholders = Array(
                    repeating: "?", count: selectedIdentityColors.count
                ).joined(separator: ", ")
                identityConditions.append(
                    """
                    EXISTS (
                        SELECT 1 FROM card_color_identity ci
                        WHERE ci.card_id = c.id
                        AND ci.color COLLATE NOCASE IN (\(placeholders))
                    )
                    """
                )
                values.append(contentsOf: selectedIdentityColors.map(Value.text))
            }

            if includesColorlessIdentity {
                identityConditions.append(
                    "NOT EXISTS (SELECT 1 FROM card_color_identity ci WHERE ci.card_id = c.id)"
                )
            }

            clauses.append("(" + identityConditions.joined(separator: " OR ") + ")")
        }

        return (
            sql: clauses.isEmpty ? "1 = 1" : clauses.joined(separator: " AND "),
            values: values
        )
    }

    private static func normalizedSearchText(_ value: String) -> String {
        value.decomposedStringWithCanonicalMapping
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .lowercased()
    }

    private static func trigrams(_ value: String) -> [String] {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count >= 3 else {
            return []
        }

        var grams = Set<String>()
        for index in 0...(scalars.count - 3) {
            grams.insert(String(String.UnicodeScalarView(scalars[index..<(index + 3)])))
        }
        return grams.sorted()
    }

    private static func normalizedRarity(_ value: String) -> String {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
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
            return value.trimmingCharacters(in: .whitespacesAndNewlines).capitalized
        }
    }

    private func execute(_ sql: String) throws {
        guard let handle else {
            throw Self.makeError("The card database is closed.")
        }

        var errorMessage: UnsafeMutablePointer<CChar>?
        let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard result == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) }
                ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errorMessage)
            throw Self.makeError(message)
        }
    }

    private func scalarInt(
        _ sql: String,
        values: [Value] = []
    ) throws -> Int {
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw databaseError()
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let handle else {
            throw Self.makeError("The card database is closed.")
        }

        var statement: OpaquePointer?
        let result = sql.withCString {
            sqlite3_prepare_v2(handle, $0, -1, &statement, nil)
        }
        guard result == SQLITE_OK, let statement else {
            throw databaseError()
        }
        return statement
    }

    private func bind(_ values: [Value], to statement: OpaquePointer) throws {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let text):
                result = text.withCString {
                    sqlite3_bind_text(statement, index, $0, -1, transient)
                }
            case .integer(let integer):
                result = sqlite3_bind_int64(statement, index, sqlite3_int64(integer))
            }

            guard result == SQLITE_OK else {
                throw databaseError()
            }
        }
    }

    private func textColumn(_ statement: OpaquePointer, index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else {
            return ""
        }
        return String(cString: value)
    }

    private func databaseError() -> NSError {
        let message = handle.map { String(cString: sqlite3_errmsg($0)) }
            ?? "Unknown SQLite error."
        return Self.makeError(message)
    }

    private static func makeError(_ message: String) -> NSError {
        NSError(
            domain: "CardDatabase",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

enum CardDatabaseLoader {
    static func openFromBundle() throws -> CardDatabase {
        guard let url = Bundle.main.url(
            forResource: "cards",
            withExtension: "sqlite"
        ) else {
            throw NSError(
                domain: "CardDatabase",
                code: 404,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "cards.sqlite was not found in the app bundle. Build the app so the database generation step can run."
                ]
            )
        }

        return try CardDatabase(url: url)
    }

    static func makeCard(from record: CardDatabaseRecord) throws -> Card {
        let raw = try JSONDecoder().decode(
            XMageRawCard.self,
            from: Data(record.rawJSON.utf8)
        )

        let formattedMana = (raw.manaCosts ?? "")
            .replacingOccurrences(of: "@@@", with: "")

        let supers = (raw.supertypes ?? "")
            .components(separatedBy: "@@@")
            .filter { !$0.isEmpty }

        let types = (raw.types ?? "")
            .components(separatedBy: "@@@")
            .filter { !$0.isEmpty }

        let colors = [
            ("White", raw.white == true),
            ("Blue", raw.blue == true),
            ("Black", raw.black == true),
            ("Red", raw.red == true),
            ("Green", raw.green == true)
        ]
        .compactMap { $0.1 ? $0.0 : nil }

        let subs = (raw.subtypes ?? "")
            .components(separatedBy: "@@@")
            .filter { !$0.isEmpty }

        let mainTypes = (supers + types)
            .map { $0.capitalized }
            .joined(separator: " ")

        let typeLine = subs.isEmpty
            ? mainTypes
            : "\(mainTypes) — \(subs.joined(separator: " "))"

        let rulesText = (raw.rules ?? "")
            .components(separatedBy: "@@@")
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
            .replacingOccurrences(of: "{this}", with: raw.name)
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "<i>", with: "")
            .replacingOccurrences(of: "</i>", with: "")

        let hasPowerToughnessStats = types.contains { rawType in
            ["Creature", "Vehicle", "Spacecraft"].contains {
                rawType.caseInsensitiveCompare($0) == .orderedSame
            }
        }

        let statsLine: String?
        if hasPowerToughnessStats,
           let power = raw.power,
           let toughness = raw.toughness,
           !power.isEmpty,
           !toughness.isEmpty {
            statsLine = "\(power)/\(toughness)"
        } else if let loyalty = raw.startingLoyalty, !loyalty.isEmpty {
            statsLine = "Loyalty: \(loyalty)"
        } else if let defense = raw.startingDefense, !defense.isEmpty {
            statsLine = "Defense: \(defense)"
        } else {
            statsLine = nil
        }

        return Card(
            id: raw.name,
            name: raw.name,
            manaCost: formattedMana,
            manaValue: raw.manaValue,
            requiresFaceManaValueCheck: raw.splitCard == true
                || raw.doubleFaced == true
                || raw.doubleFacedCard == true,
            typeLine: typeLine,
            rulesText: rulesText,
            statsLine: statsLine,
            types: types,
            colors: colors,
            printings: record.printings
        )
    }
}
