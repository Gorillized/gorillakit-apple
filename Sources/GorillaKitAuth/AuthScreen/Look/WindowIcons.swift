import Foundation
#if canImport(SwiftUI)
import SwiftUI

// The icons of the sign-in window. Apple's is the system's own symbol,
// which Apple allows for Sign in with Apple and nothing else; Google's
// mark and the line icons are drawn here, from the same outlines the
// hosted pages use, so the package ships no image files.

// AppleMark is the Apple logo. Its button draws it in the colour of the
// title beside it, and that is pure black or pure white: never a grey,
// never the accent.

struct AppleMark: View {
    var body: some View {
        Image(systemName: "apple.logo")
            .resizable()
            .scaledToFit()
            .accessibilityHidden(true)
    }
}

// GoogleMark is Google's four-colour "G". Its colours are Google's and
// do not follow the theme.
struct GoogleMark: View {
    private static let parts: [(Color, String)] = [
        (AuthScreenPalette.hex(0x4285F4),
         "M22.56 12.25c0-.78-.07-1.53-.2-2.25H12v4.26h5.92c-.26 1.37-1.04 2.53-2.21 3.31v2.77h3.57c2.08-1.92 3.28-4.74 3.28-8.09z"),
        (AuthScreenPalette.hex(0x34A853),
         "M12 23c2.97 0 5.46-.98 7.28-2.66l-3.57-2.77c-.98.66-2.23 1.06-3.71 1.06-2.86 0-5.29-1.93-6.16-4.53H2.18v2.84C3.99 20.53 7.7 23 12 23z"),
        (AuthScreenPalette.hex(0xFBBC05),
         "M5.84 14.09c-.22-.66-.35-1.36-.35-2.09s.13-1.43.35-2.09V7.07H2.18C1.43 8.55 1 10.22 1 12s.43 3.45 1.18 4.93l3.66-2.84z"),
        (AuthScreenPalette.hex(0xEA4335),
         "M12 5.38c1.62 0 3.06.56 4.21 1.64l3.15-3.15C17.45 2.09 14.97 1 12 1 7.7 1 3.99 3.47 2.18 7.07l3.66 2.84c.87-2.6 3.3-4.53 6.16-4.53z"),
    ]

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width, size.height) / 24
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            for (color, d) in GoogleMark.parts {
                context.fill(SVGPath.path(d).applying(transform), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

// ProviderMark is the mark of GitHub, X, Claude or ChatGPT (OpenAI's),
// from the outlines the web windows use. Three are drawn in the
// foreground colour; Claude's keeps its own.
struct ProviderMark: View {
    let provider: SignInProvider

    init(_ provider: SignInProvider) {
        self.provider = provider
    }

    static let claudeColour = AuthScreenPalette.hex(0xD97757)

    // outlines are on the 24-point grid.
    static let outlines: [SignInProvider: Path] = [
        .github: SVGPath.path(
            "M12 .297c-6.63 0-12 5.373-12 12 0 5.303 3.438 9.8 8.205 11.385.6.113.82-.258.82-.577 0-.285-.01-1.04-.015-2.04-3.338.724-4.042-1.61-4.042-1.61C4.422 18.07 3.633 17.7 3.633 17.7c-1.087-.744.084-.729.084-.729 1.205.084 1.838 1.236 1.838 1.236 1.07 1.835 2.809 1.305 3.495.998.108-.776.417-1.305.76-1.605-2.665-.3-5.466-1.332-5.466-5.93 0-1.31.465-2.38 1.235-3.22-.135-.303-.54-1.523.105-3.176 0 0 1.005-.322 3.3 1.23.96-.267 1.98-.399 3-.405 1.02.006 2.04.138 3 .405 2.28-1.552 3.285-1.23 3.285-1.23.645 1.653.24 2.873.12 3.176.765.84 1.23 1.91 1.23 3.22 0 4.61-2.805 5.625-5.475 5.92.42.36.81 1.096.81 2.22 0 1.606-.015 2.896-.015 3.286 0 .315.21.69.825.57C20.565 22.092 24 17.592 24 12.297c0-6.627-5.373-12-12-12"),
        .x: SVGPath.path(
            "M18.244 2.25h3.308l-7.227 8.26 8.502 11.24H16.17l-5.214-6.817L4.99 21.75H1.68l7.73-8.835L1.254 2.25H8.08l4.713 6.231zm-1.161 17.52h1.833L7.084 4.126H5.117z"),
        .claude: SVGPath.path(
            "m4.7144 15.9555 4.7174-2.6471.079-.2307-.079-.1275h-.2307l-.7893-.0486-2.6956-.0729-2.3375-.0971-2.2646-.1214-.5707-.1215-.5343-.7042.0546-.3522.4797-.3218.686.0608 1.5179.1032 2.2767.1578 1.6514.0972 2.4468.255h.3886l.0546-.1579-.1336-.0971-.1032-.0972L6.973 9.8356l-2.55-1.6879-1.3356-.9714-.7225-.4918-.3643-.4614-.1578-1.0078.6557-.7225.8803.0607.2246.0607.8925.686 1.9064 1.4754 2.4893 1.8336.3643.3035.1457-.1032.0182-.0728-.164-.2733-1.3539-2.4467-1.445-2.4893-.6435-1.032-.17-.6194c-.0607-.255-.1032-.4674-.1032-.7285L6.287.1335 6.6997 0l.9957.1336.419.3642.6192 1.4147 1.0018 2.2282 1.5543 3.0296.4553.8985.2429.8318.091.255h.1579v-.1457l.1275-1.706.2368-2.0947.2307-2.6957.0789-.7589.3764-.9107.7468-.4918.5828.2793.4797.686-.0668.4433-.2853 1.8517-.5586 2.9021-.3643 1.9429h.2125l.2429-.2429.9835-1.3053 1.6514-2.0643.7286-.8196.85-.9046.5464-.4311h1.0321l.759 1.1293-.34 1.1657-1.0625 1.3478-.8804 1.1414-1.2628 1.7-.7893 1.36.0729.1093.1882-.0183 2.8535-.607 1.5421-.2794 1.8396-.3157.8318.3886.091.3946-.3278.8075-1.967.4857-2.3072.4614-3.4364.8136-.0425.0304.0486.0607 1.5482.1457.6618.0364h1.621l3.0175.2247.7892.522.4736.6376-.079.4857-1.2142.6193-1.6393-.3886-3.825-.9107-1.3113-.3279h-.1822v.1093l1.0929 1.0686 2.0035 1.8092 2.5075 2.3314.1275.5768-.3218.4554-.34-.0486-2.2039-1.6575-.85-.7468-1.9246-1.621h-.1275v.17l.4432.6496 2.3436 3.5214.1214 1.0807-.17.3521-.6071.2125-.6679-.1214-1.3721-1.9246L14.38 17.959l-1.1414-1.9428-.1397.079-.674 7.2552-.3156.3703-.7286.2793-.6071-.4614-.3218-.7468.3218-1.4753.3886-1.9246.3157-1.53.2853-1.9004.17-.6314-.0121-.0425-.1397.0182-1.4328 1.9672-2.1796 2.9446-1.7243 1.8456-.4128.164-.7164-.3704.0667-.6618.4008-.5889 2.386-3.0357 1.4389-1.882.929-1.0868-.0062-.1579h-.0546l-6.3385 4.1164-1.1293.1457-.4857-.4554.0608-.7467.2307-.2429 1.9064-1.3114Z"),
        .chatgpt: SVGPath.path(
            "M22.2819 9.8211a5.9847 5.9847 0 0 0-.5157-4.9108 6.0462 6.0462 0 0 0-6.5098-2.9A6.0651 6.0651 0 0 0 4.9807 4.1818a5.9847 5.9847 0 0 0-3.9977 2.9 6.0462 6.0462 0 0 0 .7427 7.0966 5.98 5.98 0 0 0 .511 4.9107 6.051 6.051 0 0 0 6.5146 2.9001A5.9847 5.9847 0 0 0 13.2599 24a6.0557 6.0557 0 0 0 5.7718-4.2058 5.9894 5.9894 0 0 0 3.9977-2.9001 6.0557 6.0557 0 0 0-.7475-7.0729zm-9.022 12.6081a4.4755 4.4755 0 0 1-2.8764-1.0408l.1419-.0804 4.7783-2.7582a.7948.7948 0 0 0 .3927-.6813v-6.7369l2.02 1.1686a.071.071 0 0 1 .038.052v5.5826a4.504 4.504 0 0 1-4.4945 4.4944zm-9.6607-4.1254a4.4708 4.4708 0 0 1-.5346-3.0137l.142.0852 4.783 2.7582a.7712.7712 0 0 0 .7806 0l5.8428-3.3685v2.3324a.0804.0804 0 0 1-.0332.0615L9.74 19.9502a4.4992 4.4992 0 0 1-6.1408-1.6464zM2.3408 7.8956a4.485 4.485 0 0 1 2.3655-1.9728V11.6a.7664.7664 0 0 0 .3879.6765l5.8144 3.3543-2.0201 1.1685a.0757.0757 0 0 1-.071 0l-4.8303-2.7865A4.504 4.504 0 0 1 2.3408 7.872zm16.5963 3.8558L13.1038 8.364 15.1192 7.2a.0757.0757 0 0 1 .071 0l4.8303 2.7913a4.4944 4.4944 0 0 1-.6765 8.1042v-5.6772a.79.79 0 0 0-.407-.667zm2.0107-3.0231l-.142-.0852-4.7735-2.7818a.7759.7759 0 0 0-.7854 0L9.409 9.2297V6.8974a.0662.0662 0 0 1 .0284-.0615l4.8303-2.7866a4.4992 4.4992 0 0 1 6.6802 4.66zM8.3065 12.863l-2.02-1.1638a.0804.0804 0 0 1-.038-.0567V6.0742a4.4992 4.4992 0 0 1 7.3757-3.4537l-.142.0805L8.704 5.459a.7948.7948 0 0 0-.3927.6813zm1.0976-2.3654l2.602-1.4998 2.6069 1.4998v2.9994l-2.5974 1.4997-2.6067-1.4997Z"),
    ]

    private struct Outline: Shape {
        let path: Path

        func path(in rect: CGRect) -> Path {
            let scale = min(rect.width, rect.height) / 24
            return path.applying(CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(CGAffineTransform(
                    translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale)))
        }
    }

    var body: some View {
        let mark = Outline(path: ProviderMark.outlines[provider] ?? Path())
        Group {
            if provider == .claude {
                mark.fill(ProviderMark.claudeColour)
            } else {
                mark.fill()
            }
        }
        .accessibilityHidden(true)
    }
}

// Glyph is one of the window's own line icons, drawn on a 24-point
// grid from the outlines of the approved design, so the package ships
// no image files. `symbol` is an SF Symbol, for the steps the design
// drew no icon for.
enum Glyph: Equatable {
    case close, back, arrow, check, mail, lock, key, agent
    case symbol(String)

    // lineWidth is the stroke on the 24-point grid.
    var lineWidth: CGFloat {
        switch self {
        case .close, .back: return 2.2
        case .check: return 2.4
        case .arrow, .key: return 2
        default: return 1.9
        }
    }

    // stroked and filled are the outlines on the 24-point grid.
    var stroked: Path {
        var p = Path()
        switch self {
        case .close:
            p = SVGPath.path("M6 6l12 12M18 6L6 18")
        case .back:
            p = SVGPath.path("M15 6l-6 6 6 6")
        case .arrow:
            p = SVGPath.path("M5 12h14M13 6l6 6-6 6")
        case .check:
            p = SVGPath.path("M5 12.5l4.5 4.5L19 7.5")
        case .mail:
            p = SVGPath.path("M3.5 7.5l8.5 6 8.5-6")
            p.addRoundedRect(in: CGRect(x: 3, y: 5, width: 18, height: 14), cornerSize: CGSize(width: 2.5, height: 2.5))
        case .lock:
            p.addRoundedRect(in: CGRect(x: 5, y: 11, width: 14, height: 9), cornerSize: CGSize(width: 2.5, height: 2.5))
            p.move(to: CGPoint(x: 8, y: 11))
            p.addLine(to: CGPoint(x: 8, y: 8))
            p.addArc(center: CGPoint(x: 12, y: 8), radius: 4, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: 16, y: 11))
        case .key:
            p = SVGPath.path("M11 12l8-8M16 7l3 3M14 9l2 2")
            p.addEllipse(in: CGRect(x: 4, y: 11, width: 8, height: 8))
        case .agent:
            p = SVGPath.path("M12 8V5M3 13v2M21 13v2")
            p.addRoundedRect(in: CGRect(x: 5, y: 8, width: 14, height: 11), cornerSize: CGSize(width: 3, height: 3))
            p.addEllipse(in: CGRect(x: 11, y: 3, width: 2, height: 2))
        case .symbol:
            break
        }
        return p
    }

    var filled: Path {
        var p = Path()
        if self == .agent {
            p.addEllipse(in: CGRect(x: 8.6, y: 12.6, width: 1.8, height: 1.8))
            p.addEllipse(in: CGRect(x: 13.6, y: 12.6, width: 1.8, height: 1.8))
        }
        return p
    }
}

// GlyphIcon draws a Glyph in the current foreground colour, filling
// the square it is given.
struct GlyphIcon: View {
    let glyph: Glyph

    init(_ glyph: Glyph) {
        self.glyph = glyph
    }

    var body: some View {
        Group {
            if case .symbol(let name) = glyph {
                Image(systemName: name)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.medium)
                    .padding(1)
            } else {
                GeometryReader { geo in
                    let scale = min(geo.size.width, geo.size.height) / 24
                    let transform = CGAffineTransform(scaleX: scale, y: scale)
                    ZStack {
                        glyph.stroked.applying(transform)
                            .stroke(style: StrokeStyle(
                                lineWidth: glyph.lineWidth * scale, lineCap: .round, lineJoin: .round))
                        glyph.filled.applying(transform).fill()
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// SVGPath reads the subset of SVG path data the marks above use: M, L,
// H, V, C, S, A and Z, absolute and relative.
enum SVGPath {
    // addArc draws an elliptical arc as SVG defines it (the SVG
    // specification's notes, "conversion from endpoint to center
    // parameterization"), in curves of a quarter turn at most.
    private static func addArc(
        to path: inout Path, from start: CGPoint, radii: CGSize, turn: CGFloat, large: Bool, sweep: Bool,
        end: CGPoint
    ) {
        var rx = abs(radii.width), ry = abs(radii.height)
        guard start != end else { return }
        guard rx > 0, ry > 0 else {
            path.addLine(to: end)
            return
        }
        let phi = turn * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (start.x - end.x) / 2, dy = (start.y - end.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy, y1 = -sinPhi * dx + cosPhi * dy
        // Radii too small to reach grow until they do.
        let reach = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if reach > 1 {
            rx *= reach.squareRoot()
            ry *= reach.squareRoot()
        }
        let below = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let factor = (max(0, rx * rx * ry * ry - below) / below).squareRoot() * (large == sweep ? -1 : 1)
        let cx1 = factor * rx * y1 / ry, cy1 = -factor * ry * x1 / rx
        let center = CGPoint(
            x: cosPhi * cx1 - sinPhi * cy1 + (start.x + end.x) / 2,
            y: sinPhi * cx1 + cosPhi * cy1 + (start.y + end.y) / 2)
        let from = atan2((y1 - cy1) / ry, (x1 - cx1) / rx)
        var angle = atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - from
        if sweep && angle < 0 { angle += 2 * .pi }
        if !sweep && angle > 0 { angle -= 2 * .pi }

        let pieces = max(1, Int((abs(angle) / (.pi / 2) - 1e-6).rounded(.up)))
        let step = angle / CGFloat(pieces)
        let pull = 4 / 3 * tan(step / 4)
        func onEllipse(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(
                x: center.x + cosPhi * rx * x - sinPhi * ry * y,
                y: center.y + sinPhi * rx * x + cosPhi * ry * y)
        }
        for piece in 0..<pieces {
            let a = from + step * CGFloat(piece), b = a + step
            path.addCurve(
                to: piece == pieces - 1 ? end : onEllipse(cos(b), sin(b)),
                control1: onEllipse(cos(a) - pull * sin(a), sin(a) + pull * cos(a)),
                control2: onEllipse(cos(b) + pull * sin(b), sin(b) - pull * cos(b)))
        }
    }

    static func path(_ d: String) -> Path {
        var path = Path()
        var numbers: [CGFloat] = []
        var command: Character = " "
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?

        func flush() {
            var i = 0
            func take() -> CGFloat {
                defer { i += 1 }
                return i < numbers.count ? numbers[i] : 0
            }
            let relative = command.isLowercase
            func point() -> CGPoint {
                let x = take(), y = take()
                return relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            }
            switch command {
            case "M", "m":
                var first = true
                while i < numbers.count || first {
                    let p = point()
                    if first {
                        path.move(to: p)
                        start = p
                        first = false
                    } else {
                        path.addLine(to: p)
                    }
                    current = p
                }
                lastControl = nil
            case "L", "l":
                while i < numbers.count {
                    let p = point()
                    path.addLine(to: p)
                    current = p
                }
                lastControl = nil
            case "H", "h":
                while i < numbers.count {
                    let x = take()
                    current = CGPoint(x: relative ? current.x + x : x, y: current.y)
                    path.addLine(to: current)
                }
                lastControl = nil
            case "V", "v":
                while i < numbers.count {
                    let y = take()
                    current = CGPoint(x: current.x, y: relative ? current.y + y : y)
                    path.addLine(to: current)
                }
                lastControl = nil
            case "C", "c":
                while i < numbers.count {
                    let c1 = point(), c2 = point(), end = point()
                    path.addCurve(to: end, control1: c1, control2: c2)
                    lastControl = c2
                    current = end
                }
            case "S", "s":
                while i < numbers.count {
                    let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                    let c2 = point(), end = point()
                    path.addCurve(to: end, control1: c1, control2: c2)
                    lastControl = c2
                    current = end
                }
            case "A", "a":
                while i < numbers.count {
                    let radii = CGSize(width: take(), height: take())
                    let turn = take(), large = take() != 0, sweep = take() != 0
                    let end = point()
                    addArc(to: &path, from: current, radii: radii, turn: turn, large: large, sweep: sweep, end: end)
                    current = end
                }
                lastControl = nil
            case "Z", "z":
                path.closeSubpath()
                current = start
                lastControl = nil
            default:
                break
            }
            numbers = []
        }

        var token = ""
        func endNumber() {
            if !token.isEmpty, let v = Double(token) {
                numbers.append(CGFloat(v))
            }
            token = ""
        }
        for ch in d {
            if ch.isLetter {
                endNumber()
                if command != " " { flush() }
                command = ch
                if ch == "Z" || ch == "z" {
                    flush()
                    command = " "
                }
            } else if ch == "-" {
                endNumber()
                token = "-"
            } else if ch == "." {
                if token.contains(".") { endNumber() }
                token.append(ch)
            } else if ch.isNumber {
                token.append(ch)
            } else {
                endNumber()
            }
        }
        endNumber()
        if command != " " { flush() }
        return path
    }
}

#endif
