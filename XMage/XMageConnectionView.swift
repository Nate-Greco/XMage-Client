#if os(macOS)
import AppKit
import SwiftUI

/// Minimal native session window. The deck-builder remains the app's main
/// experience; this window makes the verified networking bridge reachable
/// without embedding server credentials in source or defaults.
@MainActor
public struct XMageConnectionView: View {
    @ObservedObject private var controller: XMageSessionController

    @State private var primaryHost = "beta.xmage.today"
    @State private var primaryPort = "17171"
    @State private var callbackHost = ""
    @State private var callbackPort = ""
    @State private var username = ""
    @State private var password = ""
    @State private var restoreSessionID = ""

    public init(controller: XMageSessionController) {
        self._controller = ObservedObject(wrappedValue: controller)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            connectionForm

            HStack(spacing: 12) {
                Button {
                    connect()
                } label: {
                    if controller.isConnecting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Connect", systemImage: "network")
                    }
                }
                .disabled(controller.isConnecting || controller.isConnected || !canConnect)

                Button(role: .destructive) {
                    Task { await controller.disconnect() }
                } label: {
                    Label("Disconnect", systemImage: "xmark.circle")
                }
                .disabled(!controller.isConnected && !controller.isConnecting)

                Spacer()

                Text(controller.isConnected ? "Connected" : (controller.isConnecting ? "Connecting" : "Disconnected"))
                    .foregroundStyle(controller.isConnected ? .green : .secondary)
            }

            if let error = controller.lastError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            Divider()

            HStack {
                Text("Session events")
                    .font(.headline)
                Spacer()
                Text("\(controller.events.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            List(controller.events.reversed(), id: \.messageID) { event in
                DisclosureGroup {
                    Text(event.payloadJSON)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !event.rawWireBytes.isEmpty {
                        Text("Raw callback: \(event.rawWireBytes.count) bytes")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(event.methodName)
                                .font(.system(.body, design: .monospaced).weight(.semibold))
                            Spacer()
                            Text("#\(event.messageID)")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Text(event.eventKind)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.inset)
        }
        .padding(20)
        .frame(minWidth: 660, minHeight: 620)
        .navigationTitle("XMage Connection")
        .onDisappear {
            // Closing the dedicated connection window is equivalent to an
            // explicit disconnect; do not leave the listener or lease running.
            Task { await controller.disconnect() }
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.willSleepNotification
            )
        ) { _ in
            Task { await controller.handleSystemSleep() }
        }
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.didWakeNotification
            )
        ) { _ in
            controller.handleSystemWake()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: NSApplication.willTerminateNotification
            )
        ) { _ in
            Task { await controller.disconnect() }
        }
    }

    private var connectionForm: some View {
        Form {
            Section("Server") {
                TextField("Primary host", text: $primaryHost)
                TextField("Primary port", text: $primaryPort)
                TextField("Callback host override (optional)", text: $callbackHost)
                TextField("Callback locator port override (optional)", text: $callbackPort)
            }

            Section("Account") {
                TextField("Username", text: $username)
                SecureField("Password (leave blank for public beta)", text: $password)
                TextField("Restore session ID (optional)", text: $restoreSessionID)
            }

            Section("Protocol") {
                LabeledContent("Pinned XMage version", value: "1.4.64-V1")
                LabeledContent("Native ABI", value: "v\(XMageNativeSession.apiVersion)")
                Text("Session, lease, pinger and listener IDs are generated for each connection.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var canConnect: Bool {
        let host = primaryHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let primaryPortText = primaryPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let callbackPortText = callbackPort.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !host.isEmpty,
              let port = UInt16(primaryPortText),
              port != 0,
              !username.isEmpty else {
            return false
        }

        // Empty callback overrides intentionally request automatic local
        // interface/port selection in the Rust FFI.
        return callbackPortText.isEmpty
            || UInt16(callbackPortText).map { $0 != 0 } == true
    }

    private func connectionOptions() throws -> XMageNativeConnectionOptions {
        let primaryPortText = primaryPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let callbackPortText = callbackPort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let primaryPortValue = UInt16(primaryPortText), primaryPortValue != 0 else {
            throw XMageNativeSessionError.start("The primary server port must be between 1 and 65535.")
        }

        let callbackPortValue: UInt16
        if callbackPortText.isEmpty {
            callbackPortValue = 0
        } else if let parsed = UInt16(callbackPortText), parsed != 0 {
            callbackPortValue = parsed
        } else {
            throw XMageNativeSessionError.start(
                "The callback locator port must be empty or between 1 and 65535."
            )
        }

        return XMageNativeConnectionOptions(
            primaryHost: primaryHost.trimmingCharacters(in: .whitespacesAndNewlines),
            primaryPort: primaryPortValue,
            callbackHost: callbackHost.trimmingCharacters(in: .whitespacesAndNewlines),
            callbackPort: callbackPortValue,
            username: username,
            password: password,
            restoreSessionID: restoreSessionID.isEmpty ? nil : restoreSessionID,
            clientMajor: 1,
            clientMinor: 4,
            clientRelease: 64,
            clientBuildTime: "",
            clientReleaseInfo: "V1"
        )
    }

    private func connect() {
        Task {
            do {
                try await controller.connectWithRetry(
                    optionsProvider: { try self.connectionOptions() },
                    shouldRetry: XMageNativeSessionError.isRetryableStartupError
                )
            } catch {
                // The controller publishes the same error for presentation.
            }
        }
    }
}
#endif
