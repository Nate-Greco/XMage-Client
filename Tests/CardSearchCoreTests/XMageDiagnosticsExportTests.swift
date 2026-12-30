import XCTest
@testable import CardSearchCore

final class XMageDiagnosticsExportTests: XCTestCase {
    func testArchivePreservesEventMetadataPayloadAndBase64WireBytes() throws {
        let raw = Data([0xAC, 0xED, 0x00, 0x05, 0x01, 0x02])
        let event = XMageDiagnosticEventRecord(
            messageID: 12,
            methodName: "CHATMESSAGE",
            eventKind: "message.chat",
            objectID: "player-1",
            payloadJSON: #"{"username":"Alice","message":"hello"}"#,
            rawWireBytes: raw
        )
        let timestamp = Date(timeIntervalSince1970: 1_767_000_000)
        let archive = XMageDiagnosticsArchive(
            exportedAt: timestamp,
            sessionPhase: "game",
            events: [event]
        )

        let data = try archive.encodedJSON()
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(json["format_version"] as? Int, 1)
        XCTAssertEqual(json["session_phase"] as? String, "game")
        XCTAssertEqual(json["event_count"] as? Int, 1)
        XCTAssertNotNil(json["exported_at"] as? String)

        let records = try XCTUnwrap(json["events"] as? [[String: Any]])
        let exported = try XCTUnwrap(records.first)
        XCTAssertEqual(exported["message_id"] as? Int, 12)
        XCTAssertEqual(exported["method_name"] as? String, "CHATMESSAGE")
        XCTAssertEqual(exported["event_kind"] as? String, "message.chat")
        XCTAssertEqual(exported["object_id"] as? String, "player-1")
        XCTAssertEqual(exported["payload_json"] as? String, event.payloadJSON)
        XCTAssertEqual(exported["raw_wire_byte_count"] as? Int, raw.count)
        XCTAssertEqual(exported["raw_wire_bytes_base64"] as? String, raw.base64EncodedString())
    }

    func testArchiveSupportsNoEventsAndStillReportsSessionPhase() throws {
        let archive = XMageDiagnosticsArchive(sessionPhase: "idle", events: [])
        let data = try archive.encodedJSON()
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )

        XCTAssertEqual(json["event_count"] as? Int, 0)
        XCTAssertEqual(json["session_phase"] as? String, "idle")
        XCTAssertEqual((json["events"] as? [Any])?.count, 0)
    }
}
