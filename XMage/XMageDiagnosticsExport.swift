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
