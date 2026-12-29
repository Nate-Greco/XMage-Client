# Rust networking core architecture

Status: initial workspace and callback contract committed; transport is not yet
implemented. This document defines the target boundaries.

## Runtime shape

```text
SwiftUI
  │ typed app intent / typed event (narrow FFI)
  ▼
xmage-client-core
  ├── session lifecycle, auth, leases, reconnect
  ├── callback ordering and event dispatch
  ├── game/lobby/table application models
  └── JSONL diagnostics (optional)
        │
        ├── xmage-protocol (generated DTOs + handwritten callback taxonomy)
        │
        ├── xmage-jboss-remoting (bisocket sockets, request pools, callback channel)
        │
        └── xmage-java-ser (lossless Java serialization graph codec)
                 │
                 ▼
             XMage 1.4.64-V1 server
```

The Rust crates are independent of SwiftUI, AppKit and Xcode. The only layer
that knows Swift's FFI representation is the future `xmage-ffi` crate.

## Boundaries and ownership

### Java serialization

`xmage-java-ser` owns Java Object Serialization v5, not XMage DTO semantics. The
initial bounded reader parses stream headers, strings, class and proxy descriptors,
objects, arrays, enums, references, block data, resets, serializable field data and
write-method annotations. It is not yet a complete Java codec: stream-level
exceptions, legacy non-block externalizable classes, writer parity and full
golden-fixture coverage remain open.
The reader and writer must preserve class descriptors, serial UIDs, class
hierarchies, field signatures, primitive values, object/array identity,
back-references, cycles, custom-write block data, enums, reset markers, modified
UTF-8 and long strings.

Use an arena/index-based graph representation (`NodeId` references into a
per-message node arena), not `Rc<RefCell<_>>` or a tree-only value. This keeps
cycles representable, avoids reference-count churn, is `Send`-friendly and
makes resource accounting explicit. Intern class descriptors and field names
within a stream epoch; clear handle tables exactly when `TC_RESET` is read.

### XMage schema and DTOs

`xmage-protocol` owns generated descriptions of Java serializable classes,
enums and `MageServer` method signatures for one exact XMage tag. A generator
must record the upstream commit, jar names, schema digest and generation tool
version.

Keep generated DTO shape separate from handwritten conversions and app types.
Unknown classes/fields must remain in the decoded graph. Missing optional fields
are defaults only when the pinned Java schema or observed fixtures justify that
default; do not silently default required protocol fields.

### JBoss Remoting 2 bisocket

`xmage-jboss-remoting` owns TCP framing, version markers, request/response
objects, callback/control sockets, lease pings and connection-pool lifecycle.
The current crate validates complete version-prefixed Java object-stream records
and can consume one record at a time from a persistent stream body, returning the
exact number of bytes consumed. It recognizes block-data version 22, `TC_RESET`,
then an object, with legacy versions 1/2 and the 254 close marker. It is not yet a
TCP socket owner or complete bisocket client. Persistent connection pools,
secondary control sockets, callback requests and lease handling are still planned.
The primary RPC path and callback path are independent: callbacks can arrive
while an RPC is in flight.

Use one writer owner per socket. Each request/response connection is serialized
through its owner; do not concurrently write Java serialization records to one
socket. Callback sockets feed a bounded channel, but a full channel must never
silently discard a prompt, table transition or user action. Coalesce only
verified replaceable full snapshots, and record any coalescing in diagnostics.

### Session and callback ordering

XMage assigns a per-session `messageId` to callbacks. Restore order before
applying state. Reorder buffers must have explicit maximum entries, byte budget
and gap timeout; a missing id must not stall the entire client forever. A
late callback after a gap was skipped is diagnostic and must not roll state
backwards.

Callback categories are not sufficient to determine coalescing. In particular,
`GAME_UPDATE_AND_INFORM` includes user-visible information and must not be
treated as an interchangeable `GAME_UPDATE`.

### Game state and reconnect

Treat `GameView` as a snapshot, not a set of commands. Preserve the latest
snapshot and active prompt per game **within the owning authenticated session**.
Do not share this cache across player sessions: server views can include a
player's own hand and playable-object data. Clear the entry at game completion
or session eviction. Reconnect should render the most recent cached state while
the server restores the live callback stream; the cache is not a replacement
for the server or a source of inferred game rules.

### Swift boundary

The Swift app receives application-level events and commands, not
`ClientCallback`, Java descriptors or JBoss types. Keep JSON projection for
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
- maximum pending callback count and pending byte size;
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
