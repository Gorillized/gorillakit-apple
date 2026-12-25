import XCTest
#if canImport(SwiftUI)
import SwiftUI
#endif
#if canImport(AppKit)
import AppKit
#endif
@testable import GorillaKitAuth

// The window on the server's contract, and what the second review
// found: a look or a `required` of the wrong type costs nothing,
// Escape in classic, the Mac panel with its app's window, the credit's
// contrast.
@MainActor
final class SignInWindowMergeTests: XCTestCase {
    private var keychainService: String!
    private let baseURL = URL(string: "https://auth.test")!

    override func setUp() async throws {
        keychainService = uniqueKeychainService()
    }

    override func tearDown() async throws {
        try? KeychainStorage(service: keychainService, accessGroup: nil).deleteAll()
        URLProtocolStub.clear()
    }

    private func makeClient() -> AuthClient {
        AuthClient(
            config: AuthConfig.test(baseURL: baseURL, keychainService: keychainService),
            urlSession: URLProtocolStub.makeSession(), appleDriver: FakeAppleDriver(),
            keychain: KeychainStorage(service: keychainService, accessGroup: nil), clock: { Date() })
    }

    // MARK: - Lenient reading

    // A `look` with a field of the wrong type never changes which ways
    // are offered: the ways are read without it, and the rest of the
    // look is kept.
    func testALookOfTheWrongTypeDoesNotCostTheWaysToSignIn() async throws {
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data("""
                {"methods":["passkey","magic_link"],"google_client_ids":[],
                 "look":{"hide_credit":"yes","app_name":"DiveLab","accent":7}}
                """.utf8))
        }
        let client = makeClient()
        let options = try await client.signInOptions()
        XCTAssertEqual(options.methods, ["passkey", "magic_link"])
        XCTAssertEqual(client.cachedSignInLook?.appName, "DiveLab")
        XCTAssertNil(client.cachedSignInLook?.hideCredit)

        let vm = AuthScreenViewModel(auth: client, onComplete: { _ in })
        await vm.loadOptions()
        XCTAssertEqual(vm.methods, [.passkey, .magicLink], "not every way, as when auth cannot be read")
        XCTAssertEqual(vm.orderedWays, [.passkey, .magicLink])

        // A look that is not an object at all.
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data(#"{"methods":["apple"],"google_client_ids":[],"look":"blue"}"#.utf8))
        }
        let other = makeClient()
        let otherOptions = try await other.signInOptions()
        XCTAssertEqual(otherOptions.methods, ["apple"])
        XCTAssertNil(other.cachedSignInLook)

        // A well-formed look is read by both.
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data(
                #"{"methods":["apple"],"google_client_ids":[],"look":{"hide_credit":true,"layout":"classic"}}"#.utf8))
        }
        let good = makeClient()
        let goodOptions = try await good.signInOptions()
        XCTAssertEqual(goodOptions.look?.hideCredit, true)
        XCTAssertEqual(good.cachedSignInLook?.hideCredit, true)
        XCTAssertEqual(good.cachedSignInLook?.layoutValue, .classic)
    }

    // Answers that are wrong for another reason still fail.
    func testOptionsUnreadableForAnotherReasonStillFail() async {
        URLProtocolStub.reset { _ in
            .init(statusCode: 200, data: Data(#"{"methods":"apple","look":{"hide_credit":"yes"}}"#.utf8))
        }
        do {
            _ = try await makeClient().signInOptions()
            XCTFail("read an answer without its methods")
        } catch {}
        XCTAssertNil(AuthClient.droppingLook(from: Data(#"{"methods":[]}"#.utf8)))
    }

    // Only a `required` that is not true or false is dropped.
    func testOnlyAnUnreadableRequiredIsDropped() throws {
        let good = Data(#"{"tools":[{"pattern":"a","required":true},{"pattern":"b","required":false},{"pattern":"c"}]}"#.utf8)
        XCTAssertNil(AuthClient.droppingUnreadableRequired(from: good), "nothing to drop")
        let odd = Data(#"{"name":"n","tools":[{"pattern":"a","required":"yes"},{"pattern":"b","required":true},{"pattern":"c","required":1}]}"#.utf8)
        let cleaned = try XCTUnwrap(AuthClient.droppingUnreadableRequired(from: odd))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: cleaned) as? [String: Any])
        let tools = try XCTUnwrap(object["tools"] as? [[String: Any]])
        XCTAssertNil(tools[0]["required"])
        XCTAssertEqual(tools[1]["required"] as? Bool, true)
        XCTAssertNil(tools[2]["required"], "1 is not true")
        XCTAssertEqual(object["name"] as? String, "n")
    }

    // The generated request leaves `tools` out unless given, so a
    // plain Allow is the answer older servers know.
    func testTheGeneratedApproveRequestLeavesToolsOutUnlessGiven() throws {
        func keys(_ request: DeviceApproveRequest) throws -> Set<String> {
            let data = try JSONEncoder().encode(request)
            return Set(try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
        }
        XCTAssertEqual(try keys(DeviceApproveRequest(allow: true, userCode: "BCDFGHJK")), ["allow", "user_code"])
        XCTAssertEqual(
            try keys(DeviceApproveRequest(allow: true, tools: ["a"], userCode: "BCDFGHJK")),
            ["allow", "user_code", "tools"])
    }

    // MARK: - Words and leaves

    #if canImport(SwiftUI)
    // Ticks locked from the first lookup say why.
    func testTicksLockedFromTheFirstLookupSayWhy() {
        let tools = [AgentTool(pattern: "a", label: "A"), AgentTool(pattern: "b", label: "B")]
        var locked = AgentApproval(
            name: "Claude", agentID: "a", agentVersion: "1", tools: tools, requestedAt: Date())
        locked.choosable = false
        XCTAssertFalse(locked.choosable)
        XCTAssertEqual(AgentApprovalView.message(for: locked, error: nil), AuthScreenStrings.agentToolsFixed)
        let free = AgentApproval(
            name: "Claude", agentID: "a", agentVersion: "1", tools: tools, requestedAt: Date())
        XCTAssertNil(AgentApprovalView.message(for: free, error: nil))
        // An error still comes first.
        XCTAssertEqual(
            AgentApprovalView.message(for: locked, error: .network(code: -1009)),
            AuthError.network(code: -1009).errorDescription)
    }

    // Classic's "Change" beside the line takes Escape, as the round
    // Back does in circles: Escape leaves the code and password steps
    // on a Mac in both layouts.
    func testClassicsChangeLinkTakesEscape() throws {
        let change = StepLeave(
            kind: .back, title: "Back", classic: .beside("Change"), identifier: "auth.back", action: {})
        let link = try XCTUnwrap(change.besideLink)
        XCTAssertTrue(link.cancels)
        XCTAssertEqual(link.title, "Change")
        XCTAssertNil(StepLeave(kind: .close, title: "Close", classic: nil, identifier: "x", action: {}).besideLink)
        XCTAssertNil(
            StepLeave(kind: .back, title: "Back", classic: .under("Use another way"), identifier: "x", action: {})
                .besideLink)
    }

    #if DEBUG
    func testTheCodeAndPasswordStepsLeaveByALinkThatTakesEscapeInClassic() throws {
        let theme = AuthScreenGallery.previewTheme(.classic)
        for name in ["code", "code-expired", "password"] {
            let item = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == name })
            let vm = AuthScreenGallery.model(item, theme: theme)
            XCTAssertEqual(vm.leave(in: .classic)?.besideLink?.cancels, true, name)
        }
    }

    // A step still drawn as the window moves on keeps the shape of
    // its leave, so its head does not jump as it fades; the leave does
    // nothing any more.
    func testAStepThatIsFadingOutKeepsTheShapeOfItsLeave() throws {
        let theme = AuthScreenGallery.previewTheme(.circles)
        let item = try XCTUnwrap(AuthScreenGallery.items.first { $0.name == "code" })
        let vm = AuthScreenGallery.model(item, theme: theme)
        let live = try XCTUnwrap(vm.leave(in: .circles, step: "code"))
        XCTAssertEqual(live.kind, .back)
        XCTAssertEqual(live.identifier, "auth.useAnotherWay")

        vm.setStateForTesting(.agentDone(.denied))
        XCTAssertNil(vm.leave(in: .circles), "the new step has none")
        let gone = try XCTUnwrap(vm.leave(in: .circles, step: "code"), "the head of the old step would jump")
        XCTAssertEqual(gone.kind, .back)
        XCTAssertEqual(gone.classic, .beside(AuthScreenStrings.change))
        gone.action()
        XCTAssertEqual(vm.state, .agentDone(.denied), "a leave of a step that is gone does nothing")
        XCTAssertEqual(vm.leave(in: .circles, step: "password")?.kind, .back)
        // The first screen keeps its X as the card turns to the code.
        XCTAssertEqual(vm.leave(in: .circles, step: "entry")?.kind, .close)
        XCTAssertEqual(vm.leave(in: .circles, step: "entry")?.identifier, "auth.gone")
        XCTAssertNil(vm.leave(in: .circles, step: "done"))
    }
    #endif

    // MARK: - The email field on the first screen of circles

    func testTheFirstScreenIsTitledSignInToTheApp() {
        XCTAssertEqual(FirstView.firstTitle(appName: "DiveLab"), "Sign in to DiveLab")
        XCTAssertEqual(FirstView.firstTitle(appName: ""), "Sign in")
        XCTAssertEqual(AuthScreenStrings.firstSub, "New here? You can create an account next")
    }

    // The keyboard does not jump up when the window opens on an
    // iPhone or iPad; on a Mac the field may take the keys.
    func testTheEmailFieldTakesFocusOnlyOnAMac() {
        #if os(macOS)
        XCTAssertTrue(FirstView.focusesEmail)
        #else
        XCTAssertFalse(FirstView.focusesEmail)
        #endif
    }

    // There is no email step between the first screen and the code or
    // the password: the address is sent from the first screen, and
    // Back returns to it with the address kept.
    func testTheAddressIsSentFromTheFirstScreen() async {
        URLProtocolStub.reset { _ in .init(statusCode: 202, data: Data()) }
        let vm = AuthScreenViewModel(auth: makeClient(), onComplete: { _ in }, onCancel: {})
        vm.setOptionsForTesting(methods: [.apple, .magicLink], terms: nil)
        vm.mergesSignUp = true
        XCTAssertEqual(vm.stepID, "entry")
        XCTAssertEqual(vm.leave(in: .circles)?.kind, .close)

        vm.email = "alex@example"
        await vm.submitEmail()
        XCTAssertEqual(vm.entryProblem, .invalidEmail)
        XCTAssertEqual(vm.stepID, "entry")
        XCTAssertTrue(URLProtocolStub.recordedRequests().isEmpty)

        vm.email = "alex@example.com"
        await vm.submitEmail()
        XCTAssertEqual(vm.stepID, "code")
        vm.goBack()
        XCTAssertEqual(vm.stepID, "entry")
        XCTAssertEqual(vm.entryStep, .first)
        XCTAssertEqual(vm.email, "alex@example.com")

        // With passwords: the password step, and back.
        let other = AuthScreenViewModel(auth: makeClient(), onComplete: { _ in })
        other.setOptionsForTesting(methods: [.password], terms: nil)
        other.mergesSignUp = true
        other.email = "alex@example.com"
        await other.submitEmail()
        XCTAssertEqual(other.stepID, "password")
        other.goBack()
        XCTAssertEqual(other.stepID, "entry")
        XCTAssertEqual(other.email, "alex@example.com")
    }

    // The field is there when the project signs in by email; the
    // circles are the other ways, in the order given, whatever place
    // email has in it.
    func testTheCirclesAreTheOtherWaysInOrder() {
        let vm = AuthScreenViewModel(auth: makeClient(), onComplete: { _ in })
        vm.setOptionsForTesting(methods: [.apple, .passkey, .magicLink], terms: nil)
        vm.mergesSignUp = true
        vm.setLookForTesting(nil, order: [.passkey, .magicLink, .apple])
        XCTAssertTrue(vm.showsEmail)
        XCTAssertEqual(vm.orderedWays.filter { !$0.isEmail }, [.passkey, .apple])

        vm.setOptionsForTesting(methods: [.apple, .passkey], terms: nil)
        XCTAssertFalse(vm.showsEmail, "no field without an email way")
        vm.setOptionsForTesting(methods: [.magicLink], terms: nil)
        XCTAssertTrue(vm.showsEmail)
        XCTAssertTrue(vm.orderedWays.filter { !$0.isEmail }.isEmpty, "no line with or, no circles")
    }

    // MARK: - The turn

    // Forward from right to left, as to the next page of a book: below
    // zero the right edge comes forward and goes over to the left.
    @MainActor
    func testTheCardTurnsLikeAPage() {
        XCTAssertEqual(AuthScreen.turnAway(back: false), -90)
        XCTAssertEqual(AuthScreen.turnAway(back: true), 90)
    }

    // MARK: - The credit

    // "Powered by" can be read on any app: 4.5 to 1 at least, over a
    // white app and a black one, under every dim the window draws.
    func testTheCreditCanBeReadOverAnyApp() {
        for dim in [GkitCredit.lightestDim, 0.34, 0.5, 0.6] {
            for app in [1.0, 0.9, 0.5, 0.0] {
                XCTAssertGreaterThanOrEqual(
                    GkitCredit.contrast(app: app, dim: dim), 4.5, "app \(app), dim \(dim)")
            }
        }
        // Without the plate it could not: the bare dim over white is
        // about 2 to 1.
        let ground = 1.0 * (1 - 0.34)
        let bare = 1.05 / (pow((ground + 0.055) / 1.055, 2.4) + 0.05)
        XCTAssertLessThan(bare, 3)
    }
    #endif

    // MARK: - The Mac panel and its app's window

    #if os(macOS) && canImport(SwiftUI)
    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func opened() throws -> (NSWindow, MacCardCoordinator, CardPanel) {
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let anchor = NSView(frame: .zero)
        parent.contentView?.addSubview(anchor)
        let coordinator = MacCardCoordinator()
        coordinator.show(AnyView(Text("card")), from: anchor)
        spin(0.2)
        return (parent, coordinator, try XCTUnwrap(coordinator.panel))
    }

    // A system sheet is shown from the app's window, not from the
    // card's see-through panel that holds the keys.
    func testSystemSheetsAnchorToTheAppsWindowNotTheCard() throws {
        let (parent, coordinator, panel) = try opened()
        XCTAssertTrue(SheetAnchor.window(key: panel, main: nil) === parent)
        XCTAssertTrue(SheetAnchor.window(key: parent, main: nil) === parent)
        XCTAssertTrue(SheetAnchor.window(key: nil, main: parent) === parent)
        XCTAssertNil(SheetAnchor.window(key: nil, main: nil))
        coordinator.close(animated: false)
        parent.close()
    }

    // The panel is light or dark as the app's window is, and changes
    // with it.
    func testThePanelFollowsTheAppsAppearance() throws {
        let (parent, coordinator, panel) = try opened()
        parent.appearance = NSAppearance(named: .darkAqua)
        spin(0.05)
        XCTAssertEqual(panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua)
        parent.appearance = NSAppearance(named: .aqua)
        spin(0.05)
        XCTAssertEqual(panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .aqua)
        coordinator.close(animated: false)
        parent.close()
    }

    // While the card is up VoiceOver does not read the app behind it;
    // afterwards it does again.
    func testTheAppBehindTheCardIsHiddenFromVoiceOverWhileItIsUp() throws {
        let (parent, coordinator, panel) = try opened()
        XCTAssertEqual(parent.contentView?.isAccessibilityHidden(), true)
        XCTAssertTrue(panel.isAccessibilityModal())
        coordinator.close(animated: false)
        XCTAssertEqual(parent.contentView?.isAccessibilityHidden(), false)
        parent.close()
    }

    // A sheet on the app's window would come up under or beside the
    // card: the card stands aside while it is up, and comes back.
    func testTheCardStandsAsideForASheetOnTheAppsWindow() throws {
        let (parent, coordinator, panel) = try opened()
        panel.alphaValue = 1
        NotificationCenter.default.post(name: NSWindow.willBeginSheetNotification, object: parent)
        spin(0.05)
        XCTAssertTrue(coordinator.sheetUp)
        XCTAssertEqual(panel.alphaValue, 0)
        XCTAssertTrue(panel.ignoresMouseEvents)
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: parent)
        spin(0.05)
        XCTAssertFalse(coordinator.sheetUp)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertFalse(panel.ignoresMouseEvents)
        coordinator.close(animated: false)
        parent.close()
    }

    // A sheet that was up before the card opened told of its start
    // before the card listened.
    func testTheCardWaitsForASheetThatWasThereFirst() throws {
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        let anchor = NSView(frame: .zero)
        parent.contentView?.addSubview(anchor)
        parent.orderFront(nil)
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
            backing: .buffered, defer: false)
        sheet.isReleasedWhenClosed = false
        parent.beginSheet(sheet)
        try XCTSkipIf(parent.attachedSheet == nil, "no sheet can be shown here")

        let coordinator = MacCardCoordinator()
        coordinator.show(AnyView(Text("card")), from: anchor)
        spin(0.4)
        let panel = try XCTUnwrap(coordinator.panel)
        XCTAssertTrue(coordinator.sheetUp)
        XCTAssertEqual(panel.alphaValue, 0)
        XCTAssertTrue(panel.ignoresMouseEvents)

        // A critical sheet over it ends: the first one is still there.
        let critical = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
            backing: .buffered, defer: false)
        critical.isReleasedWhenClosed = false
        parent.beginCriticalSheet(critical)
        spin(0.4)
        parent.endSheet(critical)
        spin(0.6)
        XCTAssertTrue(parent.attachedSheet === sheet)
        XCTAssertTrue(coordinator.sheetUp)
        XCTAssertEqual(panel.alphaValue, 0)

        parent.endSheet(sheet)
        spin(0.6)
        XCTAssertFalse(coordinator.sheetUp)
        XCTAssertEqual(panel.alphaValue, 1)
        XCTAssertFalse(panel.ignoresMouseEvents)
        coordinator.close(animated: false)
        parent.close()
    }

    // A line of circles starts with the circle at the row's edge, even
    // where the name under it is wider, up to the overhang given.
    func testALineOfCirclesStartsAtTheEdgeHoweverWideTheName() {
        final class Seen { var x: [String: CGFloat] = [:] }
        func place(name: CGFloat, overhang: CGFloat) -> CGFloat {
            let seen = Seen()
            let item = VStack(spacing: 7) {
                Color.red.frame(width: 48, height: 48)
                    .background(GeometryReader { g -> Color in
                        seen.x["circle"] = g.frame(in: .named("row")).minX
                        return Color.clear
                    })
                    .alignmentGuide(.lineStart) { $0[.leading] }
                Color.blue.frame(width: name, height: 12)
            }
            let host = NSHostingView(rootView: FlowRow(spacing: 7, lineSpacing: 12, overhang: overhang) { item }
                .frame(width: 300, height: 100, alignment: .topLeading)
                .coordinateSpace(name: "row"))
            host.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
            host.layoutSubtreeIfNeeded()
            spin(0.05)
            return seen.x["circle"] ?? -999
        }
        XCTAssertEqual(place(name: 54, overhang: 22), 0, accuracy: 0.5)
        XCTAssertEqual(place(name: 80, overhang: 22), 0, accuracy: 0.5)
        XCTAssertEqual(place(name: 108, overhang: 22), 8, accuracy: 0.5, "the name stays inside the card")
        XCTAssertEqual(place(name: 80, overhang: 0), 16, accuracy: 0.5)
    }

    // The app's window closed with the card up: the window is
    // cancelled, once, and the panel is gone.
    func testClosingTheAppsWindowCancelsTheWindow() throws {
        let (parent, coordinator, _) = try opened()
        var closed = 0, gaveUp = 0
        coordinator.onParentClosed = { closed += 1 }
        coordinator.onGaveUp = { gaveUp += 1 }
        parent.close()
        spin(0.1)
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(gaveUp, 0)
        XCTAssertNil(coordinator.panel)
        // Closing the panel ourselves is not the window closing.
        coordinator.close(animated: false)
        XCTAssertEqual(closed, 1)
    }

    // What the presenter does then: the view model's cancel, through
    // the link, so the app hears onCancel.
    func testTheLinkCancelsTheWindowAsItsXWould() {
        var cancelled = 0
        let vm = AuthScreenViewModel(auth: makeClient(), onComplete: { _ in }, onCancel: { cancelled += 1 })
        let link = WindowLink()
        link.cancel = { [weak vm] in vm?.cancel() }
        link.cancel?()
        XCTAssertEqual(cancelled, 1)
    }
    #endif
}
