import XCTest
@testable import CardSearchCore

final class XMageTableOptionSelectionTests: XCTestCase {
    func testPrefersGenericFreeformDuelAndAvoidsCommanderPairing() {
        let games = [
            XMageTableGameType(name: "Freeform Commander Two Player Duel", minPlayers: 2, maxPlayers: 2),
            XMageTableGameType(name: "Two Player Duel", minPlayers: 2, maxPlayers: 2),
            XMageTableGameType(name: "Freeform Two Player Duel", minPlayers: 2, maxPlayers: 2)
        ]

        let selection = XMageTableOptionSelection.selectBasicLandTestPair(
            gameTypes: games,
            deckTypes: ["Variant Magic - Freeform Commander", "Constructed - Freeform"]
        )

        XCTAssertEqual(selection?.gameType.name, "Freeform Two Player Duel")
        XCTAssertEqual(selection?.deckType, "Constructed - Freeform")
    }

    func testRejectsCommanderOnlyServerOptionsForBasicLandDeck() {
        let selection = XMageTableOptionSelection.selectBasicLandTestPair(
            gameTypes: [
                XMageTableGameType(name: "Freeform Commander Two Player Duel", minPlayers: 2, maxPlayers: 2),
                XMageTableGameType(name: "Commander Two Player Duel", minPlayers: 2, maxPlayers: 2)
            ],
            deckTypes: ["Constructed - Freeform", "Variant Magic - Freeform Commander"]
        )

        XCTAssertNil(selection)
    }

    func testRejectsGameTypesThatCannotSeatTwoPlayers() {
        let selection = XMageTableOptionSelection.selectBasicLandTestPair(
            gameTypes: [
                XMageTableGameType(name: "Freeform Two Player Duel", minPlayers: 3, maxPlayers: 4),
                XMageTableGameType(name: "Freeform Solo", minPlayers: 1, maxPlayers: 1)
            ],
            deckTypes: ["Constructed - Freeform"]
        )

        XCTAssertNil(selection)
    }

    func testRequiresTheDeckTypeUsedByTheBasicLandFixture() {
        let selection = XMageTableOptionSelection.selectBasicLandTestPair(
            gameTypes: [
                XMageTableGameType(name: "Two Player Duel", minPlayers: 2, maxPlayers: 2)
            ],
            deckTypes: ["Constructed - Standard", "Variant Magic - Commander"]
        )

        XCTAssertNil(selection)
    }
}
