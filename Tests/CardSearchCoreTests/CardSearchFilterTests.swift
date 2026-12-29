import XCTest
@testable import CardSearchCore

final class CardSearchFilterTests: XCTestCase {
    private let printings = [
        CardSearchPrinting(setCode: "M21", cardNumber: "10", rarity: "Rare"),
        CardSearchPrinting(setCode: "M21", cardNumber: "11", rarity: "Mythic"),
        CardSearchPrinting(setCode: "DOM", cardNumber: "12", rarity: "Common")
    ]

    func testCompatibilityIncludesLegalAndRestrictedCards() {
        XCTAssertTrue(CardSearchFilter.isCompatible(legality: "legal"))
        XCTAssertTrue(CardSearchFilter.isCompatible(legality: "restricted"))
        XCTAssertTrue(CardSearchFilter.isCompatible(legality: "LEGAL"))
    }

    func testCompatibilityExcludesIllegalBannedAndUnknownCards() {
        XCTAssertFalse(CardSearchFilter.isCompatible(legality: "not_legal"))
        XCTAssertFalse(CardSearchFilter.isCompatible(legality: "banned"))
        XCTAssertFalse(CardSearchFilter.isCompatible(legality: "unknown"))
        XCTAssertFalse(CardSearchFilter.isCompatible(legality: nil))
    }

    func testMultipleCompatibilityFormatsUseAnySelectedFormat() {
        let legalities = [
            "modern": "not_legal",
            "commander": "legal",
            "legacy": "banned"
        ]

        XCTAssertTrue(CardSearchFilter.isCompatible(
            legalities: legalities,
            formatKeys: ["modern", "commander"]
        ))
        XCTAssertFalse(CardSearchFilter.isCompatible(
            legalities: legalities,
            formatKeys: ["modern", "legacy"]
        ))
    }

    func testMultipleCompatibilityFormatsCanMatchRestrictedCards() {
        XCTAssertTrue(CardSearchFilter.isCompatible(
            legalities: [
                "vintage": "restricted",
                "modern": "not_legal"
            ],
            formatKeys: ["vintage", "modern"]
        ))
    }

    func testNoFiltersMatchesAnyPrinting() {
        let filter = CardSearchFilter()

        XCTAssertTrue(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature"],
            printings: printings
        ))
        XCTAssertEqual(filter.matchingPrintings(printings).count, 3)
    }

    func testNameSearchIsCaseInsensitive() {
        let filter = CardSearchFilter(query: "eXaMpLe")

        XCTAssertTrue(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Different Card",
            types: ["Creature"],
            printings: printings
        ))
    }

    func testMultipleSelectedTypesUseAnyMatch() {
        let filter = CardSearchFilter(selectedTypes: ["Instant", "Creature"])

        XCTAssertTrue(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Example Spell",
            types: ["Sorcery"],
            printings: printings
        ))
    }

    func testSelectedSetAndRarityCombine() {
        let filter = CardSearchFilter(
            selectedSet: "M21",
            selectedRarities: ["Mythic Rare"]
        )

        XCTAssertEqual(
            filter.matchingPrintings(printings),
            [CardSearchPrinting(setCode: "M21", cardNumber: "11", rarity: "Mythic")]
        )
    }

    func testSetAndRarityFiltersMustBothMatch() {
        let filter = CardSearchFilter(
            selectedSet: "DOM",
            selectedRarities: ["Rare"]
        )

        XCTAssertFalse(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature"],
            printings: printings
        ))
    }

    func testTypeAndPrintingFiltersCombineWithNameSearch() {
        let filter = CardSearchFilter(
            query: "mage",
            selectedSet: "M21",
            selectedTypes: ["Creature"],
            selectedRarities: ["Rare"]
        )

        XCTAssertTrue(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature", "Wizard"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Example Spell",
            types: ["Instant"],
            printings: printings
        ))
    }

    func testMythicRarityAliasesNormalize() {
        XCTAssertEqual(CardSearchFilter.normalizedRarity("Mythic"), "Mythic Rare")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("mythic rare"), "Mythic Rare")
    }
 
    func testSelectedColorMatchesMulticolorCards() {
        let filter = CardSearchFilter(selectedColors: ["Red"])

        XCTAssertTrue(filter.matchesCard(
            name: "Boros Recruit",
            types: ["Creature"],
            colors: ["Red", "White"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Merfolk Adept",
            types: ["Creature"],
            colors: ["Blue"],
            printings: printings
        ))
    }

    func testMultipleSelectedColorsUseAnyMatch() {
        let filter = CardSearchFilter(selectedColors: ["Blue", "Green"])

        XCTAssertTrue(filter.matchesCard(
            name: "Simic Adept",
            types: ["Creature"],
            colors: ["Green", "Blue"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Goblin Raider",
            types: ["Creature"],
            colors: ["Red"],
            printings: printings
        ))
    }

    func testColorlessFilterOnlyMatchesColorlessCards() {
        let filter = CardSearchFilter(selectedColors: ["Colorless"])

        XCTAssertTrue(filter.matchesCard(
            name: "Wastes",
            types: ["Basic", "Land"],
            colors: [],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Island",
            types: ["Basic", "Land"],
            colors: ["Blue"],
            printings: printings
        ))
    }

    func testColorFilterCombinesWithNameAndTypeFilters() {
        let filter = CardSearchFilter(
            query: "mage",
            selectedTypes: ["Creature"],
            selectedColors: ["Blue"]
        )

        XCTAssertTrue(filter.matchesCard(
            name: "Merfolk Mage",
            types: ["Creature", "Wizard"],
            colors: ["Blue"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Merfolk Mage",
            types: ["Creature", "Wizard"],
            colors: ["Green"],
            printings: printings
        ))
    }
    func testCardColourAndColourIdentityAreIndependent() {
        let plainsColourFilter = CardSearchFilter(selectedColors: ["White"])
        let plainsIdentityFilter = CardSearchFilter(selectedColorIdentity: ["White"])

        XCTAssertFalse(plainsColourFilter.matchesCard(
            name: "Plains",
            types: ["Basic", "Land"],
            colors: [],
            colorIdentity: ["White"],
            printings: printings
        ))

        XCTAssertTrue(plainsIdentityFilter.matchesCard(
            name: "Plains",
            types: ["Basic", "Land"],
            colors: [],
            colorIdentity: ["White"],
            printings: printings
        ))
    }

    func testColourlessColourIdentityIsIndependentFromCardColour() {
        let identityFilter = CardSearchFilter(selectedColorIdentity: ["Colorless"])

        XCTAssertFalse(identityFilter.matchesCard(
            name: "Plains",
            types: ["Basic", "Land"],
            colors: [],
            colorIdentity: ["White"],
            printings: printings
        ))

        XCTAssertTrue(identityFilter.matchesCard(
            name: "Wastes",
            types: ["Basic", "Land"],
            colors: [],
            colorIdentity: [],
            printings: printings
        ))
    }


    func testDCKParserReadsMainDeckEntries() {
        let parsed = DCKLineParser.parse("2 [M21:123] Example Card")

        XCTAssertEqual(parsed, ParsedDCKLine(
            quantity: 2,
            setCode: "M21",
            cardNumber: "123",
            rawReference: "M21:123",
            name: "Example Card",
            isSideboard: false
        ))
    }

    func testDCKParserReadsSideboardEntriesWithOrWithoutSpace() {
        let spaced = DCKLineParser.parse("SB: 2 [M21:123] Example Card")
        let compact = DCKLineParser.parse("sb:1 [M21:123] Example Card")

        XCTAssertEqual(spaced?.isSideboard, true)
        XCTAssertEqual(spaced?.quantity, 2)
        XCTAssertEqual(compact?.isSideboard, true)
        XCTAssertEqual(compact?.quantity, 1)
        XCTAssertEqual(compact?.name, "Example Card")
    }

    func testDCKParserRejectsMalformedEntries() {
        XCTAssertNil(DCKLineParser.parse("SB: [M21:123] Example Card"))
        XCTAssertNil(DCKLineParser.parse("3 M21 Example Card"))
        XCTAssertNil(DCKLineParser.parse("1 [] Example Card"))
        XCTAssertNil(DCKLineParser.parse(""))
    }

}
