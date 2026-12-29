# XMage Rust core

A UI-independent Rust client core for the SwiftUI XMage application.

The Rust workspace is deliberately separate from the Xcode project. It owns the
XMage wire protocol, Java object serialization, JBoss Remoting, session lifecycle,
typed callbacks and game-state events. Swift owns presentation and user input.

## Workspace crates

| Crate | Responsibility |
|---|---|
| `xmage-protocol` | Version-pinned callback catalog, Java DTO schema and protocol constants |
| `xmage-client-core` | Session orchestration, callback envelopes, typed events and app-facing commands |
| `xmage-java-ser` | Planned: bounded Java Object Serialization reader/writer and object graph |
| `xmage-jboss-remoting` | Planned: JBoss Remoting 2 bisocket transport |
| `xmage-ffi` | Planned: narrow Swift boundary; no UI or protocol logic |

## Build and test

From the repository root:

```sh
cargo test --manifest-path rust/Cargo.toml --workspace
```

The current first slice is the callback catalog and raw callback envelope. It is
not yet a working network client. The Java serialization and bisocket crates
must pass their fixture suites before live-server compatibility is claimed.

## Upstream pin

See [upstream-xmage.toml](upstream-xmage.toml). Schema generation must use the
exact pinned XMage release jars. Do not generate descriptors from an arbitrary
local XMage checkout and silently use them for another release.

## Design constraints

- No Java runtime or bridge is required at runtime.
- No game rules engine is ported; XMage remains authoritative.
- The hot path uses typed Rust values and immutable byte buffers. JSON is an
  optional diagnostic/interoperability projection, not the internal state model.
- Preserve the original serialized callback beside any decoded representation.
- Unknown callback names and unknown DTO fields must remain observable, not crash
  the session or disappear without a diagnostic.
- Every parser and decompressor has explicit resource limits.
- Callback delivery is ordered by XMage's per-session message ID, with bounded
  gap handling and no silent loss of prompts or table-changing events.
