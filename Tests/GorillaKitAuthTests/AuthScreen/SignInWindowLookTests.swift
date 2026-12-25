import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
@testable import GorillaKitAuth

// What the sign-in window draws and in what order: the ordered ways,
// the project's `look` and what wins over it, "Last used", and the
// email and password steps.
@MainActor
final class SignInWindowLookTests: XCTestCase {
    private var keychainService: String!
    private var defaultsName: String!
    private var defaults: UserDefaults!
    private let baseURL = URL(string: "https://auth.test")!
    private let principalID = UUID()

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
        defaultsName = "gk.tests." + UUID().uuidString
        defaults = UserDefaults(suiteName: defaultsName)
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        defaults.removePersistentDomain(forName: defaultsName)
        URLProtocolStub.clear()
    }

    // MARK: - The order

    func testTheWaysAreDrawnInTheOrderAuthAnswers() async {
        options(#"{"methods":["passkey","magic_link","agent","google","apple"],"google_client_ids":[]}"#)
        let vm = makeViewModel(google: true)
        await vm.loadOptions()
        XCTAssertEqual(vm.orderedWays, [.passkey, .magicLink, .agent, .google, .apple])
        // Signing up offers no agent; the order of the rest holds.
        XCTAssertEqual(vm.orderedWays(for: .signUp), [.passkey, .magicLink, .google, .apple])
    }

    func testTheAppsOrderWinsOverAuths() async {
        options(#"{"methods":["apple","google","passkey","magic_link","agent"],"google_client_ids":[]}"#)
        let vm = makeViewModel(order: [.magicLink, .agent, .apple], google: true)
        await vm.loadOptions()
        XCTAssertEqual(vm.methods, [.magicLink, .apple], "the ordered list is also the list of ways")
        XCTAssertEqual(vm.orderedWays, [.magicLink, .agent, .apple])
    }

    func testAnUnorderedSetKeepsAuthsOrderAndAnAgentNotPlacedComesLast() async {
        options(#"{"methods":["magic_link","passkey","apple","agent"],"google_client_ids":[]}"#)
        let vm = makeViewModel(methods: [.apple, .magicLink])
        await vm.loadOptions()
        XCTAssertEqual(vm.orderedWays, [.magicLink, .apple, .agent])

        // An app's ordered list is exactly what shows: one without
        // the agent shows no Agent button.
        let ordered = makeViewModel(order: [.apple, .magicLink])
        await ordered.loadOptions()
        XCTAssertTrue(ordered.offersAgent)
        XCTAssertEqual(ordered.orderedWays, [.apple, .magicLink])
    }

    // On the classic Sign up view, which takes no password, the Email
    // button stands where the first of password and magic_link does.
    func testOnSignUpEmailStandsWhereTheFirstOfPasswordAndMagicLinkIs() async {
        options(#"{"methods":["password","apple","magic_link"],"google_client_ids":[]}"#)
        let vm = makeViewModel()
        await vm.loadOptions()
        XCTAssertEqual(vm.orderedWays(for: .signIn), [.password, .apple])
        XCTAssertEqual(vm.orderedWays(for: .signUp), [.magicLink, .apple])

        options(#"{"methods":["apple","magic_link","password"],"google_client_ids":[]}"#)
        let last = makeViewModel()
        await last.loadOptions()
        XCTAssertEqual(last.orderedWays(for: .signUp), [.apple, .magicLink])

        // A project with passwords only signs nobody up by email.
        options(#"{"methods":["password","apple"],"google_client_ids":[]}"#)
        let only = makeViewModel()
        await only.loadOptions()
        XCTAssertEqual(only.orderedWays(for: .signUp), [.apple])
    }

    func testWithNoOrderKnownTheUsualOneIsUsed() {
        let vm = makeViewModel(methods: [.magicLink, .passkey, .apple, .google], google: true)
        vm.setOptionsForTesting(methods: [.magicLink, .passkey, .apple, .google], terms: nil)
        XCTAssertEqual(vm.orderedWays, [.apple, .google, .passkey, .magicLink])
    }

    func testEmailIsOneButtonWhateverTheProjectOffers() async {
        options(#"{"methods":["password","apple","magic_link"],"google_client_ids":[]}"#)
        let vm = makeViewModel()
        await vm.loadOptions()
        XCTAssertEqual(vm.orderedWays, [.password, .apple], "one Email button, where the first of the two stands")
        XCTAssertEqual(FirstView.shortName(.password), "Email")
        // A password is only for signing in: signing up, the button is
        // the emailed code's, in the same place.
        XCTAssertEqual(vm.orderedWays(for: .signUp), [.magicLink, .apple])
        // Google needs the app's provider.
        options(#"{"methods":["google","apple"],"google_client_ids":[]}"#)
        let noProvider = makeViewModel()
        await noProvider.loadOptions()
        XCTAssertEqual(noProvider.orderedWays, [.apple])
    }

    func testMethodNamesOfTheAPI() {
        XCTAssertEqual(AuthScreenMethod(method: "magic_link"), .magicLink)
        XCTAssertEqual(AuthScreenMethod(method: "agent"), .agent)
        XCTAssertNil(AuthScreenMethod(method: "totp"))
        XCTAssertNil(AuthScreenMethod.agent.factor)
        XCTAssertEqual(AuthScreenMethod(.passkey), .passkey)
        XCTAssertTrue(AuthScreenMethod.password.isEmail)
    }

    // MARK: - The look

    func testTheLookIsDecodedAndEveryPartIsOptional() async throws {
        options("""
            {"methods":["apple","magic_link"],"google_client_ids":[],
             "look":{"layout":"classic","app_name":"DiveLab","logo_url":"https://divelab.app/icon.png",
                     "accent":"#1F3A7A","accent_dark":"#C9E6FF"}}
            """)
        let vm = makeViewModel()
        await vm.loadOptions()
        let look = try XCTUnwrap(vm.look)
        XCTAssertEqual(look.layoutValue, .classic)
        XCTAssertEqual(look.appName, "DiveLab")
        XCTAssertEqual(look.logoURL, URL(string: "https://divelab.app/icon.png"))
        XCTAssertEqual(SignInLook.rgb(look.accent), 0x1F3A7A)
        XCTAssertEqual(SignInLook.rgb(look.accentDark), 0xC9E6FF)

        // Today's server sends no look.
        options(#"{"methods":["apple"],"google_client_ids":[]}"#)
        let plain = makeViewModel()
        await plain.loadOptions()
        XCTAssertNil(plain.look)
        XCTAssertEqual(AuthScreenTheme.default.resolving(plain.look).effectiveLayout, .simple)

        // Parts that are missing, empty or not what they should be
        // are left out; the rest still counts.
        options("""
            {"methods":["apple"],"google_client_ids":[],
             "look":{"layout":"cards","app_name":"","logo_url":"http://example.com/a.png","accent":"navy","extra":1}}
            """)
        let odd = makeViewModel()
        await odd.loadOptions()
        XCTAssertEqual(odd.methods, [.apple], "an odd look does not lose the options")
        let resolved = AuthScreenTheme.default.resolving(odd.look)
        XCTAssertEqual(resolved.effectiveLayout, .simple, "a layout it does not know is none")
        XCTAssertEqual(resolved.appName, "")
        XCTAssertNil(resolved.logo, "a logo is https or nothing")
        XCTAssertNil(resolved.accent)

        // A look that is not an object at all.
        options(#"{"methods":["apple"],"google_client_ids":[],"look":"circles"}"#)
        let wrong = makeViewModel()
        await wrong.loadOptions()
        XCTAssertNil(wrong.look)
        XCTAssertEqual(wrong.methods, [.apple])
    }

    #if canImport(SwiftUI)
    func testWhatTheAppPassesWinsThenTheProjectsThenTheDefaults() throws {
        let look = try JSONDecoder().decode(SignInLook.self, from: Data("""
            {"layout":"classic","app_name":"DiveLab","logo_url":"https://divelab.app/icon.png",
             "accent":"#1F3A7A","accent_dark":"#C9E6FF"}
            """.utf8))

        // Nothing passed: all of it is the project's.
        let fromProject = AuthScreenTheme.default.resolving(look)
        XCTAssertEqual(fromProject.effectiveLayout, .classic)
        XCTAssertEqual(fromProject.appName, "DiveLab")
        XCTAssertEqual(fromProject.logo, .url(URL(string: "https://divelab.app/icon.png")!))
        XCTAssertEqual(fromProject.accent, AuthScreenPalette.hex(0x1F3A7A))
        XCTAssertEqual(fromProject.accentDark, AuthScreenPalette.hex(0xC9E6FF))

        // What the app passes wins, part by part.
        let red = AuthScreenPalette.hex(0xB00020)
        let app = AuthScreenTheme(appName: "Mine", logo: .symbol("star"), accent: red, layout: .circles)
        let mixed = app.resolving(look)
        XCTAssertEqual(mixed.effectiveLayout, .circles)
        XCTAssertEqual(mixed.appName, "Mine")
        XCTAssertEqual(mixed.logo, .symbol("star"))
        XCTAssertEqual(mixed.accent, red)
        XCTAssertNil(mixed.accentDark, "the project's dark accent does not go with the app's accent")

        let named = AuthScreenTheme(appName: "Mine").resolving(look)
        XCTAssertEqual(named.appName, "Mine")
        XCTAssertEqual(named.effectiveLayout, .classic)
        XCTAssertEqual(named.accent, AuthScreenPalette.hex(0x1F3A7A))

        // Neither: simple, no accent, no name.
        let neither = AuthScreenTheme.default.resolving(nil)
        XCTAssertEqual(neither.effectiveLayout, .simple)

        // Each layout by its name, and the app's choice over it.
        for layout in AuthScreenLayout.allCases {
            let named = SignInLook(layout: layout.rawValue)
            XCTAssertEqual(AuthScreenTheme.default.resolving(named).effectiveLayout, layout)
            XCTAssertEqual(AuthScreenTheme(layout: .circles).resolving(named).effectiveLayout, .circles)
        }
        XCTAssertNil(neither.accent)
        XCTAssertEqual(neither.appName, "")
        XCTAssertNil(neither.logo)
    }

    // In dark the main buttons are white with ink text whatever the
    // accent; the accent's tint is for the small things only: links,
    // ticks, the "Last used" circle and the ring of the field in use.
    func testInDarkTheMainButtonsAreWhiteAndTheTintIsForSmallThings() {
        let navy = AuthScreenPalette.hex(0x1F3A7A)
        let white = Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)
        let theme = AuthScreenTheme(accent: navy)
        XCTAssertEqual(theme.mainFill(for: .light), navy)
        XCTAssertEqual(theme.mainText(for: .light), white)
        XCTAssertEqual(theme.mainFill(for: .dark), white, "never a pale slab of the accent")
        XCTAssertEqual(theme.mainText(for: .dark), AuthScreenPalette.standardDark.actionText)
        XCTAssertEqual(theme.markFill(for: .dark), AuthScreenTheme.tint(of: navy))
        XCTAssertNotEqual(theme.markText(for: .dark), white, "dark ink on the light tint")
        XCTAssertEqual(theme.markFill(for: .light), navy)
        XCTAssertEqual(theme.focusRing(for: .dark), AuthScreenTheme.tint(of: navy))
        XCTAssertEqual(theme.focusRing(for: .light), navy)

        let given = AuthScreenTheme(accent: navy, accentDark: AuthScreenPalette.hex(0xC9E6FF))
        XCTAssertEqual(given.mainFill(for: .dark), white)
        XCTAssertEqual(given.markFill(for: .dark), AuthScreenPalette.hex(0xC9E6FF))
        XCTAssertEqual(given.accentColor(for: .dark), AuthScreenPalette.hex(0xC9E6FF), "links")

        // Without an accent the ring is the ink at 60%, not pure white.
        let plain = AuthScreenTheme()
        XCTAssertEqual(plain.focusRing(for: .dark), AuthScreenPalette.standardDark.ink.opacity(0.6))
        XCTAssertEqual(plain.mainFill(for: .dark), white)
        XCTAssertEqual(plain.markFill(for: .dark), white)
    }

    // Apple's circle is white with a black logo, with an outline in
    // light. Never grey, never the accent, and no custom palette
    // changes it.
    func testApplesCircleIsBlackAndWhiteWhateverTheAccentAndPalette() {
        let black = Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 1)
        let white = Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)
        let pink = AuthScreenPalette.hex(0xFF00AA)
        let odd = AuthScreenPalette(
            sheet: pink, ink: pink, muted: pink, hairline: pink, faint: pink, action: pink, actionText: pink,
            error: pink, fill: pink)
        func colours(_ way: AuthScreenMethod, dark: Bool) -> MethodCircle.Colours {
            MethodCircle.colours(way, dark: dark, palette: odd)
        }
        XCTAssertEqual(colours(.apple, dark: false).fill, white)
        XCTAssertEqual(colours(.apple, dark: false).ink, black)
        XCTAssertNotNil(colours(.apple, dark: false).outline)
        XCTAssertEqual(colours(.apple, dark: true).fill, white)
        XCTAssertEqual(colours(.apple, dark: true).ink, black)
        XCTAssertNil(colours(.apple, dark: true).outline)
        // The wide button of the way last used takes the main buttons'
        // colours, except where the way's owner has rules of its own.
        let main = (fill: Color.blue, ink: Color.yellow)
        for way in [AuthScreenMethod.passkey, .github, .x, .chatgpt] {
            XCTAssertEqual(LastUsedButton.colours(way, dark: false, main: main).fill, .blue)
            XCTAssertEqual(LastUsedButton.colours(way, dark: false, main: main).ink, .yellow)
        }
        for way in [AuthScreenMethod.apple, .claude] {
            XCTAssertEqual(LastUsedButton.colours(way, dark: false, main: main).fill, black)
            XCTAssertEqual(LastUsedButton.colours(way, dark: false, main: main).ink, white)
            XCTAssertEqual(LastUsedButton.colours(way, dark: true, main: main).fill, white)
            XCTAssertEqual(LastUsedButton.colours(way, dark: true, main: main).ink, black)
        }
        XCTAssertEqual(
            LastUsedButton.colours(.google, dark: false, main: main).fill,
            Color(.sRGB, red: 19.0 / 255, green: 19.0 / 255, blue: 20.0 / 255, opacity: 1)
        )
        XCTAssertEqual(LastUsedButton.colours(.google, dark: true, main: main).fill, white)
        // The others follow the palette.
        XCTAssertEqual(colours(.passkey, dark: false).fill, pink)
        XCTAssertNil(colours(.passkey, dark: true).outline)
    }

    // In classic dark every way's button has one look: black, with
    // white words; in light Apple's is black on white.
    // Apple's is white with black words in dark too (Apple's white
    // style).
    func testInClassicDarkEveryMethodButtonLooksTheSame() {
        let black = Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 1)
        let white = Color(.sRGB, red: 1, green: 1, blue: 1, opacity: 1)
        let dark = AuthScreenPalette.standardDark
        for way in AuthScreenMethod.allCases where way != .apple {
            XCTAssertEqual(ClassicMethodButton.ground(way, dark: true), black, "\(way)")
            XCTAssertEqual(ClassicMethodButton.ink(way, dark: true, palette: dark), white, "\(way)")
        }
        XCTAssertEqual(ClassicMethodButton.ground(.apple, dark: true), white)
        XCTAssertEqual(ClassicMethodButton.ink(.apple, dark: true, palette: dark), black)
        XCTAssertEqual(ClassicMethodButton.ground(.apple, dark: false), white)
        XCTAssertEqual(ClassicMethodButton.ink(.apple, dark: false, palette: .standardLight), black)
        XCTAssertEqual(ClassicMethodButton.ground(.google, dark: false), Color.clear)
    }

    // On the black buttons of classic dark the outline and the "Last
    // used" tag can be seen: the outline is 3 to 1 on black, the tag's
    // words 4.5 to 1 on its ground.
    func testTheOutlineAndTheTagCanBeReadOnTheBlackButtons() {
        var environment = EnvironmentValues()
        environment.colorScheme = .dark
        let dark = AuthScreenPalette.standardDark
        let black = Color(.sRGB, red: 0, green: 0, blue: 0, opacity: 1).resolve(in: environment)
        // The outline is the ink at 36%, drawn over the black button.
        let ink = dark.ink.resolve(in: environment)
        let mixed = Color.Resolved(
            red: ink.red * 0.36, green: ink.green * 0.36, blue: ink.blue * 0.36, opacity: 1)
        XCTAssertGreaterThanOrEqual(AuthScreenTheme.contrast(mixed, black), 3)
        let hairline = dark.hairline.resolve(in: environment)
        XCTAssertLessThan(AuthScreenTheme.contrast(hairline, black), 3, "the plain hairline would be too faint")
        XCTAssertGreaterThanOrEqual(
            AuthScreenTheme.contrast(dark.muted.resolve(in: environment), dark.sheet.resolve(in: environment)), 4.5)
    }

    // A logo at an address is fetched only over https.
    func testALogoIsLoadedOnlyOverHTTPS() throws {
        XCTAssertTrue(LogoView<EmptyView>.loads(try XCTUnwrap(URL(string: "https://cdn.example.com/logo.png"))))
        XCTAssertFalse(LogoView<EmptyView>.loads(try XCTUnwrap(URL(string: "http://cdn.example.com/logo.png"))))
        XCTAssertFalse(LogoView<EmptyView>.loads(try XCTUnwrap(URL(string: "file:///tmp/logo.png"))))
        XCTAssertFalse(LogoView<EmptyView>.loads(try XCTUnwrap(URL(string: "data:image/png;base64,AAAA"))))
    }

    // A tiny label grows with the text only so far.
    func testTinyLabelsStopGrowingWithTheText() {
        XCTAssertEqual(WindowStyle.labelLimit, 1.6)
        // A phone's row of circles is centred; one too wide stays in.
        XCTAssertEqual(FlowRow.lineX(line: 190, in: 329), 69.5)
        XCTAssertEqual(FlowRow.lineX(line: 400, in: 329), 0)
        // Few circles stand well apart; five still share one row.
        XCTAssertEqual(FlowRow.gap(items: 180, count: 3, in: 329, least: 5, most: 20), 20)
        XCTAssertEqual(FlowRow.gap(items: 300, count: 5, in: 329, least: 5, most: 20), 7.25)
        XCTAssertEqual(FlowRow.gap(items: 60, count: 1, in: 329, least: 5, most: 20), 5)
        // What is pressed on a phone is drawn at 44 or more, and five
        // ways in and six digits fit one row of a 393 point phone.
        let phone = WindowStyle.Controls.phone
        XCTAssertEqual(phone.circle, 56)
        XCTAssertTrue([phone.corner, phone.arrow, phone.digit].allSatisfy { $0 >= WindowStyle.minTap })
        let room: CGFloat = 393 - 2 * 12 - 2 * 20
        XCTAssertLessThanOrEqual(5 * phone.column + 4 * phone.columnGap - (phone.column - phone.circle) / 2, room)
        XCTAssertLessThanOrEqual(6 * phone.digit + 5 * phone.digitGap, room)
        XCTAssertFalse(WindowStyle.fade > 0.25, "the cross-fade is about 200 ms")
    }
    #endif

    // MARK: - Last used

    func testLastUsedIsRememberedAfterASignInAndNeverReorders() async {
        URLProtocolStub.reset { request in
            if request.url?.path == "/v1/sessions/magic_link/request" {
                return .init(statusCode: 202, data: Data())
            }
            return .init(statusCode: 200, data: self.sessionOK())
        }
        let vm = makeViewModel(methods: [.apple, .magicLink])
        vm.setOptionsForTesting(methods: [.apple, .magicLink], terms: nil)
        XCTAssertNil(vm.lastUsed, "a device with no record shows none")
        XCTAssertFalse(vm.isLastUsed(.apple))
        let before = vm.orderedWays

        vm.email = "alex@example.com"
        await vm.continueWithEmail()
        XCTAssertNil(LastUsedStore(config: config, defaults: defaults).method, "asking for a code is not a sign-in")
        await vm.submitCode("482915")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(LastUsedStore(config: config, defaults: defaults).method, .magicLink)

        // The next window on this device marks it, in the same order.
        let next = makeViewModel(methods: [.apple, .magicLink])
        next.setOptionsForTesting(methods: [.apple, .magicLink], terms: nil)
        XCTAssertEqual(next.lastUsed, .magicLink)
        XCTAssertTrue(next.isLastUsed(.magicLink))
        XCTAssertTrue(next.isLastUsed(.password), "the Email button answers for both of its ways")
        XCTAssertFalse(next.isLastUsed(.apple))
        XCTAssertEqual(next.orderedWays, before)
    }

    func testASignInThatFailsOrIsCancelledIsNotRemembered() async {
        URLProtocolStub.reset { _ in
            .init(statusCode: 401, data: problemJSON(code: "E_AUTH_APPLE_TOKEN_INVALID"),
                  headers: ["Content-Type": "application/problem+json"])
        }
        let vm = makeViewModel(methods: [.apple])
        vm.setOptionsForTesting(methods: [.apple], terms: nil)
        await vm.signInWithApple()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertNil(LastUsedStore(config: config, defaults: defaults).method)

        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.sessionOK()) }
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(LastUsedStore(config: config, defaults: defaults).method, .apple)
    }

    // A swipe on a sheet the app closes is the X. On the last steps,
    // which have none, it is their Done: after onComplete the app never
    // hears onCancel.
    func testASwipeOnTheLastStepsIsTheirDone() async {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.sessionOK()) }
        var said: [String] = []
        let vm = makeViewModel(
            methods: [.apple], onComplete: { _ in said.append("complete") }, onCancel: { said.append("cancel") })
        vm.hostClose = { said.append("close") }
        vm.setStateForTesting(.agentDone(.denied))
        vm.swipedAway()
        XCTAssertEqual(said, ["cancel"], "nobody is signed in")

        said = []
        vm.setStateForTesting(.entry)
        await vm.signInWithApple()
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        vm.swipedAway()
        XCTAssertEqual(said, ["complete", "close"])

        XCTAssertFalse(vm.holdsSheet)
        vm.setStateForTesting(.mfaEnrolDone(recoveryCodes: ["A"]))
        XCTAssertTrue(vm.holdsSheet)
    }

    // The way last used is the big button, and leaves the circles; the
    // others keep their order. The email stays a field.
    func testTheWayLastUsedLeavesTheRowOfCircles() {
        let ways: [AuthScreenMethod] = [.apple, .magicLink, .google, .passkey, .agent]
        let google = FirstView.split(ways, lastUsed: .google)
        XCTAssertEqual(google.first, .google)
        XCTAssertEqual(google.others, [.apple, .passkey, .agent])
        for last in [nil, .magicLink, .password, .agent, .github] as [AuthScreenMethod?] {
            let none = FirstView.split(ways, lastUsed: last)
            XCTAssertNil(none.first)
            XCTAssertEqual(none.others, [.apple, .google, .passkey, .agent])
        }
    }

    func testLastUsedIsPerProjectAndNeverTheAgent() {
        let store = LastUsedStore(config: config, defaults: defaults)
        store.remember(.google)
        XCTAssertEqual(store.method, .google)
        store.remember(.agent)
        XCTAssertEqual(store.method, .google, "connecting an agent is no sign-in")

        let elsewhere = AuthConfig.test(baseURL: URL(string: "https://other.test")!, keychainService: keychainService)
        XCTAssertNil(LastUsedStore(config: elsewhere, defaults: defaults).method)
        var project = AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
        project.publishableKey = "pk_test_other"
        XCTAssertNil(LastUsedStore(config: project, defaults: defaults).method, "another project on the same auth")

        // What is stored is a method's name and nothing about the person.
        let stored = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("com.gorillakit.auth.lastUsed.") }
        XCTAssertEqual(stored.values.compactMap { $0 as? String }, ["google"])

        // A name this version does not know reads as no record.
        defaults.set("carrier_pigeon", forKey: stored.keys.first!)
        XCTAssertNil(store.method)
    }

    // MARK: - The email and password steps

    func testThePasswordIsAStepAfterTheEmailNeverBesideIt() async {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: self.sessionOK()) }
        let vm = makeViewModel(methods: [.password, .magicLink])
        vm.setOptionsForTesting(methods: [.password, .magicLink], terms: nil)
        vm.mergesSignUp = true
        XCTAssertEqual(vm.stepID, "entry")

        // Return in the empty field does nothing: nothing to send yet.
        for nothing in ["", "   "] {
            vm.email = nothing
            await vm.submitEmail()
            XCTAssertNil(vm.entryProblem)
            XCTAssertEqual(vm.stepID, "entry")
        }

        // The address is typed on the first screen itself.
        vm.email = "not an address"
        await vm.submitEmail()
        XCTAssertEqual(vm.entryProblem, .invalidEmail)
        XCTAssertEqual(vm.stepID, "entry")

        vm.email = "alex@example.com"
        await vm.submitEmail()
        XCTAssertEqual(vm.stepID, "password")
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty, "nothing is sent before the password")

        // Back is the first screen, and the address stays.
        XCTAssertFalse(vm.goesBack)
        vm.goBack()
        XCTAssertEqual(vm.stepID, "entry")
        XCTAssertTrue(vm.goesBack, "the card turns the other way")
        XCTAssertEqual(vm.email, "alex@example.com")

        await vm.submitEmail()
        await vm.submitPassword("correct horse")
        guard case .signedIn = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(LastUsedStore(config: config, defaults: defaults).method, .password)
    }

    func testWithoutPasswordsTheEmailStepSendsTheCodeAndBackReturnsToIt() async {
        URLProtocolStub.reset { _ in .init(statusCode: 202, data: Data()) }
        let vm = makeViewModel(methods: [.apple, .magicLink])
        vm.setOptionsForTesting(methods: [.apple, .magicLink], terms: nil)
        vm.mergesSignUp = true
        vm.email = "alex@example.com"
        await vm.submitEmail()
        guard case .emailCode = vm.state else { return XCTFail("state is \(vm.state)") }
        XCTAssertEqual(vm.stepID, "code")
        // One screen signs in and signs up, and asks before it makes an
        // account: the code is a sign-in's.
        let sent = URLProtocolStub.recordedRequests().first?.httpBody
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        XCTAssertEqual(sent?["kind"] as? String, "signin")

        vm.goBack()
        XCTAssertEqual(vm.state, .entry)
        XCTAssertEqual(vm.stepID, "entry", "back from the code is the first screen")
        XCTAssertEqual(vm.email, "alex@example.com", "with the address, to correct it")
        XCTAssertTrue(vm.goesBack)

        // The classic layout has the address on its first view.
        let classic = makeViewModel(methods: [.apple, .magicLink])
        classic.setOptionsForTesting(methods: [.apple, .magicLink], terms: nil)
        classic.email = "alex@example.com"
        await classic.submitEmail()
        guard case .emailCode = classic.state else { return XCTFail("state is \(classic.state)") }
        classic.goBack()
        XCTAssertEqual(classic.stepID, "entry")
    }

    // MARK: - Helpers

    private var config: AuthConfig {
        AuthConfig.test(baseURL: baseURL, keychainService: keychainService)
    }

    private func options(_ json: String) {
        URLProtocolStub.reset { _ in .init(statusCode: 200, data: Data(json.utf8)) }
    }

    private func makeViewModel(
        methods: Set<FactorKind>? = nil,
        order: [AuthScreenMethod]? = nil,
        google: Bool = false,
        onComplete: @escaping (Session) -> Void = { _ in },
        onCancel: (() -> Void)? = nil
    ) -> AuthScreenViewModel {
        let client = AuthClient(
            config: config, urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
        return AuthScreenViewModel(
            auth: client, mode: .signIn, methods: methods, methodOrder: order,
            google: google ? { _ in GoogleCredential(idToken: "t") } : nil,
            uptime: { Date().timeIntervalSinceReferenceDate },
            defaults: defaults,
            onComplete: onComplete, onCancel: onCancel)
    }

    private nonisolated func sessionOK() -> Data {
        Data(#"{"access_token":"a","refresh_token":"r","expires_in":900,"principal_id":"\#(principalID.uuidString)","factor_id":"\#(principalID.uuidString)"}"#.utf8)
    }
}
