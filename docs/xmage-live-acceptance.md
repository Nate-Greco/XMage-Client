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
present on the repository's default branch. This workflow is being introduced
on `feat/rust-network-core`, so the Actions button becomes available after the
workflow lands on `main`; at dispatch time, select
`feat/rust-network-core` as the ref to test this implementation.

Until then, the same runner can be executed locally on macOS after setting
`XMAGE_PRIMARY_HOST`, `XMAGE_USERNAME`, and `XMAGE_PASSWORD` (and, when
needed, `XMAGE_CALLBACK_HOST`):

```sh
cargo build --manifest-path rust/Cargo.toml -p xmage-ffi --release
swiftc \
  -I rust/crates/xmage-ffi/include \
  -L rust/target/release -lxmage_ffi \
  XMage/XMageNativeSession.swift \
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

## Scope and limitations

This is a live transport/session acceptance test, not a complete playable-game
test. It does not create or join a table, send chat, start an AI game, exercise
game prompts, or force Bisocket/primary-connection failure. Those scenarios
need additional typed MageServer RPC APIs and server-side test orchestration.
Do not mark live compatibility complete until the workflow has run successfully
against the pinned server and the server/JDK build details and run URL are
recorded in the release checklist.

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
empty password. This acceptance is a live transport/session lifecycle pass,
not a playable-game acceptance; table, lobby, gameplay prompts, and forced
transport-recovery scenarios remain out of scope.
