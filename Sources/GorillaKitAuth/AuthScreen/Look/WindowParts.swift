import Foundation
#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// The parts the sign-in window is made of. Each reads the look from
// the environment through WindowStyle and draws itself for the layout
// in use, so a step is written once for both.

// WindowSpinner turns while a request is in flight.
struct WindowSpinner: View {
    let color: Color
    var size: CGFloat = 18
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.75)
            .stroke(color, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(turning ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turning)
            .onAppear { turning = true }
            .accessibilityLabel(AuthScreenStrings.working)
    }
}

// RoundButton is the grey circle at the card's top right: an X to
// close, a chevron to go back. It is drawn at 44 points on a phone and
// at 30 elsewhere; its tap target is 44 everywhere.
struct RoundButton: View {
    let glyph: Glyph
    let label: String
    let identifier: String
    // cancels: Escape presses it.
    var cancels: Bool = false
    let action: () -> Void
    private var style = WindowStyle()
    @Environment(\.isEnabled) private var isEnabled

    init(_ glyph: Glyph, label: String, identifier: String, cancels: Bool = false, action: @escaping () -> Void) {
        self.glyph = glyph
        self.label = label
        self.identifier = identifier
        self.cancels = cancels
        self.action = action
    }

    private var side: CGFloat { style.cornerButton }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(style.palette.fill)
                GlyphIcon(glyph)
                    .frame(width: side > 40 ? 18 : 15, height: side > 40 ? 18 : 15)
                    .foregroundStyle(style.palette.muted)
            }
            .frame(width: side, height: side)
            .frame(width: WindowStyle.minTap, height: WindowStyle.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .keyboardShortcut(cancels ? .cancelAction : nil)
        .opacity(isEnabled ? 1 : 0.5)
        // The target reaches past the circle; the layout keeps the
        // circle's own size.
        .padding(-(WindowStyle.minTap - side) / 2)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

// LogoView draws the app's logo in a square. A logo at an address is
// loaded when the view shows; one that is not https, or that does not
// load, draws `fallback` instead (nothing, unless one is given).
struct LogoView<Fallback: View>: View {
    let logo: AuthScreenLogo
    let size: CGFloat
    @ViewBuilder var fallback: () -> Fallback
    private var style = WindowStyle()

    init(_ logo: AuthScreenLogo, size: CGFloat, @ViewBuilder fallback: @escaping () -> Fallback) {
        self.logo = logo
        self.size = size
        self.fallback = fallback
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
    }

    var body: some View {
        Group {
            switch logo {
            case .asset(let name, let bundle):
                Image(name, bundle: bundle).resizable().scaledToFill().clipShape(shape)
                    .frame(width: size, height: size)
            case .image(let image):
                image.resizable().scaledToFill().clipShape(shape)
                    .frame(width: size, height: size)
            case .symbol(let name):
                Image(systemName: name).resizable().scaledToFit().foregroundStyle(style.palette.ink)
                    .frame(width: size, height: size)
            case .url(let url):
                if LogoView.loads(url) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().scaledToFill().clipShape(shape)
                                .frame(width: size, height: size)
                        case .failure:
                            fallback()
                        default:
                            // On its way: the logo's room, empty.
                            Color.clear.frame(width: size, height: size)
                        }
                    }
                } else {
                    fallback()
                }
            }
        }
        .accessibilityHidden(true)
    }

    // loads: the address is one the window fetches. https only.
    static func loads(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
    }
}

extension LogoView where Fallback == EmptyView {
    init(_ logo: AuthScreenLogo, size: CGFloat) {
        self.init(logo, size: size, fallback: { EmptyView() })
    }
}

// HeadIcon is what stands at the head of a step: the app's logo, a
// grey circle with the step's symbol, or the filled tick of a step
// that went well.
enum HeadIcon: Equatable {
    case logo
    case glyph(Glyph)
    case done
}

struct HeadIconView: View {
    let icon: HeadIcon
    let size: CGFloat
    // square: the classic layout's tick is a rounded square.
    var square: Bool = false
    private var style = WindowStyle()

    init(_ icon: HeadIcon, size: CGFloat, square: Bool = false) {
        self.icon = icon
        self.size = size
        self.square = square
    }

    var body: some View {
        Group {
            switch icon {
            case .logo:
                if let logo = style.logo {
                    LogoView(logo, size: size) {
                        disc(.symbol("person"), fill: style.palette.fill, ink: style.palette.ink)
                    }
                } else {
                    disc(.symbol("person"), fill: style.palette.fill, ink: style.palette.ink)
                }
            case .glyph(let glyph):
                disc(glyph, fill: style.palette.fill, ink: style.palette.ink)
            case .done:
                disc(.check, fill: style.markFill, ink: style.markText)
            }
        }
        .accessibilityHidden(true)
    }

    private func disc(_ glyph: Glyph, fill: Color, ink: Color) -> some View {
        ZStack {
            if square {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(fill)
            } else {
                Circle().fill(fill)
            }
            GlyphIcon(glyph)
                .frame(width: size * 0.44, height: size * 0.44)
                .foregroundStyle(ink)
        }
        .frame(width: size, height: size)
    }
}

// StepLeave is the way back or out of a step. Every step of both
// layouts has one, or a main button that leaves ("Done", "Start
// again"). In circles it is the round X or back button at the top
// right (or a word, "Sign out"). In classic a `.close` is the X beside
// the app's name, and anything else a link: under the step, or beside
// the line under the title ("pat@example.com · Change").
struct StepLeave {
    enum Kind {
        case close, back, text
    }

    // Classic is where the classic layout draws a leave that is not
    // an X, and in which words.
    enum Classic: Equatable {
        case under(String)
        case beside(String)
    }

    var kind: Kind
    // title is the button's name for VoiceOver, and the word itself
    // for `.text`.
    var title: String
    // classic nil draws the link under the step, in `title`'s words.
    var classic: Classic?
    var identifier: String
    var action: () -> Void
}

// StepLink is a link on the line under a step's title: "Send a new
// code", "Change". It is a button of its own, with a 44-point target,
// and moves under the line where the two do not fit side by side.
struct StepLink {
    var title: String
    var identifier: String
    var enabled: Bool = true
    // cancels: Escape presses it.
    var cancels: Bool = false
    var action: () -> Void
}

extension StepLeave {
    // besideLink is the classic layout's link beside the line under
    // the title ("Change"). Escape leaves by it: the classic card has
    // no round button to take the key.
    var besideLink: StepLink? {
        guard kind != .close, case .beside(let words) = classic else { return nil }
        return StepLink(title: words, identifier: identifier, cancels: true, action: action)
    }
}

// SubLine is the grey line under a step's title, with a link after it
// when there is one: side by side with a middle dot between them where
// they fit, else the link on a line of its own.
struct SubLine: View {
    let text: Text
    var link: StepLink?
    private var style = WindowStyle()

    init(_ text: Text, link: StepLink? = nil) {
        self.text = text
        self.link = link
    }

    var body: some View {
        if let link {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    line.lineLimit(1)
                    Text("\u{00B7}")
                        .font(style.sub)
                        .foregroundStyle(style.palette.muted)
                        .accessibilityHidden(true)
                    button(link)
                }
                VStack(alignment: .leading, spacing: 2) {
                    line.fixedSize(horizontal: false, vertical: true)
                    button(link)
                }
            }
        } else {
            line.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var line: some View {
        text
            .font(style.sub)
            .foregroundStyle(style.palette.muted)
            .accessibilityIdentifier("auth.sub")
    }

    private func button(_ link: StepLink) -> some View {
        TextLink(
            link.title, identifier: link.identifier, font: style.sub.weight(.medium), cancels: link.cancels,
            action: link.action)
            .disabled(!link.enabled)
    }
}

// StepFrame arranges one step. In circles: icon, title and one grey
// line at the top left, the way out at the top right, the step's
// control along the bottom edge. In classic: logo and name, a big
// title, then everything in a column.
struct StepFrame<Middle: View, Bottom: View>: View {
    var icon: HeadIcon = .logo
    let title: String
    var sub: Text?
    // subLink is a link after `sub` in circles ("Send a new code").
    var subLink: StepLink?
    // The classic layout's own words, where they differ.
    var classicTitle: String?
    var classicSub: Text?
    // classicMark is drawn above the classic title (the tick of a step
    // that went well).
    var classicMark: HeadIcon?
    var leave: StepLeave?
    var identifier: String
    @ViewBuilder var middle: () -> Middle
    @ViewBuilder var bottom: () -> Bottom
    private var style = WindowStyle()

    init(
        icon: HeadIcon = .logo, title: String, sub: Text? = nil, subLink: StepLink? = nil,
        classicTitle: String? = nil, classicSub: Text? = nil, classicMark: HeadIcon? = nil,
        leave: StepLeave? = nil, identifier: String,
        @ViewBuilder middle: @escaping () -> Middle, @ViewBuilder bottom: @escaping () -> Bottom
    ) {
        self.icon = icon
        self.title = title
        self.sub = sub
        self.subLink = subLink
        self.classicTitle = classicTitle
        self.classicSub = classicSub
        self.classicMark = classicMark
        self.leave = leave
        self.identifier = identifier
        self.middle = middle
        self.bottom = bottom
    }

    var body: some View {
        Group {
            if style.isCircles {
                circles
            } else {
                classic
            }
        }
        .accessibilityIdentifier(identifier)
    }

    private var circles: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: style.headGap) {
                HeadIconView(icon, size: style.headIcon)
                VStack(alignment: .leading, spacing: style.compact ? 2 : 3) {
                    titleText(title)
                    if let sub, !style.isSimple {
                        SubLine(sub, link: subLink)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: style.headIcon, alignment: .leading)
                if let leave {
                    leaveControl(leave)
                }
            }
            // In simple the line has the card's whole width, under the head.
            if let sub, style.isSimple {
                SubLine(sub, link: subLink)
                    .padding(.top, 10)
            }
            middle()
            Spacer(minLength: 14)
            bottom()
        }
    }

    // The classic layout's link beside the line under the title.
    private var besideLink: StepLink? { leave?.besideLink }

    // The classic layout's link under the step.
    private var underLink: String? {
        guard let leave, leave.kind != .close else { return nil }
        switch leave.classic {
        case .under(let words): return words
        case .beside: return (classicSub ?? sub) == nil ? leave.title : nil
        case nil: return leave.title
        }
    }

    private var classic: some View {
        VStack(alignment: .leading, spacing: 0) {
            ClassicBrand(close: leave.flatMap { $0.kind == .close ? $0 : nil })
            if let classicMark {
                HeadIconView(classicMark, size: 52, square: true)
                    .padding(.top, 26)
            }
            titleText(classicTitle ?? title)
                .padding(.top, 24)
            if let text = classicSub ?? sub {
                SubLine(text, link: besideLink)
                    .padding(.top, 8)
            }
            middle()
            bottom()
            if let leave, let underLink {
                // Escape leaves by it: the classic card has no round
                // button to take the key.
                TextLink(underLink, identifier: leave.identifier, cancels: true, action: leave.action)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 16)
            }
        }
    }

    private func titleText(_ text: String) -> some View {
        Text(text)
            .font(style.title)
            .tracking(style.titleTracking)
            .foregroundStyle(style.palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("auth.title")
    }

    @ViewBuilder
    private func leaveControl(_ leave: StepLeave) -> some View {
        switch leave.kind {
        case .close:
            RoundButton(.close, label: leave.title, identifier: leave.identifier, cancels: true, action: leave.action)
        case .back:
            RoundButton(.back, label: leave.title, identifier: leave.identifier, cancels: true, action: leave.action)
        case .text:
            Button(action: leave.action) {
                Text(leave.title)
                    .font(style.font(15))
                    .foregroundStyle(style.palette.muted)
                    .frame(minWidth: WindowStyle.minTap, minHeight: WindowStyle.minTap)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressDim())
            .keyboardShortcut(.cancelAction)
            .padding(.vertical, -(WindowStyle.minTap - 22) / 2)
            .accessibilityIdentifier(leave.identifier)
        }
    }
}

extension StepFrame where Middle == EmptyView {
    init(
        icon: HeadIcon = .logo, title: String, sub: Text? = nil, subLink: StepLink? = nil,
        classicTitle: String? = nil, classicSub: Text? = nil, classicMark: HeadIcon? = nil,
        leave: StepLeave? = nil, identifier: String,
        @ViewBuilder bottom: @escaping () -> Bottom
    ) {
        self.init(
            icon: icon, title: title, sub: sub, subLink: subLink, classicTitle: classicTitle,
            classicSub: classicSub, classicMark: classicMark, leave: leave, identifier: identifier,
            middle: { EmptyView() }, bottom: bottom)
    }
}

// ClassicBrand is the classic card's first line: the logo and the
// app's name, and the X where the window can close.
struct ClassicBrand: View {
    var close: StepLeave?
    private var style = WindowStyle()

    init(close: StepLeave? = nil) {
        self.close = close
    }

    var body: some View {
        HStack(spacing: 9) {
            HStack(spacing: 9) {
                if let logo = style.logo {
                    LogoView(logo, size: 28)
                }
                if !style.appName.isEmpty {
                    Text(style.appName)
                        .font(style.font(15, .semibold))
                        .foregroundStyle(style.palette.ink)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("auth.brand")
            Spacer(minLength: 0)
            if let close {
                RoundButton(.close, label: close.title, identifier: "auth.cancel", cancels: true, action: close.action)
            }
        }
        .frame(minHeight: 28)
    }
}

// WindowText builds the window's running text.
enum WindowText {
    // filled is `format` with its one %@ filled by `value` in the ink.
    static func filled(_ format: String, _ value: String, ink: Color) -> Text {
        guard let range = format.range(of: "%@") else { return Text(format) }
        return Text(String(format[..<range.lowerBound]))
            + Text(value).foregroundColor(ink)
            + Text(String(format[range.upperBound...]))
    }
}

// TextLink is a text link under or beside a control: ink and
// underlined in circles, the accent in classic. It is a button, so
// VoiceOver reaches it as one, and its tap target is 44 points tall
// whatever the line's height. `cancels`: Escape presses it.
struct TextLink: View {
    let title: String
    // lead is said before the link and not underlined; pressing it works
    // too.
    var lead: String?
    let identifier: String
    var font: Font?
    var cancels: Bool = false
    let action: () -> Void
    private var style = WindowStyle()
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ title: String, lead: String? = nil, identifier: String, font: Font? = nil, cancels: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.lead = lead
        self.identifier = identifier
        self.font = font
        self.cancels = cancels
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            words
                .font(font ?? style.linkFont)
                // One line; more at the largest text sizes, never cut.
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 12)
                .frame(minWidth: WindowStyle.minTap, minHeight: WindowStyle.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .keyboardShortcut(cancels ? .cancelAction : nil)
        .opacity(isEnabled ? 1 : 0.5)
        .padding(.vertical, -12)
        .accessibilityIdentifier(identifier)
    }

    private var words: Text {
        let link = Text(title).underline().foregroundStyle(style.link)
        guard let lead else { return link }
        return Text(lead + " ").fontWeight(.regular).foregroundStyle(style.palette.muted) + link
    }
}

// LastUsedTag is the small "Last used" tag on the top right corner of
// a classic button.
struct LastUsedTag: View {
    private var style = WindowStyle()

    init() {}

    var body: some View {
        Text(AuthScreenStrings.lastUsed)
            .font(style.tag)
            .foregroundStyle(style.palette.muted)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(Capsule().fill(style.palette.sheet))
            .overlay(Capsule().strokeBorder(style.outline, lineWidth: 1))
            .offset(x: -10, y: -9)
            .accessibilityHidden(true)
    }
}

// FooterBand is the grey band along the classic card's bottom edge:
// the line that changes between Sign in and Sign up, or who is signed
// in. It reaches the card's edges through the card's padding.
struct FooterBand<Content: View>: View {
    @ViewBuilder var content: () -> Content
    private var style = WindowStyle()

    init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .padding(.horizontal, 12)
            .background(style.palette.fill)
            .overlay(alignment: .top) {
                Rectangle().fill(style.palette.hairline).frame(height: 1)
            }
            .padding(.horizontal, -style.cardPadH)
            .padding(.bottom, -style.cardPadV)
    }
}

// ErrorLine is an error: one line in the error colour, directly over
// or under the control it is about. VoiceOver hears it when it
// appears.
struct ErrorLine: View {
    let message: String
    private var style = WindowStyle()

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Text(message)
            .font(style.small)
            .foregroundStyle(style.palette.error)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("auth.error")
            .onAppear { announce(message) }
            .onChange(of: message) { _, new in announce(new) }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
}

// HintLine is a quiet line that comes by itself, where an ErrorLine
// would be. VoiceOver hears it when it appears.
struct HintLine: View {
    let hint: String
    private var style = WindowStyle()

    init(_ hint: String) {
        self.hint = hint
    }

    var body: some View {
        Text(hint)
            .font(style.small)
            .foregroundStyle(style.palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("auth.code.hint")
            .onAppear { AccessibilityNotification.Announcement(hint).post() }
    }
}

// MainButton is a step's main button: a full-width pill in circles, a
// rounded box in classic, filled with the accent (or ink) in light and
// white in dark.
// `secondary` is its quiet twin ("Deny", "Connect an agent").
struct MainButton: View {
    let title: String
    var busy: Bool = false
    var dimmed: Bool = false
    var secondary: Bool = false
    // outlined: a pill on the card's own ground with a line around it, for
    // a step's button where another one leads. It must not be grey under a
    // grey field. Return still presses it.
    var outlined: Bool = false
    // takesReturn: Return presses the button. Not for a button that
    // gives something away ("Allow"): a Return held a moment too long
    // on the step before must not press it.
    var takesReturn: Bool = true
    // width fixes the button's width; nil fills the row.
    var width: CGFloat?
    var height: CGFloat?
    // lastUsed puts the "Last used" tag on the button's top right
    // corner (the classic Continue button, when the person last signed
    // in by email) and says so to VoiceOver.
    var lastUsed: Bool = false
    let identifier: String
    let action: () -> Void
    private var style = WindowStyle()

    // pressesOnReturn: Return presses the button.
    var pressesOnReturn: Bool { takesReturn && !secondary }

    init(
        title: String, busy: Bool = false, dimmed: Bool = false, secondary: Bool = false, outlined: Bool = false,
        takesReturn: Bool = true, width: CGFloat? = nil, height: CGFloat? = nil, lastUsed: Bool = false,
        identifier: String, action: @escaping () -> Void
    ) {
        self.lastUsed = lastUsed
        self.title = title
        self.busy = busy
        self.dimmed = dimmed
        self.secondary = secondary
        self.outlined = outlined
        self.takesReturn = takesReturn
        self.width = width
        self.height = height
        self.identifier = identifier
        self.action = action
    }

    private var fill: Color {
        if secondary { return style.isCircles ? style.palette.fill : Color.clear }
        return style.mainFill
    }

    // dimsWords: without a line the pill keeps its ground while it is
    // dimmed, or it is lost in the glass.
    private var dimsWords: Bool { dimmed && outlined && style.lineless }

    private var ink: Color { secondary || outlined ? style.palette.ink : style.mainText }

    var body: some View {
        let tall = height ?? style.buttonHeight
        Button(action: action) {
            HStack(spacing: 8) {
                if busy {
                    WindowSpinner(color: ink, size: 16)
                }
                // A long label, or large text, shrinks and then takes a
                // second line; it is never cut short.
                Text(title)
                    .font(style.button)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(ink)
            .opacity(dimsWords ? style.disabledOpacity : 1)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .frame(width: width)
            .frame(minHeight: max(tall, WindowStyle.minTap))
            .background {
                if outlined && style.lineless {
                    Capsule().fill(WindowStyle.glassFill(dark: style.dark, underField: true))
                        .modifier(GlassLift(on: !style.dark))
                } else if style.isCircles && outlined {
                    // The outline is a filled capsule under a smaller one,
                    // as LastUsedButton's.
                    // Drawn as one, so that a dimmed one shows no layers.
                    ZStack {
                        Capsule().fill(style.palette.sheet)
                        Capsule().fill(style.quietLine)
                        Capsule().fill(style.palette.sheet).padding(1)
                    }
                    .compositingGroup()
                } else if style.isCircles {
                    Capsule().fill(fill)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fill)
                    if secondary {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(style.outline, lineWidth: 1)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .keyboardShortcut(pressesOnReturn ? .defaultAction : nil)
        .disabled(busy || dimmed)
        .opacity(dimmed && !dimsWords ? style.disabledOpacity : (busy ? 0.7 : 1))
        .overlay(alignment: .topTrailing) {
            if lastUsed && !style.isCircles {
                LastUsedTag()
            }
        }
        .accessibilityLabel(lastUsed ? String(format: AuthScreenStrings.lastUsedAccessibility, title) : title)
        .accessibilityIdentifier(identifier)
    }
}

// ArrowButton is the round arrow that sends what a field holds: inside
// the pill field, and beside a code. A spinner takes the arrow's place
// while the request is in flight.
struct ArrowButton: View {
    var size: CGFloat = 38
    var busy: Bool = false
    var dimmed: Bool = false
    let label: String
    let action: () -> Void
    private var style = WindowStyle()

    init(size: CGFloat = 38, busy: Bool = false, dimmed: Bool = false, label: String, action: @escaping () -> Void) {
        self.size = size
        self.busy = busy
        self.dimmed = dimmed
        self.label = label
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(style.mainFill)
                if busy {
                    WindowSpinner(color: style.mainText, size: size * 0.42)
                } else {
                    GlyphIcon(.arrow)
                        .frame(width: size * 0.52, height: size * 0.52)
                        .foregroundStyle(style.mainText)
                }
            }
            .frame(width: size, height: size)
            .frame(width: max(size, WindowStyle.minTap), height: max(size, WindowStyle.minTap))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .keyboardShortcut(.defaultAction)
        .disabled(busy || dimmed)
        .opacity(dimmed ? style.disabledOpacity : 1)
        .padding(-(max(size, WindowStyle.minTap) - size) / 2)
        .accessibilityLabel(label)
        .accessibilityIdentifier("auth.primary")
    }
}

// StepField is a step's one text field with the control that sends it.
// In circles: a grey pill with a round arrow inside. In simple: the pill
// with the main button under it. In classic: a
// label, an outlined field and the main button under it.
struct StepField<Extra: View>: View {
    enum Kind {
        case email, password, oneTimeCode
    }

    let label: String
    @Binding var text: String
    let kind: Kind
    var placeholder: String = ""
    var invalid: Bool = false
    var busy: Bool = false
    var dimmed: Bool = false
    // error is said directly over the pill, and between the field and
    // the button in classic.
    var error: String?
    // errorBelow: the pill's error is said under it instead.
    var errorBelow: Bool = false
    let buttonTitle: String
    let identifier: String
    // focuses: the field takes the keyboard as the step appears.
    var focuses: Bool = true
    // lastUsed marks the classic button "Last used"; over the pill it
    // is the small label above its left end.
    var lastUsed: Bool = false
    // leads: the button under the field is the step's main one. False
    // where another button leads, and this one is quiet.
    var leads: Bool = true
    let onSubmit: () -> Void
    // extra sits between the classic field and its button (the Sign
    // up view's terms tick).
    @ViewBuilder var extra: () -> Extra
    private var style = WindowStyle()
    @FocusState private var focused: Bool
    @Environment(\.authScreenReveal) private var reveal

    // buttonID names the button under the field, for the window to keep it
    // above the keyboard.
    static var buttonID: String { "auth.field.button" }

    init(
        label: String, text: Binding<String>, kind: Kind, placeholder: String = "",
        invalid: Bool = false, busy: Bool = false, dimmed: Bool = false, error: String? = nil,
        errorBelow: Bool = false,
        buttonTitle: String, identifier: String, focuses: Bool = true, lastUsed: Bool = false,
        leads: Bool = true, onSubmit: @escaping () -> Void, @ViewBuilder extra: @escaping () -> Extra
    ) {
        self.errorBelow = errorBelow
        self.lastUsed = lastUsed
        self.leads = leads
        self.label = label
        self._text = text
        self.kind = kind
        self.placeholder = placeholder
        self.invalid = invalid
        self.busy = busy
        self.dimmed = dimmed
        self.error = error
        self.buttonTitle = buttonTitle
        self.identifier = identifier
        self.focuses = focuses
        self.onSubmit = onSubmit
        self.extra = extra
    }

    var body: some View {
        Group {
            if style.isCircles {
                pill
            } else {
                boxed
            }
        }
        .onAppear { if focuses { focused = true } }
        .onChange(of: focused) { _, now in
            // The keyboard is coming up: the button under the field
            // stays in view.
            if now && (style.isSimple || !style.isCircles) { reveal?(StepField.buttonID) }
        }
    }

    private var pill: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error, !errorBelow {
                ErrorLine(error)
            }
            if lastUsed {
                Text(AuthScreenStrings.lastUsed)
                    .font(style.label(style.compact ? 12 : 10))
                    .foregroundStyle(style.palette.faint)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.leading, 20)
                    .padding(.bottom, -5)
                    .accessibilityHidden(true)
            }
            HStack(spacing: 8) {
                if style.isSimple && kind == .email {
                    GlyphIcon(.mail)
                        .frame(width: 20, height: 20)
                        .foregroundStyle(style.palette.faint)
                        .accessibilityHidden(true)
                }
                input
                if !style.isSimple {
                    ArrowButton(
                        size: style.arrowButton, busy: busy, dimmed: dimmed, label: buttonTitle,
                        action: onSubmit)
                }
            }
            .padding(.leading, 20)
            .padding(.trailing, style.isSimple ? 20 : (style.compact ? 6 : 7))
            .frame(minHeight: style.fieldHeight)
            // The ring of a field that is not right is a filled
            // capsule under a smaller one.
            .background(Capsule().fill(style.palette.fill).padding(invalid ? 1.5 : 0))
            .background(Capsule().fill(invalid ? style.palette.error : Color.clear))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            if let error, errorBelow {
                ErrorLine(error)
            }
            extra()
            if style.isSimple {
                MainButton(
                    title: buttonTitle, busy: busy, dimmed: dimmed, outlined: !leads,
                    identifier: "auth.primary", action: onSubmit)
                    .padding(.top, 2)
                    .id(StepField.buttonID)
            }
        }
    }

    private var boxed: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(style.fieldLabel)
                .foregroundStyle(style.palette.ink)
                .accessibilityHidden(true)
            input
                .padding(.horizontal, 14)
                .frame(minHeight: max(style.fieldHeight, WindowStyle.minTap))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            invalid ? style.palette.error : (focused ? style.focusRing : style.palette.hairline),
                            lineWidth: focused || invalid ? 1.5 : 1)
                }
                .contentShape(Rectangle())
                .onTapGesture { focused = true }
                .padding(.top, 7)
            extra()
            if let error {
                ErrorLine(error)
                    .padding(.top, 10)
            }
            MainButton(
                title: buttonTitle, busy: busy, dimmed: dimmed, lastUsed: lastUsed,
                identifier: "auth.primary", action: onSubmit)
                .padding(.top, 16)
                .id(StepField.buttonID)
        }
    }

    // The pill has no label over it: its placeholder names it.
    private var promptWords: String { placeholder.isEmpty && style.isCircles ? label : placeholder }

    // In simple the prompt is drawn over the field: a field cuts its own at
    // the largest text sizes.
    private var prompt: Text? {
        style.isSimple ? nil : Text(promptWords).foregroundColor(style.palette.faint)
    }

    @ViewBuilder
    private var input: some View {
        Group {
            switch kind {
            case .email:
                TextField("", text: $text, prompt: prompt)
                    .textContentType(.username)
                    .autocorrectionDisabled(true)
                    #if canImport(UIKit)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.continue)
                    #endif
            case .password:
                SecureField("", text: $text, prompt: prompt)
                    .textContentType(.password)
                    #if canImport(UIKit)
                    .submitLabel(.go)
                    #endif
            case .oneTimeCode:
                TextField("", text: $text, prompt: prompt)
                    .textContentType(.oneTimeCode)
                    .autocorrectionDisabled(true)
                    #if canImport(UIKit)
                    .keyboardType(.numberPad)
                    #endif
            }
        }
        .textFieldStyle(.plain)
        .font(style.input)
        .foregroundStyle(style.palette.ink)
        .tint(style.link)
        .overlay(alignment: .leading) {
            if style.isSimple && text.isEmpty {
                Text(promptWords)
                    .font(style.input)
                    .foregroundStyle(style.palette.faint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .focused($focused)
        .onSubmit(onSubmit)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(
            lastUsed && style.isCircles ? String(format: AuthScreenStrings.lastUsedAccessibility, label) : label)
        .accessibilityIdentifier(identifier)
    }
}

extension StepField where Extra == EmptyView {
    init(
        label: String, text: Binding<String>, kind: Kind, placeholder: String = "",
        invalid: Bool = false, busy: Bool = false, dimmed: Bool = false, error: String? = nil,
        errorBelow: Bool = false,
        buttonTitle: String, identifier: String, focuses: Bool = true, lastUsed: Bool = false,
        leads: Bool = true, onSubmit: @escaping () -> Void
    ) {
        self.init(
            label: label, text: text, kind: kind, placeholder: placeholder, invalid: invalid, busy: busy,
            dimmed: dimmed, error: error, errorBelow: errorBelow, buttonTitle: buttonTitle, identifier: identifier, focuses: focuses,
            lastUsed: lastUsed, leads: leads, onSubmit: onSubmit, extra: { EmptyView() })
    }
}

// CodeSlots is the six-digit code: six circles (boxes in classic)
// drawn over one text field, so the code autofills from Mail and
// Messages, pastes whole, and is one field to VoiceOver. It draws the
// binding's digits, whatever the field itself holds, and cleans
// nothing: the binding's owner does (AuthScreenViewModel.codeChanged),
// so that one place sees each change once.
struct CodeSlots: View {
    enum Look {
        case normal, wrong, off
    }

    @Binding var code: String
    var look: Look = .normal
    var onSubmit: () -> Void = {}
    private var style = WindowStyle()
    @FocusState private var focused: Bool

    static let length = 6

    // The field is never disabled while a code is checked: a disabled
    // field gives up the keyboard, and the card would jump as it went
    // and came back. What is typed meanwhile is dropped by the
    // binding's owner.
    init(code: Binding<String>, look: Look = .normal, onSubmit: @escaping () -> Void = {}) {
        self._code = code
        self.look = look
        self.onSubmit = onSubmit
    }

    private var side: CGFloat { style.scaled(style.codeSlot) }

    var body: some View {
        HStack(spacing: style.isCircles ? style.controls.digitGap : 8) {
            ForEach(0..<CodeSlots.length, id: \.self) { index in
                slot(index)
            }
        }
        .accessibilityHidden(true)
        .frame(minHeight: WindowStyle.minTap)
        .overlay {
            TextField("", text: $code)
                .textFieldStyle(.plain)
                .textContentType(.oneTimeCode)
                .autocorrectionDisabled(true)
                #if canImport(UIKit)
                .keyboardType(.numberPad)
                #endif
                .font(style.font(19, .semibold))
                // The digits are drawn by the slots; the field only
                // takes the typing.
                .foregroundStyle(Color.clear)
                .tint(Color.clear)
                #if os(macOS)
                // AppKit selects a field's text as it takes the focus
                // and paints the selection whatever the tint.
                .opacity(0.02)
                #endif
                .focused($focused)
                .onSubmit(onSubmit)
                .disabled(look == .off)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(AuthScreenStrings.codeField)
                .accessibilityValue(code.isEmpty
                    ? String(format: AuthScreenStrings.codeDigits, 0)
                    : code.map(String.init).joined(separator: " "))
                .accessibilityIdentifier("auth.code.field")
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .onAppear { focused = look != .off }
        .onChange(of: look) { _, now in
            if now != .off { focused = true }
        }
    }

    @ViewBuilder
    private func slot(_ index: Int) -> some View {
        let digits = Array(code)
        let filled = index < digits.count
        let active = index == digits.count && focused && look == .normal
        let ink = look == .wrong ? style.palette.error : (look == .off ? style.palette.faint : style.palette.ink)
        let text = Text(filled ? String(digits[index]) : " ")
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .monospacedDigit()
            .foregroundStyle(ink)
        if style.isCircles {
            text
                .font(style.font(style.compact ? 18 : 19, .semibold))
                .frame(minWidth: 24, maxWidth: side, minHeight: 24, maxHeight: side)
                .aspectRatio(1, contentMode: .fit)
                .background(Circle().fill(style.palette.fill))
                .overlay {
                    Circle().strokeBorder(
                        look == .wrong ? style.palette.error : (active ? style.focusRing : Color.clear),
                        lineWidth: 1.5)
                }
        } else {
            text
                .font(style.font(21, .semibold))
                .frame(maxWidth: .infinity, minHeight: style.scaled(50))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(
                        look == .wrong ? style.palette.error : (active ? style.focusRing : style.palette.hairline),
                        lineWidth: active ? 1.5 : 1)
                }
        }
    }
}

// TermsRow is the box a person ticks to agree to the terms: a grey
// panel with a round tick in circles, a square tick and the sentence
// in classic. The two links open in the browser.
struct TermsRow: View {
    @Binding var ticked: Bool
    let terms: ProjectTerms
    private var style = WindowStyle()

    init(ticked: Binding<Bool>, terms: ProjectTerms) {
        self._ticked = ticked
        self.terms = terms
    }

    private var tickSide: CGFloat { style.isCircles ? 24 : 20 }

    var body: some View {
        HStack(alignment: .top, spacing: style.isCircles ? 12 : 11) {
            Button {
                ticked.toggle()
            } label: {
                TickMark(on: ticked, round: style.isCircles, size: tickSide)
                    .frame(width: WindowStyle.minTap, height: WindowStyle.minTap)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressDim())
            // A 44-point target around the tick; the layout keeps the
            // tick's own size, so the sentence's links never lie
            // under the target's right-hand part.
            .padding(-(WindowStyle.minTap - tickSide) / 2)
            .padding(.top, style.isCircles ? 0 : 1)
            .accessibilityLabel(TermsRow.sentence(for: terms).plain)
            .accessibilityValue(ticked ? AuthScreenStrings.termsTicked : AuthScreenStrings.termsNotTicked)
            .accessibilityAddTraits(.isToggle)
            .accessibilityIdentifier("auth.terms.tick")
            Text(attributed)
                .font(style.small)
                .foregroundStyle(style.palette.ink)
                .tint(style.link)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, style.isCircles ? 2 : 0)
                .accessibilityIdentifier("auth.terms.text")
        }
        .padding(.horizontal, style.isCircles ? 16 : 0)
        .padding(.vertical, style.isCircles ? 14 : 0)
        .background {
            if style.isCircles {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(style.palette.fill)
            }
        }
    }

    // Sentence is the words a person agrees to, and where in them the
    // two links are.
    struct Sentence {
        let plain: String
        let termsRange: Range<String.Index>?
        let privacyRange: Range<String.Index>?
    }

    // sentence builds "I agree to the Terms of Use and the Privacy
    // Policy", or the shorter one for a project that names no privacy
    // policy.
    static func sentence(for terms: ProjectTerms) -> Sentence {
        sentence(for: terms, both: AuthScreenStrings.termsAgreeBoth, one: AuthScreenStrings.termsAgreeOne)
    }

    static func sentence(for terms: ProjectTerms, both: String, one: String) -> Sentence {
        let termsName = AuthScreenStrings.termsOfUse
        let privacyName = AuthScreenStrings.privacyPolicy
        let plain = terms.privacyURL != nil
            ? String(format: both, termsName, privacyName)
            : String(format: one, termsName)
        let termsRange = plain.range(of: termsName)
        let privacyRange = terms.privacyURL == nil ? nil : plain.range(of: privacyName, options: .backwards)
        return Sentence(plain: plain, termsRange: termsRange, privacyRange: privacyRange)
    }

    private var attributed: AttributedString {
        TermsRow.linked(TermsRow.sentence(for: terms), terms: terms, font: style.linkFont)
    }

    static func linked(_ sentence: Sentence, terms: ProjectTerms, font: Font) -> AttributedString {
        var out = AttributedString(sentence.plain)
        func link(_ range: Range<String.Index>?, _ url: URL?) {
            guard let range, let url,
                  let lower = AttributedString.Index(range.lowerBound, within: out),
                  let upper = AttributedString.Index(range.upperBound, within: out) else { return }
            // By attribute type, not by key path: a key path into the
            // attribute scopes is not Sendable.
            out[lower..<upper][AttributeScopes.FoundationAttributes.LinkAttribute.self] = url
            out[lower..<upper][AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = .single
            out[lower..<upper][AttributeScopes.SwiftUIAttributes.FontAttribute.self] = font
        }
        link(sentence.termsRange, terms.termsLink)
        link(sentence.privacyRange, terms.privacyLink)
        return out
    }
}

// AgreesLine is the small line under a button that makes an account:
// pressing it agrees to the project's terms.
struct AgreesLine: View {
    let terms: ProjectTerms
    private var style = WindowStyle()

    init(terms: ProjectTerms) {
        self.terms = terms
    }

    var body: some View {
        let sentence = TermsRow.sentence(
            for: terms, both: AuthScreenStrings.creatingAgreesBoth, one: AuthScreenStrings.creatingAgreesOne)
        Text(TermsRow.linked(sentence, terms: terms, font: style.label(12)))
            .font(style.label(12))
            .foregroundStyle(style.palette.muted)
            .tint(style.palette.muted)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("auth.agrees")
    }
}

// TickMark is a tick: round in circles, a rounded square in classic.
// On, it is filled with the accent (or ink); `locked` greys it, for a
// permission that cannot be turned off.
struct TickMark: View {
    let on: Bool
    var round: Bool = true
    var locked: Bool = false
    var size: CGFloat = 18
    private var style = WindowStyle()

    init(on: Bool, round: Bool = true, locked: Bool = false, size: CGFloat = 18) {
        self.on = on
        self.round = round
        self.locked = locked
        self.size = size
    }

    var body: some View {
        let ring = locked ? style.palette.faint : (style.dark ? style.palette.faint : AuthScreenPalette.hex(0xA9AFB8))
        let fill = locked ? ring : style.markFill
        let mark = locked ? style.palette.sheet : style.markText
        ZStack {
            if round {
                Circle().fill(on ? fill : Color.clear)
                Circle().strokeBorder(on ? Color.clear : ring, lineWidth: 1.5)
            } else {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(on ? fill : Color.clear)
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(on ? Color.clear : ring, lineWidth: 1.5)
            }
            if on {
                GlyphIcon(.check)
                    .frame(width: size * 0.62, height: size * 0.62)
                    .foregroundStyle(mark)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// OrDivider is the classic layout's line with "or" in it.
struct OrDivider: View {
    private var style = WindowStyle()

    init() {}

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(style.palette.hairline).frame(height: 1)
            Text(AuthScreenStrings.or)
                .font(style.note)
                .foregroundStyle(style.palette.muted)
            Rectangle().fill(style.palette.hairline).frame(height: 1)
        }
        .accessibilityHidden(true)
    }
}

// Pasteboard copies a line of text.
enum Pasteboard {
    static func copy(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

#endif

// MARK: - "Powered by gkit"

// GkitMark is gkit's seven-dot mark, in the colour it is given: four
// solid dots and three at 35%.
struct GkitMark: View {
    // In the mark's own box, 28 by 26 with its corner at (2, 3).
    static let solid: [CGPoint] = [
        CGPoint(x: 16, y: 16), CGPoint(x: 7, y: 16), CGPoint(x: 20.5, y: 8.21), CGPoint(x: 20.5, y: 23.79),
    ]
    static let faint: [CGPoint] = [
        CGPoint(x: 25, y: 16), CGPoint(x: 11.5, y: 8.21), CGPoint(x: 11.5, y: 23.79),
    ]
    static let box = CGRect(x: 2, y: 3, width: 28, height: 26)
    static let radius: CGFloat = 4

    struct Dots: Shape {
        let centres: [CGPoint]

        func path(in rect: CGRect) -> Path {
            let scale = min(rect.width / GkitMark.box.width, rect.height / GkitMark.box.height)
            let left = rect.midX - GkitMark.box.width * scale / 2
            let top = rect.midY - GkitMark.box.height * scale / 2
            var path = Path()
            for centre in centres {
                let r = GkitMark.radius * scale
                path.addEllipse(in: CGRect(
                    x: left + (centre.x - GkitMark.box.minX) * scale - r,
                    y: top + (centre.y - GkitMark.box.minY) * scale - r, width: 2 * r, height: 2 * r))
            }
            return path
        }
    }

    var body: some View {
        ZStack {
            Dots(centres: GkitMark.solid)
            Dots(centres: GkitMark.faint).opacity(0.35)
        }
        .aspectRatio(GkitMark.box.width / GkitMark.box.height, contentMode: .fit)
    }
}

// GkitCredit is the line under the card on the first screen: "Powered
// by", the mark, "gkit". It opens gkit's site in the browser, as it
// does on the web; the window waits as it was. One thing to VoiceOver.
struct GkitCredit: View {
    // onDim: the line stands on the dimmed app, where it is white;
    // otherwise on the app's own ground, in the system's text colours.
    let onDim: Bool
    // inSheet: at the foot of the iPhone's sheet, in the window's grey.
    var inSheet = false
    private var style = WindowStyle()
    @Environment(\.openURL) private var openURL

    static let url = URL(string: "https://gkit.dev")!

    init(onDim: Bool, inSheet: Bool = false) {
        self.onDim = onDim
        self.inSheet = inSheet
    }

    // On the dim the words are white at wordsOpacity on a soft dark
    // plate of plateOpacity, so they can be read whatever the app
    // behind is: over a white app under the lightest dim the window
    // uses, the words are still 4.5 to 1 (see contrast).
    static let wordsOpacity = 0.86
    static let plateOpacity = 0.5
    // The lightest dim the window draws under the card (the Mac's, in
    // light).
    static let lightestDim = 0.28

    static func colours(onDim: Bool) -> (words: Color, name: Color) {
        onDim
            ? (Color.white.opacity(wordsOpacity), Color.white)
            : (Color.secondary, Color.primary)
    }

    // contrast is the WCAG contrast of the "Powered by" words against
    // what is behind them, for an app of the given grey (0 black to 1
    // white, sRGB) under a black dim of `dim`.
    static func contrast(app: Double, dim: Double) -> Double {
        func luminance(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let ground = app * (1 - dim) * (1 - plateOpacity)
        let words = wordsOpacity + (1 - wordsOpacity) * ground
        return (luminance(words) + 0.05) / (luminance(ground) + 0.05)
    }

    var body: some View {
        Button { openURL(GkitCredit.url) } label: {
            // Low as it is drawn, it takes a thumb: 10 points more on
            // every side.
            line.contentShape(Rectangle().inset(by: -10))
        }
        .buttonStyle(PressDim())
        .accessibilityLabel(AuthScreenStrings.creditLabel)
        .accessibilityAddTraits(.isLink)
        .accessibilityRemoveTraits(.isButton)
        .accessibilityIdentifier("auth.credit")
    }

    private var line: some View {
        let colours = GkitCredit.colours(onDim: onDim)
        return HStack(alignment: .center, spacing: style.capped(5)) {
            Text(AuthScreenStrings.creditPoweredBy)
                .foregroundStyle(inSheet ? style.palette.muted : colours.words)
            HStack(alignment: .center, spacing: style.capped(4)) {
                GkitMark()
                    .frame(height: style.capped(14))
                Text(verbatim: "gkit")
                    .fontWeight(.semibold)
            }
            .foregroundStyle(colours.name)
        }
        .font(style.label(12))
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, style.capped(10))
        .padding(.vertical, style.capped(4))
        // On the dimmed app, whatever is behind it: a soft dark plate
        // keeps the white words readable over a pale screen.
        .background {
            if onDim {
                // Blurred, so the app's own words do not show through
                // between these; the dark tint is over the blur. contrast
                // leaves the blur out: over a pale app it only helps.
                Capsule().fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
                    .overlay(Capsule().fill(Color.black.opacity(GkitCredit.plateOpacity)))
            }
        }
    }
}
