import Foundation

/// Validated network endpoints supplied by the XMage connection form.
///
/// A blank callback host asks the native runtime to determine the local
/// interface used to reach the primary server. A blank callback port is
/// represented as zero, which asks the native runtime to reserve an ephemeral
/// callback locator port.
public struct XMageConnectionEndpointSettings: Equatable, Sendable {
    public let primaryHost: String
    public let primaryPort: UInt16
    public let callbackHost: String
    public let callbackPort: UInt16

    public init(
        primaryHost: String,
        primaryPort: String,
        callbackHost: String,
        callbackPort: String
    ) throws {
        let normalizedPrimaryHost = primaryHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedPrimaryHost.isEmpty else {
            throw XMageConnectionEndpointValidationError.emptyPrimaryHost
        }

        let normalizedPrimaryPort = primaryPort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedPrimaryPort = UInt16(normalizedPrimaryPort), parsedPrimaryPort != 0 else {
            throw XMageConnectionEndpointValidationError.invalidPrimaryPort
        }

        let normalizedCallbackHost = callbackHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCallbackPort = callbackPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedCallbackPort: UInt16

        if normalizedCallbackPort.isEmpty {
            parsedCallbackPort = 0
        } else if let value = UInt16(normalizedCallbackPort), value != 0 {
            parsedCallbackPort = value
        } else {
            throw XMageConnectionEndpointValidationError.invalidCallbackPort
        }

        self.primaryHost = normalizedPrimaryHost
        self.primaryPort = parsedPrimaryPort
        self.callbackHost = normalizedCallbackHost
        self.callbackPort = parsedCallbackPort
    }
}

public enum XMageConnectionEndpointValidationError: Error, Equatable, LocalizedError {
    case emptyPrimaryHost
    case invalidPrimaryPort
    case invalidCallbackPort

    public var errorDescription: String? {
        switch self {
        case .emptyPrimaryHost:
            return "Enter a primary XMage server host."
        case .invalidPrimaryPort:
            return "The primary server port must be between 1 and 65535."
        case .invalidCallbackPort:
            return "The callback locator port must be empty or between 1 and 65535."
        }
    }
}
