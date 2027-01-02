import Foundation

/// Lossless-enough diagnostic record for one retained native callback.
/// The decoded JSON is kept as text and original wire bytes are base64 encoded.
public struct XMageDiagnosticEventRecord: Encodable, Equatable, Sendable {
    public let messageID: Int32
    public let methodName: String
    public let eventKind: String
    public let objectID: String?
    public let payloadJSON: String
    public let rawWireByteCount: Int
    public let rawWireBytesBase64: String

    public init(
        messageID: Int32,
        methodName: String,
        eventKind: String,
        objectID: String?,
        payloadJSON: String,
        rawWireBytes: Data
    ) {
        self.messageID = messageID
        self.methodName = methodName
        self.eventKind = eventKind
        self.objectID = objectID
        self.payloadJSON = payloadJSON
        self.rawWireByteCount = rawWireBytes.count
        self.rawWireBytesBase64 = rawWireBytes.base64EncodedString()
    }

    private enum CodingKeys: String, CodingKey {
        case messageID = "message_id"
        case methodName = "method_name"
        case eventKind = "event_kind"
        case objectID = "object_id"
        case payloadJSON = "payload_json"
        case rawWireByteCount = "raw_wire_byte_count"
        case rawWireBytesBase64 = "raw_wire_bytes_base64"
    }
}

/// Versioned diagnostic archive exported by the Network window.
/// It intentionally includes payload/chat content and raw callback bytes.
public struct XMageDiagnosticsArchive: Encodable, Equatable, Sendable {
    public let formatVersion: Int
    public let exportedAt: Date
    public let sessionPhase: String
    public let eventCount: Int
    public let events: [XMageDiagnosticEventRecord]

    public init(
        exportedAt: Date = Date(),
        sessionPhase: String,
        events: [XMageDiagnosticEventRecord]
    ) {
        self.formatVersion = 1
        self.exportedAt = exportedAt
        self.sessionPhase = sessionPhase
        self.eventCount = events.count
        self.events = events
    }

    public func encodedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    private enum CodingKeys: String, CodingKey {
        case formatVersion = "format_version"
        case exportedAt = "exported_at"
        case sessionPhase = "session_phase"
        case eventCount = "event_count"
        case events
    }
}

/// Optional raw callback capture for the live-acceptance runner. The artifact
/// contains full payload JSON and original serialized bytes; it is deliberately
/// disabled unless XMAGE_LIVE_CAPTURE_DIR is set by an explicit workflow input.
#if XMAGE_LIVE_ACCEPTANCE_TESTING
public final class XMageLiveWireCapture: @unchecked Sendable {
    private static let shared = XMageLiveWireCapture()
    private static let maximumEventCount = 256
    private static let maximumRawBytes = 48 * 1024 * 1024
    private static let maximumPayloadBytes = 64 * 1024 * 1024
    private static let maximumEncodedBytes = 160 * 1024 * 1024

    private let lock = NSLock()
    private var fileHandle: FileHandle?
    private var fileURL: URL?
    private var eventCount = 0
    private var rawByteCount = 0
    private var payloadByteCount = 0
    private var encodedByteCount = 0

    private enum CaptureError: LocalizedError {
        case eventLimit
        case byteLimit
        case payloadLimit
        case encodedLimit
        case directoryChanged
        case createFileFailed

        var errorDescription: String? {
            switch self {
            case .eventLimit:
                return "Live callback capture exceeded 256 events."
            case .byteLimit:
                return "Live callback capture exceeded 48 MiB of raw callback bytes."
            case .payloadLimit:
                return "Live callback capture exceeded 64 MiB of decoded JSON payload."
            case .encodedLimit:
                return "Live callback capture exceeded 160 MiB of encoded JSONL data."
            case .directoryChanged:
                return "Live callback capture directory changed during a session."
            case .createFileFailed:
                return "Could not create the live callback capture file."
            }
        }
    }

    private init() {}

    public static func appendIfConfigured(_ event: XMageNativeEvent) throws {
        guard
            let path = ProcessInfo.processInfo.environment["XMAGE_LIVE_CAPTURE_DIR"],
            !path.isEmpty
        else {
            return
        }
        try shared.append(event, directory: URL(fileURLWithPath: path, isDirectory: true))
    }

    private func append(_ event: XMageNativeEvent, directory: URL) throws {
        lock.lock()
        defer { lock.unlock() }

        let outputURL = directory.appendingPathComponent("callbacks.jsonl", isDirectory: false)
        if let fileURL, fileURL != outputURL {
            throw CaptureError.directoryChanged
        }
        guard eventCount < Self.maximumEventCount else {
            throw CaptureError.eventLimit
        }
        guard event.rawWireBytes.count <= Self.maximumRawBytes - rawByteCount else {
            throw CaptureError.byteLimit
        }
        let payloadBytes = event.payloadJSON.utf8.count
        guard payloadBytes <= Self.maximumPayloadBytes - payloadByteCount else {
            throw CaptureError.payloadLimit
        }

        if fileHandle == nil {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try FileManager.default.removeItem(at: outputURL)
            }
            guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
                throw CaptureError.createFileFailed
            }
            fileURL = outputURL
            fileHandle = try FileHandle(forWritingTo: outputURL)
        }

        let record = XMageDiagnosticEventRecord(
            messageID: event.messageID,
            methodName: event.methodName,
            eventKind: event.eventKind,
            objectID: event.objectID,
            payloadJSON: event.payloadJSON,
            rawWireBytes: event.rawWireBytes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var line = try encoder.encode(record)
        line.append(0x0A)
        guard line.count <= Self.maximumEncodedBytes - encodedByteCount else {
            throw CaptureError.encodedLimit
        }
        try fileHandle?.write(contentsOf: line)
        eventCount += 1
        rawByteCount += event.rawWireBytes.count
        payloadByteCount += payloadBytes
        encodedByteCount += line.count
    }
}
#endif
