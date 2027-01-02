import XCTest
@testable import CardSearchCore

private struct XMageRawRPCArrayResult: Decodable {
    let kind: String
    let values: [String]
}

final class XMageSessionClientStateTests: XCTestCase {
    func testDecodesTypedSubTypesInGameCardSnapshot() throws {
        let payload = """
        {
          "name": "Mistform Ultimus",
          "sub_types": {
            "is_all_creature_types": true,
            "is_all_nonbasic_land_types": false
          }
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let card = try decoder.decode(XMageGameCardSnapshot.self, from: Data(payload.utf8))
        XCTAssertEqual(card.subTypes?.isAllCreatureTypes, true)
        XCTAssertEqual(card.subTypes?.isAllNonbasicLandTypes, false)
    }

    func testDecodesTypedDraftPickRPCResultWithBoosterAndSuggestions() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {"kind": "object", "classes": []},
          "payload": null,
          "typedResult": {
            "picking": true,
            "timeout": 15,
            "booster_node": "NodeId(1)",
            "booster": {
              "entries": [
                {
                  "key_node": "NodeId(2)",
                  "key_uuid": "12345678-9abc-def0-0fed-cba987654321",
                  "card_node": "NodeId(3)",
                  "card": {
                    "game_object": false,
                    "is_choosable": true,
                    "is_selected": false,
                    "uses_various_art": false,
                    "card_number": "013",
                    "expansion_set_code": "M21",
                    "id_node": "NodeId(4)",
                    "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001",
                    "playable_stats_node": "NodeId(13)",
                    "playable_stats": {
                      "basic_cast_abilities": [
                        {
                          "id_node": "NodeId(12)",
                          "id": "bbbbbbbb-cccc-dddd-eeee-ffffffff0001",
                          "value": "Cast"
                        }
                      ],
                      "basic_mana_abilities": [],
                      "basic_play_abilities": [],
                      "other": []
                    }
                  }
                }
              ]
            },
            "pick_suggests_node": "NodeId(5)",
            "pick_suggests": [
              {
                "rank": 1,
                "card_id_node": "NodeId(6)",
                "card_id": "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001",
                "info": "Best pick",
                "source": "ranker"
              }
            ],
            "picks_node": "NodeId(7)",
            "picks": {"entries": []}
          }
        }
        """)
        let pick = try XCTUnwrap(response.decodeTypedResult(XMageDraftPickResultSnapshot.self))
        XCTAssertEqual(pick.picking, true)
        XCTAssertEqual(pick.timeout, 15)

        let entry = try XCTUnwrap(pick.booster?.entries?.first)
        XCTAssertEqual(entry.keyUuid, "12345678-9abc-def0-0fed-cba987654321")
        XCTAssertEqual(entry.card?.cardNumber, "013")
        XCTAssertEqual(entry.card?.id, "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001")
        XCTAssertEqual(entry.card?.isChoosable, true)
        let castAbility = try XCTUnwrap(entry.card?.playableStats?.basicCastAbilities?.first ?? nil)
        XCTAssertEqual(castAbility.value, "Cast")

        let suggestion = try XCTUnwrap(pick.pickSuggests?.first ?? nil)
        XCTAssertEqual(suggestion.rank, 1)
        XCTAssertEqual(suggestion.cardId, "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001")
        XCTAssertEqual(suggestion.info, "Best pick")
        XCTAssertEqual(suggestion.source, "ranker")
        XCTAssertTrue(pick.picks?.entries?.isEmpty ?? false)
    }

    func testDecodesBoxedJavaBooleanRPCResults() throws {
        let accepted = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {
            "$id": 1,
            "kind": "object",
            "classes": [
              {
                "class": "java.lang.Boolean",
                "fields": [
                  {
                    "name": "value",
                    "type": "Z",
                    "value": {"type": "boolean", "value": true}
                  }
                ],
                "customData": []
              }
            ]
          },
          "payload": null
        }
        """)
        XCTAssertEqual(try accepted.decodeBooleanResult(), true)

        let rejected = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {
            "$id": 2,
            "kind": "object",
            "classes": [
              {
                "class": "java.lang.Boolean",
                "fields": [
                  {
                    "name": "value",
                    "type": "Z",
                    "value": {"type": "boolean", "value": false}
                  }
                ],
                "customData": []
              }
            ]
          },
          "payload": null
        }
        """)
        XCTAssertEqual(try rejected.decodeBooleanResult(), false)
    }

    func testDecodesProjectedBooleanPrimitiveResult() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {"type": "boolean", "value": true},
          "payload": null
        }
        """)
        XCTAssertEqual(try response.decodeBooleanResult(), true)
    }

    func testDecodesJavaUUIDResultPreservingSignedLongBitPatterns() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {
            "$id": 1,
            "kind": "object",
            "classes": [
              {
                "class": "java.util.UUID",
                "fields": [
                  {
                    "name": "leastSigBits",
                    "type": "J",
                    "value": {"type": "long", "value": "-8603657889541918977"}
                  },
                  {
                    "name": "mostSigBits",
                    "type": "J",
                    "value": {"type": "long", "value": "4822678189205111"}
                  }
                ],
                "customData": []
              }
            ]
          },
          "payload": null
        }
        """)
        XCTAssertEqual(
            try response.decodeUUIDResult(),
            "00112233-4455-6677-8899-aabbccddeeff"
        )
    }

    func testDecodesNullUUIDResult() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": null,
          "payload": null
        }
        """)
        XCTAssertNil(try response.decodeUUIDResult())
    }

    func testDecodesTypedFinishedMatchListWithUUIDsAndNodeReferences() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {
            "kind": "array",
            "class": "java.util.ArrayList",
            "values": []
          },
          "payload": null,
          "typedResult": [
            {
              "is_tournament": false,
              "rated": true,
              "replay_available": true,
              "deck_type": "Constructed - Freeform",
              "end_time_node": "NodeId(1)",
              "game_type": "Two Player Duel",
              "games_node": "NodeId(2)",
              "games": ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"],
              "match_id_node": "NodeId(3)",
              "match_id": "12345678-9abc-def0-0fed-cba987654321",
              "match_name": "Friday match",
              "players": "Alice vs Bob",
              "result": "Alice won",
              "start_time_node": "NodeId(4)",
              "table_id_node": "NodeId(5)",
              "table_id": "11112222-3333-4444-5555-666677778888"
            }
          ]
        }
        """)
        let matches = try XCTUnwrap(response.decodeTypedResult([XMageMatchSnapshot?].self))
        let match = try XCTUnwrap(matches.first ?? nil)
        XCTAssertEqual(match.matchName, "Friday match")
        XCTAssertEqual(match.rated, true)
        XCTAssertEqual(match.gameType, "Two Player Duel")
        XCTAssertEqual(match.deckType, "Constructed - Freeform")
        XCTAssertEqual(match.matchId, "12345678-9abc-def0-0fed-cba987654321")
        XCTAssertEqual(match.tableId, "11112222-3333-4444-5555-666677778888")
        XCTAssertEqual(match.games ?? [], ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"])
    }

    func testDecodesTypedTournamentResultWithNestedStandingsAndGames() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {
            "kind": "object",
            "classes": [{"class": "mage.view.TournamentView"}]
          },
          "payload": null,
          "typedResult": {
            "construction_time": 60,
            "watching_allowed": true,
            "end_time_node": "NodeId(1)",
            "players_node": "NodeId(2)",
            "players": [
              {
                "points": 9,
                "quit": false,
                "flag_name": "CA",
                "history": "Won 3 matches",
                "name": "Alice",
                "results": "2-0",
                "state": "ACTIVE"
              }
            ],
            "rounds_node": "NodeId(3)",
            "rounds": [
              {
                "games_node": "NodeId(4)",
                "games": [
                  {
                    "round_num": 2,
                    "game_id": "12345678-9abc-def0-0fed-cba987654321",
                    "game_id_node": "NodeId(5)",
                    "match_id": "11112222-3333-4444-5555-666677778888",
                    "match_id_node": "NodeId(6)",
                    "players": "Alice vs Bob",
                    "result": "Alice won",
                    "state": "FINISHED",
                    "table_id": "aaaabbbb-cccc-dddd-eeee-ffff00001111",
                    "table_id_node": "NodeId(7)"
                  }
                ]
              }
            ],
            "running_info": "Round 2",
            "server_time_node": "NodeId(8)",
            "start_time_node": "NodeId(9)",
            "step_start_time_node": "NodeId(10)",
            "tournament_name": "Friday Draft",
            "tournament_state": "IN_PROGRESS",
            "tournament_type": "SWISS"
          }
        }
        """)
        let tournament = try XCTUnwrap(response.decodeTypedResult(XMageTournamentSnapshot.self))
        XCTAssertEqual(tournament.constructionTime, 60)
        XCTAssertEqual(tournament.watchingAllowed, true)
        XCTAssertEqual(tournament.tournamentName, "Friday Draft")
        XCTAssertEqual(tournament.tournamentState, "IN_PROGRESS")
        XCTAssertEqual(tournament.runningInfo, "Round 2")

        let player = try XCTUnwrap(tournament.players?.first ?? nil)
        XCTAssertEqual(player.name, "Alice")
        XCTAssertEqual(player.points, 9)
        XCTAssertEqual(player.results, "2-0")

        let round = try XCTUnwrap(tournament.rounds?.first ?? nil)
        let game = try XCTUnwrap(round.games?.first ?? nil)
        XCTAssertEqual(game.roundNum, 2)
        XCTAssertEqual(game.gameId, "12345678-9abc-def0-0fed-cba987654321")
        XCTAssertEqual(game.matchId, "11112222-3333-4444-5555-666677778888")
        XCTAssertEqual(game.tableId, "aaaabbbb-cccc-dddd-eeee-ffff00001111")
        XCTAssertEqual(game.players, "Alice vs Bob")
        XCTAssertEqual(game.result, "Alice won")
    }

    func testDecodesTypedRoomUsersRPCResultAndRetainsRawResultAccess() throws {
        let response = XMageRPCResult(json: """
        {
          "sessionId": "server-session",
          "result": {
            "kind": "array",
            "class": "java.util.ArrayList",
            "values": []
          },
          "payload": null,
          "typedResult": [
            {
              "number_active_games": 4,
              "number_game_threads": 8,
              "number_max_games": 20,
              "users_view_node": "NodeId(9)",
              "users": [
                {
                  "user_name": "Alice",
                  "constructed_rating": 1850,
                  "general_rating": 1750,
                  "limited_rating": 1650,
                  "match_quit_ratio": 5,
                  "tourney_quit_ratio": 3,
                  "flag_name": "CA",
                  "info_games": "2 active games",
                  "info_ping": "42 ms",
                  "match_history": "Played 18 matches",
                  "tourney_history": "Joined 3 drafts"
                }
              ]
            }
          ]
        }
        """)
        let raw = try XCTUnwrap(response.decodeResult(XMageRawRPCArrayResult.self))
        XCTAssertEqual(raw.kind, "array")
        XCTAssertTrue(raw.values.isEmpty)

        let rooms = try XCTUnwrap(response.decodeTypedResult([XMageRoomUsersSnapshot?].self))
        let room = try XCTUnwrap(rooms.first ?? nil)
        XCTAssertEqual(room.numberActiveGames, 4)
        XCTAssertEqual(room.numberGameThreads, 8)
        XCTAssertEqual(room.numberMaxGames, 20)

        let user = try XCTUnwrap(room.users?.first ?? nil)
        XCTAssertEqual(user.userName, "Alice")
        XCTAssertEqual(user.constructedRating, 1850)
        XCTAssertEqual(user.generalRating, 1750)
        XCTAssertEqual(user.limitedRating, 1650)
        XCTAssertEqual(user.matchQuitRatio, 5)
        XCTAssertEqual(user.tourneyQuitRatio, 3)
        XCTAssertEqual(user.flagName, "CA")
        XCTAssertEqual(user.infoGames, "2 active games")
        XCTAssertEqual(user.infoPing, "42 ms")
        XCTAssertEqual(user.matchHistory, "Played 18 matches")
        XCTAssertEqual(user.tourneyHistory, "Joined 3 drafts")
    }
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

    func testGameSnapshotDecodesServerTimingAndRollbackState() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 39,
            method: "GAME_INIT",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "buffer_time": 30,
              "game_cycle": 4,
              "priority_time": 45,
              "rollback_turns_allowed": true,
              "special": false,
              "total_effects_count": 7,
              "total_errors_count": 2,
              "turn": 12
            }
            """
        ))

        let snapshot = try! XCTUnwrap(state.gameSnapshot)
        XCTAssertEqual(snapshot.bufferTime, 30)
        XCTAssertEqual(snapshot.gameCycle, 4)
        XCTAssertEqual(snapshot.priorityTime, 45)
        XCTAssertEqual(snapshot.rollbackTurnsAllowed, true)
        XCTAssertEqual(snapshot.special, false)
        XCTAssertEqual(snapshot.totalEffectsCount, 7)
        XCTAssertEqual(snapshot.totalErrorsCount, 2)
        XCTAssertEqual(snapshot.turn, 12)
    }

    func testSubsequentGameUpdateReplacesInitialWatchedGameSnapshot() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 40,
            method: "GAME_INIT",
            kind: "table.game_init",
            payload: """
            {
              "type": "game_snapshot",
              "turn": 1,
              "phase": "MULLIGAN",
              "step": "BEGINNING",
              "active_player_name": "Alice",
              "priority_player_name": "Alice",
              "player_views": [{"name": "Alice", "life": 20}, {"name": "Bob", "life": 20}]
            }
            """
        ))
        XCTAssertEqual(state.gameSnapshot?.phase, "MULLIGAN")

        state.consume(event(
            id: 41,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "turn": 1,
              "phase": "PRECOMBAT_MAIN",
              "step": "UNTAP",
              "active_player_name": "Alice",
              "priority_player_name": "Bob",
              "player_views": [{"name": "Alice", "life": 20}, {"name": "Bob", "life": 20}]
            }
            """
        ))

        XCTAssertEqual(state.phase, .game)
        XCTAssertEqual(state.gameSnapshot?.phase, "PRECOMBAT_MAIN")
        XCTAssertEqual(state.gameSnapshot?.step, "UNTAP")
        XCTAssertEqual(state.gameSnapshot?.priorityPlayerName, "Bob")
        XCTAssertEqual(state.recentEvents.map(\.methodName), ["GAME_INIT", "GAME_UPDATE"])
    }


    func testGameSnapshotDecodesTypedCombatGroupsAndAdvertisedCardUUIDs() {
        let attackerID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        let blockerID = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        let defenderID = "cccccccc-cccc-cccc-cccc-cccccccccccc"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 91,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "turn": 4,
              "phase": "COMBAT",
              "combat_groups": [
                {
                  "is_blocked": true,
                  "defender_id": "\(defenderID)",
                  "defender_name": "Bob",
                  "attackers": {
                    "entries": [
                      {"key_uuid": "\(attackerID)", "card": {"name": "Grizzly Bears"}}
                    ]
                  },
                  "blockers": {
                    "entries": [
                      {"key_uuid": "\(blockerID)", "card": {"name": "Wall of Omens"}}
                    ]
                  }
                }
              ]
            }
            """
        ))

        let snapshot = try! XCTUnwrap(state.gameSnapshot)
        let group = try! XCTUnwrap(snapshot.combatGroups?.first ?? nil)
        let attacker = try! XCTUnwrap(group.attackers?.entries?.first ?? nil)
        let blocker = try! XCTUnwrap(group.blockers?.entries?.first ?? nil)

        XCTAssertEqual(snapshot.phase, "COMBAT")
        XCTAssertEqual(group.isBlocked, true)
        XCTAssertEqual(group.defenderId, defenderID)
        XCTAssertEqual(group.defenderName, "Bob")
        XCTAssertEqual(attacker.keyUUID, attackerID)
        XCTAssertEqual(attacker.card?.name, "Grizzly Bears")
        XCTAssertEqual(blocker.keyUUID, blockerID)
        XCTAssertEqual(blocker.card?.name, "Wall of Omens")
    }

    func testGameSnapshotDecodesStablePlayerIdentityAndStatus() {
        let playerID = "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 92,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "player_views": [
                {
                  "player_id": "\(playerID)",
                  "name": "Alice",
                  "life": 32,
                  "controlled": true,
                  "initiative": true,
                  "monarch": false,
                  "passed_all_turns": true,
                  "passed_turn": false,
                  "passed_until_end_of_turn": true,
                  "passed_until_end_step_before_my_turn": false,
                  "passed_until_next_main": true,
                  "passed_until_stack_resolved": false,
                  "buffer_time_left": 12,
                  "priority_time_left_secs": 47,
                  "priority_time_saved_time_ms": 123456,
                  "states_saved_size": 7,
                  "attachments": ["11111111-aaaa-aaaa-aaaa-aaaaaaaaaaaa"],
                  "designation_names": ["MONARCH"],
                  "battlefield_cards": {"entries": [
                    {"key_uuid": "22222222-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
                     "card": {"name": "Forest"}}
                  ]},
                  "helper_cards": {"entries": []},
                  "sideboard_cards": {"entries": [
                    {"key_uuid": "33333333-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
                     "card": {"name": "Negate"}}
                  ]},
                  "top_card": {"name": "Top card"},
                  "timer_active": true
                }
              ]
            }
            """
        ))

        let player = try! XCTUnwrap(state.gameSnapshot?.playerViews?.first ?? nil)
        XCTAssertEqual(player.playerId, playerID)
        XCTAssertEqual(player.id, playerID)
        XCTAssertEqual(player.name, "Alice")
        XCTAssertEqual(player.controlled, true)
        XCTAssertEqual(player.initiative, true)
        XCTAssertEqual(player.monarch, false)
        XCTAssertEqual(player.passedAllTurns, true)
        XCTAssertEqual(player.passedTurn, false)
        XCTAssertEqual(player.passedUntilEndOfTurn, true)
        XCTAssertEqual(player.passedUntilEndStepBeforeMyTurn, false)
        XCTAssertEqual(player.passedUntilNextMain, true)
        XCTAssertEqual(player.passedUntilStackResolved, false)
        XCTAssertEqual(player.bufferTimeLeft, 12)
        XCTAssertEqual(player.priorityTimeLeftSecs, 47)
        XCTAssertEqual(player.priorityTimeSavedTimeMs, 123456)
        XCTAssertEqual(player.statesSavedSize, 7)
        XCTAssertEqual(player.attachments?.first ?? nil, "11111111-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        XCTAssertEqual(player.designationNames?.first ?? nil, "MONARCH")
        let battlefieldEntry = try! XCTUnwrap(player.battlefieldCards?.entries?.first ?? nil)
        XCTAssertEqual(battlefieldEntry.card?.name, "Forest")
        XCTAssertEqual(player.helperCards?.entries?.count, 0)
        let sideboardEntry = try! XCTUnwrap(player.sideboardCards?.entries?.first ?? nil)
        XCTAssertEqual(sideboardEntry.card?.name, "Negate")
        XCTAssertEqual(player.topCard?.name, "Top card")
        XCTAssertEqual(player.timerActive, true)
    }

    func testGameSnapshotDecodesMyHandAndServerAdvertisedPlayableObjects() {
        let handCardID = "11111111-1111-1111-1111-111111111111"
        let playableCardID = "22222222-2222-2222-2222-222222222222"
        let abilityID = "33333333-3333-3333-3333-333333333333"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 93,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "my_hand": {
                "entries": [
                  {
                    "key_uuid": "\(handCardID)",
                    "card": {"name": "Forest", "card_types": ["LAND"]}
                  }
                ]
              },
              "can_play_objects": {
                "entries": [
                  {
                    "key_uuid": "\(playableCardID)",
                    "stats": {
                      "basic_play_abilities": [
                        {"id": "\(abilityID)", "value": "Play Forest"}
                      ]
                    }
                  }
                ]
              }
            }
            """
        ))

        let snapshot = try! XCTUnwrap(state.gameSnapshot)
        let handCard = try! XCTUnwrap(snapshot.myHand?.entries?.first ?? nil)
        let playable = try! XCTUnwrap(snapshot.canPlayObjects?.entries?.first ?? nil)
        let ability = try! XCTUnwrap(playable.stats?.basicPlayAbilities?.first ?? nil)

        XCTAssertEqual(handCard.keyUUID, handCardID)
        XCTAssertEqual(handCard.card?.name, "Forest")
        XCTAssertEqual(playable.keyUUID, playableCardID)
        XCTAssertEqual(ability.id, abilityID)
        XCTAssertEqual(ability.value, "Play Forest")
    }

    func testGameSnapshotDecodesAuxiliaryZonesAndSharedHands() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 94,
            method: "GAME_UPDATE",
            kind: "update.game_snapshot",
            payload: """
            {
              "type": "game_snapshot",
              "revealed_cards": {
                "entries": [
                  {"key_uuid": "11111111-1111-1111-1111-111111111111",
                   "card": {"name": "Lightning Bolt"}}
                ]
              },
              "revealed_views": [
                {"name": "Revealed", "cards": {
                  "entries": [
                    {"key_uuid": "22222222-2222-2222-2222-222222222222",
                     "card": {"name": "Island"}}
                  ]
                }}
              ],
              "companion_views": [
                {"name": "Companion", "cards": {
                  "entries": [
                    {"key_uuid": "33333333-3333-3333-3333-333333333333",
                     "card": {"name": "Lutri"}}
                  ]
                }}
              ],
              "exile_views": [
                {"id": "44444444-4444-4444-4444-444444444444",
                 "name": "Exile",
                 "cards": {
                   "entries": [
                     {"key_uuid": "55555555-5555-5555-5555-555555555555",
                      "card": {"name": "Swords to Plowshares"}}
                   ]
                 }}
              ],
              "looked_at_views": [
                {"name": "Top cards", "cards": {
                  "entries": [
                    {"key_uuid": "66666666-6666-6666-6666-666666666666",
                     "card": {"id": "77777777-7777-7777-7777-777777777777",
                              "is_choosable": true}}
                  ]
                }}
              ],
              "my_helper_emblems": {"entries": []},
              "opponent_hands": {"entries": [
                {"player_name": "Bob", "cards": {"entries": [
                  {"key_uuid": "88888888-8888-8888-8888-888888888888",
                   "card": {"id": "99999999-9999-9999-9999-999999999999"}}
                ]}}
              ]},
              "watched_hands": {"entries": [
                {"player_name": "Carol", "cards": {"entries": []}}
              ]}
            }
            """
        ))

        let snapshot = try! XCTUnwrap(state.gameSnapshot)
        let revealed = try! XCTUnwrap(snapshot.revealedCards?.entries?.first ?? nil)
        let revealedView = try! XCTUnwrap(snapshot.revealedViews?.first ?? nil)
        let companion = try! XCTUnwrap(snapshot.companionViews?.first ?? nil)
        let exile = try! XCTUnwrap(snapshot.exileViews?.first ?? nil)
        let lookedAt = try! XCTUnwrap(snapshot.lookedAtViews?.first ?? nil)
        let opponent = try! XCTUnwrap(snapshot.opponentHands?.entries?.first ?? nil)
        let opponentCard = try! XCTUnwrap(opponent.cards?.entries?.first ?? nil)
        let watched = try! XCTUnwrap(snapshot.watchedHands?.entries?.first ?? nil)

        let revealedViewCard = try! XCTUnwrap(revealedView.cards?.entries?.first ?? nil)
        let companionCard = try! XCTUnwrap(companion.cards?.entries?.first ?? nil)
        let exileCard = try! XCTUnwrap(exile.cards?.entries?.first ?? nil)
        let lookedAtCard = try! XCTUnwrap(lookedAt.cards?.entries?.first ?? nil)

        XCTAssertEqual(revealed.card?.name, "Lightning Bolt")
        XCTAssertEqual(revealedViewCard.card?.name, "Island")
        XCTAssertEqual(companionCard.card?.name, "Lutri")
        XCTAssertEqual(exile.id, "44444444-4444-4444-4444-444444444444")
        XCTAssertEqual(exileCard.card?.name, "Swords to Plowshares")
        XCTAssertEqual(lookedAtCard.card?.isChoosable, true)
        XCTAssertEqual(opponent.playerName, "Bob")
        XCTAssertEqual(opponentCard.card?.id, "99999999-9999-9999-9999-999999999999")
        XCTAssertEqual(watched.playerName, "Carol")
        XCTAssertEqual(snapshot.myHelperEmblems?.entries?.count, 0)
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
                  "battlefield_permanents": [
                    {
                      "key_uuid": "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
                      "card": {
                        "class_name": "mage.view.CardView",
                        "name": "Hidden commander identity",
                        "display_name": "Hidden commander",
                        "display_full_name": "Hidden commander identity",
                        "alternate_name": "Masked commander",
                        "mana_value": 7,
                        "mana_cost_left": ["3", "W", "W"],
                        "mana_cost_left_str": ["3", "W", "W"],
                        "power": "7",
                        "toughness": "7",
                        "loyalty": "4",
                        "defense": "6",
                        "zone": "BATTLEFIELD",
                        "rarity": "MYTHIC",
                        "ability_type": "ACTIVATED",
                        "mage_object_type": "PERMANENT",
                        "frame_style": "MODERN",
                        "card_number": "001",
                        "expansion_set_code": "TST",
                        "image_file_name": "TST-001.jpg",
                        "image_number": 1,
                        "game_object": true,
                        "is_choosable": false,
                        "is_selected": true,
                        "uses_various_art": true,
                        "can_attack": false,
                        "can_block": true,
                        "is_token": false,
                        "is_ability": false,
                        "controlled_by_owner": false,
                        "extra_deck_card": false,
                        "face_down": true,
                        "flip_card": false,
                        "hide_info": true,
                        "in_viewer_only": false,
                        "is_double_faced_card": false,
                        "is_split_card": false,
                        "original_is_copy": false,
                        "paid": true,
                        "rotate": false,
                        "transformable": true,
                        "transformed": false,
                        "original_color_identity": "W",
                        "paired_card_uuid": "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee",
                        "parent_id_uuid": "ffffffff-ffff-ffff-ffff-ffffffffffff",
                        "banded_card_uuids": ["aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"],
                        "target_uuids": ["bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"],
                        "starting_defense": "6",
                        "starting_loyalty": "4",
                        "left_split_costs_str": ["W"],
                        "left_split_name": "Day",
                        "left_split_rules": ["Day ability"],
                        "left_split_type_line": "Creature",
                        "right_split_costs_str": ["2", "B"],
                        "right_split_name": "Night",
                        "right_split_rules": ["Night ability"],
                        "right_split_spell_type": "INSTANT",
                        "ability_source_name": "Equipment source",
                        "ability_source_card": {
                          "class_name": "mage.view.CardView",
                          "id": "22222222-2222-2222-2222-222222222222",
                          "name": "Equipment",
                          "display_name": "Equipment",
                          "image_file_name": "equipment.jpg",
                          "face_down": false
                        },
                        "playable_stats": {
                          "basic_cast_abilities": [{"id": "33333333-3333-3333-3333-333333333333", "value": "Cast"}],
                          "basic_mana_abilities": [],
                          "basic_play_abilities": [],
                          "other": []
                        },
                        "right_split_type_line": "Sorcery",
                        "rules": ["Hidden rules text"],
                        "permanent": {
                          "attached_controller_differs": true,
                          "attached_to_permanent": true,
                          "cloaked": true,
                          "controlled": true,
                          "copy": false,
                          "damage": 3,
                          "disguised": true,
                          "flipped": false,
                          "manifested": true,
                          "morphed": false,
                          "mutated": true,
                          "phased_in": true,
                          "summoning_sickness": false,
                          "tapped": true,
                          "attached_to_uuid": "cccccccc-cccc-cccc-cccc-cccccccccccc",
                          "attachment_uuids": ["dddddddd-dddd-dddd-dddd-dddddddddddd"],
                          "mutate_view": {
                            "id": "11111111-1111-1111-1111-111111111111",
                            "name": "Mutated host"
                          },
                          "name_controller": "Alice",
                          "name_owner": "Bob"
                        },
                        "counters": [{"count": 2, "name": "+1/+1"}]
                      }
                    }
                  ],
                  "graveyard": {"entries": [{"key_uuid": "cccccccc-cccc-cccc-cccc-cccccccccccc", "card": {"name": "Grizzly Bears"}}]},
                  "exile": {"entries": []},
                  "command_list": {"entries": [{
                    "node": "NodeId(20)",
                    "class_name": "mage.view.CommanderView",
                    "id": "dddddddd-dddd-dddd-dddd-dddddddddddd",
                    "name": "Commander",
                    "card_view": {"name": "Commander", "display_name": "Commander"},
                    "rules": ["You can cast your commander from the command zone."]
                  }]},
                  "mana_pool": {"white": 1, "blue": 2, "black": 0, "red": 0, "green": 1, "colorless": 1}
                }
              ]
            }
            """
        ))

        let snapshot = try! XCTUnwrap(state.gameSnapshot)
        let player = try! XCTUnwrap(snapshot.playerViews?.first ?? nil)
        let permanentEntry = try! XCTUnwrap(player.battlefieldPermanents?.first ?? nil)
        let permanent = try! XCTUnwrap(permanentEntry.card)
        let stackEntry = try! XCTUnwrap(snapshot.stack?.entries?.first ?? nil)
        let stackCard = try! XCTUnwrap(stackEntry.card)

        XCTAssertEqual(snapshot.turn, 8)
        XCTAssertEqual(snapshot.phase, "COMBAT")
        XCTAssertEqual(stackCard.displayFullName, "Counterspell")
        XCTAssertEqual(stackCard.manaCostLeft?.compactMap { $0 }, ["U", "U"])
        XCTAssertEqual(permanent.className, "mage.view.CardView")
        XCTAssertEqual(permanent.displayName, "Hidden commander")
        XCTAssertEqual(permanent.displayFullName, "Hidden commander identity")
        XCTAssertEqual(permanent.alternateName, "Masked commander")
        XCTAssertEqual(permanent.manaValue, 7)
        XCTAssertEqual(permanent.manaCostLeftStr?.compactMap { $0 }, ["3", "W", "W"])
        XCTAssertEqual(permanent.zone, "BATTLEFIELD")
        XCTAssertEqual(permanent.rarity, "MYTHIC")
        XCTAssertEqual(permanent.abilityType, "ACTIVATED")
        XCTAssertEqual(permanent.mageObjectType, "PERMANENT")
        XCTAssertEqual(permanent.frameStyle, "MODERN")
        XCTAssertEqual(permanent.cardNumber, "001")
        XCTAssertEqual(permanent.expansionSetCode, "TST")
        XCTAssertEqual(permanent.imageFileName, "TST-001.jpg")
        XCTAssertEqual(permanent.imageNumber, 1)
        XCTAssertEqual(permanent.gameObject, true)
        XCTAssertEqual(permanent.isChoosable, false)
        XCTAssertEqual(permanent.isSelected, true)
        XCTAssertEqual(permanent.usesVariousArt, true)
        XCTAssertEqual(permanent.canAttack, false)
        XCTAssertEqual(permanent.canBlock, true)
        XCTAssertEqual(permanent.isToken, false)
        XCTAssertEqual(permanent.isAbility, false)
        XCTAssertEqual(permanent.controlledByOwner, false)
        XCTAssertEqual(permanent.extraDeckCard, false)
        XCTAssertEqual(permanent.faceDown, true)
        XCTAssertEqual(permanent.hideInfo, true)
        XCTAssertEqual(permanent.inViewerOnly, false)
        XCTAssertEqual(permanent.isDoubleFacedCard, false)
        XCTAssertEqual(permanent.isSplitCard, false)
        XCTAssertEqual(permanent.originalIsCopy, false)
        XCTAssertEqual(permanent.paid, true)
        XCTAssertEqual(permanent.transformable, true)
        XCTAssertEqual(permanent.transformed, false)
        XCTAssertEqual(permanent.originalColorIdentity, "W")
        XCTAssertEqual(permanent.pairedCardUUID, "eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee")
        XCTAssertEqual(permanent.parentIdUUID, "ffffffff-ffff-ffff-ffff-ffffffffffff")
        XCTAssertEqual(permanent.bandedCardUUIDs?.first ?? nil, "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
        XCTAssertEqual(permanent.targetUUIDs?.first ?? nil, "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")
        XCTAssertEqual(permanent.leftSplitCostsStr?.compactMap { $0 }, ["W"])
        XCTAssertEqual(permanent.leftSplitName, "Day")
        XCTAssertEqual(permanent.rightSplitCostsStr?.compactMap { $0 }, ["2", "B"])
        XCTAssertEqual(permanent.rightSplitName, "Night")
        XCTAssertEqual(permanent.abilitySourceName, "Equipment source")
        XCTAssertEqual(permanent.abilitySourceCard?.id, "22222222-2222-2222-2222-222222222222")
        XCTAssertEqual(permanent.abilitySourceCard?.name, "Equipment")
        XCTAssertEqual(permanent.abilitySourceCard?.displayName, "Equipment")
        XCTAssertEqual(permanent.abilitySourceCard?.imageFileName, "equipment.jpg")
        XCTAssertEqual(permanent.abilitySourceCard?.faceDown, false)
        let castAbility = try! XCTUnwrap(permanent.playableStats?.basicCastAbilities?.first ?? nil)
        XCTAssertEqual(castAbility.id, "33333333-3333-3333-3333-333333333333")
        XCTAssertEqual(castAbility.value, "Cast")
        XCTAssertEqual(permanent.power, "7")
        XCTAssertEqual(permanent.toughness, "7")
        XCTAssertEqual(permanent.loyalty, "4")
        XCTAssertEqual(permanent.defense, "6")
        XCTAssertEqual(permanent.permanent?.attachedControllerDiffers, true)
        XCTAssertEqual(permanent.permanent?.attachedToPermanent, true)
        XCTAssertEqual(permanent.permanent?.cloaked, true)
        XCTAssertEqual(permanent.permanent?.controlled, true)
        XCTAssertEqual(permanent.permanent?.copy, false)
        XCTAssertEqual(permanent.permanent?.damage, 3)
        XCTAssertEqual(permanent.permanent?.disguised, true)
        XCTAssertEqual(permanent.permanent?.manifested, true)
        XCTAssertEqual(permanent.permanent?.mutated, true)
        XCTAssertEqual(permanent.permanent?.phasedIn, true)
        XCTAssertEqual(permanent.permanent?.summoningSickness, false)
        XCTAssertEqual(permanent.permanent?.tapped, true)
        XCTAssertEqual(permanent.permanent?.attachedToUUID, "cccccccc-cccc-cccc-cccc-cccccccccccc")
        XCTAssertEqual(permanent.permanent?.attachmentUUIDs?.first ?? nil, "dddddddd-dddd-dddd-dddd-dddddddddddd")
        XCTAssertEqual(permanent.permanent?.mutateView?.id, "11111111-1111-1111-1111-111111111111")
        XCTAssertEqual(permanent.permanent?.mutateView?.name, "Mutated host")
        XCTAssertEqual(permanent.permanent?.nameController, "Alice")
        XCTAssertEqual(permanent.permanent?.nameOwner, "Bob")
        XCTAssertEqual(permanent.counters?.compactMap { $0 }.first?.count, 2)
        XCTAssertEqual(player.graveyard?.entries?.count, 1)
        XCTAssertEqual(player.exile?.entries?.count, 0)
        XCTAssertEqual(player.commandList?.entries?.count, 1)
        let commandObject = try! XCTUnwrap(player.commandList?.entries?.first ?? nil)
        XCTAssertEqual(commandObject.name, "Commander")
        XCTAssertEqual(commandObject.cardView?.displayName, "Commander")
        XCTAssertEqual(commandObject.rules?.first ?? nil, "You can cast your commander from the command zone.")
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
              "draft_pick_view": {
                "picking": true,
                "timeout": 30,
                "booster": {"entries": [
                  {"key_uuid": "aaaaaaaa-1111-2222-3333-444444444444",
                   "card": {"id": "bbbbbbbb-1111-2222-3333-444444444444",
                            "card_number": "123",
                            "expansion_set_code": "MKM",
                            "is_choosable": true}}
                ]},
                "pick_suggests": [
                  {"rank": 1,
                   "card_id": "bbbbbbbb-1111-2222-3333-444444444444",
                   "info": "Best pick",
                   "source": "ranker"}
                ],
                "picks": {"entries": [
                  {"key_uuid": "cccccccc-1111-2222-3333-444444444444",
                   "card": {"id": "dddddddd-1111-2222-3333-444444444444",
                            "is_selected": true}}
                ]}
              }
            }
            """
        ))

        XCTAssertEqual(state.phase, .draft)
        XCTAssertEqual(state.draftSnapshot?.draftView?.boosterNum, 2)
        XCTAssertEqual(state.draftSnapshot?.draftView?.cardNum, 5)
        XCTAssertEqual(state.draftSnapshot?.draftView?.players?.compactMap { $0 }, ["Alice", "Bob"])
        XCTAssertEqual(state.draftSnapshot?.draftPickView?.picking, true)
        XCTAssertEqual(state.draftSnapshot?.draftPickView?.timeout, 30)
        let draftPick = try! XCTUnwrap(state.draftSnapshot?.draftPickView)
        let boosterEntry = try! XCTUnwrap(draftPick.booster?.entries?.first ?? nil)
        let pickedEntry = try! XCTUnwrap(draftPick.picks?.entries?.first ?? nil)
        XCTAssertEqual(boosterEntry.keyUUID, "aaaaaaaa-1111-2222-3333-444444444444")
        XCTAssertEqual(boosterEntry.card?.id, "bbbbbbbb-1111-2222-3333-444444444444")
        XCTAssertEqual(boosterEntry.card?.cardNumber, "123")
        XCTAssertEqual(boosterEntry.card?.expansionSetCode, "MKM")
        XCTAssertEqual(boosterEntry.card?.isChoosable, true)
        let suggestion = try! XCTUnwrap(draftPick.pickSuggests?.first ?? nil)
        XCTAssertEqual(suggestion.rank, 1)
        XCTAssertEqual(suggestion.cardId, "bbbbbbbb-1111-2222-3333-444444444444")
        XCTAssertEqual(suggestion.info, "Best pick")
        XCTAssertEqual(suggestion.source, "ranker")
        XCTAssertEqual(pickedEntry.card?.isSelected, true)
    }

    func testReplayGameEventExposesTypedGameReferenceAndClearsOnReplayDone() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 10,
            method: "REPLAY_GAME",
            kind: "table.replay_game",
            objectID: "12345678-9abc-def0-0fed-cba987654321"
        ))

        XCTAssertEqual(state.phase, .replay)
        XCTAssertEqual(
            state.replayGameReference?.gameID,
            "12345678-9abc-def0-0fed-cba987654321"
        )

        state.consume(event(id: 11, method: "REPLAY_DONE", kind: "table.replay_done"))
        XCTAssertEqual(state.phase, .lobby)
        XCTAssertNil(state.replayGameReference)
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
        state.consume(event(
            id: 1,
            method: "START_GAME",
            kind: "table.start_game",
            objectID: "game-1"
        ))
        XCTAssertEqual(state.phase, .startingGame)
        XCTAssertNil(state.gameSnapshot)

        state.consume(event(
            id: 2,
            method: "GAME_INIT",
            kind: "table.game_init",
            objectID: "game-1",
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
            objectID: "game-1",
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

        state.consume(event(
            id: 2,
            method: "START_GAME",
            kind: "table.start_game",
            objectID: "game-1"
        ))

        XCTAssertEqual(state.phase, .game)
        XCTAssertEqual(state.gameSnapshot?.turn, 7)
        XCTAssertEqual(state.gameSnapshot?.playerViews?.compactMap { $0?.name }, ["Alice", "Bob"])
    }

    func testStartGameForDifferentGameDoesNotKeepPreviousSnapshot() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 1,
            method: "GAME_INIT",
            kind: "table.game_init",
            objectID: "game-1",
            payload: #"{ "type": "game_snapshot", "turn": 7 }"#
        ))

        XCTAssertEqual(state.phase, .game)
        XCTAssertEqual(state.gameSnapshot?.turn, 7)

        state.consume(event(
            id: 2,
            method: "START_GAME",
            kind: "table.start_game",
            objectID: "game-2"
        ))

        XCTAssertEqual(state.phase, .startingGame)
        XCTAssertNil(state.gameSnapshot)
    }

    func testPersonalGameInformationKeepsMessageAndTypedGameView() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 9,
            method: "GAME_INFORM_PERSONAL",
            kind: "message.personal_game_information",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "message": "Your opponent has conceded priority.",
              "game_view": {
                "type": "game_snapshot",
                "turn": 12,
                "phase": "COMBAT",
                "active_player_name": "Alice"
              }
            }
            """
        ))

        XCTAssertEqual(state.latestPersonalGameInformation?.messageID, 9)
        XCTAssertEqual(
            state.latestPersonalGameInformation?.gameID,
            "12345678-1234-5678-9abc-def012345678"
        )
        XCTAssertEqual(
            state.latestPersonalGameInformation?.message,
            "Your opponent has conceded priority."
        )
        XCTAssertEqual(state.latestPersonalGameInformation?.gameView?.turn, 12)
        XCTAssertEqual(state.latestPersonalGameInformation?.gameView?.phase, "COMBAT")
        XCTAssertEqual(state.latestPersonalGameInformation?.gameView?.activePlayerName, "Alice")

        state.prepareForRestoredSession()
        XCTAssertNil(state.latestPersonalGameInformation)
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

    func testMultiAmountPromptDecodesEntryBoundsDefaultsAndCancelOptions() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 64,
            method: "GAME_GET_MULTI_AMOUNT",
            kind: "prompt.get_multi_amount",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "min": 3,
              "max": 9,
              "multi_amount_messages": [
                {
                  "default_value": 2,
                  "min": 0,
                  "max": 4,
                  "message": "Red mana"
                },
                {
                  "default_value": 3,
                  "min": 1,
                  "max": 5,
                  "message": "Green mana"
                }
              ],
              "options_entries": [
                {"key_text": "title", "value_string": "Choose mana"},
                {"key_text": "header", "value_string": "Distribute the mana"},
                {"key_text": "canCancel", "value_boolean": true}
              ]
            }
            """
        ))

        let prompt = state.latestPrompt
        XCTAssertEqual(prompt?.kind, "prompt.get_multi_amount")
        XCTAssertEqual(prompt?.minimum, 3)
        XCTAssertEqual(prompt?.maximum, 9)
        XCTAssertEqual(prompt?.title, "Choose mana")
        XCTAssertEqual(prompt?.header, "Distribute the mana")
        XCTAssertEqual(prompt?.canCancel, true)
        XCTAssertTrue(prompt?.supportsMultiAmountResponse == true)
        XCTAssertEqual(prompt?.multiAmountMessages.count, 2)
        XCTAssertEqual(prompt?.multiAmountMessages[0].index, 0)
        XCTAssertEqual(prompt?.multiAmountMessages[0].message, "Red mana")
        XCTAssertEqual(prompt?.multiAmountMessages[0].minimum, 0)
        XCTAssertEqual(prompt?.multiAmountMessages[0].maximum, 4)
        XCTAssertEqual(prompt?.multiAmountMessages[0].defaultValue, 2)
        XCTAssertEqual(prompt?.multiAmountMessages[1].message, "Green mana")
        XCTAssertEqual(prompt?.multiAmountMessages[1].minimum, 1)
        XCTAssertEqual(prompt?.multiAmountMessages[1].maximum, 5)
        XCTAssertEqual(prompt?.multiAmountMessages[1].defaultValue, 3)
    }

    func testMultiAmountPromptRejectsInvalidEntriesTotalsAndMissingGameID() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 69,
            method: "GAME_GET_MULTI_AMOUNT",
            kind: "prompt.get_multi_amount",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "min": 0,
              "max": 9,
              "multi_amount_messages": [
                {"default_value": 8, "min": 0, "max": 4, "message": "Invalid default"}
              ]
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.supportsMultiAmountResponse ?? true)

        state.consume(event(
            id: 70,
            method: "GAME_GET_MULTI_AMOUNT",
            kind: "prompt.get_multi_amount",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "min": 9,
              "max": 2,
              "multi_amount_messages": [
                {"default_value": 2, "min": 0, "max": 4, "message": "Red"}
              ]
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.supportsMultiAmountResponse ?? true)

        state.consume(event(
            id: 71,
            method: "GAME_GET_MULTI_AMOUNT",
            kind: "prompt.get_multi_amount",
            payload: """
            {
              "type": "game_message",
              "min": 0,
              "max": 9,
              "multi_amount_messages": [
                {"default_value": 2, "min": 0, "max": 4, "message": "Red"}
              ]
            }
            """
        ))
        XCTAssertNil(state.latestPrompt?.gameID)
        XCTAssertFalse(state.latestPrompt?.supportsMultiAmountResponse ?? true)
    }

    func testPileChoicePromptDecodesBothCardListsAndHidesFaceDownNames() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 62,
            method: "GAME_CHOOSE_PILE",
            kind: "prompt.choose_pile",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "message": "Choose a pile",
              "cards_view1": {
                "entries": [
                  {
                    "key_uuid": "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001",
                    "card": {
                      "name": "Forest",
                      "display_name": "Forest",
                      "card_number": "277",
                      "expansion_set_code": "M21"
                    }
                  }
                ]
              },
              "cards_view2": {
                "entries": [
                  {
                    "key_uuid": "bbbbbbbb-cccc-dddd-eeee-ffff00000002",
                    "card": {
                      "name": "Island",
                      "display_name": "Island",
                      "face_down": true
                    }
                  }
                ]
              }
            }
            """
        ))

        let prompt = state.latestPrompt
        XCTAssertEqual(prompt?.kind, "prompt.choose_pile")
        XCTAssertEqual(prompt?.message, "Choose a pile")
        XCTAssertTrue(prompt?.supportsPileResponse == true)
        XCTAssertEqual(prompt?.pile1?.count, 1)
        XCTAssertEqual(prompt?.pile1?.first?.id, "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001")
        XCTAssertEqual(prompt?.pile1?.first?.displayName, "Forest")
        XCTAssertEqual(prompt?.pile1?.first?.cardNumber, "277")
        XCTAssertEqual(prompt?.pile1?.first?.expansionSetCode, "M21")
        XCTAssertEqual(prompt?.pile2?.first?.id, "bbbbbbbb-cccc-dddd-eeee-ffff00000002")
        XCTAssertNil(prompt?.pile2?.first?.name)
        XCTAssertEqual(prompt?.pile2?.first?.displayName, "Face-down card")
    }

    func testPileChoicePromptRequiresBothPileViewsAndValidGameID() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 63,
            method: "GAME_CHOOSE_PILE",
            kind: "prompt.choose_pile",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "cards_view1": {"entries": []}
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.supportsPileResponse ?? true)

        state.consume(event(
            id: 64,
            method: "GAME_CHOOSE_PILE",
            kind: "prompt.choose_pile",
            payload: """
            {
              "type": "game_message",
              "cards_view1": {"entries": []},
              "cards_view2": {"entries": []}
            }
            """
        ))
        XCTAssertNil(state.latestPrompt?.gameID)
        XCTAssertFalse(state.latestPrompt?.supportsPileResponse ?? true)
    }

    func testGameSelectDecodesOnlyAdvertisedAttackersAndSpecialAction() {
        let attackerID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let unlistedID = "bbbbbbbb-cccc-dddd-eeee-ffff00000002"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 85,
            method: "GAME_SELECT",
            kind: "prompt.select",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "game_view_typed": {
                "player_views": [
                  {
                    "battlefield_permanents": [
                      {"key_uuid": "\(attackerID)", "card": {"display_name": "Grizzly Bears", "is_selected": true}},
                      {"key_uuid": "\(unlistedID)", "card": {"display_name": "Forest"}}
                    ]
                  }
                ]
              },
              "options_entries": [
                {"key_text": "possibleAttackers", "value_uuids": ["\(attackerID)"]},
                {"key_text": "specialButton", "value_string": "All attack"}
              ]
            }
            """
        ))

        let prompt = state.latestPrompt
        XCTAssertTrue(prompt?.supportsSelectionResponse == true)
        XCTAssertEqual(prompt?.selectionKind, .attackers)
        XCTAssertTrue(prompt?.selectionOptionsComplete == true)
        XCTAssertEqual(prompt?.selectionOptions.map(\.id), [attackerID])
        XCTAssertEqual(prompt?.selectionOptions.first?.label, "Grizzly Bears")
        XCTAssertEqual(prompt?.selectionOptions.first?.isSelected, true)
        XCTAssertEqual(prompt?.selectionSpecialLabel, "All attack")
    }

    func testGameSelectDecodesBlockersWithoutAttackerSpecialAction() {
        let blockerID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 86,
            method: "GAME_SELECT",
            kind: "prompt.select",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "game_view_typed": {
                "player_views": [
                  {
                    "battlefield_permanents": [
                      {"key_uuid": "\(blockerID)", "card": {"display_full_name": "Llanowar Elves"}}
                    ]
                  }
                ]
              },
              "options_entries": [
                {"key_text": "possibleBlockers", "value_uuids": ["\(blockerID)"]},
                {"key_text": "specialButton", "value_string": "Unexpected action"}
              ]
            }
            """
        ))

        let prompt = state.latestPrompt
        XCTAssertTrue(prompt?.supportsSelectionResponse == true)
        XCTAssertEqual(prompt?.selectionKind, .blockers)
        XCTAssertEqual(prompt?.selectionOptions.map(\.id), [blockerID])
        XCTAssertEqual(prompt?.selectionOptions.first?.label, "Llanowar Elves")
        XCTAssertNil(prompt?.selectionSpecialLabel)
    }

    func testGameSelectRejectsUnknownOrAmbiguousSelectionKinds() {
        let id = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 87,
            method: "GAME_SELECT",
            kind: "prompt.select",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "options_entries": [
                {"key_text": "possibleAttackers", "value_uuids": ["\(id)"]},
                {"key_text": "possibleBlockers", "value_uuids": ["\(id)"]}
              ]
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.supportsSelectionResponse ?? true)

        state.consume(event(
            id: 88,
            method: "GAME_SELECT",
            kind: "prompt.select",
            objectID: "invalid-game-id",
            payload: """
            {
              "type": "game_message",
              "options_entries": [
                {"key_text": "possibleAttackers", "value_uuids": ["\(id)"]}
              ]
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.supportsSelectionResponse ?? true)
    }

    func testGameSelectDisablesCandidateButtonsWhenUUIDListContainsMalformedEntries() {
        let validID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 90,
            method: "GAME_SELECT",
            kind: "prompt.select",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "game_view_typed": {
                "player_views": [
                  {
                    "battlefield_permanents": [
                      {"key_uuid": "\(validID)", "card": {"display_name": "Grizzly Bears"}}
                    ]
                  }
                ]
              },
              "options_entries": [
                {"key_text": "possibleAttackers", "value_uuids": ["\(validID)", null]}
              ]
            }
            """
        ))

        XCTAssertTrue(state.latestPrompt?.supportsSelectionResponse == true)
        XCTAssertFalse(state.latestPrompt?.selectionOptionsComplete ?? true)
        XCTAssertEqual(state.latestPrompt?.selectionOptions.map(\.id), [validID])
    }

    func testTargetAndAttackerSelectionStateTracksServerToggleCallbacks() {
        let targetID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let attackerID = "bbbbbbbb-cccc-dddd-eeee-ffff00000002"
        let gameID = "12345678-1234-5678-9abc-def012345678"
        var state = XMageSessionClientState()

        state.consume(event(
            id: 91,
            method: "GAME_TARGET",
            kind: "prompt.target",
            objectID: gameID,
            payload: """
            {
              "type": "game_message",
              "flag": true,
              "cards_view1_typed": {
                "entries": [
                  {"key_uuid": "\(targetID)", "card": {"display_name": "Grizzly Bears"}}
                ]
              },
              "options_entries": [
                {"key_text": "possibleTargets", "value_uuids": ["\(targetID)"]},
                {"key_text": "chosenTargets", "value_uuids": []}
              ]
            }
            """
        ))
        XCTAssertEqual(state.latestPrompt?.targetOptions.map(\.id), [targetID])
        XCTAssertEqual(state.latestPrompt?.targetOptions.map(\.isSelected), [false])

        state.consume(event(
            id: 92,
            method: "GAME_TARGET",
            kind: "prompt.target",
            objectID: gameID,
            payload: """
            {
              "type": "game_message",
              "flag": false,
              "cards_view1_typed": {
                "entries": [
                  {"key_uuid": "\(targetID)", "card": {"display_name": "Grizzly Bears", "is_selected": true}}
                ]
              },
              "options_entries": [
                {"key_text": "possibleTargets", "value_uuids": ["\(targetID)"]},
                {"key_text": "chosenTargets", "value_uuids": ["\(targetID)"]},
                {"key_text": "UI.right.btn.text", "value_string": "Done"}
              ]
            }
            """
        ))
        XCTAssertTrue(state.latestPrompt?.targetCanFinishSelection == true)
        XCTAssertEqual(state.latestPrompt?.targetOptions.map(\.isSelected), [true])

        state.consume(event(
            id: 93,
            method: "GAME_SELECT",
            kind: "prompt.select",
            objectID: gameID,
            payload: """
            {
              "type": "game_message",
              "game_view_typed": {
                "player_views": [
                  {"battlefield_permanents": [
                    {"key_uuid": "\(attackerID)", "card": {"display_name": "Grizzly Bears"}}
                  ]}
                ]
              },
              "options_entries": [
                {"key_text": "possibleAttackers", "value_uuids": ["\(attackerID)"]}
              ]
            }
            """
        ))
        XCTAssertEqual(state.latestPrompt?.selectionKind, .attackers)
        XCTAssertEqual(state.latestPrompt?.selectionOptions.map(\.isSelected), [false])

        state.consume(event(
            id: 94,
            method: "GAME_SELECT",
            kind: "prompt.select",
            objectID: gameID,
            payload: """
            {
              "type": "game_message",
              "game_view_typed": {
                "player_views": [
                  {"battlefield_permanents": [
                    {"key_uuid": "\(attackerID)", "card": {"display_name": "Grizzly Bears", "is_selected": true}}
                  ]}
                ]
              },
              "options_entries": [
                {"key_text": "possibleAttackers", "value_uuids": ["\(attackerID)"]}
              ]
            }
            """
        ))
        XCTAssertEqual(state.latestPrompt?.selectionKind, .attackers)
        XCTAssertEqual(state.latestPrompt?.selectionOptions.map(\.isSelected), [true])
    }

    func testTargetPromptDecodesAdvertisedAndAlreadySelectedCardTargets() {
        let firstID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let selectedID = "bbbbbbbb-cccc-dddd-eeee-ffff00000002"
        let unadvertisedID = "cccccccc-dddd-eeee-ffff-000000000003"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 81,
            method: "GAME_TARGET",
            kind: "prompt.target",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "message": "Choose targets",
              "flag": false,
              "cards_view1_typed": {
                "entries": [
                  {"key_uuid": "\(firstID)", "card": {"display_name": "Forest"}},
                  {"key_uuid": "\(selectedID)", "card": {"display_name": "Mountain", "is_selected": true}},
                  {"key_uuid": "\(unadvertisedID)", "card": {"display_name": "Island"}}
                ]
              },
              "options_entries": [
                {"key_text": "possibleTargets", "value_uuids": ["\(firstID)"]},
                {"key_text": "chosenTargets", "value_uuids": ["\(selectedID)"]},
                {"key_text": "UI.right.btn.text", "value_string": "Done"}
              ]
            }
            """
        ))

        let prompt = state.latestPrompt
        XCTAssertTrue(prompt?.supportsTargetResponse == true)
        XCTAssertTrue(prompt?.targetOptionsComplete == true)
        XCTAssertTrue(prompt?.targetCanFinishSelection == true)
        XCTAssertEqual(prompt?.targetFinishLabel, "Done")
        XCTAssertEqual(prompt?.targetOptions.map(\.id), [firstID, selectedID])
        XCTAssertEqual(prompt?.targetOptions.map(\.label), ["Forest", "Mountain"])
        XCTAssertEqual(prompt?.targetOptions.map(\.isSelected), [false, true])
    }

    func testTargetPromptDeduplicatesUUIDsAcrossServerCandidateSourcesCaseInsensitively() {
        let targetID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        let uppercaseID = targetID.uppercased()
        var state = XMageSessionClientState()
        state.consume(event(
            id: 805,
            method: "GAME_TARGET",
            kind: "prompt.target",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "flag": false,
              "target_ids": ["\(targetID)"],
              "cards_view1_typed": {
                "entries": [
                  {"key_uuid": "\(targetID)", "card": {"display_name": "Forest"}}
                ]
              },
              "options_entries": [
                {"key_text": "possibleTargets", "value_uuids": ["\(uppercaseID)"]},
                {"key_text": "chosenTargets", "value_uuids": ["\(uppercaseID)"]}
              ]
            }
            """
        ))

        let prompt = state.latestPrompt
        XCTAssertTrue(prompt?.supportsTargetResponse == true)
        XCTAssertTrue(prompt?.targetOptionsComplete == true)
        XCTAssertEqual(prompt?.targetOptions.count, 1)
        XCTAssertEqual(prompt?.targetOptions.first?.id, targetID)
        XCTAssertEqual(prompt?.targetOptions.first?.isSelected, true)
    }

    func testTargetPromptResolvesPlayerTargetsFromTypedGameSnapshot() {
        let playerID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 82,
            method: "GAME_TARGET",
            kind: "prompt.target",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "flag": true,
              "target_ids": ["\(playerID)"],
              "game_view_typed": {
                "player_views": [
                  {"player_id_uuid": "\(playerID)", "name": "Opponent"}
                ]
              }
            }
            """
        ))

        let prompt = state.latestPrompt
        XCTAssertTrue(prompt?.supportsTargetResponse == true)
        XCTAssertTrue(prompt?.targetOptionsComplete == true)
        XCTAssertFalse(prompt?.targetCanFinishSelection ?? true)
        XCTAssertEqual(prompt?.targetOptions.map(\.id), [playerID])
        XCTAssertEqual(prompt?.targetOptions.first?.label, "Player: Opponent")
    }

    func testTargetPromptRejectsUnidentifiedCandidatesAndInvalidGameIDs() {
        let unknownID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 83,
            method: "GAME_TARGET",
            kind: "prompt.target",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "flag": true,
              "target_ids": ["\(unknownID)"]
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.targetOptionsComplete ?? true)
        XCTAssertFalse(state.latestPrompt?.supportsTargetResponse ?? true)

        state.consume(event(
            id: 84,
            method: "GAME_TARGET",
            kind: "prompt.target",
            objectID: "not-a-game-uuid",
            payload: """
            {
              "type": "game_message",
              "flag": false
            }
            """
        ))
        XCTAssertTrue(state.latestPrompt?.targetCanFinishSelection == true)
        XCTAssertFalse(state.latestPrompt?.supportsTargetResponse ?? true)
    }

    func testTargetPromptRejectsMalformedCandidateUUIDs() {
        let validID = "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"
        var state = XMageSessionClientState()
        state.consume(event(
            id: 89,
            method: "GAME_TARGET",
            kind: "prompt.target",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "flag": true,
              "target_ids": ["\(validID)", null],
              "cards_view1_typed": {
                "entries": [
                  {"key_uuid": "\(validID)", "card": {"display_name": "Forest"}}
                ]
              }
            }
            """
        ))

        XCTAssertEqual(state.latestPrompt?.targetOptions.map(\.id), [validID])
        XCTAssertFalse(state.latestPrompt?.targetOptionsComplete ?? true)
        XCTAssertFalse(state.latestPrompt?.supportsTargetResponse ?? true)
    }

    func testChoicePromptDecodesChosenFlagsAndMetadataMaps() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 91,
            method: "GAME_CHOOSE_CHOICE",
            kind: "prompt.choice",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "message": "Choose one",
              "choice": {
                "message": "Choose one",
                "required": true,
                "chosen_normal": true,
                "chosen_special": false,
                "choices": ["Draw", "Discard"],
                "sort_data": [
                  {"key_text": "left", "value_integer": 4}
                ],
                "hint_data": [
                  {"key_text": "specialHint", "value_strings": ["Choose wisely", null]}
                ]
              }
            }
            """
        ))

        let choice = state.latestPrompt?.choice
        XCTAssertEqual(choice?.chosenNormal, true)
        XCTAssertEqual(choice?.chosenSpecial, false)
        XCTAssertEqual(choice?.sortData.first?.key, "left")
        XCTAssertEqual(choice?.sortData.first?.integerValue, 4)
        XCTAssertEqual(choice?.hintData.first?.key, "specialHint")
        XCTAssertEqual(
            choice?.hintData.first?.stringValues ?? [],
            ["Choose wisely", nil]
        )
    }

    func testGeneralChoicePromptDecodesSimpleAndKeyedChoicesAndSpecialRules() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 61,
            method: "GAME_CHOOSE_CHOICE",
            kind: "prompt.choose_choice",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "message": "Choose a mode",
              "choice": {
                "class_name": "mage.choices.ChoiceImpl",
                "message": "Choose a mode",
                "sub_message": "You may choose an optional action.",
                "required": false,
                "selected_choice": "Draw a card",
                "selected_choice_key": "draw",
                "choices": ["Draw a card", "Discard a card"],
                "key_choices": [],
                "search_enabled": true,
                "search_text": "Search modes",
                "hint_type": "TEXT",
                "special_enabled": true,
                "special_can_be_empty": true,
                "special_text": "Special",
                "special_hint": "Choose a special action",
                "mana_color_choice": false
              }
            }
            """
        ))

        let simplePrompt = state.latestPrompt
        XCTAssertEqual(simplePrompt?.kind, "prompt.choose_choice")
        XCTAssertTrue(simplePrompt?.supportsChoiceResponse == true)
        XCTAssertEqual(simplePrompt?.choice?.className, "mage.choices.ChoiceImpl")
        XCTAssertEqual(simplePrompt?.choice?.message, "Choose a mode")
        XCTAssertEqual(simplePrompt?.choice?.subMessage, "You may choose an optional action.")
        XCTAssertEqual(simplePrompt?.choice?.required, false)
        XCTAssertEqual(simplePrompt?.choice?.selectedChoice, "Draw a card")
        XCTAssertEqual(simplePrompt?.choice?.selectedChoiceKey, "draw")
        XCTAssertEqual(simplePrompt?.choice?.options.map(\.label), ["Draw a card", "Discard a card"])
        XCTAssertEqual(simplePrompt?.choice?.options.map(\.responseValue), ["Draw a card", "Discard a card"])
        XCTAssertFalse(simplePrompt?.choice?.isKeyChoice ?? true)
        XCTAssertTrue(simplePrompt?.choice?.searchEnabled == true)
        XCTAssertEqual(simplePrompt?.choice?.searchText, "Search modes")
        XCTAssertTrue(simplePrompt?.choice?.specialEnabled == true)
        XCTAssertTrue(simplePrompt?.choice?.specialCanBeEmpty == true)
        XCTAssertEqual(simplePrompt?.choice?.specialText, "Special")
        XCTAssertEqual(simplePrompt?.choice?.specialHint, "Choose a special action")

        state.consume(event(
            id: 62,
            method: "GAME_CHOOSE_CHOICE",
            kind: "prompt.choose_choice",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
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
                "special_enabled": false,
                "special_can_be_empty": false
              }
            }
            """
        ))
        let keyedPrompt = state.latestPrompt
        XCTAssertTrue(keyedPrompt?.supportsChoiceResponse == true)
        XCTAssertTrue(keyedPrompt?.choice?.isKeyChoice == true)
        XCTAssertEqual(keyedPrompt?.choice?.options.map(\.label), ["Left option", "Right option"])
        XCTAssertEqual(keyedPrompt?.choice?.options.map(\.responseValue), ["left", "right"])
        XCTAssertFalse(keyedPrompt?.choice?.canCancel ?? true)
    }

    func testEmptyOptionalChoiceStillSupportsStockCancellation() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 65,
            method: "GAME_CHOOSE_CHOICE",
            kind: "prompt.choose_choice",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "choice": {
                "class_name": "mage.choices.ChoiceImpl",
                "required": false,
                "choices": [],
                "key_choices": [],
                "special_enabled": false,
                "special_can_be_empty": false
              }
            }
            """
        ))
        XCTAssertTrue(state.latestPrompt?.supportsChoiceResponse == true)
        XCTAssertTrue(state.latestPrompt?.choice?.canCancel == true)
        XCTAssertTrue(state.latestPrompt?.choice?.options.isEmpty == true)
    }

    func testGeneralChoicePromptSupportsSpecialEmptyOnlyWhenAdvertised() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 63,
            method: "GAME_CHOOSE_CHOICE",
            kind: "prompt.choose_choice",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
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
            """
        ))
        XCTAssertTrue(state.latestPrompt?.supportsChoiceResponse == true)

        state.consume(event(
            id: 64,
            method: "GAME_CHOOSE_CHOICE",
            kind: "prompt.choose_choice",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "game_message",
              "choice": {
                "class_name": "mage.choices.ChoiceImpl",
                "required": true,
                "choices": [],
                "key_choices": [],
                "special_enabled": true,
                "special_can_be_empty": false
              }
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.supportsChoiceResponse ?? true)
    }

    func testAbilityPickerPromptDecodesAdvertisedUUIDChoices() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 65,
            method: "GAME_CHOOSE_ABILITY",
            kind: "prompt.choose_ability",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "ability_picker",
              "message": "Choose a mode",
              "game_view_node": "NodeId(20)",
              "game_view": {
                "type": "game_snapshot",
                "turn": 17,
                "phase": "COMBAT",
                "step": "DECLARE_ATTACKERS",
                "active_player_name": "Alice",
                "priority_player_name": "Bob",
                "player_views": [
                  {"name": "Alice", "life": 20, "is_active": true},
                  {"name": "Bob", "life": 18, "has_priority": true}
                ]
              },
              "choices_node": "NodeId(1)",
              "choices": [
                {
                  "id_node": "NodeId(2)",
                  "id": "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001",
                  "label_node": "NodeId(3)",
                  "label": "Draw a card"
                },
                {
                  "id_node": "NodeId(4)",
                  "id": "bbbbbbbb-cccc-dddd-eeee-ffff00000002",
                  "label_node": "NodeId(5)",
                  "label": "Create a token"
                }
              ]
            }
            """
        ))

        let prompt = state.latestPrompt
        XCTAssertEqual(prompt?.kind, "prompt.choose_ability")
        XCTAssertEqual(prompt?.message, "Choose a mode")
        XCTAssertTrue(prompt?.supportsAbilityResponse == true)
        XCTAssertEqual(prompt?.abilityChoices.map(\.id), [
            "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001",
            "bbbbbbbb-cccc-dddd-eeee-ffff00000002"
        ])
        XCTAssertEqual(prompt?.abilityChoices.map(\.label), ["Draw a card", "Create a token"])
        XCTAssertEqual(prompt?.gameView?.turn, 17)
        XCTAssertEqual(prompt?.gameView?.phase, "COMBAT")
        XCTAssertEqual(prompt?.gameView?.step, "DECLARE_ATTACKERS")
        XCTAssertEqual(prompt?.gameView?.activePlayerName, "Alice")
        XCTAssertEqual(prompt?.gameView?.priorityPlayerName, "Bob")
        XCTAssertEqual(prompt?.gameView?.playerViews?.compactMap { $0?.name }, ["Alice", "Bob"])
    }

    func testAbilityPickerRejectsMalformedOrDuplicateChoicesAndMissingGameID() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 66,
            method: "GAME_CHOOSE_ABILITY",
            kind: "prompt.choose_ability",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "ability_picker",
              "choices": [
                {"id": "not-a-uuid", "label": "Invalid UUID"}
              ]
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.supportsAbilityResponse ?? true)
        XCTAssertTrue(state.latestPrompt?.abilityChoices.isEmpty ?? false)

        state.consume(event(
            id: 67,
            method: "GAME_CHOOSE_ABILITY",
            kind: "prompt.choose_ability",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: """
            {
              "type": "ability_picker",
              "choices": [
                {"id": "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001", "label": "First"},
                {"id": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEFFFF0001", "label": "Duplicate"}
              ]
            }
            """
        ))
        XCTAssertFalse(state.latestPrompt?.supportsAbilityResponse ?? true)
        XCTAssertTrue(state.latestPrompt?.abilityChoices.isEmpty ?? false)

        state.consume(event(
            id: 68,
            method: "GAME_CHOOSE_ABILITY",
            kind: "prompt.choose_ability",
            payload: """
            {
              "type": "ability_picker",
              "choices": [
                {"id": "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001", "label": "First"}
              ]
            }
            """
        ))
        XCTAssertNil(state.latestPrompt?.gameID)
        XCTAssertFalse(state.latestPrompt?.supportsAbilityResponse ?? true)
    }

    func testPromptIdentityIncludesSessionGenerationWhenCallbackIDIsReused() {
        var state = XMageSessionClientState()
        let callback = event(
            id: 73,
            method: "GAME_ASK",
            kind: "prompt.ask",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: #"{ "type": "game_message", "message": "Keep this hand?" }"#
        )

        state.consume(callback, sessionGeneration: 10)
        let oldPrompt = state.latestPrompt
        XCTAssertEqual(oldPrompt?.sessionGeneration, 10)

        state.prepareForRestoredSession()
        state.consume(callback, sessionGeneration: 11)
        let newPrompt = state.latestPrompt

        XCTAssertEqual(newPrompt?.messageID, oldPrompt?.messageID)
        XCTAssertEqual(newPrompt?.gameID, oldPrompt?.gameID)
        XCTAssertEqual(newPrompt?.sessionGeneration, 11)
        XCTAssertNotEqual(oldPrompt, newPrompt)
    }


    func testOldPromptCannotDismissPromptFromReplacementSession() {
        var state = XMageSessionClientState()
        let callback = event(
            id: 74,
            method: "GAME_ASK",
            kind: "prompt.ask",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: #"{"type":"game_message","message":"Keep this hand?"}"#
        )

        state.consume(callback, sessionGeneration: 10)
        let oldPrompt = state.latestPrompt
        XCTAssertNotNil(oldPrompt)

        state.prepareForRestoredSession()
        state.consume(callback, sessionGeneration: 11)
        let currentPrompt = state.latestPrompt
        XCTAssertNotNil(currentPrompt)

        state.dismissPrompt(oldPrompt!)
        XCTAssertEqual(state.latestPrompt, currentPrompt)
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

    func testDismissPromptOnlyClearsTheMatchingPromptSnapshot() {
        var state = XMageSessionClientState()
        let staleEvent = event(
            id: 70,
            method: "GAME_GET_AMOUNT",
            kind: "prompt.get_amount",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: #"{"type":"game_message","min":0,"max":5}"#
        )
        state.consume(staleEvent)
        let stalePrompt = state.latestPrompt!

        state.consume(event(
            id: 71,
            method: "GAME_GET_AMOUNT",
            kind: "prompt.get_amount",
            objectID: "12345678-1234-5678-9abc-def012345678",
            payload: #"{"type":"game_message","min":0,"max":5}"#
        ))

        state.dismissPrompt(stalePrompt)
        XCTAssertEqual(state.latestPrompt?.messageID, 71)

        let currentPrompt = state.latestPrompt!
        state.dismissPrompt(currentPrompt)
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
              "window_size_ratio": 0.8,
              "game_id": "12345678-90ab-cdef-1234-567890abcdef",
              "match_id": "23456789-0abc-def1-2345-67890abcdef1",
              "related_user_id": "34567890-abcd-ef12-3456-7890abcdef12",
              "room_id": "4567890a-bcde-f123-4567-890abcdef123",
              "table_id": "567890ab-cdef-1234-5678-90abcdef1234",
              "tournament_id": "67890abc-def1-2345-6789-0abcdef12345",
              "related_user_name": "Alice",
              "button1_action": "ADD_PERMISSION_TO_SEE_HAND_CARDS",
              "button1_text": "Join",
              "button2_action": "decline",
              "button2_text": "Decline",
              "button3_text": ""
            }
            """
        ))

        XCTAssertEqual(state.latestPrompt?.title, "Join table?")
        XCTAssertEqual(state.latestPrompt?.message, "Alice invited you")
        XCTAssertEqual(state.latestPrompt?.buttons, ["Join", "Decline"])
        let firstButton = try! XCTUnwrap(state.latestPrompt?.actionButtons.first)
        let secondButton = try! XCTUnwrap(state.latestPrompt?.actionButtons.dropFirst().first)
        XCTAssertEqual(firstButton.index, 1)
        XCTAssertEqual(firstButton.action, "ADD_PERMISSION_TO_SEE_HAND_CARDS")
        XCTAssertEqual(firstButton.text, "Join")
        XCTAssertEqual(secondButton.index, 2)
        XCTAssertEqual(secondButton.action, "decline")
        XCTAssertEqual(secondButton.text, "Decline")
        XCTAssertEqual(state.latestPrompt?.windowSizeRatio, 0.8)
        XCTAssertEqual(state.latestPrompt?.relatedUserName, "Alice")
        XCTAssertEqual(state.latestPrompt?.gameID, "12345678-90ab-cdef-1234-567890abcdef")
        XCTAssertEqual(state.latestPrompt?.matchID, "23456789-0abc-def1-2345-67890abcdef1")
        XCTAssertEqual(state.latestPrompt?.relatedUserID, "34567890-abcd-ef12-3456-7890abcdef12")
        XCTAssertEqual(state.latestPrompt?.roomID, "4567890a-bcde-f123-4567-890abcdef123")
        XCTAssertEqual(state.latestPrompt?.tableID, "567890ab-cdef-1234-5678-90abcdef1234")
        XCTAssertEqual(state.latestPrompt?.tournamentID, "67890abc-def1-2345-6789-0abcdef12345")
    }

    func testGamePromptPreservesSafeGenericOptionValuesAndFlag() {
        var state = XMageSessionClientState()
        state.consume(event(
            id: 8,
            method: "GAME_CHOOSE_CHOICE",
            kind: "prompt.choose_choice",
            payload: """
            {
              "type": "game_message",
              "flag": true,
              "options_entries": [
                {"key_text": "header", "value_class_name": "java.lang.String", "value_string": "Choose a mode"},
                {"key_text": "canCancel", "value_class_name": "java.lang.Boolean", "value_boolean": true},
                {"key_text": "amount", "value_class_name": "java.lang.Integer", "value_integer": 3},
                {"key_text": "hints", "value_strings": ["first", null]},
                {"key_text": "candidates", "value_uuids": ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001", null]}
              ]
            }
            """
        ))

        let prompt = try! XCTUnwrap(state.latestPrompt)
        XCTAssertEqual(prompt.flag, true)
        XCTAssertEqual(prompt.header, "Choose a mode")
        XCTAssertEqual(prompt.optionEntries.count, 5)
        XCTAssertEqual(prompt.optionEntries[0].valueClassName, "java.lang.String")
        XCTAssertEqual(prompt.optionEntries[1].booleanValue, true)
        XCTAssertEqual(prompt.optionEntries[2].integerValue, 3)
        XCTAssertEqual(prompt.optionEntries[3].stringValues?.first ?? nil, "first")
        XCTAssertEqual(prompt.optionEntries[3].stringValues?.count, 2)
        XCTAssertNil(prompt.optionEntries[3].stringValues?.last ?? nil)
        XCTAssertEqual(prompt.optionEntries[4].uuidValues?.first ?? nil, "aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001")
        XCTAssertEqual(prompt.optionEntries[4].uuidValues?.count, 2)
        XCTAssertNil(prompt.optionEntries[4].uuidValues?.last ?? nil)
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
              "additional_info": "Match complete",
              "client_player": {
                "name": "Alice",
                "life": 3,
                "is_human": true,
                "user_data": {
                  "constructed_rating": 1850,
                  "general_rating": 1750,
                  "group_id": 2,
                  "limited_rating": 1650,
                  "match_quit_ratio": 5,
                  "tourney_quit_ratio": 3,
                  "flag_name": "CA",
                  "match_history": "Played 10 matches",
                  "requested_hand_players_node": "NodeId(30)",
                  "requested_hand_players": [
                    {
                      "player_id": "11112222-3333-4444-5555-666677778888",
                      "player_id_node": "NodeId(31)",
                      "requested_player_ids": ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"],
                      "requested_player_ids_node": "NodeId(32)"
                    }
                  ],
                  "tourney_history": "Joined 4 drafts",
                  "user_id_str": "alice"
                }
              },
              "match_view": {
                "is_tournament": false,
                "rated": true,
                "replay_available": true,
                "game_type": "Two Player Duel",
                "deck_type": "Constructed - Freeform",
                "match_id": "12345678-9abc-def0-0fed-cba987654321",
                "match_name": "Evening match",
                "players": "Alice vs Bob",
                "result": "Alice won",
                "table_id": "11112222-3333-4444-5555-666677778888",
                "games": ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"]
              },
              "players": [
                {"name": "Alice", "life": 3, "is_human": true},
                {"name": "Bob", "life": 0, "has_left": true}
              ]
            }
            """
        ))

        XCTAssertEqual(state.phase, .gameOver)
        XCTAssertEqual(state.gameResult?.won, true)
        XCTAssertEqual(state.gameResult?.wins, 2)
        XCTAssertEqual(state.gameResult?.winsNeeded, 2)
        XCTAssertEqual(state.gameResult?.additionalInfo, "Match complete")
        XCTAssertEqual(state.gameResult?.clientPlayer?.name, "Alice")
        XCTAssertEqual(state.gameResult?.clientPlayer?.life, 3)
        XCTAssertEqual(state.gameResult?.clientPlayer?.userData?.constructedRating, 1850)
        XCTAssertEqual(state.gameResult?.clientPlayer?.userData?.groupId, 2)
        XCTAssertEqual(state.gameResult?.clientPlayer?.userData?.requestedHandPlayers?.first?.playerId, "11112222-3333-4444-5555-666677778888")
        XCTAssertEqual(state.gameResult?.clientPlayer?.userData?.requestedHandPlayers?.first?.requestedPlayerIds ?? [], ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"])
        XCTAssertEqual(state.gameResult?.matchView?.matchName, "Evening match")
        XCTAssertEqual(state.gameResult?.matchView?.matchId, "12345678-9abc-def0-0fed-cba987654321")
        XCTAssertEqual(state.gameResult?.matchView?.rated, true)
        XCTAssertEqual(state.gameResult?.matchView?.games ?? [], ["aaaaaaaa-bbbb-cccc-dddd-eeeeffff0001"])
        XCTAssertEqual(state.gameResult?.players?.compactMap { $0?.name }, ["Alice", "Bob"])
        XCTAssertNil(state.gameSnapshot)
        XCTAssertNil(state.draftSnapshot)
    }

    func testUUIDSetRPCArgumentEncodesAsAnExplicitTaggedArray() throws {
        let arguments: [XMageRPCArgument] = [
            .uuid("12345678-9abc-def0-0fed-cba987654321"),
            .uuidSet([
                "12345678-9abc-def0-0fed-cba987654321",
                "11112222-3333-4444-5555-666677778888"
            ])
        ]

        let data = try JSONEncoder().encode(arguments)
        let values = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])

        XCTAssertEqual(values[0]["type"] as? String, "uuid")
        XCTAssertEqual(values[0]["value"] as? String, "12345678-9abc-def0-0fed-cba987654321")
        XCTAssertEqual(values[1]["type"] as? String, "uuidSet")
        XCTAssertEqual(
            values[1]["value"] as? [String],
            [
                "12345678-9abc-def0-0fed-cba987654321",
                "11112222-3333-4444-5555-666677778888"
            ]
        )
    }

    func testMageVersionRPCArgumentEncodesEverySchemaField() throws {
        let version = XMageRPCMageVersion(
            major: 1,
            minor: 4,
            release: 64,
            buildTime: "2026-12-27",
            releaseInfo: "1.4.64-V1"
        )
        let data = try JSONEncoder().encode(XMageRPCArgument.mageVersion(version))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(value["type"] as? String, "mageVersion")
        XCTAssertEqual(value["major"] as? Int, 1)
        XCTAssertEqual(value["minor"] as? Int, 4)
        XCTAssertEqual(value["release"] as? Int, 64)
        XCTAssertEqual(value["buildTime"] as? String, "2026-12-27")
        XCTAssertEqual(value["releaseInfo"] as? String, "1.4.64-V1")
    }

    func testDeckCardListsRPCArgumentUsesXMageFieldNames() throws {
        let deck = XMageRPCDeckCardLists(
            name: "Fixture",
            author: "Tester",
            cards: [
                XMageDeckCardEntry(
                    amount: 2,
                    cardName: "Island",
                    setCode: "M21",
                    cardNumber: "265"
                )
            ],
            sideboard: []
        )
        let data = try JSONEncoder().encode(XMageRPCArgument.deckCardLists(deck))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cards = try XCTUnwrap(value["cards"] as? [[String: Any]])

        XCTAssertEqual(value["type"] as? String, "deckCardLists")
        XCTAssertEqual(value["name"] as? String, "Fixture")
        XCTAssertEqual(value["author"] as? String, "Tester")
        XCTAssertEqual(cards.first?["amount"] as? Int, 2)
        XCTAssertEqual(cards.first?["card_name"] as? String, "Island")
        XCTAssertEqual(cards.first?["set_code"] as? String, "M21")
        XCTAssertEqual(cards.first?["card_number"] as? String, "265")
        XCTAssertNil(cards.first?["cardName"])
    }

    func testUserDataRPCArgumentEncodesXMageSettingsAndDefaults() throws {
        let userData = XMageRPCUserData(
            avatarId: 7,
            userSkipPrioritySteps: XMageRPCUserSkipPrioritySteps(
                stopOnDeclareAttackers: false,
                yourTurn: XMageRPCSkipPrioritySteps(main1: false)
            ),
            flagName: "custom.png"
        )
        let data = try JSONEncoder().encode(XMageRPCArgument.userData(userData))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let settings = try XCTUnwrap(value["value"] as? [String: Any])
        let skip = try XCTUnwrap(settings["userSkipPrioritySteps"] as? [String: Any])
        let yourTurn = try XCTUnwrap(skip["yourTurn"] as? [String: Any])

        XCTAssertEqual(value["type"] as? String, "userData")
        XCTAssertEqual(settings["avatarId"] as? Int, 7)
        XCTAssertEqual(settings["flagName"] as? String, "custom.png")
        XCTAssertEqual(settings["userIdStr"] as? String, "")
        XCTAssertEqual(settings["manaPoolAutomatic"] as? Bool, true)
        XCTAssertEqual(skip["stopOnDeclareAttackers"] as? Bool, false)
        XCTAssertEqual(yourTurn["main1"] as? Bool, false)
    }

    func testMatchOptionsRPCArgumentEncodesCataloguedFieldsAndDefaults() throws {
        let options = XMageRPCMatchOptions(
            name: "Fixture",
            playerTypes: ["HUMAN", "COMPUTER_DRAFT_BOT"],
            rated: true,
            winsNeeded: 3
        )
        let data = try JSONEncoder().encode(XMageRPCArgument.matchOptions(options))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try XCTUnwrap(value["value"] as? [String: Any])

        XCTAssertEqual(value["type"] as? String, "matchOptions")
        XCTAssertEqual(payload["name"] as? String, "Fixture")
        XCTAssertEqual(payload["playerTypes"] as? [String], ["HUMAN", "COMPUTER_DRAFT_BOT"])
        XCTAssertEqual(payload["matchTimeLimit"] as? String, "MIN__25")
        XCTAssertEqual(payload["rated"] as? Bool, true)
        XCTAssertEqual(payload["winsNeeded"] as? Int, 3)
        XCTAssertNil(payload["password"])
    }

    func testTournamentOptionsRPCArgumentEncodesNestedLimitedAndMatchOptions() throws {
        let tournament = XMageRPCTournamentOptions(
            limitedOptions: XMageRPCLimitedOptions(
                numberBoosters: 6,
                sets: ["M21", "KHM"]
            ),
            matchOptions: XMageRPCMatchOptions(name: ""),
            name: "Friday Draft",
            playerTypes: ["HUMAN", "HUMAN"],
            tournamentType: "SWISS"
        )
        let data = try JSONEncoder().encode(XMageRPCArgument.tournamentOptions(tournament))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let payload = try XCTUnwrap(value["value"] as? [String: Any])
        let limited = try XCTUnwrap(payload["limitedOptions"] as? [String: Any])
        let match = try XCTUnwrap(payload["matchOptions"] as? [String: Any])

        XCTAssertEqual(value["type"] as? String, "tournamentOptions")
        XCTAssertEqual(payload["name"] as? String, "Friday Draft")
        XCTAssertEqual(payload["tournamentType"] as? String, "SWISS")
        XCTAssertEqual(limited["numberBoosters"] as? Int, 6)
        XCTAssertEqual(limited["sets"] as? [String], ["M21", "KHM"])
        XCTAssertEqual(match["name"] as? String, "")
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

private extension XMageSessionClientState {
    mutating func consume(_ event: XMageApplicationEvent) {
        consume(event, sessionGeneration: 0)
    }
}
