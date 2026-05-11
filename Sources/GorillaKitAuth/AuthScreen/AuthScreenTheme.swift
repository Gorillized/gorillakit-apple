import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI)

// AuthScreenTheme is the typed theming surface for the drop-in auth UI.
// Every per-factor view reads its colors / radii / brand metadata from
// the resolved theme passed via SwiftUI environment so consumers can
// override either at the screen level (`AuthScreen(theme:)`) or via
// `.environment(\.authScreenTheme, ...)` higher in the tree.
//
// The shape mirrors the server-side CSS variable surface (T3.6-A): a
// small fixed set of semantic slots — primary brand color, text,
// background, error, border, plus typography and corner radius — is
// enough to give consumers brand consistency without exposing every
// per-control knob.
public struct AuthScreenTheme: Equatable, Sendable {
    public var primaryColor: Color
    public var primaryTextColor: Color
    public var backgroundColor: Color
    public var textColor: Color
    public var secondaryTextColor: Color
    public var errorColor: Color
    public var borderColor: Color
    public var fontDesign: Font.Design
    public var cornerRadius: CGFloat
    public var cardMaxWidth: CGFloat
    public var brandName: String
    public var logoSystemImageName: String?

    public init(
        primaryColor: Color = Color.accentColor,
        primaryTextColor: Color = .white,
        backgroundColor: Color = Color(.sRGB, white: 0.98, opacity: 1),
        textColor: Color = Color(.sRGB, white: 0.1, opacity: 1),
        secondaryTextColor: Color = Color(.sRGB, white: 0.4, opacity: 1),
        errorColor: Color = Color(.sRGB, red: 0.85, green: 0.2, blue: 0.2, opacity: 1),
        borderColor: Color = Color(.sRGB, white: 0.85, opacity: 1),
        fontDesign: Font.Design = .default,
        cornerRadius: CGFloat = 12,
        cardMaxWidth: CGFloat = 420,
        brandName: String = "",
        logoSystemImageName: String? = nil
    ) {
        self.primaryColor = primaryColor
        self.primaryTextColor = primaryTextColor
        self.backgroundColor = backgroundColor
        self.textColor = textColor
        self.secondaryTextColor = secondaryTextColor
        self.errorColor = errorColor
        self.borderColor = borderColor
        self.fontDesign = fontDesign
        self.cornerRadius = cornerRadius
        self.cardMaxWidth = cardMaxWidth
        self.brandName = brandName
        self.logoSystemImageName = logoSystemImageName
    }

    public static let `default` = AuthScreenTheme()

    public static let dark = AuthScreenTheme(
        primaryColor: Color(.sRGB, red: 0.36, green: 0.55, blue: 1, opacity: 1),
        primaryTextColor: .white,
        backgroundColor: Color(.sRGB, white: 0.08, opacity: 1),
        textColor: Color(.sRGB, white: 0.95, opacity: 1),
        secondaryTextColor: Color(.sRGB, white: 0.65, opacity: 1),
        errorColor: Color(.sRGB, red: 1, green: 0.42, blue: 0.42, opacity: 1),
        borderColor: Color(.sRGB, white: 0.2, opacity: 1)
    )
}

// SwiftUI environment plumbing — child views read the resolved theme
// without explicit prop-drilling so per-factor views stay terse.
private struct AuthScreenThemeKey: EnvironmentKey {
    static let defaultValue: AuthScreenTheme = .default
}

public extension EnvironmentValues {
    var authScreenTheme: AuthScreenTheme {
        get { self[AuthScreenThemeKey.self] }
        set { self[AuthScreenThemeKey.self] = newValue }
    }
}

#endif
