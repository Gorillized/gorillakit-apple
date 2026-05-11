import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
@testable import GorillaKitAuth

#if canImport(SwiftUI)

final class AuthScreenThemeTests: XCTestCase {
    func testDefaultThemeHasBrandedAccents() {
        let theme = AuthScreenTheme.default
        XCTAssertEqual(theme.cornerRadius, 12)
        XCTAssertEqual(theme.cardMaxWidth, 420)
        XCTAssertTrue(theme.brandName.isEmpty)
        XCTAssertNil(theme.logoSystemImageName)
    }

    func testDarkThemeOverridesColors() {
        let dark = AuthScreenTheme.dark
        let light = AuthScreenTheme.default
        XCTAssertNotEqual(dark.backgroundColor, light.backgroundColor)
        XCTAssertNotEqual(dark.textColor, light.textColor)
    }

    func testCustomThemePropagatesViaInit() {
        var theme = AuthScreenTheme()
        theme.primaryColor = .red
        theme.brandName = "ACME"
        XCTAssertEqual(theme.primaryColor, .red)
        XCTAssertEqual(theme.brandName, "ACME")
    }

    @MainActor
    func testEnvironmentKeyDefaultsToDefault() {
        var values = EnvironmentValues()
        XCTAssertEqual(values.authScreenTheme, .default)
        var custom = AuthScreenTheme()
        custom.cornerRadius = 24
        values.authScreenTheme = custom
        XCTAssertEqual(values.authScreenTheme.cornerRadius, 24)
    }
}

#endif
