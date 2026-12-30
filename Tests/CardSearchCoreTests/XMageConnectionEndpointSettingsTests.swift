import XCTest
@testable import CardSearchCore

final class XMageConnectionEndpointSettingsTests: XCTestCase {
    func testBlankCallbackOverridesSelectAutomaticAddressAndPort() throws {
        let settings = try XMageConnectionEndpointSettings(
            primaryHost: "  beta.xmage.today  ",
            primaryPort: " 17171 ",
            callbackHost: "  ",
            callbackPort: ""
        )

        XCTAssertEqual(settings.primaryHost, "beta.xmage.today")
        XCTAssertEqual(settings.primaryPort, 17171)
        XCTAssertEqual(settings.callbackHost, "")
        XCTAssertEqual(settings.callbackPort, 0)
    }

    func testCallbackHostCanBeOverriddenWhilePortRemainsAutomatic() throws {
        let settings = try XMageConnectionEndpointSettings(
            primaryHost: "beta.xmage.today",
            primaryPort: "17171",
            callbackHost: "192.168.1.25",
            callbackPort: " "
        )

        XCTAssertEqual(settings.callbackHost, "192.168.1.25")
        XCTAssertEqual(settings.callbackPort, 0)
    }

    func testCallbackPortCanBeOverriddenWhileHostRemainsAutomatic() throws {
        let settings = try XMageConnectionEndpointSettings(
            primaryHost: "beta.xmage.today",
            primaryPort: "17171",
            callbackHost: "",
            callbackPort: "45678"
        )

        XCTAssertEqual(settings.callbackHost, "")
        XCTAssertEqual(settings.callbackPort, 45678)
    }

    func testBothCallbackOverridesCanBeProvided() throws {
        let settings = try XMageConnectionEndpointSettings(
            primaryHost: "beta.xmage.today",
            primaryPort: "17171",
            callbackHost: "192.168.1.25",
            callbackPort: "45678"
        )

        XCTAssertEqual(settings.callbackHost, "192.168.1.25")
        XCTAssertEqual(settings.callbackPort, 45678)
    }

    func testRejectsEmptyPrimaryHost() {
        XCTAssertThrowsError(
            try XMageConnectionEndpointSettings(
                primaryHost: "  ",
                primaryPort: "17171",
                callbackHost: "",
                callbackPort: ""
            )
        ) { error in
            XCTAssertEqual(error as? XMageConnectionEndpointValidationError, .emptyPrimaryHost)
        }
    }

    func testRejectsInvalidPrimaryPorts() {
        for value in ["", "0", "-1", "65536", "abc"] {
            XCTAssertThrowsError(
                try XMageConnectionEndpointSettings(
                    primaryHost: "beta.xmage.today",
                    primaryPort: value,
                    callbackHost: "",
                    callbackPort: ""
                ),
                "Expected primary port '\\(value)' to be rejected"
            ) { error in
                XCTAssertEqual(
                    error as? XMageConnectionEndpointValidationError,
                    .invalidPrimaryPort
                )
            }
        }
    }

    func testRejectsInvalidNonemptyCallbackPorts() {
        for value in ["0", "-1", "65536", "abc"] {
            XCTAssertThrowsError(
                try XMageConnectionEndpointSettings(
                    primaryHost: "beta.xmage.today",
                    primaryPort: "17171",
                    callbackHost: "",
                    callbackPort: value
                ),
                "Expected callback port '\\(value)' to be rejected"
            ) { error in
                XCTAssertEqual(
                    error as? XMageConnectionEndpointValidationError,
                    .invalidCallbackPort
                )
            }
        }
    }
}
