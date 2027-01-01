# Rust networking core architecture

Status: isolated Rust workspace, bounded Java Serialization v5 graph reader/writer,
pinned schema extraction/validation/codegen, persistent TCP and Bisocket
control/callback primitives, schema-driven JBoss invocation envelopes, an
established-session MageServer RPC client, callback-first stock user startup,
coordinated action-2/addListener/action-4 callback bootstrap and listener-preserving action-2 recovery,
primary RPC reconnection primitives, bounded ordered callback dispatch,
nonblocking single-owner polling of both callback channels, and a
SessionRuntime with a serialized priority RPC worker, negotiated lease renewal
during normal polling and callback-recovery backoff, earliest lease/recovery
deadlines, gap deadlines, backpressure handling and orderly shutdown are
implemented and CI-tested. The caller drives SessionRuntime::poll from its event loop; a
server-requested action-4 connection still uses a bounded synchronous connect
and ObjectStream handshake. This is not yet a release-ready playable client:
complete nested game/prompt/lobby DTO coverage, remaining prompt families whose legal
response rules are not yet modeled, server-captured XMage serialization fixtures,
and a full playable lobby/game experience in the deck-builder remain outstanding. The dedicated SwiftUI Network window, shared session controller, low-churn connection-status model, typed Swift session-state reducer, main-room table browser, spectator watch request, server-driven table creation, owner auto-seat and human table join using the active deck's exact printings, stock NewTableDialog MatchOptions defaults, explicit-rejection-only owner table rollback, and macOS lifecycle cleanup are implemented. The Network window presents lobby/table rows from the pinned TableView/SeatView schema, server-advertised game/deck choices, the current activity phase, draft progress, game turn/phase/player summaries, latest prompt, chat line, and game result. On `START_GAME`, the session controller calls the separate stock `gameJoin(gameId, playerSessionId)` RPC once per game before expecting gameplay prompts; `GAME_INIT` and subsequent `GAME_UPDATE` callbacks then drive the snapshot reducer. The selected deck is shared into the Network window through a small deck-submission snapshot so the native FFI smoke target does not depend on the full deck editor. The Network window and Deck Builder lobby sheet support the pinned stock response
shapes for GAME_ASK, GAME_GET_AMOUNT, GAME_CHOOSE_ABILITY, GAME_GET_MULTI_AMOUNT,
GAME_CHOOSE_PILE, GAME_CHOOSE_CHOICE, GAME_TARGET and GAME_SELECT. Responses are
keyed by the callback game UUID and constrained to server-advertised bounds or
choices; unsupported prompt families remain informational until their legal
response sets are modeled. Live beta runs #83 and #85 verified the starting-player
GAME_TARGET UUID response, both initial Mulligan responses, stock GAME_SELECT
Boolean-false pass-priority response, and subsequent spectator GAME_UPDATE
delivery. Live attacker/blocker selection, optional target toggling/completion,
All attack, remaining prompt families, and a full playable game remain open. The Deck Builder toolbar now opens an in-window lobby sheet that reuses the same table browser and create/join/watch actions from the Network window. The Swift UI retains at most 250 diagnostic events and caps their estimated payload history at 8 MiB; the latest event is kept separately for immediate inspection. The Network window can export a versioned JSON diagnostics archive containing retained event metadata, decoded callback JSON and original wire bytes (base64), with an explicit notice that chat and raw payload data may be sensitive. The xmage-ffi C ABI, universal macOS static library and Swift session owner wrapper are implemented; their arm64/x86_64 build and Swift link/run smoke test pass in CI. Live beta acceptance on December 30, 2026 verified callback delivery and lease renewal, then passed the optional two-player table create/HUMAN owner-join/seat-verification/leave/cleanup flow against `beta.xmage.today:17171` (run #30). The disruptive recovery checks also passed against the same beta: action-2 listener recovery preserved the authenticated player session and delivered a real post-recovery START_GAME callback over action-4 (run [#44](https://github.com/Nate-Greco/XMage-Client/actions/runs/52893023369)); primary RPC loss produced ReconnectRequired, allowed the old lease to expire, then authenticated a fresh session with new identifiers and completed a table-list RPC (run [#45](https://github.com/Nate-Greco/XMage-Client/actions/runs/52893275453)). Spectator watch, broader chat/table transitions and playable-game prompts remain outstanding. Track release acceptance in
docs/rust-network-core-release-checklist.md.

## Runtime shape

SwiftUI
  -> XMageSessionClientState (typed Swift projection of callback families)
  -> typed app intent / typed event (narrow FFI)
  -> xmage-client-core
       - established RPC session and callback-first user startup
       - coordinated Bisocket listener/control/callback bootstrap and recovery
       - lossless callback decode and ordered bounded dispatch
       - nonblocking single-owner poll of action-2 and action-4 channels
       - negotiated lease state, renewal retries and monotonic deadlines, including
  renewal servicing during callback-recovery backoff
       - serialized priority RPC worker for app and control operations
       - callback queue/backpressure and gap-deadline scheduling
       - primary RPC reconnect with fresh callback-first authentication
       - C ABI session start/event/shutdown surface and Swift handle owner
       - remaining: admin auth, playable prompt/game navigation, and
         app-level reconnect policy
       - game/lobby/table application models
       - optional JSONL diagnostics
       - xmage-protocol (generated DTOs + handwritten callback taxonomy)
       - xmage-jboss-remoting (bisocket sockets, request pools, callback channel)
       - xmage-java-ser (lossless Java serialization graph codec)
  -> XMage 1.4.64-V1 server

The Rust crates remain UI-independent. The xmage-ffi crate is the narrow
native boundary: it exposes a C ABI for session startup, typed-event polling
and explicit shutdown, with owned event/error buffers. The Swift
XMageNativeSession wrapper owns that handle and copies event data into Swift
values before freeing native memory. A single app-owned XMageSessionController
is shared across the home screen, deck-builder window, and dedicated XMage
Network window. It runs polling on a detached task, publishes typed callback
events on the main actor, and requests orderly shutdown on disconnect.
Connection status and navigation to the Network window are available from both
the home screen and deck-builder toolbar. The macOS project builds a universal
arm64/x86_64 static library, and CI compiles/links both Swift wrappers and runs
an ABI smoke test. Controller-level Swift integration tests now cover callback publication/state
reduction, startup retry policy, error propagation, shutdown and sleep/wake
lifecycle. The opt-in live fault-injection runner is feature-gated so its hooks
are absent from the normal app build; CI compiles and links both build modes.
Its action-2 callback-recovery and primary-RPC-loss scenarios passed against
the beta on December 30, 2026 (runs #44 and #45). The remaining playable-game
experience and reconnect-during-active-game behavior are still outstanding.

## Boundaries and ownership

### Java serialization

xmage-java-ser owns Java Object Serialization v5, not XMage DTO semantics. The
bounded reader/writer and arena graph currently cover stream headers, strings,
class and proxy descriptors, objects, arrays, enums, references, block data,
resets, serializable field data and write-method annotations. The graph
preserves object identity, cycles, class inheritance, arbitrary UTF-16 code
units and unknown class descriptors.

A checked-in golden corpus is generated by OpenJDK 21 and tested for
byte-for-byte read/re-encode parity. It currently covers primitive wrappers,
modified UTF-8 (including NUL and supplementary characters), arrays, ArrayList,
HashMap, LinkedHashMap, HashSet, Date, enums, UUIDs, serializable inheritance,
shared string references and a self-referential object. CI regenerates the corpus
with the JDK and fails on drift.

This is not yet a complete Java codec: stream-level TC_EXCEPTION records and
legacy non-block Externalizable classes remain unsupported. More importantly,
the JDK corpus does not yet contain every XMage DTO and custom serialization
shape. Add server-captured XMage golden fixtures before claiming XMage object
compatibility.

Use an arena/index-based graph representation (NodeId references into a
per-message node arena), not Rc<RefCell<_>> or a tree-only value. This keeps
cycles representable, avoids reference-count churn, is Send-friendly and
makes resource accounting explicit. Intern class descriptors and field names
within a stream epoch; clear handle tables exactly when TC_RESET is read.

### XMage schema and DTOs

xmage-protocol owns the callback catalog and validated Java class descriptors,
enums and MageServer method signatures. The Java extractor uses ObjectStreamClass
and reflection against the pinned server JAR directory, recording SHA-256 for
every input JAR. The Rust validator enforces the 1.4.64-V1 release pin, schema
version, class counts, field type codes, callback catalog parity and unique RPC
signatures. The code generator emits static Rust tables for Java classes/fields,
RPC methods, callbacks and source JAR hashes; no schema JSON parse is required
at runtime. Extraction errors remain visible and block generation.

The schema has been extracted from the pinned 1.4.64-V1 distribution: 161
serializable classes, 70 MageServer methods and 43 callbacks, with zero
extraction errors. CI downloads the exact release ZIP, verifies its SHA-256,
extracts the schema, validates it in Rust, generates static Rust descriptor
tables and compiles those tables. The schema metadata records upstream artifact
JAR names/digests and generator/JDK versions.

Keep generated DTO shape separate from handwritten conversions and app types.
Unknown classes/fields must remain in the decoded graph. Missing optional fields
are defaults only when the pinned Java schema or observed fixtures justify that
default; do not silently default required protocol fields.

### JBoss Remoting 2 bisocket and invocation layer

xmage-jboss-remoting owns TCP framing, version markers, request/response objects,
callback/control sockets, and invocation serialization. The crate validates
version-prefixed Java object-stream records and consumes one record at a time
from a persistent stream body. RemotingConnection exchanges the Java
ObjectStream header, owns a TCP socket, sends object-stream bodies, handles
partial reads, retains trailing coalesced records in a bounded buffer, and
sends the 254 close marker.

The invocation builder creates InvocationRequest/Response, RemoteInvocation,
NameBasedInvocation and InternalInvocation from the pinned generated class
descriptors. MageServer method argument signatures come from the 70-method
catalog; primitive arguments are boxed as Java wrapper objects. It handles the
stock no-argument null params convention, Java HashMap custom data, direct
string control arguments and InvokerLocator DTO decoding. The client-core
MageServerRpcSession serializes calls over one established primary connection,
validates response session IDs and retains the response graph for later DTO
decoding. Its typed connect_user helper builds the six-argument connectUser
call from the pinned catalog, constructs MageVersion in the same object graph,
and keeps the player session ID distinct from the transport session ID. Boolean
results can be read without converting the graph to JSON. get_server_state
decodes ServerState's version, test-mode/content-version fields and string
arrays. It also provides typed GameTypeView and TournamentTypeView values plus
forward-compatible PlayerType enum names; the original collection NodeIds stay
available in the same response graph for fields the typed view does not yet
model. get_compatible_server_state mirrors MageVersion's strict
major/minor/release/releaseInfo check and deliberately ignores buildTime.
MageUserData and the nested UserSkipPrioritySteps/SkipPrioritySteps settings
have schema-driven builders; their Default implementation mirrors the pinned
Java UserData.getDefaultUserDataView() defaults. connect_set_user_data sends
the preferences DTO and separate userIdStr argument without flattening it to
JSON.

The internal-call surface can request getSecondaryInvokerLocator, send the
initial $PING$ callback-lease request, and renew that lease using the JBoss
ClientHolder object. The bootstrap response's nested InvocationResponse payload
is inspected for clientLeasePeriod; the pinned XMage server config sets this to
5000 ms, and the CallbackLease state retains the negotiated value. Renewal
requests carry leasePingerId, timeStamp and ClientHolderKey[callbackSessionId],
with the JBoss callback connection configuration. The CallbackLease API exposes the server-negotiated renewal interval. The
SessionRuntime owns the lease schedule after startup and sends renewals through
its priority RPC worker while callback polling continues on the event-loop
thread; it does not spawn a separate timer thread. Supply the monotonic Instant
at which the initial $PING$ succeeded as lease_established_at when starting the
runtime, because callback-first user login may consume part of the lease period.
Subsequent deadlines are measured from the successful renewal response time
recorded by the RPC worker. Orderly shutdown is also
explicit: removeListener on CALLBACK, close caller-owned control/callback
sockets, send $DISCONNECT$ with the direct ClientHolderKey holder and timeout,
then send a second $DISCONNECT$ with timeout only to release the invoker lease.
The wire descriptor is pinned
to org.jboss.remoting.ClientHolder from the server's jboss-remoting 2.5.4.SP5
dependency. The raw control socket uses the action-2 listener identity, reads server PING and
CREATE_CALLBACK_SOCKET commands, and opens action-4 callback sockets. Callback
sockets perform their own Java stream handshake, recognize standalone
transport-ACK blocks, echo ACKs, and surface versioned callback records.

This is still not a complete JBoss Remoting 2 client session. The
login_user helper sequences the stock user flow on one serialized RPC session:
connectUser, getServerState and strict MageVersion compatibility validation,
then connectSetUserData with the typed UserData DTO. Successful results retain
all three RPC responses and the ServerState graph backing its NodeIds; the
preference-update Boolean is exposed without changing the stock client's
login decision. login_user_with_callback_transport follows the pinned
SessionImpl order: identify the action-2 Bisocket control socket, register
addListener, open the empty CALLBACK stream, wait for action-4 callback-socket
creation, then perform connectUser, getServerState and connectSetUserData.
It requires the base callback Client session ID to match the session ID
passed to MageServer login methods; this unadorned ID remains the primary RPC
and lease identity. JBoss Remoting scopes inbound callback InvocationRequest
IDs as `baseClientSessionId + "+" + listenerId`, so CallbackTransport stores
and validates a separate listener-scoped callback invocation ID. It never
substitutes that compound ID for login or lease traffic. CallbackTransport
consumes PING/CREATE_CALLBACK_SOCKET commands, opens or replaces action-4
callback sockets, and feeds records to CallbackDispatcher.
close_callback_transport removes the listener before closing local sockets during orderly logout. By contrast, recover_callback_transport reconnects only the action-2 control socket using the existing listener ID and callback session ID. It must not call removeListener/addListener: on the pinned server, removeListener deletes the SessionManager record backing the authenticated player, while addListener creates a new empty record under the same transport ID. The existing listener remains registered and issues a fresh PING/CREATE_CALLBACK_SOCKET sequence; the client accepts the replacement action-4 socket while retaining its callback dispatcher, queue and message-order cursor. The runtime refuses recovery if the listener is no longer known to be registered; that case requires a fresh authenticated user-session startup rather than silently replacing the server session. Loss of the primary RPC session also requires fresh authentication. Admin login remains future work. receive_callback extracts
the nested ClientCallback value, preserves its exact raw JBoss record, decodes
plain or bounded GZIP-wrapped payloads, and sends the required InvocationResponse
for non-oneway requests. CallbackDispatcher restores messageId order and bounds
the combined ready/reorder queue by callback count and serialized/decompressed
wire bytes. A single missing-ID callback is admitted to release a full reorder
queue; other over-limit callbacks are returned intact to the caller so it can
stop reading and apply backpressure rather than lose an event.

The primary RPC path and callback path are independent: callbacks can arrive
while an RPC is in flight. Negotiated ClientHolder renewal and the two-request
orderly lease disconnect are implemented. SessionRuntime serializes primary
RPC access on one worker, polls both callback channels from the owner thread,
schedules renewals and callback gap deadlines, and prioritizes control traffic
over queued app RPCs. It uses capped exponential backoff only for errors
classified as safe to retry; I/O timeouts and ambiguous stream failures require
reconnection rather than request replay. The application must drive poll and
report failures from ordinary RPC call handles. Reopening an
action-4 callback socket on CREATE_CALLBACK_SOCKET is handled by
CallbackTransport. Re-establishing a broken action-2 control connection to the already-registered listener is supported while the primary RPC session remains healthy, without removing/recreating the authenticated server Session. reconnect_user_session_after_primary_loss replaces a dead primary
socket, shuts down the stale local callback transport, and re-runs the
callback-first login sequence with fresh caller-supplied credentials. Since the
old primary is unavailable, its server-side callback lease cannot be explicitly
removed and is left to expire. Connection pools and forced-failure/active-game
compatibility scenarios remain outstanding. The public beta transport/session
and basic table create/join/leave acceptance passed on December 30, 2026; see
the release checklist for run #30 and remaining live scenarios.

Use one writer owner per socket. Each request/response connection is serialized
through its owner; do not concurrently write Java serialization records to one
socket. A rejected callback must be retained by the caller while it pauses
reads or transitions the session to recovery. Coalesce only verified
replaceable full snapshots, and record any coalescing in diagnostics.

### Session and callback ordering

XMage assigns a per-session messageId to callbacks. CallbackDispatcher restores
order before application delivery and bounds both the ready queue and
out-of-order buffer. SessionRuntime tracks a monotonic deadline for the current
missing ID and explicitly invokes skip_expired_gap; if a gap is filled and a
new gap appears, the new expected ID receives a fresh deadline. Every skipped
range is reported, and a late callback after a skipped gap is classified as
stale rather than rolling application state backwards. The count/byte cap reserves one callback admission for the current
missing ID so queued future events cannot deadlock the reorder buffer.

Callback categories are not sufficient to determine coalescing. In particular,
GAME_UPDATE_AND_INFORM includes user-visible information and must not be
treated as an interchangeable GAME_UPDATE.

### Game state and reconnect

Treat GameView as a snapshot, not a set of commands. Preserve the latest
snapshot and active prompt per game within the owning authenticated session.
Do not share this cache across player sessions: server views can include a
player's own hand and playable-object data. Clear the entry at game completion
or session eviction. Reconnect should render the most recent cached state while
the server restores the live callback stream; the cache is not a replacement
for the server or a source of inferred game rules.

### Swift boundary

The Swift app receives application-level events and commands, not
ClientCallback, Java descriptors or JBoss types. Keep JSON projection for
diagnostics and optional compatibility consumers. For the normal Swift path,
prefer a versioned typed FFI surface and transfer shared immutable buffers only
where raw callback inspection is needed.

## Performance and safety budgets

Every untrusted server-controlled decode has configurable limits:

- maximum frame/message bytes;
- maximum decompressed bytes and compression ratio;
- maximum graph nodes, handles, array/list elements and nesting depth;
- maximum total string and field-name bytes;
- maximum JSON projection depth, nodes and encoded bytes;
- maximum queued callback count and serialized/decompressed wire-byte size,
  plus separate limits on the out-of-order pending buffer;
- maximum in-flight RPCs and idle pooled connections.

Use checked arithmetic before allocations. Never trust serialized collection
sizes, gzip lengths, array lengths or recursion depth. Decode errors are typed
and scoped to one message when recovery is safe; malformed framing or stream
state invalidates the socket.

## Testing ladder

1. Java Object Serialization fixtures emitted by a real JDK, for each primitive,
   String/modified UTF-8, arrays, enums, collections, class inheritance,
   references, cycles, custom-write data, exceptions and reset boundaries.
2. Byte-identical writer fixtures for values where identity and class ordering
   require exact parity. Reader correctness is tested separately from writer
   canonicalization.
3. Golden XMage DTO fixtures captured from the pinned server, including all
   callback methods, compressed and uncompressed payloads, complex prompts,
   tournament/draft/table events and unknown fields.
4. Loopback tests for JBoss framing, socket pool reuse, close markers, callback
   sockets, concurrent requests, leases, reconnect and out-of-order callback IDs.
5. Live integration against the pinned stock server: login, lobby, create/join,
   game vs AI, every prompt type, chat, sideboard and reconnect mid-game.

A passing parser test is not a live-server compatibility claim. Cargo compilation,
Swift FFI integration and live-server interoperability are reported separately.


## Callback-first user session startup

`MageServerRpcSession::login_user_with_callback_transport` matches the
stock XMage client startup order on an already-established primary RPC socket:

1. Validate that the callback client's session ID matches
   `UserLoginRequest.player_session_id`.
2. Open the Bisocket control channel, register the CALLBACK listener, and send
   the empty CALLBACK stream-open request.
3. Process control commands until CREATE_CALLBACK_SOCKET arrives, then open and
   handshake the action-4 callback socket.
4. Adopt the callback client's Remoting session ID for the subsequent
   MageServer calls.
5. Run `connectUser`, fetch and validate `ServerState`, and send the typed
   `UserData` preferences through `connectSetUserData`.

If the login sequence fails after callback setup, the session attempts
server-side listener removal only while the primary request/response stream
remains synchronized. After an ambiguous transport failure it closes the
primary and local Bisocket sockets and skips further RPC cleanup, allowing the server-side lease
to expire normally rather than risking a late response being consumed by a
different request. The previous primary RPC session ID is restored in either
case. `UserSessionStartError` records the failed stage and any secondary
cleanup error, and exposes whether another RPC is safe. A successful
`ConnectedUserSession` returns the callback transport, registration
responses, and typed login result. Lease renewal timing remains caller-owned;
this entry point does not spawn a background task.

## Prompt-response RPC boundary

The Swift/C bridge queues supported prompt responses on the same serialized primary-RPC
worker used by application calls. The queue operation returns a call ID without waiting
for the network reply. A separate poll operation observes completion, leaving callback
socket polling, ordered event dispatch, and lease maintenance available while the
response is in flight.

The currently modeled response values are Boolean, Integer, String, UUID, and the
pinned XMage `ManaType` enum. The C ABI bounds outstanding completion handles to 64
per session. Local cancellation drops the completion handle only; it cannot revoke an
RPC that has already reached the transport.

`sendPlayerAction` is exposed through a typed Swift `XMagePlayerAction` model.
Action-specific builders cover the stock null, Integer, UUID and String payloads
observed in the pinned 1.4.64-V1 client/server code; the API deliberately does not
expose its arbitrary Java `Object` parameter or permit mismatched action/data pairs.
The server-side `GameController.sendPlayerAction` thread-affinity TODO remains an
upstream concern and is not changed by this client-only implementation.

## Callback-channel recovery policy

The runtime keeps callback transport recovery on the existing single-owner poll path.
On an action-2 or action-4 transport failure it marks recovery due immediately; a
transient recovery failure schedules up to five additional attempts at 250 ms, 500 ms,
1 s, 2 s and 4 s. The delay is capped at 4 s. The action-2 control socket and listener
registration are rebuilt, while the callback dispatcher, queued callbacks, and message
ordering cursor are retained.

The C ABI event poller calls the recovery state machine automatically from its normal
poll path and from backpressure-only maintenance polling. It does not spawn another
reader. The action-2 reconnect handshake is bounded and synchronous; while the action-4
stream-open RPC is pending on the serialized primary worker, each recovery poll
continues consuming action-2 PING/CREATE_CALLBACK_SOCKET commands so the replacement
action-4 socket can be established before the RPC reply arrives. The reply is
completed through nonblocking polling on later iterations. The callback poller never
waits on the lower-QoS RPC worker. The live-acceptance player-session ping also queues
under the runtime mutex and waits only after both Swift and FFI state locks are
released, on a utility-QoS task. Direct Rust integrations can schedule using
`callback_recovery_deadline` and call `recover_callback_transport_at`.

Recovery classifies failures rather than replaying arbitrary requests. Transient
callback-socket failures stay on the current session; ambiguous primary-RPC failures
require a fresh authenticated session; malformed protocol/control data and exhausted
retries are terminal for the active runtime.

## Session retry and primary-connection restoration

`XMageSessionController.connectWithRetry` provides bounded app-level startup retries
and automatic recovery when the Rust runtime enters `ReconnectRequired`. The controller
reads the stable runtime lifecycle through the C ABI; it does not infer recoverability
from transport error strings. Terminal poll, authentication and protocol failures do
not start a replacement session.

For primary-connection loss, the controller invokes the caller's options provider,
passes the previous authenticated player-session ID as `restoreSessionID`, and creates
fresh transport, player, lease, pinger and listener IDs. It keeps the last game/draft/chat
projection visible, clears stale prompt and callback history, and waits for the previous
poller/event consumer to stop before publishing the replacement session. The restore
token is retained if automatic attempts fail so a later manual retry can still restore
the same XMage player session.

The policy uses capped exponential delays and remains cancellable by disconnect, sleep,
a newer connect, or task cancellation. It does not replay an RPC after an ambiguous
transport failure: the server may already have processed that request.
