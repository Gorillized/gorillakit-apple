import Foundation
#if canImport(SwiftUI)
import SwiftUI
#endif

#if canImport(SwiftUI)

// AuthScreenTheme is what an app gives the sign-in window to make it
// its own: the layout, its name, its logo, its accent and its fonts.
//
// What the theme leaves unset comes from the project's own settings
// (`look` of GET /v1/sign_in_options, see `resolving`); with neither,
// the layout is `circles`, there is no accent, and no name shows.
//
// The window is black, white and greys. An accent, when there is one,
// fills the main buttons and the wide "Last used" one (in light; in
// dark they are white), the ticks,
// rings the field in use, and in the
// classic layout colours the links; nothing else. The Apple button is
// never tinted.
public struct AuthScreenTheme: Equatable, Sendable {
    // layout chooses between the two layouts. Nil is the project's
    // choice, else `circles`.
    public var layout: AuthScreenLayout?
    // appName is the app's name, used in the window's words and read
    // out with the logo. Empty is the project's name, else none.
    public var appName: String
    // logo is the app's icon. Nil is the project's logo, else none.
    public var logo: AuthScreenLogo?
    // accent is the app's colour; accentDark is the one to use in
    // dark, a light tint that dark text reads on. Without accentDark
    // a light tint of the accent is made. Nil is the project's accent,
    // else none.
    public var accent: Color?
    public var accentDark: Color?
    // titleFontName and bodyFontName name custom fonts the app has
    // registered (a PostScript or family name). Nil is the system font.
    // Sizes still follow Dynamic Type.
    public var titleFontName: String?
    public var bodyFontName: String?
    // appearance forces light or dark; `.system` follows the device.
    public var appearance: Appearance
    public var light: AuthScreenPalette
    public var dark: AuthScreenPalette
    // maxWidth was the width of the old window's column. The card's
    // width is the layout's now; this is read by nothing.
    public var maxWidth: CGFloat
    // showsCredit: the "Powered by gkit" line under the card on the
    // first screen. nil follows the project (`look.hide_credit`), which
    // shows it unless it was turned off there; true or false is the
    // app's own word and wins.
    public var showsCredit: Bool?

    public enum Appearance: Equatable, Sendable {
        case system, light, dark
    }

    public init(
        appName: String = "",
        logo: AuthScreenLogo? = nil,
        accent: Color? = nil,
        accentDark: Color? = nil,
        titleFontName: String? = nil,
        bodyFontName: String? = nil,
        appearance: Appearance = .system,
        light: AuthScreenPalette = .standardLight,
        dark: AuthScreenPalette = .standardDark,
        maxWidth: CGFloat = 440,
        layout: AuthScreenLayout? = nil,
        showsCredit: Bool? = nil
    ) {
        self.showsCredit = showsCredit
        self.layout = layout
        self.appName = appName
        self.logo = logo
        self.accent = accent
        self.accentDark = accentDark
        self.titleFontName = titleFontName
        self.bodyFontName = bodyFontName
        self.appearance = appearance
        self.light = light
        self.dark = dark
        self.maxWidth = maxWidth
    }

    // default sets nothing: the project's look, else circles in black
    // and white, system fonts, light or dark with the device.
    public static let `default` = AuthScreenTheme()

    // resolving fills what this theme leaves unset from the project's
    // look. What the app set always wins. The project's accent is
    // taken only where the app set none, and the project's dark accent
    // only together with the project's accent and where the app set no
    // dark accent of its own.
    public func resolving(_ look: SignInLook?) -> AuthScreenTheme {
        guard let look else { return self }
        var out = self
        if out.layout == nil {
            out.layout = look.layoutValue
        }
        if out.showsCredit == nil, look.hideCredit == true {
            out.showsCredit = false
        }
        if out.appName.isEmpty, let name = look.appName {
            out.appName = name
        }
        if out.logo == nil, let url = look.logoURL {
            out.logo = .url(url)
        }
        if out.accent == nil, let rgb = SignInLook.rgb(look.accent) {
            out.accent = AuthScreenPalette.hex(rgb)
            if out.accentDark == nil {
                out.accentDark = SignInLook.rgb(look.accentDark).map(AuthScreenPalette.hex)
            }
        }
        return out
    }

    // creditShown: the "Powered by gkit" line is drawn (on the first
    // screen). Shown unless the app or the project turned it off.
    public var creditShown: Bool { showsCredit ?? true }

    // effectiveLayout is the layout that draws: the one set, else
    // circles.
    public var effectiveLayout: AuthScreenLayout { layout ?? .circles }

    // palette is the palette for a colour scheme, after `appearance`.
    public func palette(for scheme: ColorScheme) -> AuthScreenPalette {
        resolved(scheme) == .dark ? dark : light
    }

    // accentColor is the accent as a colour to draw text and lines
    // in (the classic layout's links, the text cursor): the accent in
    // light; in dark accentDark, else the accent where it can be read
    // on the dark card (3 to 1), else a light tint of it. Without an
    // accent it is the palette's ink.
    public func accentColor(for scheme: ColorScheme) -> Color {
        let drawn = resolved(scheme)
        let palette = palette(for: scheme)
        guard let accent else { return palette.ink }
        guard drawn == .dark else { return accent }
        if let accentDark { return accentDark }
        let environment = AuthScreenTheme.environment(.dark)
        let ratio = AuthScreenTheme.contrast(accent.resolve(in: environment), palette.sheet.resolve(in: environment))
        return ratio >= 3 ? accent : AuthScreenTheme.tint(of: accent)
    }

    // mainFill is what fills the main buttons (Continue, Allow, Done,
    // the round arrow): in light the accent, else the palette's action
    // colour; in dark always the palette's action colour, which is
    // white. A pale tint of the accent is never a large slab.
    public func mainFill(for scheme: ColorScheme) -> Color {
        let palette = palette(for: scheme)
        guard let accent, resolved(scheme) != .dark else { return palette.action }
        return accent
    }

    // mainText is what is written on mainFill.
    public func mainText(for scheme: ColorScheme) -> Color {
        guard accent != nil, resolved(scheme) != .dark else { return palette(for: scheme).actionText }
        return text(on: mainFill(for: scheme), scheme: scheme)
    }

    // markFill is what fills the small things: the ticks. It is the accent, in
    // dark as accentColor gives it; else the palette's action colour.
    public func markFill(for scheme: ColorScheme) -> Color {
        accent == nil ? palette(for: scheme).action : accentColor(for: scheme)
    }

    // markText is what is drawn on markFill.
    public func markText(for scheme: ColorScheme) -> Color {
        guard accent != nil else { return palette(for: scheme).actionText }
        return text(on: markFill(for: scheme), scheme: scheme)
    }

    // focusRing is the 1.5-point ring of the field that has the
    // keyboard: the accent (in dark, its tint), else the ink at 60%.
    public func focusRing(for scheme: ColorScheme) -> Color {
        accent == nil ? palette(for: scheme).ink.opacity(0.6) : accentColor(for: scheme)
    }

    // text is what can be read on `fill`: white where white can; on a
    // light fill the accent itself where that can, else near-black.
    private func text(on fill: Color, scheme: ColorScheme) -> Color {
        let environment = AuthScreenTheme.environment(resolved(scheme))
        let ground = fill.resolve(in: environment)
        let white = Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)
        if AuthScreenTheme.contrast(white.resolve(in: environment), ground) >= 3 {
            return white
        }
        if let accent, AuthScreenTheme.contrast(accent.resolve(in: environment), ground) >= 4.5 {
            return accent
        }
        return AuthScreenPalette.hex(0x111418)
    }

    // tint is a light tint of a colour: a quarter of it on white.
    internal static func tint(of colour: Color) -> Color {
        let c = colour.resolve(in: environment(.light))
        func mix(_ v: Float) -> Double { Double(v) * 0.25 + 0.75 }
        return Color(.sRGB, red: mix(c.red), green: mix(c.green), blue: mix(c.blue), opacity: 1)
    }

    private static func environment(_ scheme: ColorScheme) -> EnvironmentValues {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        return environment
    }

    // contrast is the WCAG contrast ratio of two colours, 1 to 21.
    internal static func contrast(_ first: Color.Resolved, _ second: Color.Resolved) -> Double {
        // A see-through colour is judged as mixed with black, which
        // on the dark card is close to what is seen.
        func luminance(_ colour: Color.Resolved) -> Double {
            Double(colour.opacity) * (0.2126 * Double(colour.linearRed) + 0.7152 * Double(colour.linearGreen) + 0.0722 * Double(colour.linearBlue))
        }
        let (a, b) = (luminance(first), luminance(second))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    // resolved is the scheme the window draws in.
    public func resolved(_ scheme: ColorScheme) -> ColorScheme {
        switch appearance {
        case .system: return scheme
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// AuthScreenLogo is the app's logo: a real image, or an SF Symbol.
public enum AuthScreenLogo: Equatable, @unchecked Sendable {
    // asset is an image in an asset catalog, by name; bundle nil is the
    // app's main bundle.
    case asset(String, bundle: Bundle? = nil)
    // image is any SwiftUI image.
    case image(Image)
    // symbol is an SF Symbol, drawn in the ink colour.
    case symbol(String)
    // url is a square image at an https address, loaded when the
    // window shows: the project's own logo comes this way. An address
    // that is not https is not loaded, and a logo that does not load
    // is left out (the step's own symbol stands in its place).
    case url(URL)
}

// AuthScreenPalette is the window's colours for one appearance.
public struct AuthScreenPalette: Equatable, Sendable {
    // sheet is the card.
    public var sheet: Color
    // ink is text and icons.
    public var ink: Color
    // muted is second lines and labels.
    public var muted: Color
    // hairline is the outline of the classic layout's card, fields and
    // buttons, and the lines between rows.
    public var hairline: Color
    // faint is "Last used", placeholders and an unticked ring.
    public var faint: Color
    // fill is the grey of the round buttons, the pill fields and the
    // chips.
    public var fill: Color
    // action and actionText are the main button where there is no
    // accent.
    public var action: Color
    public var actionText: Color
    // error is the colour of an error's line.
    public var error: Color

    // fill, when not given, is the ink at 7%.
    public init(
        sheet: Color, ink: Color, muted: Color, hairline: Color, faint: Color,
        action: Color, actionText: Color, error: Color, fill: Color? = nil
    ) {
        self.sheet = sheet
        self.ink = ink
        self.muted = muted
        self.hairline = hairline
        self.faint = faint
        self.fill = fill ?? ink.opacity(0.07)
        self.action = action
        self.actionText = actionText
        self.error = error
    }

    // The colours of the approved design (the hosted pages use the
    // same ones).
    public static let standardLight = AuthScreenPalette(
        sheet: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1),
        ink: AuthScreenPalette.hex(0x111418),
        muted: AuthScreenPalette.hex(0x5A6270),
        hairline: AuthScreenPalette.hex(0xD3D8DE),
        faint: AuthScreenPalette.hex(0x8A919C),
        action: AuthScreenPalette.hex(0x111418),
        actionText: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1),
        error: AuthScreenPalette.hex(0xB3261E),
        fill: AuthScreenPalette.hex(0xF0F1F3)
    )

    public static let standardDark = AuthScreenPalette(
        sheet: AuthScreenPalette.hex(0x1C1C1E),
        ink: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1),
        muted: AuthScreenPalette.hex(0xA1A1A6),
        hairline: AuthScreenPalette.hex(0x48484C),
        faint: AuthScreenPalette.hex(0x8E8E93),
        action: Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1),
        actionText: AuthScreenPalette.hex(0x1C1C1E),
        error: AuthScreenPalette.hex(0xFF8A7A),
        fill: AuthScreenPalette.hex(0x2C2C2E)
    )

    // The colours of the look before this one.
    @available(*, deprecated, renamed: "standardLight")
    public static var ledgerLight: AuthScreenPalette { standardLight }
    @available(*, deprecated, renamed: "standardDark")
    public static var ledgerDark: AuthScreenPalette { standardDark }

    // onGlass is the palette on the system's glass, whose grey changes
    // with what is behind it: fields, circles and lines that keep their
    // standard colours are drawn see-through instead, so they stand out
    // from it whatever it is.
    func onGlass(dark: Bool) -> AuthScreenPalette {
        let standard: AuthScreenPalette = dark ? .standardDark : .standardLight
        var copy = self
        // Darker than the glass in light, lighter in dark.
        if fill == standard.fill { copy.fill = standard.ink.opacity(dark ? 0.14 : 0.1) }
        // The greys are stronger, to be read over an app of the other
        // shade: a light sheet over a black app, a dark one over a white.
        let grey = AuthScreenPalette.hex(dark ? 0xD1D1D6 : 0x454B57)
        if muted == standard.muted { copy.muted = grey }
        if faint == standard.faint { copy.faint = grey }
        if hairline == standard.hairline { copy.hairline = standard.ink.opacity(dark ? 0.22 : 0.16) }
        return copy
    }

    // hex makes an sRGB colour from 0xRRGGBB.
    public static func hex(_ rgb: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255,
            opacity: 1
        )
    }
}

// The theme travels in the environment, so every part of the window
// reads it without being handed it.
private struct AuthScreenThemeKey: EnvironmentKey {
    static let defaultValue: AuthScreenTheme = .default
}

public extension EnvironmentValues {
    var authScreenTheme: AuthScreenTheme {
        get { self[AuthScreenThemeKey.self] }
        set { self[AuthScreenThemeKey.self] = newValue }
    }
}

extension AuthScreenTheme {
    // onGlass is the theme in the iPhone's sheet of glass.
    func onGlass() -> AuthScreenTheme {
        var copy = self
        copy.light = light.onGlass(dark: false)
        copy.dark = dark.onGlass(dark: true)
        return copy
    }
}

#endif
