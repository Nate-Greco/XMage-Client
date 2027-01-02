import XCTest
@testable import CardSearchCore

final class XMageTableOptionSelectionTests: XCTestCase {

    func testDecodesTypedSingleTableResultWithFullSeatMetadata() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {"kind": "object", "classes": []},
          "payload": null,
          "typedResult": {
            "table_id": "12345678-9abc-def0-0fed-cba987654321",
            "table_id_node": "NodeId(1)",
            "table_name": "Friday Commander",
            "table_state": "WAITING",
            "table_state_text": "Waiting for players",
            "game_type": "Commander",
            "deck_type": "Commander",
            "controller_name": "Alice",
            "additional_info_full": "Bring a casual deck",
            "additional_info_short": "Casual",
            "create_time_node": "NodeId(2)",
            "games_node": "NodeId(3)",
            "games": ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"],
            "minimum_rating": "1600",
            "quit_ratio": "2%",
            "seats_info": "1/4",
            "skill_level": "CASUAL",
            "is_tournament": false,
            "limited": false,
            "passworded": false,
            "rated": true,
            "spectators_allowed": true,
            "seats": [
              {
                "player_id": "11112222-3333-4444-5555-666677778888",
                "player_id_node": "NodeId(4)",
                "player_name": "Alice",
                "player_type": "HUMAN",
                "flag_name": "CA",
                "history": "Won 3 of the last 5 matches",
                "general_rating": 1650,
                "limited_rating": 1550,
                "constructed_rating": 1700
              }
            ]
          }
        }
        """)
        let table = try XCTUnwrap(response.decodeTypedResult(XMageLobbyTable.self))
        XCTAssertEqual(table.tableId, "12345678-9abc-def0-0fed-cba987654321")
        XCTAssertEqual(table.tableIdNode, "NodeId(1)")
        XCTAssertEqual(table.tableName, "Friday Commander")
        XCTAssertEqual(table.additionalInfoFull, "Bring a casual deck")
        XCTAssertEqual(table.createTimeNode, "NodeId(2)")
        XCTAssertEqual(table.games ?? [], ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"])
        XCTAssertEqual(table.minimumRating, "1600")
        XCTAssertEqual(table.quitRatio, "2%")

        let seat = try XCTUnwrap(table.occupiedSeats.first)
        XCTAssertEqual(seat.playerId, "11112222-3333-4444-5555-666677778888")
        XCTAssertEqual(seat.playerIdNode, "NodeId(4)")
        XCTAssertEqual(seat.playerName, "Alice")
        XCTAssertEqual(seat.history, "Won 3 of the last 5 matches")
        XCTAssertEqual(seat.generalRating, 1650)
    }

    func testDecodesTournamentCreationAsTypedLobbyTable() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {"kind": "object", "classes": []},
          "payload": null,
          "typedResult": {
            "table_id": "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001",
            "table_name": "Friday Draft",
            "is_tournament": true,
            "spectators_allowed": true
          }
        }
        """)
        let table = try XCTUnwrap(response.decodeTypedResult(XMageLobbyTable.self))
        XCTAssertEqual(table.tableId, "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001")
        XCTAssertEqual(table.tableName, "Friday Draft")
        XCTAssertEqual(table.isTournament, true)
        XCTAssertEqual(table.spectatorsAllowed, true)
    }

    func testDecodesFullLobbyTableAndSeatMetadata() throws {
        let payload = """
        [
          {
            "table_id": "12345678-9abc-def0-0fed-cba987654321",
            "table_id_node": "NodeId(4)",
            "table_name": "Friday Commander",
            "additional_info_full": "Bring a casual deck",
            "additional_info_short": "Casual",
            "create_time_node": "NodeId(5)",
            "games_node": "NodeId(6)",
            "games": ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"],
            "minimum_rating": "1600",
            "quit_ratio": "2%",
            "seats": [
              {
                "player_id": "11112222-3333-4444-5555-666677778888",
                "player_id_node": "NodeId(7)",
                "player_name": "Alice",
                "player_type": "HUMAN",
                "flag_name": "CA",
                "history": "Won 3 of the last 5 matches",
                "general_rating": 1650,
                "limited_rating": 1550,
                "constructed_rating": 1700
              }
            ]
          }
        ]
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let tables = try decoder.decode([XMageLobbyTable].self, from: Data(payload.utf8))

        let table = try XCTUnwrap(tables.first)
        XCTAssertEqual(table.tableId, "12345678-9abc-def0-0fed-cba987654321")
        XCTAssertEqual(table.tableIdNode, "NodeId(4)")
        XCTAssertEqual(table.additionalInfoFull, "Bring a casual deck")
        XCTAssertEqual(table.createTimeNode, "NodeId(5)")
        XCTAssertEqual(table.gamesNode, "NodeId(6)")
        XCTAssertEqual(table.games ?? [], ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"])
        XCTAssertEqual(table.minimumRating, "1600")
        XCTAssertEqual(table.quitRatio, "2%")

        let seat = try XCTUnwrap(table.occupiedSeats.first)
        XCTAssertEqual(seat.playerIdNode, "NodeId(7)")
        XCTAssertEqual(seat.history, "Won 3 of the last 5 matches")
        XCTAssertEqual(seat.generalRating, 1650)
    }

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
