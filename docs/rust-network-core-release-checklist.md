# Rust network core release checklist

This checklist separates code/CI validation from actual XMage compatibility.
Do not mark the client release-ready until every required item is checked.

## Completed foundations

- [x] Pinned XMage 1.4.64-V1 schema extraction and validation (161 serializable
  classes, 70 MageServer methods, 43 callback enum values).
- [x] Bounded Java Serialization v5 graph codec with JDK-generated golden tests.
- [x] JBoss primary RPC framing, invocation construction and response decoding.
- [x] Bisocket action-2 control and action-4 callback socket primitives.
- [x] Callback-first user login, strict server version check and user preference
  update.
- [x] Callback decoding with raw-record retention and bounded GZIP expansion.
- [x] Ordered callback dispatch with count/byte backpressure and explicit gap
  handling.
- [x] Negotiated callback lease request, renewal and orderly disconnect APIs.
- [x] Caller-driven callback-channel recovery and primary RPC reconnect with
  fresh user authentication.
- [x] Nonblocking single-owner poll_once API for the action-2 control and
  action-4 callback channels; callback socket creation uses bounded synchronous
  connect/handshake timeouts.
- [x] Loopback coverage for startup, server-requested action-4 callback socket
  replacement while preserving a pending out-of-order dispatcher queue,
  nonblocking dual-channel polling, partial callback records, action-2 recovery
  and primary reconnect.
- [x] SessionRuntime with a serialized primary-RPC worker, separate bounded
  app/control queues, lease renewal scheduling during normal polling and
  callback-recovery backoff, earliest lease/recovery deadlines, callback gap
  deadlines, callback backpressure retry, recovery, and orderly shutdown.
- [x] Priority worker test proving queued runtime control work is serviced ahead
  of queued application RPCs after the current in-flight request completes.
- [x] CI validation for schema extraction, JDK fixtures, formatting, Clippy and
  Rust workspace tests.
- [x] Dispatch every stock server-backed `USER_REQUEST_DIALOG` action
  through its pinned MageServer method and exact UUID/session arguments; keep
  client-only resource downloads out of the networking layer and preserve
  keep-games shutdown semantics.

## Required before a playable-client release

### Runtime ownership and lifecycle

- [x] Add SessionRuntime to coordinate dual-channel callback polling, serialized
  primary RPC ownership, lease renewal, callback gap deadlines and callback
  transport recovery.
- [x] Add bounded app/control RPC queues and prioritize lease/control/shutdown
  work over queued application calls.
- [x] Retain rejected callbacks intact under backpressure and preserve message
  ordering state through callback-channel recovery.
- [x] Add terminal-vs-reconnect error classification; ambiguous RPC I/O timeouts
  require reconnect rather than unsafe replay.
- [x] Anchor the first renewal deadline to the initial lease-bootstrap time and
  later deadlines to the actual successful renewal-completion time.
- [x] Continue negotiated callback-lease renewal while callback transport
  recovery is in backoff; service overdue renewals over the primary RPC worker
  and wake on the earlier lease/recovery deadline. The deterministic regression
  test passed in [Rust core run](https://github.com/Nate-Greco/XMage-Client/actions/runs/52868273619).
- [x] Add deterministic gap-deadline tests and loopback worker-priority tests.
- [x] Wire cancellation and orderly shutdown into Swift login, logout,
  explicit disconnect, connection-window close, system sleep and process
  termination; surface the need to reconnect after wake.
- [x] Add a bounded Swift primary-connect retry primitive that requests fresh
  connection options on every attempt and lets the app classify retryable errors.
- [x] Add bounded callback-channel reconnect backoff in the Rust runtime;
  C event polling retries transient callback failures on the existing poll owner,
  while primary-RPC ambiguity requires fresh authentication and terminal protocol
  failures stop recovery.
- [x] Queue the action-4 callback stream-open on the serialized RPC worker
  and complete it through nonblocking reply polling; action-2 control polling
  continues while the reply is pending so CREATE_CALLBACK_SOCKET is serviced.
  Player-session verification releases Swift/FFI locks before waiting on the
  utility-QoS task, and primary-disconnect injection is enqueue-only.
- [x] Expose a typed C ABI startup failure code and wire the dedicated XMage
  connection form to bounded retries only for transient initial transport
  failures; authentication, configuration and protocol failures are not retried.

### Typed application events

- [x] Add forward-compatible event classification for all 43 pinned callback
  methods, preserving unknown methods and original serialized callback bytes.
- [x] Add top-level pinned DTO projections for chat, table/draft messages, game
  snapshots, player/card summaries, user-request dialogs, ability pickers,
  multi-amount prompts and game-end summaries. CardsView map order and UUID keys
  are preserved in typed projections.
- [x] Preserve prompt choice runtime class and node, target UUIDs and
  runtime classes, and arbitrary prompt option map entries (string keys,
  value node IDs and concrete class names) without coercing unknown DTOs.
- [x] Forward `GAME_INFORM_PERSONAL`'s nested typed `GameView` through
  FFI JSON and retain the callback message, game UUID and game snapshot in
  Swift; display the personal message in the Network window. Covered by FFI
  JSON and Swift reducer tests.
- [x] Forward all existing `GameSnapshotView` and `PlayerView` typed
  fields through FFI JSON, including card collections, UUID-keyed battlefield
  permanents and command-list objects; retain their source node references.
  Cover the FFI boundary with nested collection/command-object regression tests
  and preserve target value runtime-class metadata.
- [x] Project the schema-pinned `mage.view.MutateView` nested in a
  `PermanentView` as typed UUID/name fields through Rust and FFI JSON while
  retaining its source node; cover graph projection and FFI serialization.
- [x] Project stock `TOURNAMENT_INIT` / `TOURNAMENT_UPDATE`
  callbacks as typed `TournamentView` payloads and `TOURNAMENT_OVER` as
  message text through Rust and FFI JSON; retain the source object graph.
- [ ] Complete deeper typed DTO coverage for every lobby/table/player/game
  collection and server-defined choice/pile implementation, plus personal-info
  payloads. Unknown DTO nodes remain accessible in the retained object graph.
  Partial coverage: [PR #109](https://github.com/Nate-Greco/XMage-Client/pull/109)
  expands schema-pinned CardView/PermanentView metadata, counters, UUID
  collections and opaque nested-node references; this does not complete the
  remaining player, lobby, choice or pile DTOs.
- [x] Project `PlayerView.commandList` as a polymorphic
  `CommandObjectView` list (Emblem, Plane, Dungeon and Commander) while
  retaining unknown future implementations and their original graph nodes.
  Implemented in [PR #116](https://github.com/Nate-Greco/XMage-Client/pull/116).
- [x] Project `ChoiceImpl`'s `chosenNormal`/`chosenSpecial` flags and typed
  `sortData` integer entries / `hintData` string-list entries while retaining
  each original map node. Unknown map values remain losslessly addressable.
  Implemented in [PR #117](https://github.com/Nate-Greco/XMage-Client/pull/117).
- [x] Add queued typed prompt-response RPC APIs for Boolean, Integer, String,
  UUID and the schema-pinned ManaType enum, with asynchronous C/Swift call IDs.
- [x] Add typed `sendPlayerAction` builders for the stock `PlayerAction` cases
  and their exact null, Integer, UUID or String payloads; no arbitrary Java
  `Object` payload or mismatched action/data pair is exposed. See
  [PR #115](https://github.com/Nate-Greco/XMage-Client/pull/115).
- [x] Preserve unknown callback methods and original serialized callback
  bytes alongside the decoded object graph; typed projections are additive and
  never replace the retained source payload.
- [x] Add a typed Swift session-state reducer for lobby/table lifecycle, draft
  progress, game snapshots/player summaries, prompts, chat and game-end results;
  surface this initial overview in the dedicated Network window.
- [x] Add a main-room table browser using serverGetMainRoomId and
  roomGetAllTables, with schema-pinned TableView/SeatView projections and a
  queued roomWatchTable action for spectator-enabled tables.
- [x] Add server-driven table creation using advertised game/deck types,
  a schema-backed MatchOptions graph, and asynchronous TableView UUID result.
- [x] Join tables with the authenticated HUMAN player, stock skill value 1,
  server room/table UUIDs, optional password, and DeckCardLists built from the
  active deck-builder's exact selected set/collector-number printings.
- [x] Match stock NewTableDialog creation defaults: player count starts at 2
  clamped to the game type's advertised bounds, attack option defaults to
  MULTIPLE, and the priority clock defaults to MIN__25 (1,500 seconds).
  MatchOptions.limited follows the selected deck type: Limited decks and
  Freeform Unlimited Commander are limited; other deck types are not.
- [x] Follow stock XMage owner flow: create the table, then join the creator's
  human seat with the same password and deck. If the server explicitly returns
  false for the owner join, queue the schema-pinned
  `tableRemove(sessionId, roomId, tableId)` cleanup RPC and report cleanup
  failure separately. Do not remove the table after an ambiguous transport
  failure or server exception, since the join may already have succeeded.
- [x] Add a Deck Builder toolbar entrypoint that opens an in-window lobby
  sheet with the same table browser and create/join/watch actions; the Network
  window remains available as a standalone connection and diagnostics surface.
- [x] Add an explicit versioned JSON diagnostics export containing retained
  callback method/event metadata, payload JSON and original raw wire bytes as
  base64; display a notice that chat and raw callback content may be sensitive.
- [x] Model GAME_GET_AMOUNT prompt identity from callback game UUID, message
  ID and server-provided min/max bounds; submit the validated integer or send
  the stock Boolean-false cancel response from Network and Deck Builder views.
- [x] Model GAME_ASK as the stock Yes/No question prompt and submit Boolean
  true/false responses using the callback game UUID.
- [x] Model the pinned `GAME_CHOOSE_ABILITY` UUID-to-label choices and stock
  UUID/Boolean-false response semantics without accepting unadvertised values;
  forward its nested typed `GameView` through Rust/FFI/Swift and show turn,
  phase and active-player context beside the ability choices.
  Original response handling: [PR #108](https://github.com/Nate-Greco/XMage-Client/pull/108).
- [x] Model `GAME_GET_MULTI_AMOUNT` entries with per-entry min/max/default
  values, overall total validation, stock space-separated `sendPlayerString`
  response semantics, and Boolean-false cancellation only when `canCancel`
  is true. No option values are guessed.
  Implemented in [PR #110](https://github.com/Nate-Greco/XMage-Client/pull/110).
- [x] Model `GAME_CHOOSE_PILE` with the two pinned CardsView lists and the
  stock Boolean response (true selects pile 1; false selects pile 2), without a
  cancellation action. Face-down/hidden card names are masked in the UI.
  Implemented in [PR #111](https://github.com/Nate-Greco/XMage-Client/pull/111).
- [x] Model general `GAME_CHOOSE_CHOICE` simple and keyed options, special
  `#` mode, optional cancellation via Java null, and special-empty Java null
  only when enabled by the server's ChoiceImpl flags.
  Implemented in [PR #112](https://github.com/Nate-Greco/XMage-Client/pull/112).
- [x] Model `GAME_TARGET` with server-advertised possible/chosen UUIDs,
  card/player labels, required/optional completion semantics and guarded UUID
  responses. Malformed or unidentified candidate UUIDs disable selection.
  Implemented in [PR #113](https://github.com/Nate-Greco/XMage-Client/pull/113).
- [x] Model `GAME_SELECT` attacker/blocker UUID lists, stock Boolean completion
  and the attacker-only `special` / `All attack` action; accept only the
  exact server-advertised choices and reject malformed candidate UUIDs.
  Implemented in [PR #114](https://github.com/Nate-Greco/XMage-Client/pull/114).
- [ ] Add server-captured golden fixtures for every callback family and complex
  prompt payload, including compressed and uncompressed variants.
  The January 2, 2027 public-beta capture
  [run #53332033409](https://github.com/Nate-Greco/XMage-Client/actions/runs/53332033409)
  recorded 40 callbacks across nine methods, including target, ask, select,
  and player-update payloads. All 40 live records used `ZippedObjectImpl`
  compression; uncompressed decoding currently has a separate synthetic
  unit test. The checked-in corpus now asserts the captured prompt fields, but
  coverage of the remaining callback families and live uncompressed variants
  is still outstanding.

### Swift boundary

- [x] Create and document a versioned C ABI for session configuration,
  callback-first login, typed-event delivery, error reporting and shutdown.
- [x] Add the xmage-ffi static-library crate, C header and Clang module map.
- [x] Add the macOS universal arm64/x86_64 build and link phase to the project.
- [x] Add the Swift XMageNativeSession handle owner and deterministic event/error
  buffer release.
- [x] Add XMageSessionController to poll off the main actor, publish typed events
  and request orderly shutdown on disconnect.
- [x] Verify both Swift wrappers compile/link against the universal Rust
  static library in the macOS CI smoke workflow.
- [x] Provide a user-facing login/connection form in the dedicated XMage
  Network window, wired to native connect/disconnect, retry cancellation,
  window-close cleanup, system sleep and process termination.
- [x] Integrate shared XMage connection status and navigation into the home
  screen and deck-builder toolbar; one app-owned session controller is shared
  with the dedicated Network window.
- [x] Keep callback polling while the macOS app is merely inactive,
  minimized or in the background; the detached poll owner continues while the
  process remains running. Explicit disconnect, Network window close, system
  sleep and process termination stop the session; wake requires a fresh login.
- [x] Add controller-level Swift integration tests using an injectable fake
  session driver for callback event delivery/state reduction, retry behavior,
  error propagation and orderly shutdown. These validate the real
  `XMageSessionController` lifecycle without claiming live JBoss transport
  coverage; live server interoperability remains separately gated.
  [macOS Build and Tests](https://github.com/Nate-Greco/XMage-Client/actions/runs/52868273625)
  passed all 115 CardSearchCore tests, including all six controller integration
  cases.

### Live XMage acceptance

- [x] Run the native client against the pinned public beta at
  `beta.xmage.today:17171` and complete anonymous `connectUser`, strict
  server-state version validation and `connectSetUserData`.

- [x] Add a manual macOS acceptance workflow and native Swift runner for
  callback-first login, sustained callback/lease polling, idempotent logout
  and strict version-mismatch rejection.

- [x] Complete a live acceptance run on December 30, 2026:
  [GitHub Actions run 52688450000](https://github.com/Nate-Greco/XMage-Client/actions/runs/52688450000).
  The pinned server identified itself as XMage 1.4.64-V1, build
  `2026-12-27 17:28`. The acceptance response does not expose the server JVM/JDK
  version, so that detail remains unknown.
- [x] Verify anonymous login, callback-first startup, 30 seconds of event
  polling across the lease-renewal window, real callback delivery, orderly
  logout and idempotent shutdown. The successful run received one
  `CHATMESSAGE` callback with retained wire bytes and message ID 1.
- [x] Verify the server rejects client `1.4.63-V1` as
  `MageVersionException: Wrong client version`; the native client classifies
  this version rejection as non-retryable.
- [ ] Verify invalid credentials against a password-protected test account.
  This remains unavailable on the public anonymous beta. The runner and workflow
  now fail early when `check_invalid_credentials` is selected without a non-empty
  `XMAGE_LIVE_PASSWORD`, so a passwordless account cannot produce a false pass.
- [x] Run the opt-in `check_table_join` live acceptance mode against
  `beta.xmage.today:17171` with a temporary test table. [Run #30](https://github.com/Nate-Greco/XMage-Client/actions/runs/52860285421)
  passed on December 30, 2026. It selected the advertised `Two Player Duel`
  / `Constructed - Freeform` pair, created the table, joined as the authenticated
  HUMAN player with the known 60-Forest deck, verified the owner's seat from the
  refreshed room list, left with `roomLeaveTableOrTournament`, and cleaned up
  the empty table. The run identified the server as XMage `1.4.64-V1`; its
  output did not report a server build or JVM/JDK version.
- [x] Verify live spectator watch against XMage 1.4.64-V1. Run #63 passed
  on January 1, 2027:
  [GitHub Actions run #63](https://github.com/Nate-Greco/XMage-Client/actions/runs/53171946526).
  The third client called `roomWatchTable`, received `WATCH_GAME`, called
  `gameWatchStart`, and received a typed `GAME_INIT` for the exact game UUID
  with both seated player views. It logged out and the owner removed the
  temporary table. The app controller now performs the second RPC once per
  watched game and has duplicate-callback coverage.
- [x] Verify live spectator chat against XMage 1.4.64-V1. Run #65 passed
  on January 1, 2027:
  [GitHub Actions run #65](https://github.com/Nate-Greco/XMage-Client/actions/runs/53173604634).
  The spectator and seated peer resolved the same game-chat UUID; the
  spectator joined with `chatJoin`, received the peer's exact marker as a
  typed `CHATMESSAGE`, left with `chatLeave`, and logged out. The peer and
  owner quit and the temporary table was removed.
- [x] Verify live spectator game-update delivery against XMage 1.4.64-V1.
  Run #83 passed on January 1, 2027:
  [GitHub Actions run #83](https://github.com/Nate-Greco/XMage-Client/actions/runs/53181174742).
  Both seated clients called `gameJoin` after `START_GAME`; the spectator
  captured `GAME_INIT`; a seated client selected the starting player from
  the advertised `GAME_TARGET` UUIDs; both kept their initial Mulligan hands;
  and the spectator received a later same-game `GAME_UPDATE` with changed
  game cycle, phase, step and active player. Both players quit and the temporary
  table was absent at cleanup.
- [x] Verify live starting-player `GAME_TARGET` selection, Mulligan
  progression, and stock `GAME_SELECT` pass-priority response with spectator
  updates against XMage 1.4.64-V1. Run #85 passed on January 1, 2027:
  [GitHub Actions run #85](https://github.com/Nate-Greco/XMage-Client/actions/runs/53184774598).
  The seated client selected the starting player from the server-advertised
  `GAME_TARGET` UUIDs, both players kept their initial hands, and a seated
  player answered a real `GAME_SELECT` with Boolean `false`. The spectator
  received a later same-game `GAME_UPDATE` with changed game cycle, phase,
  step and priority player. Both players quit and the temporary table was
  absent at cleanup.
- [x] Verify live playable-card casting and mana-source selection against
  XMage 1.4.64-V1. Run #93 passed on January 1, 2027:
  [GitHub Actions run #93](https://github.com/Nate-Greco/XMage-Client/actions/runs/53195666840).
  The two seated clients each played a land and cast a creature using only
  server-advertised hand/playable-object UUIDs; the required mana-source UUID
  was selected from each `GAME_PLAY_MANA` projection. The spectator observed
  each exact creature UUID on the corresponding player's battlefield. Both
  players quit and the temporary table was absent at cleanup. This verifies
  basic land/cast/mana/spectator flow, not full combat or target selection.

- [x] Verify live `GAME_SELECT` attacker and blocker UUID selection
  against XMage 1.4.64-V1. Run:
  [live combat acceptance](https://github.com/Nate-Greco/XMage-Client/actions/runs/53209246739).
  Both seated players cast ground creatures using advertised playable-object
  UUIDs; the attacking and defending clients each sent a valid UUID from the
  corresponding server-advertised selection list. The spectator received one
  combat group containing those exact attacker and blocker UUIDs together.
  Both players quit and the temporary table was absent at cleanup.
- [x] Verify live `GAME_TARGET` spell target selection/completion against
  XMage 1.4.64-V1. Run:
  [live spell-target acceptance](https://github.com/Nate-Greco/XMage-Client/actions/runs/53220305494).
  The test casts and resolves two ground creatures to prevent XMage auto-selecting
  the only target, casts Rancor using its advertised playable-object UUID, sends
  a server-advertised creature-target UUID, and verifies that the spectator's
  typed `PermanentView.attached_to_uuid` matches that exact target. Both seated
  players kept their opening hands; spectator logout succeeded and the table
  was absent during cleanup.
- [x] Verify full live turn/combat progression against XMage 1.4.64-V1:
  [beta acceptance run 53223634618](https://github.com/Nate-Greco/XMage-Client/actions/runs/53223634618).
  Both players resolved two Memnites; the active player sent the `All attack`
  String response `special`; the defender sent a blocker UUID and an explicit
  attacking-creature target UUID. The spectator verified both attackers and the
  blocker in the combat group, one point of unblocked damage, and the subsequent
  turn/active-player change. Full playable-game acceptance remains open for the
  remaining AI and prompt families.
- [ ] Play a game vs AI and exercise each prompt family, including cancel,
  timeout, multi-choice and variable-amount prompts.
  The isolated `check_ai_game` runner and RPC serialization coverage are
  implemented in [PR #177](https://github.com/Nate-Greco/XMage-Client/pull/177),
  but remain draft/unmerged: public-beta probe
  [run #53330250164](https://github.com/Nate-Greco/XMage-Client/actions/runs/53330250164)
  found only HUMAN and the non-workable COMPUTER_DRAFT_BOT plugin, and stopped
  before table creation. Re-run against a server configured with COMPUTER_MAD
  or COMPUTER_MONTE_CARLO before checking this live gate.
- [x] Verify live typed `sendPlayerAction` payloads against XMage
  1.4.64-V1:
  [beta acceptance run 53233106857](https://github.com/Nate-Greco/XMage-Client/actions/runs/53233106857).
  Both players sent all four wire shapes: null
  (`MANA_AUTO_PAYMENT_ON`), Integer (`ROLLBACK_TURNS(1)`), UUID
  (`VIEW_LIMITED_DECK` for their own player UUID) and String
  (`REQUEST_AUTO_ANSWER_TEXT_NO` for Taj-Nar Swordsmith's optional ETB
  prompt). The server rejected rollback as unavailable on the first turn,
  returned each player's limited-deck callback, and auto-answered the optional
  prompt: both Swordsmiths resolved without a `GAME_ASK` reaching the client.
  Both matches were quit and the temporary table was absent during cleanup.
- [x] Verify callback lease renewal during a 30-second live polling session;
  run #30 completed the window without callback/lease maintenance errors.
- [x] Add opt-in manual-only fault-injection inputs to the live acceptance
  workflow. The separate Rust FFI feature and Swift runner build deliberately
  expose hooks only in the acceptance artifact; the normal app library remains
  feature-free. CI feature-checks Rust and builds/links the universal test
  artifact plus Swift runner:
  [Swift bridge run](https://github.com/Nate-Greco/XMage-Client/actions/runs/52868273622).
- [x] Run `check_callback_recovery` against the beta on December 30, 2026:
  [GitHub Actions run #44](https://github.com/Nate-Greco/XMage-Client/actions/runs/52893023369)
  passed against `beta.xmage.today:17171` (XMage 1.4.64-V1). The test forcibly
  closed action-2, recovered the existing listener without removeListener/
  addListener, verified `MageServer.ping` still recognized the authenticated
  player, created a temporary Two Player Duel, joined a second CI player, started
  the match, received a real `START_GAME` event over the recovered action-4
  socket, verified control keepalives, quit the match and removed the table.
  Nine callbacks were observed during table acceptance; one was START_GAME.
- [x] Run `check_primary_reconnect` against the beta on December 30, 2026:
  [GitHub Actions run #45](https://github.com/Nate-Greco/XMage-Client/actions/runs/52893275453)
  passed against `beta.xmage.today:17171` (XMage 1.4.64-V1). The test closed
  the primary RPC socket, observed `ReconnectRequired` after lease renewal,
  waited six seconds for the old five-second ClientHolder lease to expire,
  authenticated a fresh session with new transport/player/lease/pinger/listener
  IDs, verified a table-list RPC, and shut down cleanly.
- [x] Verify primary reconnect during an active two-player game against
  the pinned beta on January 1, 2027:
  [GitHub Actions run #53081382577](https://github.com/Nate-Greco/XMage-Client/actions/runs/53081382577).
  The runner created/joined a Two Player Duel, observed the original
  `START_GAME`, dropped the owner's primary RPC, observed `ReconnectRequired`,
  waited for the previous lease to expire, authenticated a fresh session, and
  received `GAME_INIT` for the exact same game UUID with both player views.
  Reconnect callback message IDs were strictly increasing; both players quit
  and cleanup/logout completed. The server was XMage 1.4.64-V1 at
  `beta.xmage.today:17171`.
- [x] Verify live prompt handling after active-game reconnect against
  XMage 1.4.64-V1:
  [beta acceptance run 53240628647](https://github.com/Nate-Greco/XMage-Client/actions/runs/53240628647).
  Both players accepted `gameJoin`, the starting-player selection and both
  initial Mulligan responses succeeded before disconnect, and the replacement
  session restored the same game UUID with both player views. The reconnect
  window monitored the replacement owner and still-connected peer, observed
  one prompt, and recorded zero stale answered prompts or duplicate prompt
  identities. Both players quit, the temporary table was absent and logout
  completed. This verifies the initial prompt families and reconnect callback
  window; it does not complete the separate AI/full-prompt-family acceptance.
- [ ] Capture and check in sanitized wire fixtures for any protocol shape not
  already represented in the JDK-only corpus.

## Release gate

The Rust workspace CI and native Swift link smoke test passing are necessary
but insufficient. The release gate also requires the remaining app lifecycle
and UI integration items above, plus the live XMage acceptance suite. If no reachable test server or test account is
available, mark live acceptance as blocked rather than inferred from loopback
tests.
