#if os(macOS)
import Foundation

@main
struct XMageLiveWireCaptureSmoke {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            fatalError("usage: capture-smoke <disabled|write|raw-limit|payload-limit> <directory>")
        }
        let mode = CommandLine.arguments[1]
        let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let fileURL = directory.appendingPathComponent("callbacks.jsonl")
        let fileManager = FileManager.default

        switch mode {
        case "disabled":
            precondition(ProcessInfo.processInfo.environment["XMAGE_LIVE_CAPTURE_DIR"] == nil)
            try XMageLiveWireCapture.appendIfConfigured(makeEvent(messageID: 1))
            precondition(!fileManager.fileExists(atPath: directory.path))
            print("XMage live wire capture disabled-by-default check passed.")

        case "write":
            precondition(ProcessInfo.processInfo.environment["XMAGE_LIVE_CAPTURE_DIR"] == directory.path)
            for index in 0..<256 {
                try XMageLiveWireCapture.appendIfConfigured(makeEvent(messageID: Int32(index)))
            }

            let data = try Data(contentsOf: fileURL)
            let lines = data.split(separator: 0x0A)
            precondition(lines.count == 256)
            guard
                let first = try JSONSerialization.jsonObject(with: Data(lines[0])) as? [String: Any],
                let last = try JSONSerialization.jsonObject(with: Data(lines[255])) as? [String: Any]
            else {
                fatalError("capture output was not JSONL JSON")
            }

            let raw = Data([0xAC, 0xED, 0x00, 0x05, 0x01, 0x02])
            precondition(first["message_id"] as? Int == 0)
            precondition(first["method_name"] as? String == "CALLBACK")
            precondition(first["event_kind"] as? String == "message.chat")
            precondition(first["object_id"] as? String == "test-game")
            precondition(first["payload_json"] as? String == #"{ "message": "fixture" }"#)
            precondition(first["raw_wire_byte_count"] as? Int == raw.count)
            precondition(first["raw_wire_bytes_base64"] as? String == raw.base64EncodedString())
            precondition(last["message_id"] as? Int == 255)

            var eventLimitRejected = false
            do {
                try XMageLiveWireCapture.appendIfConfigured(makeEvent(messageID: 256))
            } catch {
                eventLimitRejected = error.localizedDescription.contains("256 events")
            }
            precondition(eventLimitRejected)
            let dataAfterLimit = try Data(contentsOf: fileURL)
            precondition(dataAfterLimit == data)
            print("XMage live wire capture JSONL, raw-byte, and event-limit checks passed.")

        case "raw-limit":
            let oversized = Data(repeating: 0x7F, count: 48 * 1024 * 1024 + 1)
            var rejected = false
            do {
                try XMageLiveWireCapture.appendIfConfigured(
                    makeEvent(messageID: 1, rawWireBytes: oversized)
                )
            } catch {
                rejected = error.localizedDescription.contains("48 MiB")
            }
            precondition(rejected)
            precondition(!fileManager.fileExists(atPath: directory.path))
            print("XMage live wire capture raw-byte budget check passed.")

        case "payload-limit":
            let oversized = String(repeating: "x", count: 64 * 1024 * 1024 + 1)
            var rejected = false
            do {
                try XMageLiveWireCapture.appendIfConfigured(
                    makeEvent(messageID: 1, payloadJSON: oversized)
                )
            } catch {
                rejected = error.localizedDescription.contains("64 MiB")
            }
            precondition(rejected)
            precondition(!fileManager.fileExists(atPath: directory.path))
            print("XMage live wire capture payload budget check passed.")

        default:
            fatalError("unknown capture smoke mode: \(mode)")
        }
    }

    private static func makeEvent(
        messageID: Int32,
        payloadJSON: String = #"{ "message": "fixture" }"#,
        rawWireBytes: Data = Data([0xAC, 0xED, 0x00, 0x05, 0x01, 0x02])
    ) -> XMageNativeEvent {
        XMageNativeEvent(
            messageID: messageID,
            methodName: "CALLBACK",
            eventKind: "message.chat",
            objectID: "test-game",
            payloadJSON: payloadJSON,
            rawWireBytes: rawWireBytes
        )
    }
}
#endif
