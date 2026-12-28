import XCTest
@testable import CardSearchCore

final class CardSearchFilterTests: XCTestCase {
    private let printings = [
        CardSearchPrinting(setCode: "M21", cardNumber: "10", rarity: "Rare"),
        CardSearchPrinting(setCode: "M21", cardNumber: "11", rarity: "Mythic"),
        CardSearchPrinting(setCode: "DOM", cardNumber: "12", rarity: "Common")
    ]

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
            selectedTypes: ["Creature"],
            selectedSet: "M21",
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
}
