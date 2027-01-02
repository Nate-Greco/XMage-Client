import XCTest
@testable import CardSearchCore

@MainActor
final class XMageSessionControllerIntegrationTests: XCTestCase {
    func testAsyncShutdownRunsBlockingCleanupAtUtilityQoS() async throws {
        let driver = FakeSessionDriver(steps: [])
        try await driver.shutdownAsync()
        XCTAssertEqual(driver.shutdownQualityOfService, .utility)
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testPlayerJoinsStartedGameOnceAfterStartGameCallback() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 1,
            methodName: "START_GAME",
            eventKind: "table.start_game",
            objectID: gameID,
            payloadJSON: #"{"type":"table_message"}"#,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [
            .callback(callback),
            .callback(callback),
            .empty
        ])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "player")
        try await controller.connect(options: options)

        let gameJoined = await waitUntil {
            driver.gameJoinCount == 1
        }
        XCTAssertTrue(gameJoined)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(driver.gameJoinCount, 1)
        XCTAssertEqual(driver.lastGameJoinID, gameID)
        XCTAssertEqual(driver.lastGameJoinPlayerSessionID, options.playerSessionID)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testSpectatorStartsGameWatchOnceAfterWatchGameCallback() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 1,
            methodName: "WATCH_GAME",
            eventKind: "table.watch_game",
            objectID: gameID,
            payloadJSON: #"{"type":"table_message"}"#,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [
            .callback(callback),
            .callback(callback),
            .empty
        ])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "spectator")
        try await controller.connect(options: options)

        let watchStarted = await waitUntil {
            driver.gameWatchCount == 1
        }
        XCTAssertTrue(watchStarted)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(driver.gameWatchCount, 1)
        XCTAssertEqual(driver.lastGameWatchID, gameID)
        XCTAssertEqual(driver.lastGameWatchPlayerSessionID, options.playerSessionID)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testOldPromptCannotRespondAfterReconnectReusesCallbackID() async throws {
        let callback = XMageNativeEvent(
            messageID: 73,
            methodName: "GAME_ASK",
            eventKind: "prompt.ask",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payloadJSON: #"{ "type": "game_message", "message": "Keep this hand?" }"#,
            rawWireBytes: Data([0x01])
        )
        let firstDriver = FakeSessionDriver(steps: [.callback(callback)])
        let secondDriver = FakeSessionDriver(steps: [.callback(callback)])
        let drivers = [firstDriver, secondDriver]
        let factory = FakeSessionFactory(drivers: drivers)
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })

        try await controller.connect(options: makeConnectionOptions(username: "first"))
        let firstPromptReady = await waitUntil {
            controller.clientState.latestPrompt != nil
        }
        XCTAssertTrue(firstPromptReady)
        let oldPrompt = try XCTUnwrap(controller.clientState.latestPrompt)

        try await controller.connect(options: makeConnectionOptions(username: "second"))
        let secondPromptReady = await waitUntil {
            controller.clientState.latestPrompt?.sessionGeneration == 2
        }
        XCTAssertTrue(secondPromptReady)
        let currentPrompt = try XCTUnwrap(controller.clientState.latestPrompt)

        XCTAssertEqual(oldPrompt.messageID, currentPrompt.messageID)
        XCTAssertEqual(oldPrompt.gameID, currentPrompt.gameID)
        XCTAssertNotEqual(oldPrompt.sessionGeneration, currentPrompt.sessionGeneration)

        do {
            try await controller.answerBooleanPrompt(oldPrompt, value: true)
            XCTFail("a prompt from the previous session must not be accepted")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        XCTAssertEqual(secondDriver.booleanResponseCount, 0)
        XCTAssertEqual(controller.clientState.latestPrompt, currentPrompt)
        XCTAssertEqual(firstDriver.shutdownCount, 1)

        await controller.disconnect()
        XCTAssertEqual(secondDriver.shutdownCount, 1)
    }

    func testUserRequestButtonsDispatchToPinnedMageServerMethods() async throws {
        let gameID = "12345678-90ab-cdef-1234-567890abcdef"
        let matchID = "23456789-0abc-def1-2345-67890abcdef1"
        let relatedUserID = "34567890-abcd-ef12-3456-7890abcdef12"
        let roomID = "4567890a-bcde-f123-4567-890abcdef123"
        let tableID = "567890ab-cdef-1234-5678-90abcdef1234"
        let tournamentID = "67890abc-def1-2345-6789-0abcdef12345"
        let cases: [(action: String, method: String, argumentTypes: [String], playerActionValue: String?)] = [
            ("ADD_PERMISSION_TO_SEE_HAND_CARDS", "sendPlayerAction", ["enum", "uuid", "string", "uuid"], "ADD_PERMISSION_TO_SEE_HAND_CARDS"),
            ("ADD_PERMISSION_TO_ROLLBACK_TURN", "sendPlayerAction", ["enum", "uuid", "string", "null"], "ADD_PERMISSION_TO_ROLLBACK_TURN"),
            ("DENY_PERMISSION_TO_ROLLBACK_TURN", "sendPlayerAction", ["enum", "uuid", "string", "null"], "DENY_PERMISSION_TO_ROLLBACK_TURN"),
            ("CLIENT_CONCEDE_GAME", "sendPlayerAction", ["enum", "uuid", "string", "null"], "CONCEDE"),
            ("CLIENT_CONCEDE_MATCH", "matchQuit", ["uuid", "string"], nil),
            ("CLIENT_STOP_WATCHING", "gameWatchStop", ["uuid", "string"], nil),
            ("CLIENT_QUIT_TOURNAMENT", "tournamentQuit", ["uuid", "string"], nil),
            ("CLIENT_QUIT_DRAFT_TOURNAMENT", "draftQuit", ["uuid", "string"], nil),
            ("CLIENT_REMOVE_TABLE", "tableRemove", ["string", "uuid", "uuid"], nil),
            ("CLIENT_REPLAY_ACTION", "replayStop", ["uuid", "string"], nil)
        ]

        for (index, testCase) in cases.enumerated() {
            let payload: [String: Any] = [
                "type": "user_request",
                "game_id": gameID,
                "match_id": matchID,
                "related_user_id": relatedUserID,
                "room_id": roomID,
                "table_id": tableID,
                "tournament_id": tournamentID,
                "button1_action": testCase.action,
                "button1_text": "Continue"
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let payloadJSON = try XCTUnwrap(String(data: data, encoding: .utf8))
            let callback = XMageNativeEvent(
                messageID: Int32(index + 1),
                methodName: "USER_REQUEST_DIALOG",
                eventKind: "prompt.user_request",
                objectID: gameID,
                payloadJSON: payloadJSON,
                rawWireBytes: Data([0x01])
            )
            let driver = FakeSessionDriver(steps: [.callback(callback), .empty])
            let controller = XMageSessionController(sessionFactory: { _ in driver })
            let options = makeConnectionOptions(username: "user-request-\(index)")
            try await controller.connect(options: options)

            let promptReady = await waitUntil {
                controller.clientState.latestPrompt?.messageID == Int32(index + 1)
            }
            XCTAssertTrue(promptReady, testCase.action)
            let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
            XCTAssertEqual(prompt.gameID, gameID)
            XCTAssertEqual(prompt.matchID, matchID)
            XCTAssertEqual(prompt.relatedUserID, relatedUserID)
            XCTAssertEqual(prompt.roomID, roomID)
            XCTAssertEqual(prompt.tableID, tableID)
            XCTAssertEqual(prompt.tournamentID, tournamentID)
            let shouldExit = try await controller.respondToUserRequestButton(prompt, buttonIndex: 1)
            XCTAssertFalse(shouldExit)

            XCTAssertEqual(driver.lastCatalogInvokeMethod, testCase.method, testCase.action)
            let arguments = try XCTUnwrap(driver.lastCatalogInvokeArguments)
            let encoded = try JSONEncoder().encode(arguments)
            let values = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
            XCTAssertEqual(values.map { $0["type"] as? String ?? "" }, testCase.argumentTypes, testCase.action)
            if testCase.method == "sendPlayerAction" {
                XCTAssertEqual(values[0]["class"] as? String, "mage.constants.PlayerAction")
                XCTAssertEqual(values[0]["value"] as? String, testCase.playerActionValue, testCase.action)
                XCTAssertEqual(values[1]["value"] as? String, gameID)
                XCTAssertEqual(values[2]["value"] as? String, options.playerSessionID)
                if testCase.action == "ADD_PERMISSION_TO_SEE_HAND_CARDS" {
                    XCTAssertEqual((values[3]["value"] as? String)?.lowercased(), relatedUserID.lowercased())
                }
            } else if testCase.method == "tableRemove" {
                XCTAssertEqual(values[0]["value"] as? String, options.playerSessionID)
                XCTAssertEqual(values[1]["value"] as? String, roomID)
                XCTAssertEqual(values[2]["value"] as? String, tableID)
            } else {
                XCTAssertEqual(values[0]["value"] as? String,
                               testCase.action == "CLIENT_QUIT_TOURNAMENT" || testCase.action == "CLIENT_QUIT_DRAFT_TOURNAMENT"
                                ? tournamentID
                                : gameID)
                XCTAssertEqual(values[1]["value"] as? String, options.playerSessionID)
            }

            await controller.disconnect()
            XCTAssertEqual(driver.shutdownCount, 1)
        }
    }

    func testUserRequestDisconnectAndExitKeepGamesUseSpecialShutdown() async throws {
        let actions: [(String, Bool)] = [
            ("CLIENT_DISCONNECT_KEEP_GAMES", false),
            ("CLIENT_EXIT_KEEP_GAMES", true)
        ]

        for (index, action) in actions.enumerated() {
            let gameID = "12345678-90ab-cdef-1234-567890abcdef"
            let payload: [String: Any] = [
                "type": "user_request",
                "game_id": gameID,
                "button1_action": action.0,
                "button1_text": "Continue"
            ]
            let data = try JSONSerialization.data(withJSONObject: payload)
            let payloadJSON = try XCTUnwrap(String(data: data, encoding: .utf8))
            let callback = XMageNativeEvent(
                messageID: Int32(90 + index),
                methodName: "USER_REQUEST_DIALOG",
                eventKind: "prompt.user_request",
                objectID: gameID,
                payloadJSON: payloadJSON,
                rawWireBytes: Data([0x01])
            )
            let driver = FakeSessionDriver(steps: [.callback(callback), .empty])
            let controller = XMageSessionController(sessionFactory: { _ in driver })
            try await controller.connect(options: makeConnectionOptions(username: "keep-games-\(index)"))

            let promptReady = await waitUntil {
                controller.clientState.latestPrompt?.messageID == Int32(90 + index)
            }
            XCTAssertTrue(promptReady, action.0)
            let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
            let shouldExit = try await controller.respondToUserRequestButton(prompt, buttonIndex: 1)

            XCTAssertEqual(shouldExit, action.1, action.0)
            XCTAssertEqual(driver.shutdownCount, 1)
            XCTAssertTrue(driver.shutdownKeepingGamesActive, action.0)
        }
    }

    func testOrdinaryDisconnectDoesNotUseKeepGamesShutdown() async throws {
        let driver = FakeSessionDriver(steps: [.empty])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        try await controller.connect(options: makeConnectionOptions(username: "ordinary-disconnect"))
        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
        XCTAssertFalse(driver.shutdownKeepingGamesActive)
    }

    func testTypedPlayerActionsUseSchemaPinnedEnumAndExactDataTypes() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let playerID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let driver = FakeSessionDriver(steps: [.empty])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "player-actions")
        try await controller.connect(options: options)

        func assertArguments(
            action: String,
            dataType: String,
            dataString: String? = nil,
            dataInteger: Int? = nil
        ) throws {
            XCTAssertEqual(driver.lastCatalogInvokeMethod, "sendPlayerAction")
            let arguments = try XCTUnwrap(driver.lastCatalogInvokeArguments)
            let encoded = try JSONEncoder().encode(arguments)
            let values = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
            XCTAssertEqual(values.count, 4)
            XCTAssertEqual(values[0]["type"] as? String, "enum")
            XCTAssertEqual(values[0]["class"] as? String, "mage.constants.PlayerAction")
            XCTAssertEqual(values[0]["value"] as? String, action)
            XCTAssertEqual(values[1]["type"] as? String, "uuid")
            XCTAssertEqual(values[1]["value"] as? String, gameID)
            XCTAssertEqual(values[2]["type"] as? String, "string")
            XCTAssertEqual(values[2]["value"] as? String, options.playerSessionID)
            XCTAssertEqual(values[3]["type"] as? String, dataType)
            if let dataString {
                XCTAssertEqual(values[3]["value"] as? String, dataString)
            }
            if let dataInteger {
                XCTAssertEqual(values[3]["value"] as? Int, dataInteger)
            }
        }

        try await controller.sendPlayerAction(
            .rollbackTurns(2),
            gameID: gameID,
            playerSessionID: options.playerSessionID
        )
        try assertArguments(action: "ROLLBACK_TURNS", dataType: "integer", dataInteger: 2)

        try await controller.sendPlayerAction(
            .requestHandVisibility(ofPlayerID: playerID),
            gameID: gameID,
            playerSessionID: options.playerSessionID
        )
        try assertArguments(
            action: "REQUEST_PERMISSION_TO_SEE_HAND_CARDS",
            dataType: "uuid",
            dataString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEFFFF0001"
        )

        try await controller.sendPlayerAction(
            .autoAnswerByAbility(abilityID: playerID, message: "May I draw?", yes: true),
            gameID: gameID,
            playerSessionID: options.playerSessionID
        )
        try assertArguments(
            action: "REQUEST_AUTO_ANSWER_ID_YES",
            dataType: "string",
            dataString: "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001#May I draw?"
        )

        try await controller.sendPlayerAction(
            .passPriority(.untilStackResolved),
            gameID: gameID,
            playerSessionID: options.playerSessionID
        )
        try assertArguments(action: "PASS_PRIORITY_UNTIL_STACK_RESOLVED", dataType: "null")

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testPlayerActionMappingsMatchStockPayloadContracts() throws {
        let playerID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEFFFF0001"
        let cases: [(XMagePlayerAction, String, String)] = [
            (.passPriority(.untilMyNextTurn), "PASS_PRIORITY_UNTIL_MY_NEXT_TURN", "null"),
            (.passPriority(.untilTurnEndStep), "PASS_PRIORITY_UNTIL_TURN_END_STEP", "null"),
            (.passPriority(.untilNextMainPhase), "PASS_PRIORITY_UNTIL_NEXT_MAIN_PHASE", "null"),
            (.passPriority(.untilNextTurn), "PASS_PRIORITY_UNTIL_NEXT_TURN", "null"),
            (.passPriority(.untilNextTurnSkipStack), "PASS_PRIORITY_UNTIL_NEXT_TURN_SKIP_STACK", "null"),
            (.passPriority(.untilStackResolved), "PASS_PRIORITY_UNTIL_STACK_RESOLVED", "null"),
            (.passPriority(.untilEndStepBeforeMyNextTurn), "PASS_PRIORITY_UNTIL_END_STEP_BEFORE_MY_NEXT_TURN", "null"),
            (.passPriority(.cancelAllActions), "PASS_PRIORITY_CANCEL_ALL_ACTIONS", "null"),
            (.undo, "UNDO", "null"),
            (.rollbackTurns(1), "ROLLBACK_TURNS", "integer"),
            (.approveRollback, "ADD_PERMISSION_TO_ROLLBACK_TURN", "null"),
            (.denyRollback, "DENY_PERMISSION_TO_ROLLBACK_TURN", "null"),
            (.concede, "CONCEDE", "null"),
            (.manaAutoPayment(enabled: true), "MANA_AUTO_PAYMENT_ON", "null"),
            (.manaAutoPayment(enabled: false), "MANA_AUTO_PAYMENT_OFF", "null"),
            (.restrictedManaAutoPayment(enabled: true), "MANA_AUTO_PAYMENT_RESTRICTED_ON", "null"),
            (.restrictedManaAutoPayment(enabled: false), "MANA_AUTO_PAYMENT_RESTRICTED_OFF", "null"),
            (.useFirstManaAbility(enabled: true), "USE_FIRST_MANA_ABILITY_ON", "null"),
            (.useFirstManaAbility(enabled: false), "USE_FIRST_MANA_ABILITY_OFF", "null"),
            (.holdPriority(enabled: true), "HOLD_PRIORITY", "null"),
            (.holdPriority(enabled: false), "UNHOLD_PRIORITY", "null"),
            (.permissionRequestsAllowed(enabled: true), "PERMISSION_REQUESTS_ALLOWED_ON", "null"),
            (.permissionRequestsAllowed(enabled: false), "PERMISSION_REQUESTS_ALLOWED_OFF", "null"),
            (.grantHandVisibility(toPlayerID: playerID), "ADD_PERMISSION_TO_SEE_HAND_CARDS", "uuid"),
            (.revokeHandVisibility, "REVOKE_PERMISSIONS_TO_SEE_HAND_CARDS", "null"),
            (.requestHandVisibility(ofPlayerID: playerID), "REQUEST_PERMISSION_TO_SEE_HAND_CARDS", "uuid"),
            (.viewLimitedDeck(ofPlayerID: playerID), "VIEW_LIMITED_DECK", "uuid"),
            (.viewSideboard(ofPlayerID: playerID), "VIEW_SIDEBOARD", "uuid"),
            (.resetAutoSelectReplacementEffects, "RESET_AUTO_SELECT_REPLACEMENT_EFFECTS", "null"),
            (.resetTriggerOrder, "TRIGGER_AUTO_ORDER_RESET_ALL", "null"),
            (.triggerOrderByAbility(abilityID: playerID, first: true), "TRIGGER_AUTO_ORDER_ABILITY_FIRST", "uuid"),
            (.triggerOrderByAbility(abilityID: playerID, first: false), "TRIGGER_AUTO_ORDER_ABILITY_LAST", "uuid"),
            (.triggerOrderByName(name: "Grizzly Bears", first: true), "TRIGGER_AUTO_ORDER_NAME_FIRST", "string"),
            (.triggerOrderByName(name: "Grizzly Bears", first: false), "TRIGGER_AUTO_ORDER_NAME_LAST", "string"),
            (.resetAutoAnswers, "REQUEST_AUTO_ANSWER_RESET_ALL", "null"),
            (.autoAnswerByAbility(abilityID: playerID, message: "May I draw?", yes: true), "REQUEST_AUTO_ANSWER_ID_YES", "string"),
            (.autoAnswerByAbility(abilityID: playerID, message: "May I draw?", yes: false), "REQUEST_AUTO_ANSWER_ID_NO", "string"),
            (.autoAnswerByText(message: "May I draw?", yes: true), "REQUEST_AUTO_ANSWER_TEXT_YES", "string"),
            (.autoAnswerByText(message: "May I draw?", yes: false), "REQUEST_AUTO_ANSWER_TEXT_NO", "string"),
            (.requestRollbackPermission, "REQUEST_PERMISSION_TO_ROLLBACK_TURN", "null"),
            (.toggleRecordMacro, "TOGGLE_RECORD_MACRO", "null")
        ]

        for (action, expectedName, expectedDataType) in cases {
            let (name, data) = try action.rpcFields()
            XCTAssertEqual(name, expectedName)
            let encoded = try JSONEncoder().encode(data)
            let value = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertEqual(value["type"] as? String, expectedDataType, expectedName)
        }
    }

    func testTypedPlayerActionsRejectInvalidValuesBeforeRPC() async throws {
        let driver = FakeSessionDriver(steps: [.empty])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "invalid-player-action")
        try await controller.connect(options: options)

        do {
            try await controller.sendPlayerAction(
                .rollbackTurns(-1),
                gameID: "12345678-1234-5678-9abc-def012345678",
                playerSessionID: options.playerSessionID
            )
            XCTFail("negative rollback turns must be rejected")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        do {
            try await controller.sendPlayerAction(
                .viewLimitedDeck(ofPlayerID: "not-a-uuid"),
                gameID: "12345678-1234-5678-9abc-def012345678",
                playerSessionID: options.playerSessionID
            )
            XCTFail("player IDs must be valid UUIDs")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        do {
            try await controller.sendPlayerAction(
                .undo,
                gameID: "not-a-game-uuid",
                playerSessionID: options.playerSessionID
            )
            XCTFail("game ID must be a valid UUID")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        do {
            try await controller.sendPlayerAction(
                .undo,
                gameID: "12345678-1234-5678-9abc-def012345678",
                playerSessionID: "  "
            )
            XCTFail("player session ID must not be empty")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        do {
            try await controller.sendPlayerAction(
                .triggerOrderByName(name: "Card {this}", first: true),
                gameID: "12345678-1234-5678-9abc-def012345678",
                playerSessionID: options.playerSessionID
            )
            XCTFail("trigger names must not contain the stock placeholder")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        XCTAssertNil(driver.lastCatalogInvokeMethod)
        await controller.disconnect()
    }

    func testPileChoicePromptSelectsPileOneWithBooleanTrue() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 79,
            methodName: "GAME_CHOOSE_PILE",
            eventKind: "prompt.choose_pile",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "message": "Choose a pile",
              "cards_view1": {"entries": []},
              "cards_view2": {"entries": []}
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "pile-one-test")
        try await controller.connect(options: options)

        let promptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsPileResponse == true
        }
        XCTAssertTrue(promptReady)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        try await controller.choosePilePrompt(prompt, pile1: true)

        XCTAssertEqual(driver.booleanResponseCount, 1)
        XCTAssertEqual(driver.lastBooleanResponseGameID, gameID)
        XCTAssertEqual(driver.lastBooleanResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastBooleanResponseValue, true)
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testPileChoicePromptSelectsPileTwoWithBooleanFalse() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 80,
            methodName: "GAME_CHOOSE_PILE",
            eventKind: "prompt.choose_pile",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "message": "Choose a pile",
              "cards_view1": {"entries": []},
              "cards_view2": {"entries": []}
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "pile-two-test")
        try await controller.connect(options: options)

        let promptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsPileResponse == true
        }
        XCTAssertTrue(promptReady)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        try await controller.choosePilePrompt(prompt, pile1: false)

        XCTAssertEqual(driver.booleanResponseCount, 1)
        XCTAssertEqual(driver.lastBooleanResponseGameID, gameID)
        XCTAssertEqual(driver.lastBooleanResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastBooleanResponseValue, false)
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testGameSelectSubmitsOnlyAdvertisedAttackerUUIDs() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let attackerID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let callback = XMageNativeEvent(
            messageID: 85,
            methodName: "GAME_SELECT",
            eventKind: "prompt.select",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "game_view_typed": {
                "player_views": [
                  {
                    "battlefield_permanents": [
                      {"key_uuid": "\(attackerID)", "card": {"display_name": "Grizzly Bears"}}
                    ]
                  }
                ]
              },
              "options_entries": [
                {"key_text": "possibleAttackers", "value_uuids": ["\(attackerID)"]}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "select-attacker")
        try await controller.connect(options: options)

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsSelectionResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)

        do {
            try await controller.chooseSelectionPrompt(
                prompt,
                optionID: "bbbbbbbb-cccc-dddd-eeee-ffff00000002"
            )
            XCTFail("An unadvertised permanent must not be submitted")
        } catch {
            XCTAssertEqual(driver.uuidResponseCount, 0)
        }

        try await controller.chooseSelectionPrompt(prompt, optionID: attackerID)
        XCTAssertEqual(driver.uuidResponseCount, 1)
        XCTAssertEqual(driver.lastUUIDResponseGameID, gameID)
        XCTAssertEqual(driver.lastUUIDResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastUUIDResponseValue, attackerID)
        XCTAssertNil(controller.clientState.latestPrompt)
        await controller.disconnect()
    }

    func testGameSelectFinishesWithStockBooleanTrueResponse() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 86,
            methodName: "GAME_SELECT",
            eventKind: "prompt.select",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "options_entries": [
                {"key_text": "possibleBlockers", "value_uuids": []}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        try await controller.connect(options: makeConnectionOptions(username: "select-finish"))

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsSelectionResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        XCTAssertTrue(prompt.selectionOptionsComplete)
        try await controller.finishSelectionPrompt(prompt)

        XCTAssertEqual(driver.booleanResponseCount, 1)
        XCTAssertEqual(driver.lastBooleanResponseGameID, gameID)
        XCTAssertEqual(driver.lastBooleanResponseValue, true)
        XCTAssertNil(controller.clientState.latestPrompt)
        await controller.disconnect()
    }

    func testGameSelectInvokesAllAttackOnlyWhenAdvertised() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 87,
            methodName: "GAME_SELECT",
            eventKind: "prompt.select",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "options_entries": [
                {"key_text": "possibleAttackers", "value_uuids": []},
                {"key_text": "specialButton", "value_string": "All attack"}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        try await controller.connect(options: makeConnectionOptions(username: "select-special"))

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsSelectionResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        try await controller.useSpecialSelectionPrompt(prompt)

        XCTAssertEqual(driver.stringResponseCount, 1)
        XCTAssertEqual(driver.lastStringResponseGameID, gameID)
        XCTAssertEqual(driver.lastStringResponseValue, "special")
        XCTAssertNil(controller.clientState.latestPrompt)
        await controller.disconnect()
    }

    func testTargetPromptSubmitsOnlyAdvertisedUUIDs() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let targetID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let callback = XMageNativeEvent(
            messageID: 73,
            methodName: "GAME_TARGET",
            eventKind: "prompt.target",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "message": "Choose a target",
              "flag": true,
              "cards_view1_typed": {
                "entries": [
                  {"key_uuid": "\(targetID)", "card": {"display_name": "Forest"}}
                ]
              },
              "options_entries": [
                {"key_text": "possibleTargets", "value_uuids": ["\(targetID)"]}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "target-select")
        try await controller.connect(options: options)

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsTargetResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)

        do {
            try await controller.chooseTargetPrompt(
                prompt,
                targetID: "bbbbbbbb-cccc-dddd-eeee-ffff00000002"
            )
            XCTFail("An unadvertised target must not be submitted")
        } catch {
            XCTAssertEqual(driver.uuidResponseCount, 0)
        }

        try await controller.chooseTargetPrompt(prompt, targetID: targetID)
        XCTAssertEqual(driver.uuidResponseCount, 1)
        XCTAssertEqual(driver.lastUUIDResponseGameID, gameID)
        XCTAssertEqual(driver.lastUUIDResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastUUIDResponseValue, targetID)
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testOptionalTargetPromptFinishesWithStockBooleanFalseResponse() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 74,
            methodName: "GAME_TARGET",
            eventKind: "prompt.target",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "message": "Finish target selection",
              "flag": false,
              "options_entries": [
                {"key_text": "UI.right.btn.text", "value_string": "Cancel"}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        try await controller.connect(options: makeConnectionOptions(username: "target-finish"))

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsTargetResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        XCTAssertTrue(prompt.targetCanFinishSelection)
        try await controller.finishTargetSelectionPrompt(prompt)

        XCTAssertEqual(driver.booleanResponseCount, 1)
        XCTAssertEqual(driver.lastBooleanResponseGameID, gameID)
        XCTAssertEqual(driver.lastBooleanResponseValue, false)
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
    }

    func testChoicePromptSubmitsSelectedValueAndSpecialPrefix() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 74,
            methodName: "GAME_CHOOSE_CHOICE",
            eventKind: "prompt.choose_choice",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "choice": {
                "class_name": "mage.choices.ChoiceImpl",
                "required": true,
                "choices": ["Draw a card", "Discard a card"],
                "key_choices": [],
                "special_enabled": true,
                "special_can_be_empty": false
              }
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "choice-simple")
        try await controller.connect(options: options)

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsChoiceResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        let option = try XCTUnwrap(prompt.choice?.options.first)
        try await controller.chooseChoicePrompt(prompt, optionID: option.id, special: true)

        XCTAssertEqual(driver.stringResponseCount, 1)
        XCTAssertEqual(driver.lastStringResponseGameID, gameID)
        XCTAssertEqual(driver.lastStringResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastStringResponseValue, "#Draw a card")
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testChoicePromptSubmitsKeyNotLabelForKeyedChoices() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 75,
            methodName: "GAME_CHOOSE_CHOICE",
            eventKind: "prompt.choose_choice",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "choice": {
                "class_name": "mage.choices.ChoiceImpl",
                "required": true,
                "choices": [],
                "key_choices": [
                  {"key_text": "left", "value_string": "Left option"},
                  {"key_text": "right", "value_string": "Right option"}
                ],
                "special_enabled": false
              }
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "choice-keyed")
        try await controller.connect(options: options)

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsChoiceResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        let option = try XCTUnwrap(prompt.choice?.options.first(where: { $0.label == "Left option" }))
        try await controller.chooseChoicePrompt(prompt, optionID: option.id, special: false)

        XCTAssertEqual(driver.lastStringResponseValue, "left")
        XCTAssertEqual(driver.stringResponseCount, 1)
        await controller.disconnect()
    }

    func testOptionalChoiceCancellationSendsJavaNullNotEmptyString() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 76,
            methodName: "GAME_CHOOSE_CHOICE",
            eventKind: "prompt.choose_choice",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "choice": {
                "class_name": "mage.choices.ChoiceImpl",
                "required": false,
                "choices": ["Accept"],
                "key_choices": [],
                "special_enabled": false
              }
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "choice-null")
        try await controller.connect(options: options)

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsChoiceResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        try await controller.cancelChoicePrompt(prompt)

        XCTAssertEqual(driver.lastCatalogInvokeMethod, "sendPlayerString")
        XCTAssertEqual(driver.stringResponseCount, 0)
        guard let arguments = driver.lastCatalogInvokeArguments else {
            return XCTFail("expected a catalog sendPlayerString invocation")
        }
        XCTAssertEqual(arguments.count, 3)
        guard case .uuid(let sentGameID) = arguments[0],
              case .string(let sentPlayerSessionID) = arguments[1],
              case .null = arguments[2] else {
            return XCTFail("expected game UUID, player-session string and Java null")
        }
        XCTAssertEqual(sentGameID, gameID)
        XCTAssertEqual(sentPlayerSessionID, options.playerSessionID)
        await controller.disconnect()
    }

    func testSpecialEmptyChoiceSendsJavaNullOnlyWhenAllowed() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 77,
            methodName: "GAME_CHOOSE_CHOICE",
            eventKind: "prompt.choose_choice",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "choice": {
                "class_name": "mage.choices.ChoiceImpl",
                "required": true,
                "choices": [],
                "key_choices": [],
                "special_enabled": true,
                "special_can_be_empty": true
              }
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "choice-special-empty")
        try await controller.connect(options: options)

        let ready = await waitUntil {
            controller.clientState.latestPrompt?.supportsChoiceResponse == true
        }
        XCTAssertTrue(ready)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        try await controller.submitEmptySpecialChoicePrompt(prompt)

        XCTAssertEqual(driver.lastCatalogInvokeMethod, "sendPlayerString")
        XCTAssertEqual(driver.stringResponseCount, 0)
        guard let arguments = driver.lastCatalogInvokeArguments else {
            return XCTFail("expected Java null for empty special selection")
        }
        XCTAssertEqual(arguments.count, 3)
        if case .null = arguments[2] {
        } else {
            XCTFail("expected a Java null third argument")
        }
        await controller.disconnect()
    }

    func testAbilityPickerPromptOnlySubmitsAnAdvertisedUUIDChoice() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let firstChoiceID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let secondChoiceID = "bbbbbbbb-cccc-dddd-eeee-ffff00000002"
        let callback = XMageNativeEvent(
            messageID: 81,
            methodName: "GAME_CHOOSE_ABILITY",
            eventKind: "prompt.choose_ability",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "ability_picker",
              "message": "Choose a mode",
              "choices": [
                {"id": "\(firstChoiceID)", "label": "Draw a card"},
                {"id": "\(secondChoiceID)", "label": "Create a token"}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "ability-picker-test")
        try await controller.connect(options: options)

        let promptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsAbilityResponse == true
        }
        XCTAssertTrue(promptReady)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)

        do {
            try await controller.chooseAbilityPrompt(
                prompt,
                choiceID: "cccccccc-dddd-eeee-ffff-000000000003"
            )
            XCTFail("an unadvertised UUID must not be submitted")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }
        XCTAssertEqual(driver.uuidResponseCount, 0)

        try await controller.chooseAbilityPrompt(prompt, choiceID: secondChoiceID)
        XCTAssertEqual(driver.uuidResponseCount, 1)
        XCTAssertEqual(driver.lastUUIDResponseGameID, gameID)
        XCTAssertEqual(driver.lastUUIDResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastUUIDResponseValue, secondChoiceID)
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testAbilityPickerCancellationUsesBooleanFalseResponse() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 83,
            methodName: "GAME_CHOOSE_ABILITY",
            eventKind: "prompt.choose_ability",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "ability_picker",
              "message": "Choose a mode",
              "choices": [
                {"id": "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001", "label": "Draw a card"}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "ability-picker-cancel")
        try await controller.connect(options: options)

        let promptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsAbilityResponse == true
        }
        XCTAssertTrue(promptReady)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)

        try await controller.cancelAbilityPrompt(prompt)

        XCTAssertEqual(driver.booleanResponseCount, 1)
        XCTAssertEqual(driver.lastBooleanResponseGameID, gameID)
        XCTAssertEqual(driver.lastBooleanResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastBooleanResponseValue, false)
        XCTAssertEqual(driver.uuidResponseCount, 0)
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testMultiAmountPromptValidatesEntriesAndTotalBeforeSendingStringResponse() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 84,
            methodName: "GAME_GET_MULTI_AMOUNT",
            eventKind: "prompt.get_multi_amount",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "min": 5,
              "max": 8,
              "multi_amount_messages": [
                {"default_value": 2, "min": 0, "max": 5, "message": "Red mana"},
                {"default_value": 3, "min": 0, "max": 5, "message": "Green mana"}
              ],
              "options_entries": [
                {"key_text": "header", "value_string": "Distribute mana"},
                {"key_text": "canCancel", "value_boolean": false}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "multi-amount-test")
        try await controller.connect(options: options)

        let promptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsMultiAmountResponse == true
        }
        XCTAssertTrue(promptReady)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        XCTAssertEqual(prompt.header, "Distribute mana")
        XCTAssertEqual(prompt.canCancel, false)

        do {
            try await controller.cancelMultiAmountPrompt(prompt)
            XCTFail("cancellation must be rejected when canCancel is false")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }
        XCTAssertEqual(driver.booleanResponseCount, 0)

        do {
            try await controller.submitMultiAmountPrompt(prompt, values: [6, 0])
            XCTFail("an entry above its server-supplied maximum must not be submitted")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }
        do {
            try await controller.submitMultiAmountPrompt(prompt, values: [2, 2])
            XCTFail("a total below the server-supplied minimum must not be submitted")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }
        XCTAssertEqual(driver.stringResponseCount, 0)

        try await controller.submitMultiAmountPrompt(prompt, values: [2, 3])
        XCTAssertEqual(driver.stringResponseCount, 1)
        XCTAssertEqual(driver.lastStringResponseGameID, gameID)
        XCTAssertEqual(driver.lastStringResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastStringResponseValue, "2 3")
        XCTAssertEqual(driver.booleanResponseCount, 0)
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testMultiAmountCancellationRequiresServerCanCancelOption() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 85,
            methodName: "GAME_GET_MULTI_AMOUNT",
            eventKind: "prompt.get_multi_amount",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "min": 0,
              "max": 5,
              "multi_amount_messages": [
                {"default_value": 1, "min": 0, "max": 5, "message": "Choose amount"}
              ],
              "options_entries": [
                {"key_text": "canCancel", "value_boolean": true}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let driver = FakeSessionDriver(steps: [.callback(callback)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let options = makeConnectionOptions(username: "multi-amount-cancel")
        try await controller.connect(options: options)

        let promptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsMultiAmountResponse == true
        }
        XCTAssertTrue(promptReady)
        let prompt = try XCTUnwrap(controller.clientState.latestPrompt)
        XCTAssertEqual(prompt.canCancel, true)

        try await controller.cancelMultiAmountPrompt(prompt)
        XCTAssertEqual(driver.booleanResponseCount, 1)
        XCTAssertEqual(driver.lastBooleanResponseGameID, gameID)
        XCTAssertEqual(driver.lastBooleanResponsePlayerSessionID, options.playerSessionID)
        XCTAssertEqual(driver.lastBooleanResponseValue, false)
        XCTAssertEqual(driver.stringResponseCount, 0)
        XCTAssertNil(controller.clientState.latestPrompt)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testMultiAmountPromptFromPreviousSessionCannotSubmit() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 86,
            methodName: "GAME_GET_MULTI_AMOUNT",
            eventKind: "prompt.get_multi_amount",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "min": 0,
              "max": 5,
              "multi_amount_messages": [
                {"default_value": 1, "min": 0, "max": 5, "message": "Choose amount"}
              ]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let firstDriver = FakeSessionDriver(steps: [.callback(callback)])
        let secondDriver = FakeSessionDriver(steps: [.callback(callback)])
        let factory = FakeSessionFactory(drivers: [firstDriver, secondDriver])
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })

        try await controller.connect(options: makeConnectionOptions(username: "multi-amount-first"))
        let firstPromptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsMultiAmountResponse == true
        }
        XCTAssertTrue(firstPromptReady)
        let oldPrompt = try XCTUnwrap(controller.clientState.latestPrompt)

        try await controller.connect(options: makeConnectionOptions(username: "multi-amount-second"))
        let replacementPromptReady = await waitUntil {
            controller.clientState.latestPrompt?.sessionGeneration == 2
        }
        XCTAssertTrue(replacementPromptReady)

        do {
            try await controller.submitMultiAmountPrompt(oldPrompt, values: [1])
            XCTFail("a previous-session prompt must not submit a string response")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        XCTAssertEqual(firstDriver.stringResponseCount, 0)
        XCTAssertEqual(secondDriver.stringResponseCount, 0)
        XCTAssertEqual(firstDriver.shutdownCount, 1)

        await controller.disconnect()
        XCTAssertEqual(secondDriver.shutdownCount, 1)
    }

    func testPileChoicePromptFromPreviousSessionCannotSubmit() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let callback = XMageNativeEvent(
            messageID: 78,
            methodName: "GAME_CHOOSE_PILE",
            eventKind: "prompt.choose_pile",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "game_message",
              "message": "Choose a pile",
              "cards_view1": {"entries": []},
              "cards_view2": {"entries": []}
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let firstDriver = FakeSessionDriver(steps: [.callback(callback)])
        let secondDriver = FakeSessionDriver(steps: [.callback(callback)])
        let factory = FakeSessionFactory(drivers: [firstDriver, secondDriver])
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })

        try await controller.connect(options: makeConnectionOptions(username: "pile-first"))
        let firstPromptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsPileResponse == true
        }
        XCTAssertTrue(firstPromptReady)
        let oldPrompt = try XCTUnwrap(controller.clientState.latestPrompt)

        try await controller.connect(options: makeConnectionOptions(username: "pile-second"))
        let replacementPromptReady = await waitUntil {
            controller.clientState.latestPrompt?.sessionGeneration == 2
        }
        XCTAssertTrue(replacementPromptReady)
        let replacementPrompt = try XCTUnwrap(controller.clientState.latestPrompt)

        do {
            try await controller.choosePilePrompt(oldPrompt, pile1: true)
            XCTFail("a previous-session pile prompt must not submit a Boolean response")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        XCTAssertEqual(firstDriver.booleanResponseCount, 0)
        XCTAssertEqual(secondDriver.booleanResponseCount, 0)
        XCTAssertEqual(controller.clientState.latestPrompt, replacementPrompt)
        XCTAssertEqual(firstDriver.shutdownCount, 1)

        await controller.disconnect()
        XCTAssertEqual(secondDriver.shutdownCount, 1)
    }

    func testAbilityPickerPromptFromPreviousSessionCannotSubmit() async throws {
        let gameID = "12345678-1234-5678-9abc-def012345678"
        let choiceID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let callback = XMageNativeEvent(
            messageID: 82,
            methodName: "GAME_CHOOSE_ABILITY",
            eventKind: "prompt.choose_ability",
            objectID: gameID,
            payloadJSON: """
            {
              "type": "ability_picker",
              "message": "Choose a mode",
              "choices": [{"id": "\(choiceID)", "label": "Draw a card"}]
            }
            """,
            rawWireBytes: Data([0x01])
        )
        let firstDriver = FakeSessionDriver(steps: [.callback(callback)])
        let secondDriver = FakeSessionDriver(steps: [.callback(callback)])
        let factory = FakeSessionFactory(drivers: [firstDriver, secondDriver])
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })

        try await controller.connect(options: makeConnectionOptions(username: "first"))
        let firstPromptReady = await waitUntil {
            controller.clientState.latestPrompt?.supportsAbilityResponse == true
        }
        XCTAssertTrue(firstPromptReady)
        let oldPrompt = try XCTUnwrap(controller.clientState.latestPrompt)

        try await controller.connect(options: makeConnectionOptions(username: "second"))
        let replacementPromptReady = await waitUntil {
            controller.clientState.latestPrompt?.sessionGeneration == 2
        }
        XCTAssertTrue(replacementPromptReady)
        let replacementPrompt = try XCTUnwrap(controller.clientState.latestPrompt)
        XCTAssertNotEqual(oldPrompt.sessionGeneration, replacementPrompt.sessionGeneration)

        do {
            try await controller.chooseAbilityPrompt(oldPrompt, choiceID: choiceID)
            XCTFail("a previous-session prompt must not submit a UUID")
        } catch {
            XCTAssertTrue(error is XMageNativeSessionError)
        }

        XCTAssertEqual(firstDriver.uuidResponseCount, 0)
        XCTAssertEqual(secondDriver.uuidResponseCount, 0)
        XCTAssertEqual(controller.clientState.latestPrompt, replacementPrompt)
        XCTAssertEqual(firstDriver.shutdownCount, 1)

        await controller.disconnect()
        XCTAssertEqual(secondDriver.shutdownCount, 1)
    }

    func testCallbackIsPublishedAndReducedIntoClientState() async throws {
        let event = makeChatEvent()
        let driver = FakeSessionDriver(steps: [.callback(event)])
        let controller = XMageSessionController(sessionFactory: { _ in driver })

        try await controller.connect(options: makeConnectionOptions())

        let callbackWasPublished = await waitUntil {
            controller.latestEvent?.messageID == event.messageID
        }
        XCTAssertTrue(callbackWasPublished)
        XCTAssertEqual(controller.events.map(\.messageID), [event.messageID])
        XCTAssertEqual(controller.clientState.latestChat?.username, "Alice")
        XCTAssertEqual(controller.clientState.latestChat?.message, "hello from integration test")
        XCTAssertEqual(controller.latestEvent?.rawWireBytes, Data([0xAC, 0xED, 0x00, 0x05]))
        XCTAssertTrue(controller.isConnected)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
        XCTAssertFalse(controller.isConnected)
    }

    func testDisconnectDuringNativeStartupShutsDownLateSession() async throws {
        let gate = BlockingSessionFactoryGate()
        let driver = FakeSessionDriver(steps: [])
        let controller = XMageSessionController(sessionFactory: { _ in
            gate.waitUntilReleased()
            return driver
        })
        let connectTask = Task { @MainActor in
            try await controller.connectWithRetry(
                policy: XMageReconnectPolicy(maxAttempts: 1),
                optionsProvider: { self.makeConnectionOptions() },
                shouldRetry: XMageNativeSessionError.isRetryableStartupError
            )
        }

        let nativeStartupEntered = await waitUntil {
            gate.didEnter
        }
        XCTAssertTrue(nativeStartupEntered)
        XCTAssertTrue(controller.isConnecting)

        await controller.disconnect()
        XCTAssertFalse(controller.isConnected)
        XCTAssertFalse(controller.isConnecting)

        gate.release()

        do {
            try await connectTask.value
            XCTFail("a native session returned after disconnect must not be published")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(driver.shutdownCount, 1)
        XCTAssertFalse(controller.isConnected)
        XCTAssertFalse(controller.isConnecting)
    }

    func testDisconnectDuringLobbyOptionsLoadClosesLateSession() async throws {
        let gate = BlockingSessionFactoryGate()
        let driver = FakeSessionDriver(steps: [], lobbyOptionsGate: gate)
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let connectTask = Task { @MainActor in
            try await controller.connectWithRetry(
                policy: XMageReconnectPolicy(maxAttempts: 1),
                optionsProvider: { self.makeConnectionOptions() },
                shouldRetry: XMageNativeSessionError.isRetryableStartupError
            )
        }

        let lobbyOptionsLoadEntered = await waitUntil {
            gate.didEnter
        }
        XCTAssertTrue(lobbyOptionsLoadEntered)
        XCTAssertTrue(controller.isConnecting)

        await controller.disconnect()
        XCTAssertFalse(controller.isConnected)
        XCTAssertFalse(controller.isConnecting)

        gate.release()

        do {
            try await connectTask.value
            XCTFail("a session whose lobby options finish after disconnect must not be published")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(driver.shutdownCount, 1)
        XCTAssertFalse(controller.isConnected)
        XCTAssertFalse(controller.isConnecting)
    }

    func testDisconnectCancelsAndDrainsInFlightCreateTable() async throws {
        let driver = FakeSessionDriver(steps: [])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        try await controller.connect(options: makeConnectionOptions())

        let createTask = Task { @MainActor in
            try await controller.createTable(
                tableName: "cancelled create",
                gameType: "Two Player Duel",
                deckType: "Constructed - Freeform",
                password: nil
            )
        }

        let createStarted = await waitUntil {
            driver.createTableStarted
        }
        XCTAssertTrue(createStarted)

        await controller.disconnect()

        let createWasCancelled = await waitUntil {
            driver.createTableCancelled
        }
        XCTAssertTrue(createWasCancelled)
        do {
            _ = try await createTask.value
            XCTFail("disconnect should cancel an in-flight create operation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(driver.shutdownCount, 1)
        XCTAssertFalse(driver.shutdownBeforeCreateTableFinished)
        XCTAssertFalse(controller.isConnected)
    }

    func testPollFailureIsSurfacedAndClosesNativeSessionWithoutReconnect() async throws {
        let driver = FakeSessionDriver(steps: [.failure("first callback poll failure")])
        let factory = FakeSessionFactory(driver: driver, retryableFailures: 0)
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })

        try await controller.connectWithRetry(
            policy: XMageReconnectPolicy(
                maxAttempts: 3,
                initialDelayMilliseconds: 1,
                maximumDelayMilliseconds: 1
            ),
            optionsProvider: { self.makeConnectionOptions() },
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        let pollFailureAndCleanupWerePublished = await waitUntil {
            controller.lastError?.contains("first callback poll failure") == true
                && driver.shutdownCount == 1
        }
        XCTAssertTrue(pollFailureAndCleanupWerePublished)
        XCTAssertFalse(controller.isConnected)
        XCTAssertEqual(factory.attemptCount, 1, "terminal poll failures must not start a replacement session")

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1, "disconnect must not shut down the already-ended poll task twice")
    }

    func testReconnectRequiredRestoresWithFreshIDsAndPreservesPreviousSessionState() async throws {
        let originalEvent = makeChatEvent()
        let disconnectedDriver = FakeSessionDriver(steps: [
            .callback(originalEvent),
            .reconnectRequired("primary connection was lost")
        ])
        let replacementDriver = FakeSessionDriver(steps: [])
        let factory = FakeSessionFactory(drivers: [disconnectedDriver, replacementDriver])
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })

        var optionsRequests = 0
        try await controller.connectWithRetry(
            policy: XMageReconnectPolicy(
                maxAttempts: 2,
                initialDelayMilliseconds: 1,
                maximumDelayMilliseconds: 1
            ),
            optionsProvider: {
                optionsRequests += 1
                return self.makeConnectionOptions(username: "integration-test")
            },
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        let restored = await waitUntil {
            factory.attemptCount == 2 && controller.isConnected
        }
        XCTAssertTrue(restored)
        XCTAssertEqual(optionsRequests, 2)
        XCTAssertNil(controller.latestEvent, "a new session starts a new callback message-ID sequence")
        XCTAssertTrue(controller.events.isEmpty)
        XCTAssertTrue(controller.clientState.recentEvents.isEmpty)
        XCTAssertNil(controller.clientState.latestPrompt)
        XCTAssertEqual(controller.clientState.latestChat?.message, "hello from integration test")
        XCTAssertEqual(disconnectedDriver.shutdownCount, 1)

        let attempts = factory.optionsHistory
        XCTAssertEqual(attempts.count, 2)
        let previous = attempts[0]
        let replacement = attempts[1]
        XCTAssertEqual(replacement.restoreSessionID, previous.playerSessionID)
        XCTAssertNotEqual(replacement.playerSessionID, previous.playerSessionID)
        XCTAssertNotEqual(replacement.transportSessionID, previous.transportSessionID)
        XCTAssertNotEqual(replacement.leaseSessionID, previous.leaseSessionID)
        XCTAssertNotEqual(replacement.leasePingerID, previous.leasePingerID)
        XCTAssertNotEqual(replacement.listenerID, previous.listenerID)
        let replacementIDs = [
            replacement.transportSessionID,
            replacement.playerSessionID,
            replacement.leaseSessionID,
            replacement.leasePingerID,
            replacement.listenerID
        ]
        XCTAssertEqual(Set(replacementIDs).count, replacementIDs.count)
        XCTAssertFalse(replacementIDs.contains(previous.playerSessionID))
        XCTAssertTrue(controller.isConnected)

        await controller.disconnect()
        XCTAssertEqual(replacementDriver.shutdownCount, 1)
        XCTAssertFalse(controller.isConnected)
    }

    func testDisconnectCancelsAutomaticReconnectWhileOptionsAreLoading() async throws {
        let disconnectedDriver = FakeSessionDriver(steps: [
            .reconnectRequired("primary connection was lost")
        ])
        let replacementDriver = FakeSessionDriver(steps: [])
        let factory = FakeSessionFactory(drivers: [disconnectedDriver, replacementDriver])
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })
        var optionsRequests = 0
        var reconnectOptionsStarted = false
        var reconnectOptionsCancelled = false
        let optionsProvider: @MainActor () async throws -> XMageNativeConnectionOptions = {
            optionsRequests += 1
            if optionsRequests > 1 {
                reconnectOptionsStarted = true
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                } catch {
                    reconnectOptionsCancelled = true
                    throw error
                }
            }
            return self.makeConnectionOptions(username: "integration-test")
        }

        try await controller.connectWithRetry(
            policy: XMageReconnectPolicy(maxAttempts: 2),
            optionsProvider: optionsProvider,
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        let reconnectStarted = await waitUntil {
            reconnectOptionsStarted
        }
        XCTAssertTrue(reconnectStarted)

        await controller.disconnect()

        let providerWasCancelled = await waitUntil {
            reconnectOptionsCancelled
        }
        XCTAssertTrue(providerWasCancelled)
        XCTAssertEqual(factory.attemptCount, 1, "disconnect must cancel options loading before replacement startup")
        XCTAssertFalse(controller.isConnected)
        XCTAssertFalse(controller.isConnecting)
        XCTAssertEqual(disconnectedDriver.shutdownCount, 1)
        XCTAssertEqual(replacementDriver.shutdownCount, 0)
    }

    func testSecondTransportLossCanReconnectAfterFirstRestoration() async throws {
        let disconnectedDriver = FakeSessionDriver(steps: [
            .reconnectRequired("initial primary connection loss")
        ])
        let firstReplacementDriver = FakeSessionDriver(steps: [
            .reconnectRequired("replacement primary connection loss")
        ])
        let secondReplacementDriver = FakeSessionDriver(steps: [])
        let factory = FakeSessionFactory(drivers: [
            disconnectedDriver,
            firstReplacementDriver,
            secondReplacementDriver
        ])
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })
        var optionsRequests = 0

        try await controller.connectWithRetry(
            policy: XMageReconnectPolicy(
                maxAttempts: 2,
                initialDelayMilliseconds: 1,
                maximumDelayMilliseconds: 1
            ),
            optionsProvider: {
                optionsRequests += 1
                return self.makeConnectionOptions(username: "reconnect-\(optionsRequests)")
            },
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        let restoredTwice = await waitUntil(attempts: 300) {
            factory.attemptCount == 3 && controller.isConnected
        }
        XCTAssertTrue(restoredTwice)
        XCTAssertEqual(optionsRequests, 3)
        XCTAssertEqual(disconnectedDriver.shutdownCount, 1)
        XCTAssertEqual(firstReplacementDriver.shutdownCount, 1)

        let attempts = factory.optionsHistory
        XCTAssertEqual(attempts.count, 3)
        XCTAssertEqual(attempts[1].restoreSessionID, attempts[0].playerSessionID)
        XCTAssertEqual(attempts[2].restoreSessionID, attempts[1].playerSessionID)
        XCTAssertNotEqual(attempts[1].playerSessionID, attempts[0].playerSessionID)
        XCTAssertNotEqual(attempts[2].playerSessionID, attempts[1].playerSessionID)

        await controller.disconnect()
        XCTAssertEqual(secondReplacementDriver.shutdownCount, 1)
    }

    func testManualReconnectCancelsAutomaticRecoveryAndTakesOwnership() async throws {
        let disconnectedDriver = FakeSessionDriver(steps: [
            .reconnectRequired("primary connection was lost")
        ])
        let manualDriver = FakeSessionDriver(steps: [])
        let factory = FakeSessionFactory(drivers: [disconnectedDriver, manualDriver])
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })

        var automaticOptionsRequests = 0
        var automaticProviderStarted = false
        var automaticProviderCancelled = false
        let automaticOptionsProvider: @MainActor () async throws -> XMageNativeConnectionOptions = {
            automaticOptionsRequests += 1
            if automaticOptionsRequests > 1 {
                automaticProviderStarted = true
                do {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                } catch {
                    automaticProviderCancelled = true
                    throw error
                }
            }
            return self.makeConnectionOptions(username: "integration-test")
        }

        try await controller.connectWithRetry(
            policy: XMageReconnectPolicy(maxAttempts: 2),
            optionsProvider: automaticOptionsProvider,
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        let automaticRecoveryStarted = await waitUntil {
            automaticProviderStarted
        }
        XCTAssertTrue(automaticRecoveryStarted)

        try await controller.connectWithRetry(
            policy: XMageReconnectPolicy(maxAttempts: 1),
            optionsProvider: { self.makeConnectionOptions(username: "manual-reconnect") },
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        let automaticProviderWasCancelled = await waitUntil {
            automaticProviderCancelled
        }
        XCTAssertTrue(automaticProviderWasCancelled)
        XCTAssertEqual(factory.attemptCount, 2)
        XCTAssertTrue(controller.isConnected)

        let attempts = factory.optionsHistory
        XCTAssertEqual(attempts.count, 2)
        XCTAssertEqual(attempts[1].username, "manual-reconnect")
        XCTAssertEqual(attempts[1].restoreSessionID, attempts[0].playerSessionID)
        XCTAssertNotEqual(attempts[1].playerSessionID, attempts[0].playerSessionID)
        XCTAssertEqual(disconnectedDriver.shutdownCount, 1)

        await controller.disconnect()
        XCTAssertEqual(manualDriver.shutdownCount, 1)
    }

    func testManualRetryAfterFailedRecoveryUsesSavedRestoreToken() async throws {
        let disconnectedDriver = FakeSessionDriver(steps: [
            .reconnectRequired("primary connection was lost")
        ])
        let unusedDriver = FakeSessionDriver(steps: [])
        let restoredDriver = FakeSessionDriver(steps: [])
        let factory = FakeSessionFactory(
            drivers: [disconnectedDriver, unusedDriver, restoredDriver],
            failingAttempts: [
                2: .classifiedStart("replacement authentication rejected", .nonRetryable)
            ]
        )
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })
        let policy = XMageReconnectPolicy(
            maxAttempts: 2,
            initialDelayMilliseconds: 1,
            maximumDelayMilliseconds: 1
        )
        let optionsProvider: @MainActor () async throws -> XMageNativeConnectionOptions = {
            self.makeConnectionOptions(username: "integration-test")
        }

        try await controller.connectWithRetry(
            policy: policy,
            optionsProvider: optionsProvider,
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        let automaticRecoveryFailed = await waitUntil {
            factory.attemptCount == 2 && !controller.isConnecting && !controller.isConnected
        }
        XCTAssertTrue(automaticRecoveryFailed)

        try await controller.connectWithRetry(
            policy: policy,
            optionsProvider: optionsProvider,
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        XCTAssertEqual(factory.attemptCount, 3)
        XCTAssertTrue(controller.isConnected)
        let attempts = factory.optionsHistory
        XCTAssertEqual(attempts.count, 3)
        XCTAssertEqual(attempts[1].restoreSessionID, attempts[0].playerSessionID)
        XCTAssertEqual(attempts[2].restoreSessionID, attempts[0].playerSessionID)
        XCTAssertNotEqual(attempts[2].playerSessionID, attempts[0].playerSessionID)
        XCTAssertEqual(disconnectedDriver.shutdownCount, 1)

        await controller.disconnect()
        XCTAssertEqual(restoredDriver.shutdownCount, 1)
    }

    func testDisconnectCancelsPollingAndAlwaysShutsDownDriver() async throws {
        let driver = FakeSessionDriver(steps: [.empty])
        let controller = XMageSessionController(sessionFactory: { _ in driver })

        try await controller.connect(options: makeConnectionOptions())
        XCTAssertTrue(controller.isConnected)

        await controller.disconnect()

        XCTAssertFalse(controller.isConnected)
        XCTAssertNil(controller.status.lobbyOptions)
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testConnectingStateIsPublishedWhileOptionsProviderIsSuspended() async throws {
        let driver = FakeSessionDriver(steps: [])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        let connectTask = Task { @MainActor in
            try await controller.connectWithRetry(
                policy: XMageReconnectPolicy(
                    maxAttempts: 1,
                    initialDelayMilliseconds: 1,
                    maximumDelayMilliseconds: 1
                ),
                optionsProvider: {
                    try await Task.sleep(nanoseconds: 200_000_000)
                    return self.makeConnectionOptions()
                },
                shouldRetry: XMageNativeSessionError.isRetryableStartupError
            )
        }

        let connectingWasPublished = await waitUntil {
            controller.isConnecting
        }
        XCTAssertTrue(connectingWasPublished)
        XCTAssertFalse(controller.isConnected)

        try await connectTask.value
        XCTAssertTrue(controller.isConnected)
        XCTAssertFalse(controller.isConnecting)

        await controller.disconnect()
    }

    func testRetryBuildsFreshSessionAndRequestsFreshOptions() async throws {
        let driver = FakeSessionDriver(steps: [.empty])
        let factory = FakeSessionFactory(driver: driver, retryableFailures: 1)
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })
        var optionsRequests = 0

        try await controller.connectWithRetry(
            policy: XMageReconnectPolicy(
                maxAttempts: 2,
                initialDelayMilliseconds: 1,
                maximumDelayMilliseconds: 1
            ),
            optionsProvider: {
                optionsRequests += 1
                return self.makeConnectionOptions(username: "test-\(optionsRequests)")
            },
            shouldRetry: XMageNativeSessionError.isRetryableStartupError
        )

        XCTAssertEqual(factory.attemptCount, 2)
        XCTAssertEqual(optionsRequests, 2)
        XCTAssertTrue(controller.isConnected)

        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testDisconnectWhileOptionsProviderIsSuspendedPreventsLateStartup() async throws {
        let driver = FakeSessionDriver(steps: [])
        let factory = FakeSessionFactory(driver: driver, retryableFailures: 0)
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })
        let connectTask = Task { @MainActor in
            try await controller.connectWithRetry(
                policy: XMageReconnectPolicy(maxAttempts: 1),
                optionsProvider: {
                    try await Task.sleep(nanoseconds: 300_000_000)
                    return self.makeConnectionOptions()
                },
                shouldRetry: XMageNativeSessionError.isRetryableStartupError
            )
        }

        let connectingWasPublished = await waitUntil {
            controller.isConnecting
        }
        XCTAssertTrue(connectingWasPublished)

        await controller.disconnect()

        do {
            try await connectTask.value
            XCTFail("disconnect must invalidate a connect awaiting its options provider")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertFalse(controller.isConnected)
        XCTAssertFalse(controller.isConnecting)
        XCTAssertEqual(factory.attemptCount, 0)
        XCTAssertEqual(driver.shutdownCount, 0)
    }

    func testOptionsProviderFailureKeepsExistingSessionConnected() async throws {
        let driver = FakeSessionDriver(steps: [.empty])
        let controller = XMageSessionController(sessionFactory: { _ in driver })
        try await controller.connect(options: makeConnectionOptions())

        do {
            try await controller.connectWithRetry(
                policy: XMageReconnectPolicy(maxAttempts: 1),
                optionsProvider: {
                    throw XMageNativeSessionError.classifiedStart(
                        "unable to refresh connection options",
                        .nonRetryable
                    )
                },
                shouldRetry: XMageNativeSessionError.isRetryableStartupError
            )
            XCTFail("the options provider should fail before replacing the current session")
        } catch {
            XCTAssertTrue(controller.isConnected)
            XCTAssertFalse(controller.isConnecting)
            XCTAssertTrue(controller.lastError?.contains("unable to refresh connection options") == true)
        }

        XCTAssertEqual(driver.shutdownCount, 0)
        await controller.disconnect()
        XCTAssertEqual(driver.shutdownCount, 1)
    }

    func testNonRetryableStartupFailureDoesNotRetry() async throws {
        let factory = FakeSessionFactory(
            driver: FakeSessionDriver(steps: []),
            retryableFailures: 0,
            terminalFailure: true
        )
        let controller = XMageSessionController(sessionFactory: { options in
            try factory.make(options)
        })
        var optionsRequests = 0

        do {
            try await controller.connectWithRetry(
                policy: XMageReconnectPolicy(
                    maxAttempts: 3,
                    initialDelayMilliseconds: 1,
                    maximumDelayMilliseconds: 1
                ),
                optionsProvider: {
                    optionsRequests += 1
                    return self.makeConnectionOptions()
                },
                shouldRetry: XMageNativeSessionError.isRetryableStartupError
            )
            XCTFail("non-retryable startup failures must not be retried")
        } catch {
            XCTAssertFalse(XMageNativeSessionError.isRetryableStartupError(error))
        }

        XCTAssertEqual(factory.attemptCount, 1)
        XCTAssertEqual(optionsRequests, 1)
        XCTAssertFalse(controller.isConnected)
    }

    func testSystemSleepDisconnectsAndWakeRequiresFreshLogin() async throws {
        let driver = FakeSessionDriver(steps: [.empty])
        let controller = XMageSessionController(sessionFactory: { _ in driver })

        try await controller.connect(options: makeConnectionOptions())
        await controller.handleSystemSleep()

        XCTAssertFalse(controller.isConnected)
        XCTAssertEqual(driver.shutdownCount, 1)
        XCTAssertTrue(controller.lastError?.contains("before system sleep") == true)

        controller.handleSystemWake()
        XCTAssertTrue(controller.lastError?.contains("Reconnect to resume XMage") == true)
    }

    private func makeChatEvent() -> XMageNativeEvent {
        XMageNativeEvent(
            messageID: 42,
            methodName: "CHATMESSAGE",
            eventKind: "message.chat",
            objectID: nil,
            payloadJSON: """
            {
              "type": "chat_message",
              "username": "Alice",
              "message": "hello from integration test",
              "turn_info": "Turn 1",
              "message_type": "INFO"
            }
            """,
            rawWireBytes: Data([0xAC, 0xED, 0x00, 0x05])
        )
    }

    private func makeConnectionOptions(username: String = "integration-test") -> XMageNativeConnectionOptions {
        XMageNativeConnectionOptions(
            primaryHost: "127.0.0.1",
            primaryPort: 17171,
            callbackHost: "127.0.0.1",
            callbackPort: 0,
            username: username,
            password: "",
            clientMajor: 1,
            clientMinor: 4,
            clientRelease: 64,
            clientBuildTime: "2026-12-27 17:28",
            clientReleaseInfo: "integration-test"
        )
    }

    private func waitUntil(
        attempts: Int = 100,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return condition()
    }
}

private final class BlockingSessionFactoryGate: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var entered = false

    var didEnter: Bool {
        lock.lock()
        defer { lock.unlock() }
        return entered
    }

    func waitUntilReleased() {
        lock.lock()
        entered = true
        lock.unlock()
        semaphore.wait()
    }

    func release() {
        semaphore.signal()
    }
}

private final class FakeSessionDriver: XMageSessionDriving, @unchecked Sendable {
    enum Step {
        case callback(XMageNativeEvent)
        case empty
        case failure(String)
        case reconnectRequired(String)
    }

    private let lock = NSLock()
    private var steps: [Step]
    private var shutdownCalls = 0
    private var shutdownQualityOfServiceStorage: QualityOfService?
    private var shutdownKeepingGamesActiveStorage = false
    private var currentLifecycle = XMageNativeSessionLifecycle.active
    private var catalogInvokeCalls: [(method: String, arguments: [XMageRPCArgument])] = []
    private var gameJoinCalls = 0
    private var lastGameJoinIDStorage: String?
    private var lastGameJoinPlayerSessionIDStorage: String?
    private var gameWatchCalls = 0
    private var lastGameWatchIDStorage: String?
    private var lastGameWatchPlayerSessionIDStorage: String?
    private var booleanResponseCalls = 0
    private var lastBooleanGameID: String?
    private var stringResponseCalls = 0
    private var lastStringGameID: String?
    private var lastStringPlayerSessionID: String?
    private var lastStringValue: String?
    private var lastBooleanPlayerSessionID: String?
    private var lastBooleanValue: Bool?
    private var uuidResponseCalls = 0
    private var lastUUIDGameID: String?
    private var lastUUIDPlayerSessionID: String?
    private var lastUUIDValue: String?
    private var createTableStartedStorage = false
    private var createTableCancelledStorage = false
    private var shutdownBeforeCreateTableFinishedStorage = false
    private let lobbyOptionsGate: BlockingSessionFactoryGate?

    init(
        steps: [Step],
        lobbyOptionsGate: BlockingSessionFactoryGate? = nil
    ) {
        self.steps = steps
        self.lobbyOptionsGate = lobbyOptionsGate
    }

    var shutdownCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return shutdownCalls
    }

    var shutdownQualityOfService: QualityOfService? {
        lock.lock()
        defer { lock.unlock() }
        return shutdownQualityOfServiceStorage
    }

    var shutdownKeepingGamesActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return shutdownKeepingGamesActiveStorage
    }

    var lastCatalogInvokeMethod: String? {
        lock.lock()
        defer { lock.unlock() }
        return catalogInvokeCalls.last?.method
    }

    var lastCatalogInvokeArguments: [XMageRPCArgument]? {
        lock.lock()
        defer { lock.unlock() }
        return catalogInvokeCalls.last?.arguments
    }

    var gameJoinCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return gameJoinCalls
    }

    var lastGameJoinID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastGameJoinIDStorage
    }

    var lastGameJoinPlayerSessionID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastGameJoinPlayerSessionIDStorage
    }

    var gameWatchCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return gameWatchCalls
    }

    var lastGameWatchID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastGameWatchIDStorage
    }

    var lastGameWatchPlayerSessionID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastGameWatchPlayerSessionIDStorage
    }

    var booleanResponseCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return booleanResponseCalls
    }

    var lastBooleanResponseGameID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastBooleanGameID
    }

    var lastBooleanResponsePlayerSessionID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastBooleanPlayerSessionID
    }

    var lastBooleanResponseValue: Bool? {
        lock.lock()
        defer { lock.unlock() }
        return lastBooleanValue
    }

    var stringResponseCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stringResponseCalls
    }

    var lastStringResponseGameID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastStringGameID
    }

    var lastStringResponsePlayerSessionID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastStringPlayerSessionID
    }

    var lastStringResponseValue: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastStringValue
    }

    var uuidResponseCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return uuidResponseCalls
    }

    var lastUUIDResponseGameID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastUUIDGameID
    }

    var lastUUIDResponsePlayerSessionID: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastUUIDPlayerSessionID
    }

    var lastUUIDResponseValue: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastUUIDValue
    }

    var lastCatalogInvoke: (method: String, arguments: [XMageRPCArgument])? {
        lock.lock()
        defer { lock.unlock() }
        return catalogInvokeCalls.last
    }

    func invoke(method: String, arguments: [XMageRPCArgument]) async throws {
        lock.lock()
        catalogInvokeCalls.append((method: method, arguments: arguments))
        lock.unlock()
    }

    func joinGame(gameID: String, playerSessionID: String) async throws {
        lock.lock()
        gameJoinCalls += 1
        lastGameJoinIDStorage = gameID
        lastGameJoinPlayerSessionIDStorage = playerSessionID
        lock.unlock()
    }

    func watchGame(gameID: String, playerSessionID: String) async throws {
        lock.lock()
        gameWatchCalls += 1
        lastGameWatchIDStorage = gameID
        lastGameWatchPlayerSessionIDStorage = playerSessionID
        lock.unlock()
    }

    func sendPlayerBoolean(gameID: String, playerSessionID: String, value: Bool) async throws {
        lock.lock()
        booleanResponseCalls += 1
        lastBooleanGameID = gameID
        lastBooleanPlayerSessionID = playerSessionID
        lastBooleanValue = value
        lock.unlock()
    }

    func sendPlayerString(gameID: String, playerSessionID: String, value: String) async throws {
        lock.lock()
        stringResponseCalls += 1
        lastStringGameID = gameID
        lastStringPlayerSessionID = playerSessionID
        lastStringValue = value
        lock.unlock()
    }

    func sendPlayerUUID(gameID: String, playerSessionID: String, valueUUID: String) async throws {
        lock.lock()
        uuidResponseCalls += 1
        lastUUIDGameID = gameID
        lastUUIDPlayerSessionID = playerSessionID
        lastUUIDValue = valueUUID
        lock.unlock()
    }

    var createTableStarted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return createTableStartedStorage
    }

    var createTableCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return createTableCancelledStorage
    }

    var shutdownBeforeCreateTableFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return shutdownBeforeCreateTableFinishedStorage
    }

    func createTable(
        tableName: String,
        gameType: String,
        deckType: String,
        password: String?,
        playerSessionID: String
    ) async throws -> String {
        lock.lock()
        createTableStartedStorage = true
        lock.unlock()
        do {
            try await Task.sleep(nanoseconds: 5_000_000_000)
        } catch {
            lock.lock()
            createTableCancelledStorage = true
            lock.unlock()
            throw error
        }
        return "unexpected-table-id"
    }

    func nextEvent() throws -> XMageNativeEvent? {
        lock.lock()
        defer { lock.unlock() }
        guard !steps.isEmpty else { return nil }
        switch steps.removeFirst() {
        case .callback(let event):
            return event
        case .empty:
            return nil
        case .failure(let message):
            currentLifecycle = .failed
            throw XMageNativeSessionError.poll(message)
        case .reconnectRequired(let message):
            currentLifecycle = .reconnectRequired
            throw XMageNativeSessionError.poll(message)
        }
    }

    func lifecycle() throws -> XMageNativeSessionLifecycle {
        lock.lock()
        defer { lock.unlock() }
        return currentLifecycle
    }

    func lobbyOptions() throws -> XMageServerLobbyOptions {
        lobbyOptionsGate?.waitUntilReleased()
        let data = Data(#"{"deck_types":["Constructed - Freeform"],"draft_cubes":[],"game_types":[],"player_types":["HUMAN"],"test_mode":false}"#.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(XMageServerLobbyOptions.self, from: data)
    }

    func shutdown() throws {
        try shutdown(keepingGamesActive: false)
    }

    func shutdown(keepingGamesActive: Bool) throws {
        let qualityOfService = Thread.current.qualityOfService
        lock.lock()
        shutdownQualityOfServiceStorage = qualityOfService
        shutdownKeepingGamesActiveStorage = keepingGamesActive
        if createTableStartedStorage && !createTableCancelledStorage {
            shutdownBeforeCreateTableFinishedStorage = true
        }
        shutdownCalls += 1
        lock.unlock()
    }
}

private final class FakeSessionFactory: @unchecked Sendable {
    private let lock = NSLock()
    private let drivers: [any XMageSessionDriving]
    private let retryableFailures: Int
    private let terminalFailure: Bool
    private var attempts = 0
    private var requestedOptions: [XMageNativeConnectionOptions] = []

    init(
        driver: any XMageSessionDriving,
        retryableFailures: Int,
        terminalFailure: Bool = false
    ) {
        self.drivers = [driver]
        self.retryableFailures = retryableFailures
        self.terminalFailure = terminalFailure
        self.failingAttempts = [:]
    }

    private let failingAttempts: [Int: XMageNativeSessionError]

    init(
        drivers: [any XMageSessionDriving],
        failingAttempts: [Int: XMageNativeSessionError] = [:]
    ) {
        precondition(!drivers.isEmpty)
        self.drivers = drivers
        self.retryableFailures = 0
        self.terminalFailure = false
        self.failingAttempts = failingAttempts
    }

    var attemptCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return attempts
    }

    var optionsHistory: [XMageNativeConnectionOptions] {
        lock.lock()
        defer { lock.unlock() }
        return requestedOptions
    }

    func make(_ options: XMageNativeConnectionOptions) throws -> any XMageSessionDriving {
        lock.lock()
        attempts += 1
        let attempt = attempts
        requestedOptions.append(options)
        let driver = drivers[min(attempt - 1, drivers.count - 1)]
        let attemptFailure = failingAttempts[attempt]
        lock.unlock()

        if let attemptFailure {
            throw attemptFailure
        }
        if terminalFailure {
            throw XMageNativeSessionError.classifiedStart(
                "invalid server protocol",
                .nonRetryable
            )
        }
        if attempt <= retryableFailures {
            throw XMageNativeSessionError.classifiedStart(
                "temporary connection timeout",
                .retryableTransport
            )
        }
        return driver
    }
}
