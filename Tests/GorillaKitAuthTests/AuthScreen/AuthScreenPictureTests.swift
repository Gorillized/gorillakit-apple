import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(AppKit)
import AppKit
#endif
@testable import GorillaKitAuth

#if canImport(SwiftUI) && canImport(AppKit) && DEBUG

// AuthScreenPictureTests draws the sign-in window in every state of
// AuthScreenGallery, in both layouts, in light and in dark, at a
// phone's width and at a Mac's. Every run lays each one out and
// checks that it drew something. To keep the pictures, name a folder:
//
//     GK_AUTH_SCREEN_PNG_DIR=/tmp/window swift test --filter AuthScreenPictureTests
//
// It then also writes sheets-*.png, each a grid of several states,
// for looking through them quickly.
//
// The pictures are drawn by AppKit on a Mac, so the text is the Mac's
// rendering of the same views an iPhone draws; they are for looking
// at, not for comparing byte for byte.
//
// The window is drawn through NSHostingView rather than ImageRenderer:
// ImageRenderer leaves out text fields, which on a Mac are AppKit
// views.
@MainActor
final class AuthScreenPictureTests: XCTestCase {
    private static let phone = CGSize(width: 393, height: 700)
    private static let mac = CGSize(width: 560, height: 700)

    private var folder: URL? {
        ProcessInfo.processInfo.environment["GK_AUTH_SCREEN_PNG_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func theme(_ layout: AuthScreenLayout, dark: Bool, accent: Bool = true) -> AuthScreenTheme {
        var theme = AuthScreenGallery.previewTheme(layout, dark: dark, accent: accent)
        // A real picture as the logo, when the run names one.
        if let path = ProcessInfo.processInfo.environment["GK_AUTH_SCREEN_LOGO"],
           let image = NSImage(contentsOfFile: path) {
            theme.logo = .image(Image(nsImage: image))
            theme.appName = ProcessInfo.processInfo.environment["GK_AUTH_SCREEN_APP_NAME"] ?? theme.appName
        }
        return theme
    }

    func testEveryStateDrawsInBothLayoutsLightAndDark() throws {
        let folder = self.folder
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for layout in AuthScreenLayout.allCases {
            for (device, size) in [("mac", Self.mac), ("iphone", Self.phone)] {
                for dark in [false, true] {
                    var sheet: [(String, Data)] = []
                    for item in AuthScreenGallery.items {
                        let screen = AuthScreenGallery.screen(item, theme: theme(layout, dark: dark))
                            .overDimmedBackdrop()
                        let png = try draw(screen, size: size, dark: dark)
                        XCTAssertGreaterThan(
                            try inkedPixels(png), Self.leastInk, "\(item.name) drew nothing (\(layout), \(device))")
                        sheet.append((item.name, png))
                        try folder.map {
                            let name = "\(layout.rawValue)-\(device)-\(dark ? "dark" : "light")-\(item.name).png"
                            try png.write(to: $0.appendingPathComponent(name))
                        }
                    }
                    if let folder {
                        let columns = device == "mac" ? 3 : 4
                        for (index, start) in stride(from: 0, to: sheet.count, by: columns * 2).enumerated() {
                            let part = Array(sheet[start..<min(start + columns * 2, sheet.count)])
                            let png = try contactSheet(part, size: size, columns: columns)
                            let name = "sheets-\(layout.rawValue)-\(device)-\(dark ? "dark" : "light")-\(index + 1).png"
                            try png.write(to: folder.appendingPathComponent(name))
                        }
                    }
                }
            }
        }
    }

    // The iPhone's bottom sheet: every step draws in it and says how
    // tall it is, which is the sheet's height.
    func testEveryStepSaysHowTallItsSheetIs() throws {
        for layout in AuthScreenLayout.allCases {
            for dark in [false, true] {
                var heights: [String: CGFloat] = [:]
                var drawn: [(String, Data)] = []
                for item in AuthScreenGallery.items {
                    var wants: SheetWants?
                    let link = WindowLink()
                    link.sheetWants = { wants = $0 }
                    let screen = AuthScreenGallery.screen(item, theme: theme(layout, dark: dark))
                        .linked(link).inBottomSheet()
                    let png = try draw(screen, size: Self.phone, dark: dark)
                    XCTAssertGreaterThan(try inkedPixels(png), Self.leastInk, "\(item.name) drew nothing")
                    let height = try XCTUnwrap(wants, "\(item.name) says nothing of its height").height
                    XCTAssertGreaterThan(height, 120, item.name)
                    heights[item.name] = height
                    drawn.append((item.name, png))
                }
                if layout.smallCard {
                    // Above the keyboard of the smallest phone (667 points
                    // tall, 260 of them the keyboard) the code step fits.
                    let code = heights.filter { $0.key.hasPrefix("code") }
                    XCTAssertFalse(code.isEmpty)
                    for (name, height) in code { XCTAssertLessThan(height, 380, name) }
                }
                guard let folder else { continue }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for (index, start) in stride(from: 0, to: drawn.count, by: 8).enumerated() {
                    let part = Array(drawn[start..<min(start + 8, drawn.count)])
                    try contactSheet(part, size: Self.phone, columns: 4).write(to: folder.appendingPathComponent(
                        "bottom-\(layout.rawValue)-\(dark ? "dark" : "light")-\(index + 1).png"))
                }
            }
        }
    }

    // On glass the standard greys turn see-through; an app's own stay.
    func testOnGlassOnlyTheStandardGreysChange() {
        let glass = AuthScreenTheme.default.onGlass()
        XCTAssertNotEqual(glass.light.fill, AuthScreenPalette.standardLight.fill)
        XCTAssertNotEqual(glass.dark.hairline, AuthScreenPalette.standardDark.hairline)
        XCTAssertEqual(glass.light.ink, AuthScreenPalette.standardLight.ink)
        XCTAssertEqual(glass.dark.sheet, AuthScreenPalette.standardDark.sheet)
        var own = AuthScreenPalette.standardLight
        own.fill = .red
        own.hairline = .green
        own.faint = .blue
        own.muted = .brown
        XCTAssertEqual(own.onGlass(dark: false), own)
    }

    // The look an app gets with no theme and no project settings:
    // simple, no accent, no name; and the other layouts without an
    // accent.
    func testThePlainLookDraws() throws {
        let folder = self.folder
        for (name, base) in [
            ("plain-simple", AuthScreenTheme.default),
            ("plain-circles", AuthScreenTheme(layout: .circles)),
            ("plain-classic", AuthScreenTheme(layout: .classic)),
        ] {
            for dark in [false, true] {
                var theme = base
                theme.appearance = dark ? .dark : .light
                for item in AuthScreenGallery.items where ["sign-in-last-used", "terms-new", "agent-approval-choices"].contains(item.name) {
                    let screen = AuthScreenGallery.screen(item, theme: theme).overDimmedBackdrop()
                    let png = try draw(screen, size: Self.mac, dark: dark)
                    XCTAssertGreaterThan(try inkedPixels(png), Self.leastInk, "\(name) drew nothing")
                    try folder.map {
                        try png.write(to: $0.appendingPathComponent(
                            "\(name)-\(dark ? "dark" : "light")-\(item.name).png"))
                    }
                }
            }
        }
    }

    // A person who asks for much larger text still gets every part of
    // the window: the card grows taller rather than clipping. A Mac
    // has no Dynamic Type, so the text is scaled by hand, by what the
    // largest accessibility sizes come to.
    func testLargeTextGrowsTheCard() throws {
        let folder = self.folder
        for layout in AuthScreenLayout.allCases {
            for item in AuthScreenGallery.items where ["sign-in", "sign-in-last-used", "sign-in-last-used-passkey", "sign-in-every-way", "no-account", "email-typed", "code", "code-gmail", "other-ways", "find-account", "identity-new", "terms-new", "agent-code-typed", "agent-approval-choices"].contains(item.name) {
                let screen = AuthScreenGallery.screen(item, theme: theme(layout, dark: false))
                    .overDimmedBackdrop()
                    .environment(\.authScreenTextScale, 1.9)
                let png = try draw(screen, size: CGSize(width: 393, height: 1100), dark: false)
                XCTAssertGreaterThan(try inkedPixels(png), Self.leastInk)
                try folder.map {
                    try png.write(to: $0.appendingPathComponent("largetext-\(layout.rawValue)-\(item.name).png"))
                }
                // The largest accessibility size (about three times).
                let largest = AuthScreenGallery.screen(item, theme: theme(layout, dark: false))
                    .overDimmedBackdrop()
                    .environment(\.authScreenTextScale, 3.1)
                let huge = try draw(largest, size: CGSize(width: 402, height: 1700), dark: false)
                XCTAssertGreaterThan(try inkedPixels(huge), Self.leastInk)
                try folder.map {
                    try huge.write(to: $0.appendingPathComponent("largesttext-\(layout.rawValue)-\(item.name).png"))
                }
            }
        }
    }

    // The simple layout with a long app name on the smallest iPhone.
    func testALongNameOnASmallIPhoneDraws() throws {
        let folder = self.folder
        for dark in [false, true] {
            var theme = self.theme(.simple, dark: dark)
            theme.appName = "The Long Island Underwater Photographers"
            for item in AuthScreenGallery.items
            where ["sign-in-every-way", "sign-in-last-used-passkey", "other-ways", "code-gmail", "identity-new", "find-account"].contains(item.name) {
                let screen = AuthScreenGallery.screen(item, theme: theme).inBottomSheet()
                let png = try draw(screen, size: CGSize(width: 320, height: 568), dark: dark)
                XCTAssertGreaterThan(try inkedPixels(png), Self.leastInk, item.name)
                try folder.map {
                    try png.write(to: $0.appendingPathComponent(
                        "longname-\(dark ? "dark" : "light")-\(item.name).png"))
                }
            }
        }
    }

    // The way last used on top of the simple first screen: the iPhone's
    // sheet grows for it and still fits a small one, and the Mac's card.
    func testTheWayLastUsedOnTopDraws() throws {
        let folder = self.folder
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let shown = AuthScreenGallery.items.filter {
            ["sign-in-every-way", "sign-in-no-email", "other-ways", "find-account"].contains($0.name) || $0.name.hasPrefix("sign-in-last-used")
        }
        for dark in [false, true] {
            var heights: [String: CGFloat] = [:]
            for item in shown {
                var wants: SheetWants?
                let link = WindowLink()
                link.sheetWants = { wants = $0 }
                let theme = theme(.simple, dark: dark)
                let sheet = try draw(
                    AuthScreenGallery.screen(item, theme: theme).linked(link).inBottomSheet(),
                    size: Self.phone, dark: dark)
                heights[item.name] = try XCTUnwrap(wants).height
                let card = try draw(
                    AuthScreenGallery.screen(item, theme: theme).overDimmedBackdrop(), size: Self.mac, dark: dark)
                for (device, png) in [("iphone", sheet), ("mac", card)] {
                    XCTAssertGreaterThan(try inkedPixels(png), Self.leastInk, item.name)
                    try folder.map {
                        try png.write(to: $0.appendingPathComponent(
                            "ontop-\(device)-\(dark ? "dark" : "light")-\(item.name).png"))
                    }
                }
            }
            let none = try XCTUnwrap(heights["sign-in-every-way"])
            let passkey = try XCTUnwrap(heights["sign-in-last-used-passkey"])
            XCTAssertGreaterThan(passkey, none + 80, "the button, its tag and \"or\"")
            XCTAssertLessThan(passkey, 568, "the smallest iPhone shows it whole")
            if folder != nil { print("heights", heights.sorted { $0.key < $1.key }) }
        }
    }

    // The four providers' marks, large, on light and on dark: to look
    // at beside the real ones.
    func testTheProvidersMarksDrawLarge() throws {
        let folder = self.folder
        for provider in SignInProvider.allCases {
            for dark in [false, true] {
                let mark = ProviderMark(provider)
                    .frame(width: 480, height: 480)
                    .foregroundStyle(dark ? Color.white : Color.black)
                    .padding(40)
                    .background(dark ? Color.black : Color.white)
                let png = try draw(mark, size: CGSize(width: 560, height: 560), dark: dark)
                XCTAssertGreaterThan(try inkedPixels(png), Self.leastInk, "\(provider)")
                try folder.map {
                    try png.write(to: $0.appendingPathComponent(
                        "mark-\(provider.rawValue)-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }

    // The circles card keeps its size from step to step: 476 by 300
    // on a Mac, 369 by 280 on a phone. A step that cannot
    // fit grows it downwards.
    func testTheCirclesCardKeepsItsSize() {
        XCTAssertEqual(WindowCard.width(.circles, in: 900), 476)
        XCTAssertEqual(WindowCard.minHeight(.circles, compact: false, width: 476), 300)
        XCTAssertTrue(WindowCard.compact(width: 393, short: false))
        XCTAssertFalse(WindowCard.compact(width: 900, short: false))
        let phone = WindowCard.width(.circles, in: 393)
        XCTAssertEqual(phone, 369)
        XCTAssertEqual(WindowCard.minHeight(.circles, compact: true, width: phone), 280)
        XCTAssertEqual(WindowCard.width(.classic, in: 900), 348)
        XCTAssertEqual(WindowCard.minHeight(.classic, compact: false, width: 348), 0)
    }

    // A phone held on its side draws the phone's card, not the Mac's,
    // and with the keyboard up, where the window is shorter than the
    // card, the card gives up height: the step's head and its field
    // both stay on screen.
    func testAPhoneOnItsSideGetsThePhoneCardAndKeepsItOnScreen() throws {
        XCTAssertTrue(WindowCard.compact(width: 874, short: true))
        XCTAssertEqual(WindowCard.width(.circles, short: true, in: 874), 369)
        XCTAssertEqual(WindowCard.minHeight(.circles, compact: true, width: 369, available: 402), 280)
        // 190 points are left above the keyboard.
        XCTAssertEqual(WindowCard.minHeight(.circles, compact: true, width: 369, available: 190), 166)
        XCTAssertEqual(WindowCard.minHeight(.circles, compact: true, width: 369, available: 60), WindowCard.leastHeight)

        let folder = self.folder
        for item in AuthScreenGallery.items where ["email-typed", "code", "sign-in"].contains(item.name) {
            let size = CGSize(width: 874, height: 190)
            let screen = AuthScreenGallery.screen(item, theme: theme(.circles, dark: false))
                .overDimmedBackdrop()
                .environment(\.verticalSizeClass, .compact)
            let png = try draw(screen, size: size, dark: false)
            // The card is whole inside the window: its ground reaches
            // neither the top nor the bottom row of the picture.
            // The first screen (head, field, "or", circles) is taller
            // than what is left above the keyboard: its head and its
            // field stay on screen and the circles are scrolled to.
            let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
            let first = item.name != "code"
            for y in first ? [0] : [0, rep.pixelsHigh - 1] {
                let colour = try XCTUnwrap(rep.colorAt(x: rep.pixelsWide / 2, y: y))
                XCTAssertLessThan(colour.brightnessComponent, 0.9, "\(item.name): the card runs off the window")
            }
            try folder.map { try png.write(to: $0.appendingPathComponent("landscape-keyboard-\(item.name).png")) }
        }
    }

    // The classic card is centred from its first frame: its place is
    // read as it is laid out, not measured and corrected a frame
    // later, so the window does not jump as it appears.
    func testTheCardIsInItsPlaceAtOnce() {
        let circles = CardPlace(fixedHeight: 233, available: 800)
        XCTAssertEqual(circles.top(cardHeight: 233), 284)
        // A card that grew keeps its top edge.
        XCTAssertEqual(circles.top(cardHeight: 420), 284)
        let classic = CardPlace(fixedHeight: nil, available: 800)
        XCTAssertEqual(classic.top(cardHeight: 500), 150)
        // Taller than the window: it starts at the margin and scrolls.
        XCTAssertEqual(classic.top(cardHeight: 900), WindowCard.margin)
    }

    // The backdrop alone, with nothing on it, has no ink: the count is
    // of what the window drew.
    func testAnEmptySheetHasNoInk() throws {
        let png = try draw(AuthScreenPalette.standardLight.sheet, size: Self.phone, dark: false)
        XCTAssertEqual(try inkedPixels(png), 0)
    }

    // A change of step turns the card over and ends on the new step:
    // after the turn the window looks as one opened on that step.
    func testTheCardTurnsToTheNextStep() throws {
        for layout in AuthScreenLayout.allCases {
            let theme = theme(layout, dark: false)
            let item = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "sign-in-loading" })
            let model = AuthScreenGallery.model(item, theme: theme)
            model.setOptionsForTesting(methods: [.apple, .magicLink], terms: nil)
            let host = try hosted(AuthScreen(viewModel: model, theme: theme).overDimmedBackdrop(), size: Self.mac)
            let first = try picture(host)

            model.setStateForTesting(.agentDone(.denied))
            RunLoop.main.run(until: Date().addingTimeInterval(1.2))
            let after = try picture(host)
            XCTAssertNotEqual(first, after, "the card still shows the first step (\(layout))")

            let direct = AuthScreenGallery.model(item, theme: theme)
            direct.setStateForTesting(.agentDone(.denied))
            let expected = try draw(
                AuthScreen(viewModel: direct, theme: theme).overDimmedBackdrop(), size: Self.mac, dark: false)
            XCTAssertLessThan(
                try differingPixels(after, expected), 400,
                "after its turn the card is not the new step (\(layout))")
            host.window?.close()
        }
    }

    private func differingPixels(_ a: Data, _ b: Data) throws -> Int {
        let first = try XCTUnwrap(NSBitmapImageRep(data: a)), second = try XCTUnwrap(NSBitmapImageRep(data: b))
        XCTAssertEqual(first.pixelsWide, second.pixelsWide)
        XCTAssertEqual(first.pixelsHigh, second.pixelsHigh)
        let one = try XCTUnwrap(first.bitmapData), two = try XCTUnwrap(second.bitmapData)
        let n = first.samplesPerPixel
        var count = 0
        for y in 0..<min(first.pixelsHigh, second.pixelsHigh) {
            for x in 0..<min(first.pixelsWide, second.pixelsWide) {
                let p = one + y * first.bytesPerRow + x * n, q = two + y * second.bytesPerRow + x * n
                if abs(Int(p[0]) - Int(q[0])) + abs(Int(p[1]) - Int(q[1])) + abs(Int(p[2]) - Int(q[2])) > 60 {
                    count += 1
                }
            }
        }
        return count
    }

    // contactSheet lays pictures out in a grid, each under its name.
    private func contactSheet(_ pictures: [(String, Data)], size: CGSize, columns: Int) throws -> Data {
        let scale: CGFloat = 0.75
        let cell = CGSize(width: size.width * scale, height: size.height * scale + 22)
        let rows = Int((Double(pictures.count) / Double(columns)).rounded(.up))
        let whole = NSSize(width: cell.width * CGFloat(columns), height: cell.height * CGFloat(rows))
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(whole.width), pixelsHigh: Int(whole.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(origin: .zero, size: whole).fill()
        for (index, picture) in pictures.enumerated() {
            let column = index % columns, row = index / columns
            let x = CGFloat(column) * cell.width
            let top = whole.height - CGFloat(row) * cell.height
            (picture.0 as NSString).draw(
                at: NSPoint(x: x + 6, y: top - 18),
                withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                 .foregroundColor: NSColor.black])
            if let image = NSImage(data: picture.1) {
                image.draw(in: NSRect(
                    x: x, y: top - cell.height, width: cell.width, height: cell.height - 22))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    // leastInk is fewer pixels than the barest step draws.
    private static let leastInk = 3_000

    // inkedPixels counts the pixels that differ from the picture's
    // bottom-left corner, which is the bare backdrop.
    private func inkedPixels(_ png: Data) throws -> Int {
        let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
        let data = try XCTUnwrap(rep.bitmapData)
        let n = rep.samplesPerPixel, row = rep.bytesPerRow
        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let p = data + y * row + x * n
            return (Int(p[0]), Int(p[1]), Int(p[2]))
        }
        let bg = pixel(0, rep.pixelsHigh - 1)
        var inked = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let c = pixel(x, y)
                if abs(c.0 - bg.0) + abs(c.1 - bg.1) + abs(c.2 - bg.2) > 30 { inked += 1 }
            }
        }
        return inked
    }

    private func draw<V: View>(_ view: V, size: CGSize, dark: Bool) throws -> Data {
        let host = try hosted(view, size: size, dark: dark)
        return try picture(host)
    }

    private func hosted<V: View>(_ view: V, size: CGSize, dark: Bool = false) throws -> NSView {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let window = NSWindow(
            contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        // One turn of the run loop, for what the views do as they appear.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return host
    }

    private func picture(_ host: NSView) throws -> Data {
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}

#endif
