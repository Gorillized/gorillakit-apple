import Foundation
#if canImport(SwiftUI)
import SwiftUI

// WindowStyle resolves the sign-in window's look for the view that
// holds it: the layout, the palette for the colour scheme, the accent,
// and fonts and heights that follow Dynamic Type.
//
// The sizes are the approved design's (the hosted pages draw the same
// ones). `compact` is the phone's set: a window narrower than 520
// points.
struct WindowStyle: DynamicProperty {
    @Environment(\.authScreenTheme) var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.authScreenCompact) private var isCompact
    @Environment(\.authScreenOnGlass) private var onGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    // unit is 100 points at the person's text size: every font size
    // and every height that holds text is scaled by unit / 100.
    @ScaledMetric(relativeTo: .body) private var unit: CGFloat = 100
    @Environment(\.authScreenTextScale) private var extraScale

    // minTap is the smallest side of anything tappable.
    static let minTap: CGFloat = 44
    // motion is how long a cross-fade takes; flip, the card's turn.
    static let motion: Double = 0.25
    static let flip: Double = 0.5
    // fade is the cross-fade between steps where the card does not
    // turn (iPhone and iPad).
    static let fade: Double = 0.2
    // labelLimit is how far a tiny label grows with the text.
    static let labelLimit: CGFloat = 1.6
    // flips: the card turns over between steps. On a Mac only: on
    // iPhone and iPad the keyboard comes and goes with the steps, and
    // a card turning while it moves looks broken.
    #if os(macOS)
    static let flips = true
    #else
    static let flips = false
    #endif
    // phoneWidth: a window narrower than this draws the phone's sizes.
    static let phoneWidth: CGFloat = 520
    // phoneRatio is the phone card's width over its height. It is
    // taller than the credit card of the full size (476 by 300): the
    // controls are drawn for a thumb, and the first screen fits.
    static let phoneRatio: CGFloat = 369.0 / 280.0

    var compact: Bool { isCompact }
    var layout: AuthScreenLayout { theme.effectiveLayout }
    // isCircles: the small card and its parts, which `simple` shares.
    // isSimple is what `simple` alone does its own way.
    var isCircles: Bool { layout.smallCard }
    var isSimple: Bool { layout == .simple }
    var palette: AuthScreenPalette { theme.palette(for: scheme) }
    var appName: String { theme.appName }
    var logo: AuthScreenLogo? { theme.logo }
    var dark: Bool { theme.resolved(scheme) == .dark }

    // mainFill and mainText are the main buttons; markFill and
    // markText the small things: the ticks.
    var mainFill: Color { theme.mainFill(for: scheme) }
    var mainText: Color { theme.mainText(for: scheme) }
    var markFill: Color { theme.markFill(for: scheme) }
    var markText: Color { theme.markText(for: scheme) }
    // focusRing rings the field that has the keyboard, 1.5 points.
    var focusRing: Color { theme.focusRing(for: scheme) }
    // outline is the line around the classic layout's buttons and
    // tags. On the dark card's black buttons the hairline is too faint
    // to see, so it is the ink at 36% there (3 to 1 on black).
    var outline: Color { dark ? palette.ink.opacity(0.36) : palette.hairline }

    // lineless: `simple` draws no line around a button on the iPhone's
    // sheet of glass, where the fill alone tells it from the ground. With
    // Reduce Transparency or Increase Contrast it keeps the line.
    var lineless: Bool {
        WindowStyle.lineless(
            onGlass: onGlass && isSimple, reduceTransparency: reduceTransparency,
            moreContrast: contrast == .increased)
    }

    static func lineless(onGlass: Bool, reduceTransparency: Bool, moreContrast: Bool) -> Bool {
        onGlass && !reduceTransparency && !moreContrast
    }

    // glassFill is a button's ground where it has no line: white on light
    // glass; on dark glass a light veil, a stronger one under a field, so
    // that the button does not look like a second field.
    static func glassFill(dark: Bool, underField: Bool = false) -> Color {
        dark ? .white.opacity(underField ? 0.25 : 0.16) : .white
    }

    // quietLine is the line around a quiet pill: as strong as the one of
    // Apple's white button beside it in light.
    var quietLine: Color { palette.ink.opacity(dark ? 0.36 : 0.2) }
    // link is a text link: ink in circles, the accent in classic.
    var link: Color { isCircles ? palette.ink : theme.accentColor(for: scheme) }

    // scaled is a length that grows with the text.
    func scaled(_ length: CGFloat) -> CGFloat { length * unit / 100 * extraScale }

    // capped is a length that grows with the text up to `limit` times
    // its size and no further: the tiny labels (a circle's name, "Last
    // used") stay labels at the largest text sizes.
    func capped(_ length: CGFloat, limit: CGFloat = WindowStyle.labelLimit) -> CGFloat {
        length * min(unit / 100 * extraScale, limit)
    }

    // textScale is how much larger than standard the text is.
    var textScale: CGFloat { unit / 100 * extraScale }

    // label is the font of a tiny label; see capped.
    func label(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let scaledSize = capped(size)
        if let name = theme.bodyFontName, !name.isEmpty {
            return Font.custom(name, fixedSize: scaledSize).weight(weight)
        }
        return Font.system(size: scaledSize, weight: weight)
    }

    func font(_ size: CGFloat, _ weight: Font.Weight = .regular, title: Bool = false) -> Font {
        let scaledSize = scaled(size)
        if let name = title ? theme.titleFontName : theme.bodyFontName, !name.isEmpty {
            // The size is already scaled; fixedSize keeps it from being
            // scaled twice.
            return Font.custom(name, fixedSize: scaledSize).weight(weight)
        }
        return Font.system(size: scaledSize, weight: weight)
    }

    // systemFont is the system's own face whatever the theme says:
    // the Apple button is always written in it.
    func systemFont(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        Font.system(size: scaled(size), weight: weight)
    }

    // MARK: Text

    var titleSize: CGFloat { isCircles ? (compact ? 17 : 20) : 26 }
    var title: Font { font(titleSize, .semibold, title: true) }
    var titleTracking: CGFloat { (isCircles ? -0.01 : -0.015) * scaled(titleSize) }
    var sub: Font { font(isCircles ? (compact ? 13 : 15) : 15) }
    // small is running text under the head: terms, notes, errors.
    var small: Font { font(isCircles && compact ? 13 : 14) }
    var linkFont: Font { font(isCircles ? (compact ? 13 : 14) : 15, .medium) }
    var input: Font { font(isCircles ? 16 : 15) }
    var button: Font { font(isCircles ? 16 : 15, .semibold) }
    var fieldLabel: Font { font(13, .medium) }
    var note: Font { font(13) }
    var tag: Font { label(11, .medium) }

    // MARK: Sizes

    // Controls are the sizes of what is pressed, as drawn.
    struct Controls: Equatable {
        var circle, column, columnGap, icon, label, corner, arrow, digit, digitGap: CGFloat
        // columnRoom is how far apart one row's columns may stand.
        var columnRoom: CGFloat?

        // On a phone everything pressed is drawn at 44 points or more,
        // not only its tap target: a control that looks small is hard
        // to press. Five circles, and six digits, fit a 393 point phone.
        static let phone = Controls(
            circle: 56, column: 60, columnGap: 5, icon: 24, label: 13, corner: 44, arrow: 44, digit: 44, digitGap: 6, columnRoom: 20)
        static let full = Controls(
            circle: 48, column: 54, columnGap: 7, icon: 20, label: 11, corner: 30, arrow: 38, digit: 42, digitGap: 8)
    }

    // controls: the classic layout draws the full size's everywhere.
    var controls: Controls { isCircles && compact ? .phone : .full }

    var headIcon: CGFloat { compact ? 44 : 46 }
    var headGap: CGFloat { compact ? 11 : 14 }
    var methodCircle: CGFloat { controls.circle }
    var methodColumn: CGFloat { controls.column }
    var methodIcon: CGFloat { controls.icon }
    var methodLabel: CGFloat { controls.label }
    var cornerButton: CGFloat { controls.corner }
    var arrowButton: CGFloat { controls.arrow }
    var codeSlot: CGFloat { controls.digit }
    var buttonHeight: CGFloat { scaled(isCircles ? 50 : 46) }
    var fieldHeight: CGFloat { scaled(isCircles ? (compact ? 56 : 52) : 46) }
    var disabledOpacity: Double { isCircles ? 0.35 : 0.4 }

    // MARK: The card

    var cardRadius: CGFloat { isCircles ? (compact ? 17 : 22) : 20 }
    var cardPadH: CGFloat { isCircles ? (compact ? 20 : 24) : (compact ? 22 : 26) }
    var cardPadV: CGFloat { isCircles ? (compact ? 18 : 22) : 26 }
}

// Sizes of the card that do not hang on the text size, for the view
// that places it.
enum WindowCard {
    static let circlesWidth: CGFloat = 476
    static let circlesHeight: CGFloat = 300
    // phoneWidth is the circles card on a phone held on its side.
    static let phoneWidth: CGFloat = 369
    static let classicWidth: CGFloat = 348
    // margin is the least room around the card.
    static let margin: CGFloat = 12
    // leastHeight is as short as the circles card gets where the
    // window is shorter than the card.
    static let leastHeight: CGFloat = 120

    // compact: the phone's sizes draw. A window narrower than 520
    // points, or a phone held on its side (`short`).
    static func compact(width: CGFloat, short: Bool) -> Bool {
        width < WindowStyle.phoneWidth || short
    }

    static func width(_ layout: AuthScreenLayout, short: Bool = false, in available: CGFloat) -> CGFloat {
        let room = max(0, available - 2 * margin)
        if available < WindowStyle.phoneWidth { return room }
        if layout == .classic { return min(room, classicWidth) }
        return min(room, short ? phoneWidth : circlesWidth)
    }

    // minHeight is the card's fixed height: it may grow past it and
    // never shrinks under it, except in a window too short to hold it
    // (a phone on its side with the keyboard up), where it gives up
    // height so the step's head and its field both stay on screen. The
    // classic card has none.
    static func minHeight(
        _ layout: AuthScreenLayout, compact: Bool, width: CGFloat, available: CGFloat = .infinity
    ) -> CGFloat {
        guard layout.smallCard else { return 0 }
        let fixed = compact ? (width / WindowStyle.phoneRatio).rounded() : circlesHeight
        return min(fixed, max(leastHeight, available - 2 * margin))
    }
}

// CardPlace puts the card in the window: centred across, and down the
// window so that the circles card, whose height is fixed, keeps its top
// edge when it grows (it grows downwards), while the classic card,
// whose height is its content's, is centred as it is. It reads the
// card's size as it lays out, so the card is in its place from the
// first frame.
struct CardPlace: Layout {
    // fixedHeight is the circles card's fixed height; nil centres the
    // card by its own height.
    var fixedHeight: CGFloat?
    // available is the window's height.
    var available: CGFloat
    // The second subview, if there is one, hangs under the card (the
    // "Powered by gkit" line): `gap` below it, centred. It never moves
    // the card. `countsUnder` adds it to the height that scrolls, while
    // it shows.
    var countsUnder = false
    static let gap: CGFloat = 10

    private func under(_ subviews: Subviews, width: CGFloat?) -> CGFloat {
        guard countsUnder, subviews.count > 1 else { return 0 }
        return CardPlace.gap + subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    }

    func top(cardHeight: CGFloat) -> CGFloat {
        max(WindowCard.margin, ((available - (fixedHeight ?? cardHeight)) / 2).rounded())
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let card = subviews.first else { return .zero }
        let size = card.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let height = max(
            available,
            top(cardHeight: size.height) + size.height + under(subviews, width: proposal.width) + WindowCard.margin)
        return CGSize(width: proposal.width ?? size.width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let card = subviews.first else { return }
        let size = card.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        card.place(
            at: CGPoint(x: bounds.midX, y: bounds.minY + top(cardHeight: size.height)), anchor: .top,
            proposal: ProposedViewSize(width: size.width, height: size.height))
        guard subviews.count > 1 else { return }
        let line = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width - 2 * WindowCard.margin, height: nil))
        subviews[1].place(
            at: CGPoint(
                x: bounds.midX, y: bounds.minY + top(cardHeight: size.height) + size.height + CardPlace.gap),
            anchor: .top, proposal: ProposedViewSize(width: line.width, height: line.height))
    }
}

private struct AuthScreenCompactKey: EnvironmentKey {
    static let defaultValue = false
}

// Shows a part of the step above the keyboard: the classic layout's
// Continue button, as its field takes the keyboard.
private struct AuthScreenRevealKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

// A Mac has no Dynamic Type, so a picture drawn on one cannot show
// large text; the tests scale the text through this instead.
private struct AuthScreenTextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

private struct AuthScreenOnGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var authScreenTextScale: CGFloat {
        get { self[AuthScreenTextScaleKey.self] }
        set { self[AuthScreenTextScaleKey.self] = newValue }
    }

    // authScreenOnGlass: the window's ground is the system's glass.
    var authScreenOnGlass: Bool {
        get { self[AuthScreenOnGlassKey.self] }
        set { self[AuthScreenOnGlassKey.self] = newValue }
    }

    var authScreenCompact: Bool {
        get { self[AuthScreenCompactKey.self] }
        set { self[AuthScreenCompactKey.self] = newValue }
    }

    // authScreenReveal scrolls the part with this id into view.
    var authScreenReveal: (@MainActor (String) -> Void)? {
        get { self[AuthScreenRevealKey.self] }
        set { self[AuthScreenRevealKey.self] = newValue }
    }
}

// GlassLift is the soft shadow under a white button on light glass: over a
// white app the glass is nearly white too.
struct GlassLift: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        content.shadow(color: .black.opacity(on ? 0.12 : 0), radius: on ? 5 : 0, y: on ? 1.5 : 0)
    }
}

// PressDim is how a control answers a press: it dims, with no box and
// no scale, and an iPhone gives a light tap under the finger.
struct PressDim: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .tapFeedback(on: configuration.isPressed)
    }
}

extension View {
    // tapFeedback gives a light tap each time on turns true. iOS keeps
    // it silent where the person turned System Haptics off, and on a
    // device without them. A Mac has nothing like it for a click.
    @ViewBuilder
    func tapFeedback(on: Bool) -> some View {
        #if os(iOS)
        sensoryFeedback(.impact(weight: .light), trigger: on) { _, now in now }
        #else
        self
        #endif
    }
}

// GrowingCard gives its one child the card's fixed height, or the
// child's own height where that is more: the card grows to fit a step
// and never clips it.
struct GrowingCard: Layout {
    var minHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = proposal.width ?? child.sizeThatFits(.unspecified).width
        let ideal = child.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: max(minHeight, ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin, anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

// FlowRow lays its children out in a row that wraps: the method
// circles at large text sizes, the permission chips when there are
// many. A child wider than the row is given the row's width.
//
// A line starts at the row's left edge with its first item's lineStart
// guide where the item gives one (a circle is centred over a name that
// may be wider), else with its own left edge. The width the guide
// hangs out by is the item's to spare: `overhang` is the most of it
// the row lets past its edge. `centred` puts each line in the middle
// of the width instead. `roomiest` lets a single line's items stand up
// to that far apart, as far as the width goes: never wrapping for it.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8
    var overhang: CGFloat = 0
    var centred = false
    var roomiest: CGFloat?

    // gap is the space between the items of one line that needs `items`
    // points for `count` of them: the most there is, within the two.
    static func gap(items: CGFloat, count: Int, in width: CGFloat, least: CGFloat, most: CGFloat) -> CGFloat {
        guard count > 1, width.isFinite else { return least }
        return min(max((width - items) / CGFloat(count - 1), least), max(least, most))
    }

    // lineX is where a centred line of `line` begins in `width`.
    static func lineX(line: CGFloat, in width: CGFloat) -> CGFloat { max(0, (width - line) / 2) }

    // start is how far left of the edge a line's first item is placed.
    private func start(_ first: LayoutSubviews.Element, width: CGFloat) -> CGFloat {
        let guide = first.dimensions(in: ProposedViewSize(width: width, height: nil))[HorizontalAlignment.lineStart]
        return min(max(guide, 0), overhang)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + lineSpacing * CGFloat(max(0, rows.count - 1))
        // A centred row takes the width it is offered, to be centred in.
        if centred, let offered = proposal.width, offered.isFinite {
            return CGSize(width: offered, height: height)
        }
        return CGSize(width: proposal.width.map { min($0, max(width, 0)) } ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = centred ? bounds.minX + FlowRow.lineX(line: row.width, in: bounds.width)
                : bounds.minX - (row.items.first.map { start(subviews[$0], width: bounds.width) } ?? 0)
            for index in row.items {
                var size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                size.width = min(size.width, bounds.width)
                // Bottoms line up.
                subviews[index].place(
                    at: CGPoint(x: x, y: y + row.height), anchor: .bottomLeading,
                    proposal: ProposedViewSize(width: size.width, height: size.height))
                x += size.width + row.gap
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var items: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
        var gap: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            var size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            size.width = min(size.width, width)
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if !row.items.isEmpty && needed > width {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append(index)
        }
        if !row.items.isEmpty { rows.append(row) }
        for i in rows.indices { rows[i].gap = spacing }
        if let roomiest, rows.count == 1 {
            let between = CGFloat(rows[0].items.count - 1)
            let items = rows[0].width - spacing * between
            rows[0].gap = FlowRow.gap(
                items: items, count: rows[0].items.count, in: width, least: spacing, most: roomiest)
            rows[0].width = items + rows[0].gap * between
        }
        return rows
    }
}

extension HorizontalAlignment {
    // lineStart is the part of an item that stands at the left edge of
    // a FlowRow's line: the item's own left edge unless it says else.
    private enum LineStart: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.leading] }
    }

    static let lineStart = HorizontalAlignment(LineStart.self)
}

#endif
