#if os(macOS)
import Darwin
import Foundation

private struct AcceptanceFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@main
struct XMageLiveAcceptance {
    static func main() {
        do {
            try run()
        } catch {
            fputs("XMAGE_LIVE_ACCEPTANCE_FAILED: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func run() throws {
        let environment = ProcessInfo.processInfo.environment
        let primaryHost = try required("XMAGE_PRIMARY_HOST", in: environment)
        let username = try required("XMAGE_USERNAME", in: environment)
        let password = environment["XMAGE_PASSWORD"] ?? ""
        let callbackHost = environment["XMAGE_CALLBACK_HOST"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let primaryPort = try port("XMAGE_PRIMARY_PORT", defaultValue: 17_171, in: environment)
        let callbackPort = try port("XMAGE_CALLBACK_PORT", defaultValue: 0, in: environment)
        guard primaryPort > 0 else {
            throw AcceptanceFailure(message: "XMAGE_PRIMARY_PORT must be a non-zero TCP port.")
        }
        let idleSeconds = try seconds("XMAGE_LIVE_IDLE_SECONDS", defaultValue: 12, in: environment)
        let callbackTimeout = try seconds(
            "XMAGE_LIVE_CALLBACK_TIMEOUT_SECONDS",
            defaultValue: 30,
            in: environment
        )
        let requireCallback = flag("XMAGE_LIVE_REQUIRE_CALLBACK", in: environment)
        let checkVersionMismatch = flag("XMAGE_LIVE_CHECK_VERSION_MISMATCH", in: environment)
        let checkInvalidCredentials = flag("XMAGE_LIVE_CHECK_INVALID_CREDENTIALS", in: environment)

        guard idleSeconds >= 6 else {
            throw AcceptanceFailure(message: "XMAGE_LIVE_IDLE_SECONDS must be at least 6 to cross a lease-renewal deadline.")
        }
        guard callbackTimeout > 0, callbackTimeout <= 180 else {
            throw AcceptanceFailure(message: "XMAGE_LIVE_CALLBACK_TIMEOUT_SECONDS must be between 1 and 180.")
        }

        let options = XMageNativeConnectionOptions(
            primaryHost: primaryHost,
            primaryPort: primaryPort,
            callbackHost: callbackHost,
            callbackPort: callbackPort,
            username: username,
            password: password,
            clientMajor: 1,
            clientMinor: 4,
            clientRelease: 64,
            clientBuildTime: environment["XMAGE_CLIENT_BUILD_TIME"] ?? "",
            clientReleaseInfo: "V1",
            connectTimeoutMilliseconds: 15_000,
            ioTimeoutMilliseconds: 30_000,
            callbackGapTimeoutMilliseconds: 2_000
        )

        guard XMageNativeSession.apiVersion == 2 else {
            throw AcceptanceFailure(message: "Unexpected native ABI version \(XMageNativeSession.apiVersion); expected 2.")
        }

        print("XMAGE_LIVE_SERVER=\(primaryHost):\(primaryPort)")
        print("XMAGE_LIVE_VERSION=1.4.64-V1")
        print("XMAGE_LIVE_CONNECTING=true")

        let session = try XMageNativeSession(options: options)
        var shutdownAttempted = false
        defer {
            if !shutdownAttempted {
                try? session.shutdown()
            }
        }

        print("XMAGE_LIVE_LOGIN_OK=true")
        let pollSeconds = requireCallback ? max(idleSeconds, callbackTimeout) : idleSeconds
        let deadline = ProcessInfo.processInfo.systemUptime + Double(pollSeconds)
        var callbacks = 0
        var previousMessageID: Int32?

        while ProcessInfo.processInfo.systemUptime < deadline {
            if let event = try session.nextEvent() {
                guard !event.methodName.isEmpty, !event.eventKind.isEmpty else {
                    throw AcceptanceFailure(message: "Received a callback without its method or event kind.")
                }
                guard !event.rawWireBytes.isEmpty else {
                    throw AcceptanceFailure(message: "Received callback \(event.methodName) without retained wire bytes.")
                }
                if let previousMessageID, event.messageID <= previousMessageID {
                    throw AcceptanceFailure(message: "Callback message IDs were not strictly increasing.")
                }
                previousMessageID = event.messageID
                callbacks += 1
                // Do not print callback payloads: they can contain account or game data.
                print("XMAGE_LIVE_CALLBACK=\(event.methodName) kind=\(event.eventKind) id=\(event.messageID) bytes=\(event.rawWireBytes.count)")
            } else {
                Thread.sleep(forTimeInterval: 0.01)
            }
        }

        if requireCallback && callbacks == 0 {
            throw AcceptanceFailure(
                message: "No server callback arrived within \(pollSeconds) seconds. Set up a peer login or server action, or disable XMAGE_LIVE_REQUIRE_CALLBACK for an idle-server lifecycle check."
            )
        }

        print("XMAGE_LIVE_POLL_OK=true")
        print("XMAGE_LIVE_CALLBACK_COUNT=\(callbacks)")
        print("XMAGE_LIVE_POLL_SECONDS=\(pollSeconds)")

        try session.shutdown()
        shutdownAttempted = true
        try session.shutdown() // Shutdown is intentionally idempotent.
        print("XMAGE_LIVE_LOGOUT_OK=true")

        if checkVersionMismatch {
            try verifyVersionMismatch(using: options)
        }
        if checkInvalidCredentials {
            try verifyInvalidCredentials(using: options)
        }

        print("XMAGE_LIVE_ACCEPTANCE_PASSED=true")
    }

    private static func verifyVersionMismatch(
        using baseOptions: XMageNativeConnectionOptions
    ) throws {
        var options = baseOptions
        options.clientRelease = 63
        do {
            let unexpectedSession = try XMageNativeSession(options: options)
            try? unexpectedSession.shutdown()
            throw AcceptanceFailure(message: "The server accepted client 1.4.63; strict 1.4.64-V1 version validation did not reject it.")
        } catch let failure as AcceptanceFailure {
            throw failure
        } catch {
            let message = error.localizedDescription.lowercased()
            // XMage 1.4.64 reports MageVersionException as "Wrong client version";
            // other server builds may format the same rejection as "version mismatch".
            guard message.contains("version mismatch")
                || message.contains("wrong client version")
                || message.contains("mageversionexception") else {
                throw AcceptanceFailure(message: "Expected a version-mismatch rejection, received: \(error.localizedDescription)")
            }
            guard !XMageNativeSessionError.isRetryableStartupError(error) else {
                throw AcceptanceFailure(message: "Version mismatch was incorrectly classified as retryable.")
            }
            print("XMAGE_LIVE_VERSION_MISMATCH_REJECTED=true")
        }
    }

    private static func verifyInvalidCredentials(
        using baseOptions: XMageNativeConnectionOptions
    ) throws {
        var options = baseOptions
        options.password += ".xmage-invalid-acceptance-password"
        do {
            let unexpectedSession = try XMageNativeSession(options: options)
            try? unexpectedSession.shutdown()
            throw AcceptanceFailure(message: "XMage accepted the deliberately invalid password; the server may have authentication disabled.")
        } catch let failure as AcceptanceFailure {
            throw failure
        } catch {
            let message = error.localizedDescription.lowercased()
            guard message.contains("rejected the login credentials") else {
                throw AcceptanceFailure(message: "Expected an invalid-credentials rejection, received: \(error.localizedDescription)")
            }
            guard !XMageNativeSessionError.isRetryableStartupError(error) else {
                throw AcceptanceFailure(message: "Invalid credentials were incorrectly classified as retryable.")
            }
            print("XMAGE_LIVE_INVALID_CREDENTIALS_REJECTED=true")
        }
    }

    private static func required(
        _ key: String,
        in environment: [String: String]
    ) throws -> String {
        guard let value = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            throw AcceptanceFailure(message: "Required environment variable \(key) is missing.")
        }
        return value
    }

    private static func port(
        _ key: String,
        defaultValue: UInt16,
        in environment: [String: String]
    ) throws -> UInt16 {
        guard let raw = environment[key], !raw.isEmpty else { return defaultValue }
        guard let value = UInt16(raw) else {
            throw AcceptanceFailure(message: "\(key) must be a valid TCP port.")
        }
        return value
    }

    private static func seconds(
        _ key: String,
        defaultValue: Int,
        in environment: [String: String]
    ) throws -> Int {
        guard let raw = environment[key], !raw.isEmpty else { return defaultValue }
        guard let value = Int(raw), value > 0 else {
            throw AcceptanceFailure(message: "\(key) must be a positive integer.")
        }
        return value
    }

    private static func flag(
        _ key: String,
        in environment: [String: String]
    ) -> Bool {
        ["1", "true", "yes", "on"].contains(
            (environment[key] ?? "").lowercased()
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
