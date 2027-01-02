# XMage live acceptance

The live acceptance runner exercises the native Rust/Swift bridge against a real
XMage server. It is intentionally a manual workflow: it uses a real account and
must not run on every push or against an unapproved public server.

## GitHub Actions configuration

The workflow defaults to the official public beta endpoint
`beta.xmage.today:17171`. The official server instructions say registration is
not required and any username can be used without a password. Each run
therefore generates a short unique username (`ci` plus the GitHub run ID) and
uses an empty password.

To target a private/test server or use explicit credentials, configure:

- `XMAGE_LIVE_PRIMARY_HOST` (optional secret): hostname or IP override.
- `XMAGE_LIVE_USERNAME` (optional secret): dedicated test username override.
- `XMAGE_LIVE_PASSWORD` (optional secret): password override; blank is valid
  for the public beta.
- `XMAGE_LIVE_CALLBACK_HOST` (optional secret): callback locator host
  advertised to the server. Defaults to the primary host.

Optional repository variables:

- `XMAGE_LIVE_PRIMARY_PORT` (default `17171`).
- `XMAGE_LIVE_CALLBACK_PORT` (default `0`, meaning select a locally available port).

GitHub only enables `workflow_dispatch` after the workflow file is
present on the repository's default branch. Once it is merged to `main`, select
the desired feature branch as the ref when dispatching the workflow.

Until then, the same runner can be executed locally on macOS after setting
`XMAGE_PRIMARY_HOST`, `XMAGE_USERNAME`, and `XMAGE_PASSWORD` (and, when
needed, `XMAGE_CALLBACK_HOST`):

```sh
cargo build --manifest-path rust/Cargo.toml -p xmage-ffi --release --features live-acceptance-fault-injection
swiftc -D XMAGE_LIVE_ACCEPTANCE_TESTING \
  -I rust/crates/xmage-ffi/include \
  -L rust/target/release -lxmage_ffi \
  XMage/XMageNativeSession.swift \
  XMage/XMageNativeSessionModels.swift \
  XMage/XMageAsyncRPCPolicy.swift \
  XMage/XMageTableOptionSelection.swift \
  scripts/XMageLiveAcceptance.swift \
  -o rust/target/release/xmage-live-acceptance
XMAGE_PRIMARY_HOST=... XMAGE_USERNAME=... XMAGE_PASSWORD=... \
  rust/target/release/xmage-live-acceptance
```

The workflow builds the native library on macOS, compiles the Swift acceptance
runner, then invokes the real session startup and shutdown paths.

## What it verifies

The default run:

1. Starts a native session using the pinned client version `1.4.64-V1`. Startup
   includes primary RPC connection, secondary Bisocket discovery, callback lease
   bootstrap, callback registration/socket establishment, `connectUser`,
   server-state version validation and `connectSetUserData`.
2. Drives the same event poll path used by the app for at least 12 seconds. The
   default window crosses the server's normal callback lease renewal deadline;
   any transport, callback or lease-maintenance error fails the run.
3. Validates observed callbacks have a method, event kind, retained wire bytes
   and strictly increasing message IDs. Payloads are not written to CI logs.
4. Performs orderly listener removal, callback socket shutdown, lease release
   and primary RPC close. It calls shutdown a second time to verify idempotency.
5. Attempts client version `1.4.63` and requires the server to reject it as a
   non-retryable version mismatch.

The `require_callback` dispatch input makes the run fail unless at least one
real callback is observed. Use it when the test server is idle only after a
second client logs in or another server-side action is arranged to generate a
callback during the window. An idle login is not assumed to produce an
unsolicited callback.

The optional `check_invalid_credentials` input retries startup with a wrong
password and requires the server's authentication-rejection error. Enable this
only when authentication is active and the dedicated test account is protected
from lockout policies.

## Optional live table create/join acceptance

The `check_table_join` dispatch input is opt-in and defaults to false. Enable it
only when the configured live server is approved for temporary test tables.
The runner:

1. Reads the live server's advertised game types, deck types and HUMAN player
   type; it does not hard-code lobby choices.
2. Resolves the main-room UUID, creates a uniquely named two-player table, and
   captures the returned server table UUID.
3. Joins as the authenticated HUMAN player using a 60-card Forest test deck
   (M21 #277), preserving the exact card name/set/collector identity.
4. Polls the main-room list until the server projects the authenticated username
   into a seat on the created table.
5. After a successful join, leaves with the stock
   `PlayerActions.leaveTable` / `roomLeaveTableOrTournament` RPC. If
   `roomJoinTable` explicitly returns false before the player takes a seat,
   rolls back the newly created table with `tableRemove`.

A boolean-false response from `roomJoinTable` is an explicit rejection and
triggers rollback. A server exception or transport error is ambiguous; the
runner reports the table UUID for manual inspection rather than deleting a
table that may have accepted the player. A seat-verification timeout after a
successful join response uses the normal leave-table operation because the
server has already accepted the join.

This verifies table creation, Java `MatchOptions` construction, `roomJoinTable`,
the `DeckCardLists` graph, seat projection and owner cleanup against the
configured server. It does not play a game or test gameplay prompts.

## Recent live callback capture (raw artifact not checked in)

The active-game reconnect workflow completed against the public beta on
January 2, 2027:
[GitHub Actions run #53332033409](https://github.com/Nate-Greco/XMage-Client/actions/runs/53332033409).
The run used the dedicated generated-account branch and uploaded the temporary
`xmage-live-raw-callback-capture-53332033409` artifact with three-day
retention. It recorded 40 callbacks across nine server methods:

| Callback method | Captures |
| --- | ---: |
| `CHATMESSAGE` | 17 |
| `GAME_ASK` | 2 |
| `GAME_INIT` | 3 |
| `GAME_SELECT` | 2 |
| `GAME_TARGET` | 1 |
| `GAME_UPDATE` | 4 |
| `GAME_UPDATE_AND_INFORM` | 5 |
| `JOINED_TABLE` | 3 |
| `START_GAME` | 3 |

The prompt samples included a UUID-backed target set (two UUID targets and
their Java value classes), populated ask/select option maps, and game snapshots
with both player views. This confirms the existing compressed callback corpus
covers the same nine method families and provides fresh live data for stronger
field-level assertions in `captured_live_callbacks.rs`.

All 40 serialized callback records contained XMage's `ZippedObjectImpl`
wrapper (compressed payloads). The capture did not include a live uncompressed
callback; the uncompressed decoding path is covered separately by
`callback_decode::decodes_uncompressed_callback_and_preserves_original_record_bytes`.

The raw artifact is intentionally not committed: it contains full server
payloads, generated player identifiers, private game state, and chat messages.
The checked-in fixture remains sanitized; the ephemeral raw artifact expires
after its configured retention period.

## Optional live playable-AI acceptance

The `check_ai_game` dispatch input is an isolated gameplay mode. It selects
only an advertised, workable server AI type (`COMPUTER_MAD` or
`COMPUTER_MONTE_CARLO`); it never substitutes `COMPUTER_DRAFT_BOT`, which is
a draft-only player type and cannot play a normal match. The runner creates a
two-player Duel with HUMAN plus the selected AI, joins the AI seat with the
stock `roomJoinTable` RPC and a schema-backed `DeckCardLists`, starts the
match, and uses the existing callback pump to keep the human's opening hand
and answer playable-card/combat prompts. It requires a callback snapshot that
identifies the AI as active player and observes turn progression beyond the
opening turn. The runner then quits the match and removes its run-owned table;
failure cleanup uses the same owner cleanup path.

The first public-beta probe ran on January 2, 2027:
[GitHub Actions run #53330250164](https://github.com/Nate-Greco/XMage-Client/actions/runs/53330250164).
The native library and Swift runner compiled, the client logged into
`beta.xmage.today:17171` (XMage `1.4.64-V1`), and lobby preflight reported
only `HUMAN` and `COMPUTER_DRAFT_BOT`. It stopped before creating a table.
The pinned upstream `PlayerType` marks the draft bot as not workable, and the
server exposes only player implementations loaded by its configuration.
Consequently this result is a server-capability blocker, not a failed
`roomJoinTable` serialization or an AI gameplay result. To complete this
acceptance, run the same mode against a test server that enables
`COMPUTER_MAD` or `COMPUTER_MONTE_CARLO`. Do not count the draft bot as a
playable opponent.

## Optional live spectator-watch acceptance

The `check_spectator_watch` dispatch input creates a temporary two-player
match, then authenticates a third independent client and calls
`roomWatchTable` for that active table. It requires the spectator's
`WATCH_GAME` callback, then invokes the separate `gameWatchStart` RPC using
the callback's game UUID. The check requires a `GAME_INIT` callback for that
exact game UUID and validates the typed snapshot contains both original player
views. It logs out the spectator before the two players quit and the owner
removes the temporary table. This verifies the two-stage spectator-entry
protocol and initial game-state delivery; spectator chat and ongoing
game-update delivery remain separate acceptance gaps.

The check passed on January 1, 2027 against
`beta.xmage.today:17171` (XMage `1.4.64-V1`):
[GitHub Actions run #63](https://github.com/Nate-Greco/XMage-Client/actions/runs/53171946526).
The log confirms `roomWatchTable` acceptance, receipt of `WATCH_GAME`,
successful `gameWatchStart`, `GAME_INIT` for the same game UUID with both
player views, spectator logout, and temporary-table cleanup.

## Optional live spectator-chat acceptance

The `check_spectator_chat` dispatch input also enables the two-player game and
third-client spectator setup described above. After the spectator receives
`GAME_INIT`, it resolves the game's dedicated chat with `chatFindByGame`,
checks the seated sender resolves the same chat UUID, joins with
`chatJoin(chatId, playerSessionId, username)`, and requires a unique marker
sent by the seated player through `chatSendMessage` to arrive as a typed
`CHATMESSAGE` / `message.chat` callback. It verifies the callback's sender
and exact message, then leaves via `chatLeave` before logging out. This
exercises the stock game's spectator chat path; it does not yet verify
spectator-originated sends, long-term chat updates, or game-state updates.

The spectator-chat check passed on January 1, 2027 against
`beta.xmage.today:17171` (XMage `1.4.64-V1`):
[GitHub Actions run #65](https://github.com/Nate-Greco/XMage-Client/actions/runs/53173604634).
The seated peer and spectator resolved the same game-chat UUID; the spectator
joined, received the exact marker from the peer as `CHATMESSAGE`, left, and
logged out. Both players then quit and the temporary table was removed.

## Optional live spectator game-update acceptance

The `check_spectator_game_updates` dispatch input creates a temporary
two-player match, authenticates a third spectator, and completes the normal
two-stage watch flow through `roomWatchTable`, `WATCH_GAME`,
`gameWatchStart`, and `GAME_INIT`. Both seated clients then follow the stock
XMage `START_GAME` lifecycle by calling `gameJoin(gameId, playerSessionId)`
before gameplay prompts are expected. The runner holds the initial game
prompts until the spectator's baseline snapshot has been captured. One
seated client selects the starting player using the first UUID advertised in
the `GAME_TARGET` `target_ids` list; both clients then answer only the stock
`GAME_ASK` Mulligan prompts with Boolean `false` (keep hand), matching the
behavior of XMage's own `LoadCallbackClient`. Both seated responses must
succeed, and the spectator must receive a subsequent `GAME_UPDATE` /
`update.game_snapshot` for the same game UUID with at least one typed
game-state field changed from the initial snapshot. It then logs out the
spectator and uses the existing match quit/table cleanup path. This proves
delivery of a real post-initial state update, not a complete playable match or
the remaining prompt families.

The check passed on January 1, 2027 against
`beta.xmage.today:17171` (XMage `1.4.64-V1`):
[GitHub Actions run #83](https://github.com/Nate-Greco/XMage-Client/actions/runs/53181174742).
Both players completed `gameJoin`, one selected the starting player from the
advertised UUIDs, both kept their initial hands, and the spectator received a
later same-game snapshot with changed game cycle, phase, step and active
player. Both players quit and the temporary table was absent at cleanup.

## Optional live GAME_SELECT progression acceptance

The `check_game_select_progression` dispatch input reuses the verified
two-player match and third-client spectator setup. Both seated clients follow
the stock `START_GAME` lifecycle with `gameJoin(gameId, playerSessionId)`.
The spectator captures the initial `GAME_INIT` before the test releases the
starting-player and Mulligan prompts. One seated client selects the starting
player from the UUIDs advertised by `GAME_TARGET`; both clients keep their
initial hands with the stock Mulligan Boolean-false response. After the first
changed spectator `GAME_UPDATE`, the runner answers each distinct stock
`GAME_SELECT` / `prompt.select` callback once with Boolean `false`, matching
XMage's load-test client's end-priority behavior. It requires at least one
successful seated-player response and a further changed `GAME_UPDATE` for
the same game UUID to reach the spectator.

The initial spectator game-update gate passed on January 1, 2027 against
`beta.xmage.today:17171` (XMage `1.4.64-V1`):
[run #83](https://github.com/Nate-Greco/XMage-Client/actions/runs/53181174742).
The spectator received a same-game update with changed game cycle, phase,
step and active player after both players kept their hands.

The `GAME_SELECT` priority progression gate passed on January 1, 2027:
[run #85](https://github.com/Nate-Greco/XMage-Client/actions/runs/53184774598).
A seated player answered a real `GAME_SELECT` with Boolean `false`; the
spectator then received a same-game update with changed game cycle, phase,
step and priority player. Both players quit and the temporary table was absent
at cleanup. This verifies pass/end-priority progression only; it does not
verify attacker/blocker target toggles, `All attack`, or a full turn/combat
sequence.

## Application spectator battlefield status

The macOS client now has a read-only Battlefield window wired to the lobby's
watch-table request. Game snapshot callbacks are projected into typed player,
battlefield, public graveyard/exile, mana-pool, counter and stack,
event-history and chat views. Hand faces remain hidden; the spectator view only
uses the server-reported hand counts and generic card backs. Starting a new watch
clears the previous snapshot and chat before the watch RPC is sent, and the
window shows a pending state until a real game snapshot arrives.

This is application-side wiring and schema projection coverage, not proof that
the pinned public beta currently delivers every expected spectator callback.
The live spectator-watch flow still requires a two-account, two-player game
acceptance run. No gameplay actions or player prompt responses are exposed by
this view.

## Scope and limitations

The default live run remains a transport/session acceptance test. It does not
create a table unless `check_table_join` is explicitly enabled, send chat
unless `check_spectator_chat` is enabled, or advance a game beyond the initial
Mulligan prompts unless `check_spectator_game_updates` or
`check_game_select_progression` is enabled. The opt-in create/join,
spectator-watch, spectator-chat, initial spectator game-update, starting-player
`GAME_TARGET` response and stock `GAME_SELECT` pass-priority checks have
passed on the pinned beta. AI gameplay, remaining prompt families,
attacker/blocker target selection, full turn/combat transitions, and
forced-failure recovery remain unverified. Do not mark full live compatibility
complete until those remaining scenarios have run successfully against the
pinned server and the server/JDK build details and run URLs are recorded in
the release checklist.

## Live beta locator compatibility

The public beta's secondary `InvokerLocator` was observed to return a valid
host/port with its protocol field unset (the serialized URI is shaped like
`null://host:port/?`). The pinned stock XMage Java client creates its callback
`Client` from the primary Bisocket locator. The native client therefore
inherits Bisocket only when the secondary protocol field is absent, while
rejecting any explicitly different protocol. The server-provided secondary
host and port are still validated and used unchanged. The callback locator mirrors JBoss Remoting's `BisocketClientInvoker.getCallbackLocator`:
it uses the client's selected local interface address and an available local
port, with `callback` path and `isCallbackServer=true`. The secondary Bisocket
port is discovered from the server and used for the client-initiated control
and callback sockets. It is not the callback locator port.

## Beta verification note

The complete live acceptance runner passed against `beta.xmage.today:17171`
on December 30, 2026:
[GitHub Actions run 52683029485](https://github.com/Nate-Greco/XMage-Client/actions/runs/52683029485).

The run used a unique anonymous CI identity and the pinned client
`1.4.64-V1`. It completed callback-first startup and login, polled for 30
seconds across the callback lease-renewal window, received one real
`CHATMESSAGE` callback (message ID 1, retained wire bytes), performed orderly
shutdown twice, and passed the idempotent-shutdown check. It then attempted
client `1.4.63-V1`; the server rejected it with
`MageVersionException: Wrong client version`, and the client correctly
classified the rejection as non-retryable.

The server reported build `2026-12-27 17:28`. The live protocol response does
not expose the server JVM/JDK version. Invalid-password behavior was not tested:
the public beta supports anonymous login and this run intentionally used an
empty password. This historical run was a transport/session lifecycle pass, not
a playable-game acceptance.

A later opt-in create/join run passed on December 30, 2026:
[GitHub Actions run #30](https://github.com/Nate-Greco/XMage-Client/actions/runs/52860285421).
It connected to the same public beta, which identified itself as XMage
`1.4.64-V1`, created a `Two Player Duel` / `Constructed - Freeform` table,
joined as the authenticated HUMAN player with the 60-Forest test deck, verified
the owner's seat from the refreshed table list, left normally, removed the
empty table, polled for 30 seconds while receiving three callbacks, logged out,
and passed the strict version-mismatch check. This run did not report a server
build or JVM/JDK version. It verifies basic lobby/table ownership flow, not a
complete playable game; spectator watch, chat and other table transitions,
gameplay prompts, and forced transport-recovery remain unverified.


## Optional transport fault-injection checks

The manual workflow builds a separate `xmage-ffi` artifact with
`live-acceptance-fault-injection`. These hooks are feature-gated and are not
included in the normal macOS application library.

- `check_callback_recovery` abruptly closes the live action-2 control socket,
  reconnects action-2 using the existing listener ID without calling
  `removeListener` / `addListener`, verifies the authenticated player session
  remains valid through `MageServer.ping`, then creates and joins a temporary
  table. It requires at least one real action-4 callback on the recovered
  listener.
- `check_primary_reconnect` abruptly closes the primary RPC socket on its
  owning worker, waits for the negotiated lease renewal to surface
  `ReconnectRequired`, closes the local callback transport, waits six seconds
  for the beta's five-second stale ClientHolder lease to expire, then starts a
  fresh authenticated session with new transport/player/lease/pinger/listener
  IDs and verifies a table-list RPC.
- `check_active_game_reconnect` creates a two-player match, keeps the peer's
  callback lease renewed, then drops the owner's primary socket. It reconnects
  the same XMage user with fresh connection IDs and the previous player-session
  ID as `restoreSessionID`. Before disconnecting, the runner requires the
  starting-player selection and both players' initial Mulligan keep responses
  to be accepted. The replacement session must receive a `GAME_INIT` snapshot
  for that exact game UUID containing both original players. XMage may restore
  the active GameView without replaying `START_GAME` on the replacement
  listener, so the restored snapshot—not a duplicate start notification—is
  the recovery proof. The reconnect window monitors both the replacement
  owner's callbacks and the still-connected peer's callback stream; it fails
  if either receives an already-answered starting-player/Mulligan prompt or
  the same prompt identity more than once. It drains three seconds after
  `GAME_INIT` before cleanup.

  The prompt-aware active-game reconnect check passed on January 1, 2027
  against `beta.xmage.today:17171` (XMage `1.4.64-V1`):
  [GitHub Actions run 53240628647](https://github.com/Nate-Greco/XMage-Client/actions/runs/53240628647).
  Both `gameJoin` calls succeeded, the starting-player selection and both
  Mulligan responses were accepted, and the replacement session restored the
  original game UUID with both player views. The post-reconnect window observed
  one prompt, zero stale answered prompts and zero duplicate prompt identities.
  Both players quit, the temporary table was absent, and logout succeeded.
- `check_spectator_watch` creates a temporary two-player game and authenticates
  a third client. It calls `roomWatchTable` from the spectator session and
  requires a typed `GAME_INIT` for the active game's exact UUID containing
  both seated players. The spectator logs out before the players quit and the
  owner removes the table.

These checks are opt-in because they deliberately disrupt a live session. The
primary-loss checks may be selected independently; active-game reconnect also
creates and joins a temporary two-player table. Only use a dedicated test
account on the public beta.


## Optional raw callback capture

The manual live-acceptance workflow has a disabled-by-default `capture_callbacks`
input. When enabled, the runner records each callback it polls as one JSONL line
containing the callback method, event kind, object ID, decoded payload JSON and
the original Java-serialized callback bytes (base64). The original bytes are
retained before decompression/mapping, so compressed callback payloads remain
available for serializer tests.

Capture is restricted to the generated ephemeral `ci<run_id>` account and the
artifact expires after three days. It includes full game state and may include
chat text; do not enable it with a personal XMage account. These artifacts are
raw review inputs, not sanitized golden fixtures. Inspect and normalize dynamic
identifiers/content before checking any sample into the repository. Capture is
bounded to 256 events, 48 MiB of original callback bytes, 64 MiB of decoded JSON
payload, and 160 MiB of encoded JSONL output; reaching any limit fails the
capture run rather than silently truncating it.


The native Swift bridge CI also runs an offline capture smoke test. It verifies
that capture is inactive without the opt-in environment variable, that JSONL
records preserve event metadata and original bytes, that the 256-event limit
rejects the next record without truncating the file, and that raw-byte and
decoded-payload budgets reject oversized input before creating an artifact.
