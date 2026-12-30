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
- [x] Loopback coverage for startup, callback socket replacement, nonblocking
  dual-channel polling, partial callback records, recovery and primary reconnect.
- [x] SessionRuntime with a serialized primary-RPC worker, separate bounded
  app/control queues, lease renewal scheduling, callback gap deadlines,
  callback backpressure retry, recovery, and orderly shutdown.
- [x] Priority worker test proving queued runtime control work is serviced ahead
  of queued application RPCs after the current in-flight request completes.
- [x] CI validation for schema extraction, JDK fixtures, formatting, Clippy and
  Rust workspace tests.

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
- [ ] Complete deeper typed DTO coverage for every lobby/table/player/game
  collection and server-defined choice/pile implementation, plus personal-info
  payloads. Unknown DTO nodes remain accessible in the retained object graph.
- [x] Add queued typed prompt-response RPC APIs for Boolean, Integer, String,
  UUID and the schema-pinned ManaType enum, with asynchronous C/Swift call IDs.
- [ ] Add object-valued sendPlayerAction responses after its Java DTO payload and
  legal response values can be modeled without guessing server state.
- [x] Preserve unknown callback methods and original serialized callback
  bytes alongside the decoded object graph; typed projections are additive and
  never replace the retained source payload.
- [ ] Add a user-facing diagnostic export for unknown fields/methods and raw
  callback bytes.
- [ ] Model prompt identity and legal user responses without implementing game
  rules or guessing server state.
- [ ] Add server-captured golden fixtures for every callback family and complex
  prompt payload, including compressed and uncompressed variants.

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
- [ ] Integrate connection status and navigation into the deck-builder's main
  application flow.
- [x] Keep callback polling while the macOS app is merely inactive,
  minimized or in the background; the detached poll owner continues while the
  process remains running. Explicit disconnect, Network window close, system
  sleep and process termination stop the session; wake requires a fresh login.
- [ ] Add app-level Swift integration tests for real callback delivery,
  reconnection, error propagation and shutdown.

### Live XMage acceptance

- [x] Reach the public beta at `beta.xmage.today:17171` and complete
  anonymous `connectUser`, strict server-state version validation and
  `connectSetUserData` once. Full sustained polling and orderly logout still
  require a successful complete live acceptance run.

- [x] Add a manual macOS acceptance workflow and native Swift runner for callback-first login, sustained callback/lease polling, idempotent logout and strict version-mismatch rejection. The workflow is infrastructure only; live compatibility remains unchecked until a successful run against the pinned server is recorded.

- [ ] Run against the pinned stock XMage 1.4.64-V1 server and record server/JDK
  build details.
- [ ] Verify login, version mismatch, invalid credentials and logout.
- [ ] Verify lobby/table listing, create/join/watch, chat and table transitions.
- [ ] Play a game vs AI and exercise each prompt family, including cancel,
  timeout, multi-choice and variable-amount prompts.
- [ ] Verify callback lease renewal over an extended idle session.
- [ ] Force action-4 callback socket replacement and action-2 control loss.
- [ ] Force primary RPC loss and verify fresh authentication and session
  recovery.
- [ ] Verify reconnect during an active game and confirm no stale or reordered
  prompts are delivered.
- [ ] Capture and check in sanitized wire fixtures for any protocol shape not
  already represented in the JDK-only corpus.

## Release gate

The Rust workspace CI and native Swift link smoke test passing are necessary
but insufficient. The release gate also requires the remaining app lifecycle
and UI integration items above, plus the live XMage acceptance suite. If no reachable test server or test account is
available, mark live acceptance as blocked rather than inferred from loopback
tests.
