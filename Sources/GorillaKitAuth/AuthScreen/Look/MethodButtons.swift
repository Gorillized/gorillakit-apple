import Foundation
#if canImport(SwiftUI)
import SwiftUI

// The buttons of the first screen: a round one per way in the circles
// layout, a full-width outlined one in classic.

// WayIcon is the icon of one way to sign in.
struct WayIcon: View {
    let way: AuthScreenMethod

    init(_ way: AuthScreenMethod) {
        self.way = way
    }

    var body: some View {
        switch way {
        case .apple: AppleMark()
        case .google: GoogleMark()
        case .github, .x, .claude, .chatgpt:
            if let provider = way.provider { ProviderMark(provider) }
        case .passkey: GlyphIcon(.key)
        case .magicLink, .password: GlyphIcon(.mail)
        case .agent: GlyphIcon(.agent)
        }
    }
}

// MethodCircle is one way to sign in as a grey circle with its name
// under it.
//
// Apple's circle is Apple's logo-only button, in black and white
// only. In light: white with a thin outline and a black logo. In dark: always
// white with a black logo (Apple's white style, which is the one for
// dark grounds). It is never
// grey, never the accent, and its colours follow no custom palette.
struct MethodCircle: View {
    let way: AuthScreenMethod
    let label: String
    let accessibilityLabel: String
    var busy: Bool = false
    let identifier: String
    let action: () -> Void
    private var style = WindowStyle()
    @Environment(\.isEnabled) private var isEnabled

    init(
        way: AuthScreenMethod, label: String, accessibilityLabel: String,
        busy: Bool = false, identifier: String, action: @escaping () -> Void
    ) {
        self.way = way
        self.label = label
        self.accessibilityLabel = accessibilityLabel
        self.busy = busy
        self.identifier = identifier
        self.action = action
    }


    // Colours is how one circle is painted.
    struct Colours: Equatable {
        var fill: Color
        var ink: Color
        // outline nil draws none.
        var outline: Color?
    }

    // colours of a way's circle. Apple's are fixed; the others come
    // from the palette.
    static func colours(_ way: AuthScreenMethod, dark: Bool, palette: AuthScreenPalette) -> Colours {
        if way == .apple {
            let black = Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 1)
            let white = Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)
            // In dark: Apple's white style. In light: white with a
            // line around it.
            return Colours(fill: white, ink: black, outline: dark ? nil : black.opacity(0.2))
        }
        return Colours(fill: palette.fill, ink: palette.ink, outline: nil)
    }

    private var colours: Colours {
        MethodCircle.colours(way, dark: style.dark, palette: style.palette)
    }

    var body: some View {
        let side = style.methodCircle
        let colours = self.colours
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    Circle().fill(colours.fill)
                    if let outline = colours.outline {
                        Circle().strokeBorder(outline, lineWidth: 1)
                    }
                    if busy {
                        WindowSpinner(color: colours.ink)
                    } else {
                        WayIcon(way)
                            .frame(width: style.methodIcon, height: style.methodIcon)
                            .foregroundStyle(colours.ink)
                    }
                }
                .frame(width: side, height: side)
                .alignmentGuide(.lineStart) { $0[.leading] }
                // The name under a circle grows with the text, but
                // stays a label.
                Text(label)
                    .font(style.label(style.methodLabel))
                    .foregroundStyle(style.palette.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(minWidth: style.methodColumn)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .opacity(isEnabled || busy ? 1 : 0.5)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(identifier)
    }
}

// LastUsedButton is the way this person last signed in with, in the
// circles layout: one button of the card's whole width above
// everything else, with its icon beside the full wording, and "Last
// used" in small type under it. It is painted as the classic layout's
// buttons are (Apple's by Apple's rules), in the field's round shape.
struct LastUsedButton: View {
    let way: AuthScreenMethod
    let title: String
    var busy: Bool = false
    let identifier: String
    let action: () -> Void
    private var style = WindowStyle()
    @Environment(\.isEnabled) private var isEnabled

    init(
        way: AuthScreenMethod, title: String, busy: Bool = false,
        identifier: String, action: @escaping () -> Void
    ) {
        self.way = way
        self.title = title
        self.busy = busy
        self.identifier = identifier
        self.action = action
    }

    var body: some View {
        let ink = ClassicMethodButton.ink(way, dark: style.dark, palette: style.palette)
        VStack(spacing: 6) {
            Button(action: action) {
                HStack(spacing: 9) {
                    Group {
                        if busy {
                            WindowSpinner(color: ink)
                        } else {
                            WayIcon(way).foregroundStyle(ink)
                        }
                    }
                    .frame(width: 20, height: 20)
                    Text(title)
                        .font(way == .apple ? style.systemFont(16, .medium) : style.font(16, .medium))
                        .foregroundStyle(ink)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: max(style.buttonHeight, WindowStyle.minTap))
                // The outline is a filled capsule under a smaller one: a
                // stroked one leaves a tick at each of its round ends.
                .background {
                    ZStack {
                        Capsule().fill(style.palette.sheet)
                        Capsule().fill(style.outline)
                        Capsule().fill(style.palette.sheet).padding(1)
                        Capsule().fill(ClassicMethodButton.ground(way, dark: style.dark)).padding(1)
                    }
                }
                .contentShape(Capsule())
            }
            .buttonStyle(PressDim())
            .opacity(isEnabled || busy ? 1 : 0.5)
            .accessibilityLabel(String(format: AuthScreenStrings.lastUsedAccessibility, title))
            .accessibilityIdentifier(identifier)
            Text(AuthScreenStrings.lastUsed)
                .font(style.label(12))
                .foregroundStyle(style.palette.faint)
                .lineLimit(1)
                .fixedSize()
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
    }
}

// ClassicMethodButton is one way to sign in in the classic layout: an
// outlined button with the icon at its left and the full wording, and
// a small "Last used" tag on its top right corner. Every way's button
// has one look: the card's ground in light, black in dark, the same
// outline, height, corners and weight of type.
//
// Apple's follows Apple's rules for a custom Sign in with Apple
// button: the words "Continue with Apple" in the system font, the
// logo beside them, white with an outline in light and black in dark.
struct ClassicMethodButton: View {
    let way: AuthScreenMethod
    let title: String
    var lastUsed: Bool = false
    var busy: Bool = false
    let identifier: String
    let action: () -> Void
    private var style = WindowStyle()
    @Environment(\.isEnabled) private var isEnabled

    init(
        way: AuthScreenMethod, title: String, lastUsed: Bool = false, busy: Bool = false,
        identifier: String, action: @escaping () -> Void
    ) {
        self.way = way
        self.title = title
        self.lastUsed = lastUsed
        self.busy = busy
        self.identifier = identifier
        self.action = action
    }

    private var apple: Bool { way == .apple }

    // ground and ink of a way's button. Apple's is black on white in
    // light and in dark (Apple's white style), whatever the palette.
    // The others: white on black in dark, the ink on the card in
    // light.
    static func ground(_ way: AuthScreenMethod, dark: Bool) -> Color {
        if way == .apple { return Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1) }
        return dark ? Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 1) : Color.clear
    }

    static func ink(_ way: AuthScreenMethod, dark: Bool, palette: AuthScreenPalette) -> Color {
        if way == .apple { return Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 1) }
        return dark ? Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1) : palette.ink
    }

    var body: some View {
        let ink = ClassicMethodButton.ink(way, dark: style.dark, palette: style.palette)
        Button(action: action) {
            ZStack {
                Text(title)
                    .font(apple ? style.systemFont(15, .medium) : style.font(15, .medium))
                    .foregroundStyle(ink)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 44)
                    .padding(.vertical, 4)
                HStack {
                    Group {
                        if busy {
                            WindowSpinner(color: ink)
                        } else {
                            WayIcon(way).foregroundStyle(ink)
                        }
                    }
                    .frame(width: 20, height: 20)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 15)
            }
            .frame(maxWidth: .infinity, minHeight: max(style.buttonHeight, WindowStyle.minTap))
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ClassicMethodButton.ground(way, dark: style.dark)))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(style.outline, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .opacity(isEnabled || busy ? 1 : 0.5)
        .overlay(alignment: .topTrailing) {
            if lastUsed {
                LastUsedTag()
            }
        }
        .accessibilityLabel(lastUsed ? String(format: AuthScreenStrings.lastUsedAccessibility, title) : title)
        .accessibilityIdentifier(identifier)
    }
}

#endif
