#if os(macOS)
import Darwin
import Foundation
import XmageFFI

/// Swift-owned connection settings. Session credentials are copied into Rust
/// at start and should not be retained longer than the app requires.
public struct XMageNativeConnectionOptions: Sendable {
    public var primaryHost: String
    public var primaryPort: UInt16
    public var callbackHost: String
    public var callbackPort: UInt16
    public var username: String
    public var password: String
    public var transportSessionID: String
    public var playerSessionID: String
    public var restoreSessionID: String?
    public var leaseSessionID: String
    public var leasePingerID: String
    public var listenerID: String
    public var userID: String?
    public var clientMajor: Int32
    public var clientMinor: Int32
    public var clientRelease: Int32
    public var clientBuildTime: String
    public var clientReleaseInfo: String
    public var connectTimeoutMilliseconds: UInt32
    public var ioTimeoutMilliseconds: UInt32
    public var callbackGapTimeoutMilliseconds: UInt32

    public init(
        primaryHost: String,
        primaryPort: UInt16,
        callbackHost: String,
        callbackPort: UInt16,
        username: String,
        password: String,
        transportSessionID: String = UUID().uuidString,
        playerSessionID: String = UUID().uuidString,
        restoreSessionID: String? = nil,
        leaseSessionID: String = UUID().uuidString,
        leasePingerID: String = UUID().uuidString,
        listenerID: String = UUID().uuidString,
        userID: String? = nil,
        clientMajor: Int32,
        clientMinor: Int32,
        clientRelease: Int32,
        clientBuildTime: String,
        clientReleaseInfo: String,
        connectTimeoutMilliseconds: UInt32 = 10_000,
        ioTimeoutMilliseconds: UInt32 = 30_000,
        callbackGapTimeoutMilliseconds: UInt32 = 2_000
    ) {
        self.primaryHost = primaryHost
        self.primaryPort = primaryPort
        self.callbackHost = callbackHost
        self.callbackPort = callbackPort
        self.username = username
        self.password = password
        self.transportSessionID = transportSessionID
        self.playerSessionID = playerSessionID
        self.restoreSessionID = restoreSessionID
        self.leaseSessionID = leaseSessionID
        self.leasePingerID = leasePingerID
        self.listenerID = listenerID
        self.userID = userID
        self.clientMajor = clientMajor
        self.clientMinor = clientMinor
        self.clientRelease = clientRelease
        self.clientBuildTime = clientBuildTime
        self.clientReleaseInfo = clientReleaseInfo
        self.connectTimeoutMilliseconds = connectTimeoutMilliseconds
        self.ioTimeoutMilliseconds = ioTimeoutMilliseconds
        self.callbackGapTimeoutMilliseconds = callbackGapTimeoutMilliseconds
    }
}

public struct XMageNativeEvent: Sendable {
    public let messageID: Int32
    public let methodName: String
    public let eventKind: String
    public let objectID: String?
    public let payloadJSON: String
    public let rawWireBytes: Data
}

public enum XMageNativeSessionError: Error, LocalizedError {
    case start(String)
    case poll(String)
    case shutdown(String)
    case invalidEvent

    public var errorDescription: String? {
        switch self {
        case .start(let message): return "XMage session start failed: \(message)"
        case .poll(let message): return "XMage session poll failed: \(message)"
        case .shutdown(let message): return "XMage session shutdown failed: \(message)"
        case .invalidEvent: return "The Rust networking core returned an invalid event."
        }
    }
}

/// Owns one Rust session handle. Call nextEvent from a background task; the
/// underlying transport is polled synchronously and may perform a bounded
/// action-4 socket handshake. Always call shutdown on logout when possible.
public final class XMageNativeSession: @unchecked Sendable {
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public static var apiVersion: UInt32 {
        xmage_ffi_api_version()
    }

    public init(options: XMageNativeConnectionOptions) throws {
        var startError: UnsafeMutablePointer<CChar>?
        let strings: [String?] = [
            options.primaryHost,
            options.callbackHost,
            options.username,
            options.password,
            options.transportSessionID,
            options.playerSessionID,
            options.restoreSessionID,
            options.leaseSessionID,
            options.leasePingerID,
            options.listenerID,
            options.userID,
            options.clientBuildTime,
            options.clientReleaseInfo
        ]

        let created = withCStringPointers(strings) { pointers -> OpaquePointer? in
            var cOptions = XmageSessionOptions(
                primary_host: pointers[0],
                primary_port: options.primaryPort,
                callback_host: pointers[1],
                callback_port: options.callbackPort,
                username: pointers[2],
                password: pointers[3],
                transport_session_id: pointers[4],
                player_session_id: pointers[5],
                restore_session_id: pointers[6],
                lease_session_id: pointers[7],
                lease_pinger_id: pointers[8],
                listener_id: pointers[9],
                user_id_str: pointers[10],
                client_major: options.clientMajor,
                client_minor: options.clientMinor,
                client_release: options.clientRelease,
                client_build_time: pointers[11],
                client_release_info: pointers[12],
                connect_timeout_ms: options.connectTimeoutMilliseconds,
                io_timeout_ms: options.ioTimeoutMilliseconds,
                callback_gap_timeout_ms: options.callbackGapTimeoutMilliseconds
            )
            return xmage_session_start(&cOptions, &startError)
        }

        guard let created else {
            throw XMageNativeSessionError.start(takeCString(&startError) ?? "unknown error")
        }
        handle = created
    }

    /// Returns nil when no callback is ready. Invoke off the main UI thread.
    public func nextEvent() throws -> XMageNativeEvent? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else {
            throw XMageNativeSessionError.poll("session has already been shut down")
        }

        var eventPointer: UnsafeMutablePointer<XmageOwnedEvent>?
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_next_event(handle, &eventPointer, &errorPointer)
        if status < 0 {
            throw XMageNativeSessionError.poll(takeCString(&errorPointer) ?? "unknown error")
        }
        guard status == 1 else {
            return nil
        }
        guard let eventPointer else {
            throw XMageNativeSessionError.invalidEvent
        }
        defer { xmage_event_free(eventPointer) }

        let event = eventPointer.pointee
        guard
            let method = event.method_name,
            let kind = event.event_kind,
            let payload = event.payload_json
        else {
            throw XMageNativeSessionError.invalidEvent
        }
        let rawBytes: Data
        if event.raw_wire_length == 0 {
            rawBytes = Data()
        } else if let bytes = event.raw_wire_bytes {
            rawBytes = Data(bytes: bytes, count: event.raw_wire_length)
        } else {
            throw XMageNativeSessionError.invalidEvent
        }

        return XMageNativeEvent(
            messageID: event.message_id,
            methodName: String(cString: method),
            eventKind: String(cString: kind),
            objectID: event.object_id.map { String(cString: $0) },
            payloadJSON: String(cString: payload),
            rawWireBytes: rawBytes
        )
    }

    /// Consumes the native handle and attempts removeListener, lease release,
    /// callback socket shutdown, and primary RPC close.
    public func shutdown() throws {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        self.handle = nil
        var errorPointer: UnsafeMutablePointer<CChar>?
        let status = xmage_session_shutdown(handle, &errorPointer)
        guard status == 0 else {
            throw XMageNativeSessionError.shutdown(takeCString(&errorPointer) ?? "unknown error")
        }
    }

    deinit {
        if let handle {
            _ = xmage_session_shutdown(handle, nil)
        }
    }
}

private func withCStringPointers<T>(
    _ strings: [String?],
    body: ([UnsafePointer<CChar>?]) throws -> T
) rethrows -> T {
    let allocated: [UnsafeMutablePointer<CChar>?] = strings.map { value in
        guard let value else { return nil }
        return strdup(value)
    }
    defer {
        allocated.forEach { pointer in
            if let pointer {
                free(pointer)
            }
        }
    }
    return try body(allocated.map { pointer in
        pointer.map { UnsafePointer($0) }
    })
}

private func takeCString(_ pointer: inout UnsafeMutablePointer<CChar>?) -> String? {
    guard let value = pointer else { return nil }
    pointer = nil
    let message = String(cString: value)
    xmage_string_free(value)
    return message
}
#endif
