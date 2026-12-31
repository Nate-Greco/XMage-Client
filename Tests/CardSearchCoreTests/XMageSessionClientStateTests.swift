import XCTest
@testable import CardSearchCore

final class XMageSessionClientStateTests: XCTestCase {
    func testGameSnapshotProjectsTurnPhaseAndPlayerSummaries() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 1,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "turn": 4,
              "phase": "PRECOMBAT_MAIN",
              "step": "UNTAP",
              "active_player_name": "Alice",
              "priority_player_name": "Bob",
              "player_views": [
                {"name": "Alice", "life": 20, "is_active": true, "hand_count": 6, "library_count": 48},
                {"name": "Bob", "life": 17, "has_priority": true, "hand_count": 4, "library_count": 50}
              ]
            }
            """
        ))

        XCTAssertEqual(state.phase, .game)
        XCTAssertEqual(state.gameSnapshot?.turn, 4)
        XCTAssertEqual(state.gameSnapshot?.phase, "PRECOMBAT_MAIN")
        XCTAssertEqual(state.gameSnapshot?.activePlayerName, "Alice")
        XCTAssertEqual(state.gameSnapshot?.playerViews?.compactMap { $0?.name }, ["Alice", "Bob"])
        XCTAssertEqual(state.gameSnapshot?.playerViews?.compactMap { $0?.life }, [20, 17])
        XCTAssertEqual(state.recentEvents.count, 1)
    }

    func testGameSnapshotDecodesBattlefieldZonesStackManaAndHiddenCardFlags() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 90,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "turn": 8,
              "phase": "COMBAT",
              "step": "DECLARE_ATTACKERS",
              "active_player_name": "Alice",
              "priority_player_name": "Bob",
              "stack": {
                "entries": [
                  {
                    "key_uuid": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
                    "card": {
                      "name": "Counterspell",
                      "display_full_name": "Counterspell",
                      "mana_cost_left": ["U", "U"],
                      "card_types": ["INSTANT"]
                    }
                  }
                ]
              },
              "player_views": [
                {
                  "name": "Alice",
                  "life": 32,
                  "hand_count": 5,
                  "library_count": 41,
                  "battlefield_permanents": {
                    "entries": [
                      {
                        "key_uuid": "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
                        "card": {
                          "name": "Hidden commander identity",
                          "face_down": true,
                          "hide_info": true,
                          "power": "7",
                          "toughness": "7",
                          "rules": ["Hidden rules text"],
                          "permanent": {"tapped": true},
                          "counters": [{"count": 2, "name": "+1/+1"}]
                        }
                      }
                    ]
                  },
                  "graveyard": {"entries": [{"key_uuid": "cccccccc-cccc-cccc-cccc-cccccccccccc", "card": {"name": "Grizzly Bears"}}]},
                  "exile": {"entries": []},
                  "command_list": {"entries": [{"key_uuid": "dddddddd-dddd-dddd-dddd-dddddddddddd", "card": {"name": "Commander"}}]},
                  "mana_pool": {"white": 1, "blue": 2, "black": 0, "red": 0, "green": 1, "colorless": 1}
                }
              ]
            }
            """
        ))

        let snapshot = try! XCTUnwrap(state.gameSnapshot)
        let player = try! XCTUnwrap(snapshot.playerViews?.first ?? nil)
        let permanentEntry = try! XCTUnwrap(player.battlefieldPermanents?.entries?.first ?? nil)
        let permanent = try! XCTUnwrap(permanentEntry.card)
        let stackEntry = try! XCTUnwrap(snapshot.stack?.entries?.first ?? nil)
        let stackCard = try! XCTUnwrap(stackEntry.card)

        XCTAssertEqual(snapshot.turn, 8)
        XCTAssertEqual(snapshot.phase, "COMBAT")
        XCTAssertEqual(stackCard.displayFullName, "Counterspell")
        XCTAssertEqual(stackCard.manaCostLeft?.compactMap { $0 }, ["U", "U"])
        XCTAssertEqual(permanent.faceDown, true)
        XCTAssertEqual(permanent.hideInfo, true)
        XCTAssertEqual(permanent.permanent?.tapped, true)
        XCTAssertEqual(permanent.counters?.compactMap { $0 }.first?.count, 2)
        XCTAssertEqual(player.graveyard?.entries?.count, 1)
        XCTAssertEqual(player.exile?.entries?.count, 0)
        XCTAssertEqual(player.commandList?.entries?.count, 1)
        XCTAssertEqual(player.manaPool?.blue, 2)
        XCTAssertEqual(player.manaPool?.green, 1)
    }

    func testRecentChatHistoryRetainsOnlyTheMostRecentHundredMessages() {
        var state = XMageSessionClientState()
        for id in 1...125 {
            state.consume(event(
                id: Int32(id),
                method: "CHATMESSAGE",
                kind: "message.chat",
                payload: """
                {
                  "type": "chat_message",
                  "username": "Player",
                  "message": "Message \(id)"
                }
                """
            ))
        }

        XCTAssertEqual(state.recentChats.count, 100)
        XCTAssertEqual(state.recentChats.first?.message, "Message 26")
        XCTAssertEqual(state.recentChats.last?.message, "Message 125")
        XCTAssertEqual(state.latestChat?.message, "Message 125")
    }

    func testBeginWatchingGameClearsPreviousGameAndChatState() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 89,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: #"{"type":"game_snapshot","turn":4}"#
        ))
        state.consume(event(
            id: 90,
            method: "CHATMESSAGE",
            kind: "message.chat",
            payload: #"{"type":"chat_message","username":"Alice","message":"Old game"}"#
        ))
        XCTAssertNotNil(state.gameSnapshot)
        XCTAssertEqual(state.recentChats.count, 1)

        state.beginWatchingGame()

        XCTAssertEqual(state.phase, .startingGame)
        XCTAssertNil(state.gameSnapshot)
        XCTAssertNil(state.draftSnapshot)
        XCTAssertNil(state.gameResult)
        XCTAssertNil(state.latestPrompt)
        XCTAssertNil(state.latestChat)
        XCTAssertTrue(state.recentChats.isEmpty)
        XCTAssertTrue(state.recentEvents.isEmpty)
    }

    func testDraftMessageProjectsBoosterProgressAndPlayers() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 2,
            method: "DRAFT_UPDATE",
            kind: "update.draft",
            payload: """
            {
              "type": "draft_message",
              "draft_view": {
                "booster_num": 2,
                "card_num": 5,
                "is_cube": false,
                "players": ["Alice", "Bob"],
                "set_codes": ["MKM"],
                "set_names": ["Murders at Karlov Manor"]
              },
              "draft_pick_view": {"picking": true, "timeout": 30}
            }
            """
        ))

        XCTAssertEqual(state.phase, .draft)
        XCTAssertEqual(state.draftSnapshot?.draftView?.boosterNum, 2)
        XCTAssertEqual(state.draftSnapshot?.draftView?.cardNum, 5)
        XCTAssertEqual(state.draftSnapshot?.draftView?.players?.compactMap { $0 }, ["Alice", "Bob"])
        XCTAssertEqual(state.draftSnapshot?.draftPickView?.picking, true)
        XCTAssertEqual(state.draftSnapshot?.draftPickView?.timeout, 30)
    }

    func testTableLifecycleMovesThroughLobbyDraftGameAndResults() {
        var state = XMageSessionClientState()

        state.consume(event(id: 1, method: "JOINED_TABLE", kind: "table.joined"))
        XCTAssertEqual(state.phase, .lobby)

        state.consume(event(id: 2, method: "START_DRAFT", kind: "table.start_draft"))
        XCTAssertEqual(state.phase, .draft)

        state.consume(event(id: 3, method: "START_GAME", kind: "table.start_game"))
        XCTAssertEqual(state.phase, .startingGame)

        state.consume(event(id: 4, method: "GAME_OVER", kind: "table.game_over"))
        XCTAssertEqual(state.phase, .gameOver)
        XCTAssertEqual(state.latestTableEvent?.methodName, "GAME_OVER")
    }

    func testStartGameBeforeGameInitTransitionsToTheSnapshot() {
        var state = XMageSessionClientState()
        state.consume(event(id: 1, method: "START_GAME", kind: "table.start_game"))
        XCTAssertEqual(state.phase, .startingGame)
        XCTAssertNil(state.gameSnapshot)

        state.consume(event(
            id: 2,
            method: "GAME_INIT",
            kind: "table.game_init",
            payload: #"{ "type": "game_snapshot", "turn": 1 }"#
        ))

        XCTAssertEqual(state.phase, .game)
        XCTAssertEqual(state.gameSnapshot?.turn, 1)
    }

    func testPreparingRestoredSessionClearsTransientEventsButKeepsGameState() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 3,
            method: "GAME_INIT",
            kind: "table.game_init",
            payload: #"{ "type": "game_snapshot", "turn": 7 }"#
        ))
        state.consume(event(
            id: 4,
            method: "CHATMESSAGE",
            kind: "message.chat",
            payload: #"{ "type": "chat_message", "message": "Still here" }"#
        ))
        state.consume(event(
            id: 5,
            method: "GAME_GET_AMOUNT",
            kind: "prompt.get_amount",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: #"{ "type": "game_message", "min": 0, "max": 3 }"#
        ))
        XCTAssertNotNil(state.latestPrompt)
        XCTAssertFalse(state.recentEvents.isEmpty)

        state.prepareForRestoredSession()

        XCTAssertEqual(state.phase, .game)
        XCTAssertEqual(state.gameSnapshot?.turn, 7)
        XCTAssertEqual(state.latestChat?.message, "Still here")
        XCTAssertNil(state.latestPrompt)
        XCTAssertNil(state.latestTableEvent)
        XCTAssertTrue(state.recentEvents.isEmpty)
    }

    func testRestoredGameInitBeforeStartGameKeepsTheSnapshot() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 1,
            method: "GAME_INIT",
            kind: "table.game_init",
            payload: """
            {
              "type": "game_snapshot",
              "turn": 7,
              "phase": "PRECOMBAT_MAIN",
              "player_views": [
                {"name": "Alice", "life": 20},
                {"name": "Bob", "life": 18}
              ]
            }
            """
        ))

        XCTAssertEqual(state.phase, .game)
        XCTAssertEqual(state.gameSnapshot?.turn, 7)
        XCTAssertEqual(state.gameSnapshot?.playerViews?.compactMap { $0?.name }, ["Alice", "Bob"])

        state.consume(event(id: 2, method: "START_GAME", kind: "table.start_game"))

        XCTAssertEqual(state.phase, .game)
        XCTAssertEqual(state.gameSnapshot?.turn, 7)
        XCTAssertEqual(state.gameSnapshot?.playerViews?.compactMap { $0?.name }, ["Alice", "Bob"])
    }

    func testChatMessageIsKeptAsTypedLatestChat() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 5,
            method: "CHATMESSAGE",
            kind: "message.chat",
            payload: """
            {
              "type": "chat_message",
              "username": "Alice",
              "message": "Good game",
              "turn_info": "Turn 4",
              "message_type": "INFO"
            }
            """
        ))

        XCTAssertEqual(state.latestChat?.username, "Alice")
        XCTAssertEqual(state.latestChat?.message, "Good game")
        XCTAssertEqual(state.latestChat?.turnInfo, "Turn 4")
    }

    func testPromptMessageCapturesTextBoundsAndButtons() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 6,
            method: "GAME_GET_AMOUNT",
            kind: "prompt.get_amount",
            payload: """
            {
              "type": "game_message",
              "message": "Choose how much mana to spend",
              "min": 0,
              "max": 7
            }
            """
        ))

        XCTAssertEqual(state.latestPrompt?.kind, "prompt.get_amount")
        XCTAssertEqual(state.latestPrompt?.message, "Choose how much mana to spend")
        XCTAssertEqual(state.latestPrompt?.minimum, 0)
        XCTAssertEqual(state.latestPrompt?.maximum, 7)
    }

    func testAmountPromptRetainsGameUUIDAndCallbackIdentityForIntegerResponse() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 61,
            method: "GAME_GET_AMOUNT",
            kind: "prompt.get_amount",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "message": "Choose an amount",
              "min": 2,
              "max": 9
            }
            """
        ))

        XCTAssertEqual(state.latestPrompt?.messageID, 61)
        XCTAssertEqual(state.latestPrompt?.gameID, "12345678-1234-5678-9abc-def012345678")
        XCTAssertEqual(state.latestPrompt?.minimum, 2)
        XCTAssertEqual(state.latestPrompt?.maximum, 9)
        XCTAssertTrue(state.latestPrompt?.supportsAmountResponse == true)
    }

    func testAskPromptSupportsBooleanResponseOnlyWithGameUUID() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 63,
            method: "GAME_ASK",
            kind: "prompt.ask",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: #"{ "type": "game_message", "message": "Keep this hand?" }"#
        ))

        XCTAssertEqual(state.latestPrompt?.messageID, 63)
        XCTAssertEqual(state.latestPrompt?.gameID, "12345678-1234-5678-9abc-def012345678")
        XCTAssertTrue(state.latestPrompt?.supportsBooleanResponse == true)
        XCTAssertFalse(state.latestPrompt?.supportsAmountResponse ?? true)
    }

    func testAskPromptWithoutGameUUIDCannotSendBooleanResponse() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 64,
            method: "GAME_ASK",
            kind: "prompt.ask",
            payload: #"{ "type": "game_message", "message": "Keep this hand?" }"#
        ))

        XCTAssertFalse(state.latestPrompt?.supportsBooleanResponse ?? true)
    }

    func testAmountPromptWithoutGameUUIDOrValidBoundsCannotSubmit() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 62,
            method: "GAME_GET_AMOUNT",
            kind: "prompt.get_amount",
            payload: """
            {
              "type": "game_message",
              "message": "Choose an amount",
              "min": 9,
              "max": 2
            }
            """
        ))

        XCTAssertNil(state.latestPrompt?.gameID)
        XCTAssertFalse(state.latestPrompt?.supportsAmountResponse ?? true)
    }

    func testDismissPromptOnlyClearsTheMatchingCallback() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 71,
            method: "GAME_GET_AMOUNT",
            kind: "prompt.get_amount",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: #"{"type":"game_message","min":0,"max":5}"#
        ))

        state.dismissPrompt(messageID: 70)
        XCTAssertEqual(state.latestPrompt?.messageID, 71)

        state.dismissPrompt(messageID: 71)
        XCTAssertNil(state.latestPrompt)
    }

    func testUserRequestPromptCapturesTitleMessageAndButtons() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 7,
            method: "USER_REQUEST_DIALOG",
            kind: "prompt.user_request",
            payload: """
            {
              "type": "user_request",
              "title": "Join table?",
              "message": "Alice invited you",
              "button1_text": "Join",
              "button2_text": "Decline",
              "button3_text": ""
            }
            """
        ))

        XCTAssertEqual(state.latestPrompt?.title, "Join table?")
        XCTAssertEqual(state.latestPrompt?.message, "Alice invited you")
        XCTAssertEqual(state.latestPrompt?.buttons, ["Join", "Decline"])
    }

    func testStartingDraftClearsStaleGameAndResultState() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 20,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: #"{"type":"game_snapshot","turn":3}"#
        ))
        XCTAssertNotNil(state.gameSnapshot)

        state.consume(event(id: 21, method: "START_DRAFT", kind: "table.start_draft"))

        XCTAssertEqual(state.phase, .draft)
        XCTAssertNil(state.gameSnapshot)
        XCTAssertNil(state.gameResult)
    }

    func testWatchingNewGameClearsStaleDraftAndGameState() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 30,
            method: "DRAFT_UPDATE",
            kind: "update.draft",
            payload: #"{"type":"draft_message","draft_view":{"booster_num":1,"card_num":2}}"#
        ))
        XCTAssertNotNil(state.draftSnapshot)

        state.consume(event(id: 31, method: "WATCHGAME", kind: "table.watch_game"))

        XCTAssertEqual(state.phase, .startingGame)
        XCTAssertNil(state.draftSnapshot)
        XCTAssertNil(state.gameSnapshot)
    }

    func testGameEndPayloadStoresResultClearsActiveSnapshotAndChangesPhase() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 7,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "turn": 9,
              "player_views": [{"name": "Alice", "life": 3}]
            }
            """
        ))
        XCTAssertNotNil(state.gameSnapshot)

        state.consume(event(
            id: 8,
            method: "END_GAME_INFO",
            kind: "table.end_game_info",
            payload: """
            {
              "type": "game_end",
              "won": true,
              "wins": 2,
              "wins_needed": 2,
              "additional_info": "Match complete"
            }
            """
        ))

        XCTAssertEqual(state.phase, .gameOver)
        XCTAssertEqual(state.gameResult?.won, true)
        XCTAssertEqual(state.gameResult?.wins, 2)
        XCTAssertEqual(state.gameResult?.winsNeeded, 2)
        XCTAssertEqual(state.gameResult?.additionalInfo, "Match complete")
        XCTAssertNil(state.gameSnapshot)
        XCTAssertNil(state.draftSnapshot)
    }

    func testUnknownEventsRemainVisibleInBoundedRecentHistory() {
        var state = XMageSessionClientState()
        for id in 1...125 {
            state.consume(event(
                id: Int32(id),
                method: "GAME_FUTURE_\(id)",
                kind: "unknown"
            ))
        }

        XCTAssertEqual(state.recentEvents.count, 100)
        XCTAssertEqual(state.recentEvents.first?.messageID, 26)
        XCTAssertEqual(state.recentEvents.last?.messageID, 125)
    }

    private func event(
        id: Int32,
        method: String,
        kind: String,
        objectID: String? = nil,
        payload: String = #"{"type":"none"}"#
    ) -> XMageApplicationEvent {
        XMageApplicationEvent(
            messageID: id,
            methodName: method,
            eventKind: kind,
            objectID: objectID,
            payloadJSON: payload
        )
    }
}
