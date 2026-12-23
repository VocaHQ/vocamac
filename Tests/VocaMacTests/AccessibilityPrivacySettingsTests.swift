import XCTest
@testable import VocaMac

final class AccessibilityPrivacySettingsTests: XCTestCase {
    func testEarlierMacOSNamesTheAccessibilityPane() {
        let settings = AccessibilityPrivacySettings(version: .init(majorVersion: 26, minorVersion: 6, patchVersion: 0))
        XCTAssertEqual(settings.title, "Accessibility")
        XCTAssertEqual(
            settings.settingsURL?.absoluteString,
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        XCTAssertNil(settings.setupInstructions)
    }

    func testEarlyMacOS27NamesTheDeviceControlPane() {
        let settings = AccessibilityPrivacySettings(version: .init(majorVersion: 27, minorVersion: 2, patchVersion: 1))
        XCTAssertEqual(settings.title, "Device Control and Data Access")
        XCTAssertEqual(
            settings.settingsURL?.absoluteString,
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
        )
        XCTAssertNil(settings.setupInstructions)
    }

    func testMacOS273NamesTheOverridePaneAndExplainsManualAddition() throws {
        let settings = AccessibilityPrivacySettings(version: .init(majorVersion: 27, minorVersion: 3, patchVersion: 0))
        XCTAssertEqual(settings.title, "System & App Protection Override")
        XCTAssertEqual(
            settings.settingsURL?.absoluteString,
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
        )
        let instructions = try XCTUnwrap(settings.setupInstructions)
        XCTAssertTrue(instructions.contains("If it’s missing, click +"))
        XCTAssertTrue(instructions.contains("choose to override (or bypass) system protections"))
        XCTAssertTrue(instructions.contains("If its access is already enabled, quit and reopen VocaMac."))
    }
}
