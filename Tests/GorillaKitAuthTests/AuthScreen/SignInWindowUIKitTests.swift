import XCTest
#if canImport(UIKit) && canImport(SwiftUI)
import SwiftUI
import UIKit
import SafariServices
@testable import GorillaKitAuth

// The iPhone's presenter and the UIKit host, on real view controllers.
// These need UIKit, so `swift test` on a Mac skips them; run them on
// an iOS simulator with `make swift-auth-test-ios` (see the README).
@MainActor
final class SignInWindowUIKitTests: XCTestCase {
    private var window: UIWindow!
    private var root: UIViewController!

    override func setUp() async throws {
        root = UIViewController()
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        window.rootViewController = root
        window.makeKeyAndVisible()
        spin(0.1)
    }

    override func tearDown() async throws {
        root.dismiss(animated: false)
        spin(0.1)
        window.isHidden = true
        window = nil
        root = nil
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    private func makeClient() -> AuthClient {
        AuthClient(config: AuthConfig(
            baseURL: URL(string: "https://auth.invalid")!, keychainService: "gk.tests.uikit"))
    }

    // MARK: - Where to present from

    func testThePresenterIsTheRootWithNothingOverIt() {
        XCTAssertTrue(DialogPresenting.top(from: root) === root)
    }

    func testThePresenterIsTheTopmostPresentedController() {
        let sheet = UIViewController()
        root.present(sheet, animated: false)
        // Until the sheet has settled there is nothing to present
        // from; then it is the sheet.
        spin(0.8)
        XCTAssertTrue(DialogPresenting.top(from: root) === sheet, "\(String(describing: DialogPresenting.top(from: root)))")
        let over = UIViewController()
        sheet.present(over, animated: false)
        spin(0.8)
        XCTAssertTrue(DialogPresenting.top(from: root) === over, "\(String(describing: DialogPresenting.top(from: root)))")
    }

    // A `present` asked for while the app's own sheet is closing is
    // dropped by UIKit: there is nothing to present from until it is
    // gone, and the loop tries again.
    func testThereIsNoPresenterWhileASheetIsOnItsWayOut() {
        let sheet = UIViewController()
        root.present(sheet, animated: false)
        spin(0.2)
        sheet.dismiss(animated: true)
        XCTAssertNil(DialogPresenting.top(from: root), "the sheet is being dismissed")
        spin(1.0)
        XCTAssertTrue(DialogPresenting.top(from: root) === root)
    }

    func testAnAnchorInNoWindowHasNoPresenter() {
        let loose = UIViewController()
        XCTAssertNil(DialogPresenter<Text>.presenter(for: loose))
        // An anchor inside the window finds the top of that window.
        let anchor = UIViewController()
        root.addChild(anchor)
        root.view.addSubview(anchor.view)
        anchor.didMove(toParent: root)
        XCTAssertTrue(DialogPresenter<Text>.presenter(for: anchor) === root)
    }

    // MARK: - Dismissing

    // The window is dismissed through the controller that presented
    // it: with a provider's sheet over it (Google's, a passkey's) the
    // window goes, not only the sheet.
    func testDismissClosesTheWindowNotOnlyWhatIsOverIt() {
        let host = DialogHost(rootView: Text("window"))
        host.modalPresentationStyle = .overFullScreen
        root.present(host, animated: false)
        spin(0.2)
        let provider = UIViewController()
        host.present(provider, animated: false)
        spin(0.2)
        XCTAssertTrue(root.presentedViewController === host)

        DialogPresenter<Text>.dismiss(host)
        spin(1.0)
        XCTAssertNil(root.presentedViewController, "the window is still up")
        XCTAssertNil(host.presentingViewController)
    }

    // A window dismissed from outside says so, once, so isPresented
    // can follow; covered by a sheet over it, it says nothing.
    func testAWindowDismissedFromOutsideSaysSo() {
        let host = DialogHost(rootView: Text("window"))
        host.modalPresentationStyle = .overFullScreen
        var gone = 0
        host.onGone = { gone += 1 }
        root.present(host, animated: false)
        spin(0.2)

        let cover = UIViewController()
        cover.modalPresentationStyle = .fullScreen
        host.present(cover, animated: false)
        spin(0.3)
        XCTAssertEqual(gone, 0, "covered is not gone")
        cover.dismiss(animated: false)
        spin(0.3)
        XCTAssertEqual(gone, 0)

        // The app dismisses what is under the window.
        root.dismiss(animated: false)
        spin(0.5)
        XCTAssertEqual(gone, 1)
    }

    // The presenter in a SwiftUI tree: it shows the window, and when
    // the window is dismissed from outside isPresented goes back to
    // false.
    func testThePresentersBindingFollowsADismissalFromOutside() {
        final class Flag: ObservableObject { @Published var shown = true }
        struct Screen: View {
            @ObservedObject var flag: Flag
            var body: some View {
                Color.clear.background {
                    DialogPresenter(isPresented: $flag.shown) { Text("window") }
                }
            }
        }
        let flag = Flag()
        let hosting = UIHostingController(rootView: Screen(flag: flag))
        window.rootViewController = hosting
        spin(1.0)
        XCTAssertTrue(hosting.presentedViewController is DialogHost<Text>, "the window did not come up")

        hosting.dismiss(animated: false)
        spin(0.6)
        XCTAssertFalse(flag.shown, "isPresented still says the window is up")
        XCTAssertNil(hosting.presentedViewController)

        // And the button works again.
        flag.shown = true
        spin(1.0)
        XCTAssertTrue(hosting.presentedViewController is DialogHost<Text>)
        flag.shown = false
        spin(0.8)
        XCTAssertNil(hosting.presentedViewController)
    }

    // MARK: - The UIKit host

    func testTheHostReadsHowItIsShown() {
        typealias Host = AuthScreenUIHostController
        XCTAssertEqual(Host.setting(presented: true, hasParent: false, style: .overFullScreen, phone: false), .overApp)
        XCTAssertEqual(Host.setting(presented: true, hasParent: false, style: .pageSheet, phone: false), .sheet)
        XCTAssertEqual(Host.setting(presented: true, hasParent: false, style: .pageSheet, phone: true), .bottomSheet)
        XCTAssertEqual(Host.setting(presented: true, hasParent: true, style: .pageSheet, phone: true), .embedded)
        XCTAssertEqual(Host.setting(presented: true, hasParent: true, style: .overFullScreen, phone: false), .embedded)
        XCTAssertEqual(Host.setting(presented: false, hasParent: true, style: .overFullScreen, phone: false), .embedded)
        XCTAssertEqual(Host.setting(presented: false, hasParent: false, style: .overFullScreen, phone: false), .embedded)
    }

    // Presented as it is made on an iPhone, the host is in the bottom
    // sheet and can always be closed: with no onCancel it dismisses
    // itself.
    func testPresentedTheHostIsInTheBottomSheetAndClosesItself() throws {
        try XCTSkipUnless(BottomSheet.fits, "an iPad shows the card over the app")
        let host = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in })
        XCTAssertEqual(host.modalPresentationStyle, .pageSheet)
        root.present(host, animated: false)
        spin(0.3)
        XCTAssertEqual(host.settled, .bottomSheet)
        XCTAssertTrue(host.viewModel.closes, "its steps need their X")

        host.viewModel.cancel()
        spin(1.0)
        XCTAssertNil(root.presentedViewController)
    }

    // An app may still have it over the app, as on an iPad.
    func testTheHostCanStillStandOverTheApp() {
        let host = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in })
        host.modalPresentationStyle = .overFullScreen
        root.present(host, animated: false)
        spin(0.3)
        XCTAssertEqual(host.settled, .overApp)
        XCTAssertEqual(host.view.backgroundColor, .clear)
        XCTAssertFalse(host.presentationController is UISheetPresentationController, "it is in a sheet all the same")
        XCTAssertEqual(host.view.bounds.height, window.bounds.height)
        XCTAssertFalse(host.isModalInPresentation)
    }

    // The app dismisses what it presented, so the sheet does not close
    // by itself: a second dismissal would take the app's own screen.
    func testASwipeOnTheHostIsItsX() throws {
        try XCTSkipUnless(BottomSheet.fits)
        var cancelled = 0
        let host = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in }, onCancel: { cancelled += 1 })
        root.present(host, animated: false)
        spin(0.3)
        XCTAssertTrue(host.isModalInPresentation)
        let sheet = try XCTUnwrap(host.sheetPresentationController)
        sheet.delegate?.presentationControllerDidAttemptToDismiss?(sheet)
        XCTAssertEqual(cancelled, 1)
        XCTAssertTrue(root.presentedViewController === host, "the app closes it")
    }

    // MARK: - The bottom sheet

    func testTheSheetIsAsTallAsItsStep() throws {
        let link = WindowLink()
        let host = UIViewController()
        let bottom = BottomSheet(link: link)
        bottom.hold(host)
        root.present(host, animated: false)
        spin(0.5)
        var tall: [CGFloat] = []
        for height in [300.0, 420.0, 5000.0] as [CGFloat] {
            link.sheetWants?(SheetWants(height: height, held: false))
            spin(0.8)
            tall.append(host.view.bounds.height - host.view.safeAreaInsets.bottom)
        }
        XCTAssertEqual(tall[0], 300, accuracy: 2)
        XCTAssertEqual(tall[1], 420, accuracy: 2)
        XCTAssertLessThan(tall[2], window.bounds.height, "no taller than the screen")
        XCTAssertFalse(host.isModalInPresentation)
        link.sheetWants?(SheetWants(height: 300, held: true))
        XCTAssertTrue(host.isModalInPresentation, "the recovery codes are not swiped away")
    }

    // A swipe closes the window as its X does, once; dismissed by the
    // app, the window is gone and nobody pressed its X.
    func testASwipeOnTheSheetIsAnX() {
        final class Flag: ObservableObject { @Published var shown = true }
        struct Screen: View {
            @ObservedObject var flag: Flag
            let link: WindowLink
            var body: some View {
                Color.clear.background {
                    DialogPresenter(isPresented: $flag.shown, link: link, sheet: true) { Text("window") }
                }
            }
        }
        for swipes in [true, false] {
            let flag = Flag(), link = WindowLink()
            var said: [String] = []
            link.cancel = { said.append("cancel") }
            link.gone = { said.append("gone") }
            let under = UIHostingController(rootView: Screen(flag: flag, link: link))
            window.rootViewController = under
            waits { under.presentedViewController != nil }
            spin(0.8)
            if swipes, let sheet = under.presentedViewController?.sheetPresentationController {
                sheet.delegate?.presentationControllerWillDismiss?(sheet)
            }
            under.dismiss(animated: false)
            waits { !flag.shown }
            XCTAssertFalse(flag.shown)
            XCTAssertEqual(said, swipes ? ["cancel", "gone"] : ["gone"])
        }
    }

    // With onCancel the X is the app's.
    func testPresentedWithOnCancelTheXIsTheApps() {
        var cancelled = 0
        let host = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in }, onCancel: { cancelled += 1 })
        root.present(host, animated: false)
        spin(0.3)
        host.viewModel.cancel()
        XCTAssertEqual(cancelled, 1)
        XCTAssertTrue(root.presentedViewController === host, "the app closes it, not the host")
    }

    // In a full-screen cover it stands on a ground of its own, without
    // the dim.
    func testInACoverTheHostHasAGroundOfItsOwn() {
        let host = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in })
        host.modalPresentationStyle = .fullScreen
        root.present(host, animated: false)
        spin(0.3)
        XCTAssertEqual(host.settled, .sheet)
        XCTAssertEqual(host.view.backgroundColor, .systemGroupedBackground)
        XCTAssertTrue(host.viewModel.closes)
        XCTAssertFalse(host.presentationController is UISheetPresentationController)
    }

    // In a navigation controller the app presents, a swipe closes the
    // app's sheet as it always did.
    func testInAPresentedNavigationControllerASwipeStillCloses() {
        let host = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in })
        let navigation = UINavigationController(rootViewController: host)
        root.present(navigation, animated: false)
        spin(0.3)
        XCTAssertEqual(host.settled, .embedded)
        XCTAssertFalse(navigation.isModalInPresentation)
    }

    // Kept by the app and presented again, it is the same sheet; shown
    // another way next, nothing of the sheet is left on it.
    func testTheHostIsTheSameSheetEachTime() throws {
        try XCTSkipUnless(BottomSheet.fits)
        let host = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in })
        for time in 1...2 {
            root.present(host, animated: false)
            spin(0.5)
            let sheet = try XCTUnwrap(host.sheetPresentationController)
            XCTAssertEqual(sheet.detents.map(\.identifier.rawValue), ["gk.step"], "time \(time)")
            XCTAssertTrue(sheet.prefersGrabberVisible)
            XCTAssertNotNil(sheet.delegate)
            XCTAssertLessThan(host.view.bounds.height, window.bounds.height * 0.8)
            // The device's light or dark stays the device's.
            XCTAssertEqual(host.overrideUserInterfaceStyle, .unspecified)
            root.dismiss(animated: false)
            spin(0.5)
        }
        host.modalPresentationStyle = .overFullScreen
        root.present(host, animated: false)
        spin(0.3)
        XCTAssertEqual(host.settled, .overApp)
        XCTAssertFalse(host.isModalInPresentation)
    }

    func testAThemeThatForcesDarkDarkensTheHostsSheet() throws {
        try XCTSkipUnless(BottomSheet.fits)
        let host = AuthScreenUIHostController(
            auth: makeClient(), theme: AuthScreenTheme(appearance: .dark), onComplete: { _ in })
        root.present(host, animated: false)
        spin(0.5)
        XCTAssertEqual(host.overrideUserInterfaceStyle, .dark)
    }

    // Pushed, it fills its place and has an X only with onCancel.
    func testPushedTheHostHasNoXWithoutOnCancel() {
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        spin(0.1)
        let host = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in })
        navigation.pushViewController(host, animated: false)
        spin(0.3)
        XCTAssertEqual(host.settled, .embedded)
        XCTAssertEqual(host.view.backgroundColor, .systemGroupedBackground)
        XCTAssertFalse(host.viewModel.closes)

        let closable = AuthScreenUIHostController(auth: makeClient(), onComplete: { _ in }, onCancel: {})
        navigation.pushViewController(closable, animated: false)
        spin(0.3)
        XCTAssertTrue(closable.viewModel.closes)
    }

    // MARK: - A provider's page over the window

    // waits until it is so, ten seconds at most.
    private func waits(until so: () -> Bool) {
        let end = Date().addingTimeInterval(10)
        while !so(), Date() < end { spin(0.05) }
    }

    // Page stands in for the web sheet, presented over what is on top
    // and, like the system's, silent when it is taken away from under.
    private final class Page: WebSignInDriver, @unchecked Sendable {
        var up = 0
        var ended = 0
        // asking: the system still asks whether to open the page, and
        // nothing of it is in the app.
        var asking = false

        func authorize(url: URL, callbackScheme: String, place: WindowPlace) async throws -> URL {
            await MainActor.run {
                up += 1
                guard !asking else { return }
                let top = place.window?.rootViewController.map { root in
                    sequence(first: root) { $0.presentedViewController }.reversed().first ?? root
                }
                top?.present(UIViewController(), animated: false)
            }
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                await MainActor.run { ended += 1 }
                throw error
            }
            throw CancellationError()
        }
    }

    // Auth stands in for the server: it starts every sign-in.
    private final class Auth: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let answer = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(
                self, didLoad: Data(#"{"authorize_url":"https://provider.test/a","expires_in":600}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private struct NoApple: AppleSignInDriver {
        func signIn(hashedNonce: String) async throws -> AppleIdentityResult { throw CancellationError() }
    }

    private func makeClient(page: Page) -> AuthClient {
        let session = URLSessionConfiguration.ephemeral
        session.protocolClasses = [Auth.self]
        return AuthClient(
            config: AuthConfig(
                baseURL: URL(string: "https://auth.invalid")!, keychainService: "gk.tests.uikit",
                signInReturnURL: URL(string: "gktests://sign-in")),
            urlSession: URLSession(configuration: session), appleDriver: NoApple(), webDriver: page,
            keychain: KeychainStorage(service: "gk.tests.uikit", accessGroup: nil), clock: { Date() })
    }

    // opensPage presses a provider's button and waits for its page.
    private func opensPage(_ vm: AuthScreenViewModel, _ page: Page, _ what: String) {
        Task { await vm.signInWithProvider(.github) }
        waits { page.up > 0 }
        spin(0.4)
        XCTAssertEqual(page.up, 1, what)
        XCTAssertEqual(vm.activity, .provider(.github), what)
    }

    private func endsPage(_ vm: AuthScreenViewModel, _ page: Page, _ what: String) {
        waits { page.ended > 0 && vm.activity == nil }
        XCTAssertEqual(page.ended, 1, what)
        XCTAssertNil(vm.activity, "every button stays disabled: \(what)")
        XCTAssertNil(vm.error, what)
    }

    func testAWindowTakenAwayFromUnderAPageEndsThePage() {
        final class Flags: ObservableObject {
            @Published var shown = true
            @Published var there = true
        }
        struct Screen: View {
            @ObservedObject var flags: Flags
            let vm: AuthScreenViewModel
            let link: WindowLink
            var body: some View {
                if flags.there {
                    Color.clear.background {
                        DialogPresenter(isPresented: $flags.shown, link: link) {
                            AuthScreen(viewModel: vm).linked(link)
                        }
                    }
                }
            }
        }
        let ways: [(String, (Flags, UIViewController) -> Void)] = [
            ("isPresented", { flags, _ in flags.shown = false }),
            ("the presenting view goes", { flags, _ in flags.there = false }),
            ("dismissed from outside", { _, under in under.dismiss(animated: false) }),
        ]
        for (what, takeAway) in ways {
            let page = Page(), flags = Flags()
            var completed = false
            let vm = AuthScreenViewModel(auth: makeClient(page: page), onComplete: { _ in completed = true })
            let under = UIHostingController(rootView: Screen(flags: flags, vm: vm, link: WindowLink()))
            window.rootViewController = under
            waits { under.presentedViewController != nil && vm.place.window != nil }
            XCTAssertNotNil(under.presentedViewController, what)
            XCTAssertTrue(vm.place.window === window, "the page belongs in the window of the button")
            opensPage(vm, page, what)
            takeAway(flags, under)
            endsPage(vm, page, what)
            waits { under.presentedViewController == nil }
            XCTAssertNil(under.presentedViewController, what)
            XCTAssertFalse(completed, what)
        }
    }

    func testTheHostTakenAwayFromUnderAPageEndsThePage() {
        // Presented, and dismissed by what is under it.
        var page = Page()
        var host = AuthScreenUIHostController(auth: makeClient(page: page), onComplete: { _ in })
        root.present(host, animated: false)
        spin(0.5)
        opensPage(host.viewModel, page, "presented")
        root.dismiss(animated: false)
        endsPage(host.viewModel, page, "presented")

        // In a navigation controller that is presented, then dismissed.
        page = Page()
        host = AuthScreenUIHostController(auth: makeClient(page: page), onComplete: { _ in })
        root.present(UINavigationController(rootViewController: host), animated: false)
        spin(0.5)
        opensPage(host.viewModel, page, "in a navigation controller")
        root.dismiss(animated: false)
        endsPage(host.viewModel, page, "in a navigation controller")

        // Pushed, then popped.
        page = Page()
        host = AuthScreenUIHostController(auth: makeClient(page: page), onComplete: { _ in })
        let navigation = UINavigationController(rootViewController: UIViewController())
        window.rootViewController = navigation
        navigation.pushViewController(host, animated: false)
        spin(0.5)
        opensPage(host.viewModel, page, "pushed")
        navigation.popViewController(animated: false)
        endsPage(host.viewModel, page, "pushed")
    }

    // As the root of its window the host has no parent and no presenter:
    // covered by a full-screen controller it is still there.
    func testTheHostAsTheWindowsRootIsNotGoneWhenCovered() {
        let page = Page()
        page.asking = true
        let host = AuthScreenUIHostController(auth: makeClient(page: page), onComplete: { _ in })
        window.rootViewController = host
        waits { host.view.window != nil && host.viewModel.place.window != nil }
        spin(0.3)
        Task { await host.viewModel.signInWithProvider(.github) }
        waits { page.up > 0 }
        spin(0.4)
        let over = UIViewController()
        over.modalPresentationStyle = .fullScreen
        host.present(over, animated: false)
        waits { host.view.window == nil }
        XCTAssertNil(host.view.window, "it is not covered: the test shows nothing")
        spin(0.5)
        XCTAssertFalse(host.viewModel.place.left)
        XCTAssertFalse(host.viewModel.place.isGone)
        XCTAssertEqual(host.viewModel.activity, .provider(.github), "the sign-in goes on")
        XCTAssertEqual(page.ended, 0)
        host.dismiss(animated: false)
        waits { host.view.window != nil }
        XCTAssertFalse(host.viewModel.place.left)

        // No longer the root, it is gone.
        window.rootViewController = root
        endsPage(host.viewModel, page, "replaced as the root")
        XCTAssertTrue(host.viewModel.place.left)
    }

    // Web stands in for the system's sheet, which the watch tells from
    // everything the app presents itself.
    private final class Web: UIViewController {}

    private func watch(_ place: WindowPlace) -> SheetWatch {
        SheetWatch(place: place, isWebSheet: { $0 is Web })
    }

    private func standing() -> WindowPlace {
        let place = WindowPlace()
        place.stand(on: window)
        return place
    }

    // The sheet under which the sign-in was started closes itself, or
    // the app shows and hides something of its own while the system
    // asks: the web sheet can still come up.
    func testWhatTheAppPresentsAndHidesIsNotTheWebSheetGoing() {
        let picker = UIViewController()
        root.present(picker, animated: false)
        spin(0.3)
        let watch = self.watch(standing())
        XCTAssertFalse(watch.isGone)
        picker.dismiss(animated: true)
        XCTAssertFalse(watch.isGone, "the picker is on its way out")
        waits { root.presentedViewController == nil }
        XCTAssertFalse(watch.isGone, "the picker has gone")

        let alert = UIAlertController(title: "Note", message: nil, preferredStyle: .alert)
        root.present(alert, animated: false)
        spin(0.3)
        XCTAssertFalse(watch.isGone)
        alert.dismiss(animated: false)
        waits { root.presentedViewController == nil }
        XCTAssertFalse(watch.isGone, "an alert of the app's own")

        let web = Web()
        root.present(web, animated: false)
        spin(0.3)
        XCTAssertFalse(watch.isGone)
        let cover = UIViewController()
        cover.modalPresentationStyle = .fullScreen
        web.present(cover, animated: false)
        spin(0.3)
        XCTAssertFalse(watch.isGone, "covered is not gone")
        cover.dismiss(animated: false)
        waits { web.presentedViewController == nil }
        XCTAssertFalse(watch.isGone)
        web.dismiss(animated: false)
        waits { watch.isGone }
        XCTAssertTrue(watch.isGone, "the web sheet went")
    }

    func testTheWatchSeesTheWebSheetGoWithWhatIsUnderIt() {
        let under = UIViewController()
        root.present(under, animated: false)
        spin(0.3)
        let place = standing(), watch = self.watch(place)
        XCTAssertFalse(watch.isGone, "no sheet yet: the system is still asking")
        under.present(Web(), animated: false)
        spin(0.3)
        XCTAssertFalse(watch.isGone)
        root.dismiss(animated: false)
        waits { watch.isGone }
        XCTAssertTrue(watch.isGone)

        let other = self.watch(standing())
        XCTAssertFalse(other.isGone)
        window.isHidden = true
        XCTAssertTrue(other.isGone, "the window went")
    }

    func testOnlyTheSystemsOwnControllersAreTheWebSheet() throws {
        for mine in [UIViewController(), UIAlertController(), UIHostingController(rootView: Text("")), Web(),
                     SFSafariViewController(url: URL(string: "https://example.com")!)] {
            XCTAssertFalse(SheetWatch.isTheSystems(type(of: mine)), "\(type(of: mine))")
        }
        // The class iOS uses. Where it has another name, see that the
        // watch still knows the sheet.
        let sheet: AnyClass = try XCTUnwrap(NSClassFromString("SFAuthenticationViewController"))
        XCTAssertTrue(SheetWatch.isTheSystems(sheet))
    }

    // The real step's own loop, with a stand-in for the session: it says
    // nothing when its sheet is taken away, and the step ends all the same.
    private final class Silent: WebSession {
        var ended = 0
        let sheet = Web()
        let over: UIViewController
        init(over: UIViewController) { self.over = over }
        func begin(from step: WebSignInStep) -> Bool {
            over.present(sheet, animated: false)
            return true
        }
        func end() { ended += 1 }
    }

    func testTheStepEndsByItselfWhenItsSheetIsTakenAway() {
        let session = Silent(over: root)
        let step = WebSignInStep(
            place: WindowPlace(window), look: .milliseconds(100), makeSession: { _, _, _ in session },
            makeWatch: { [self] in watch($0) })
        var result: Result<URL, Error>?
        Task {
            do {
                result = .success(try await step.run(url: URL(string: "https://provider.test")!, callbackScheme: "x"))
            } catch {
                result = .failure(error)
            }
        }
        waits { root.presentedViewController === session.sheet }
        spin(1.0)
        XCTAssertNil(result, "the sheet is up")
        root.dismiss(animated: false)
        waits { result != nil }
        guard case .failure(let error)? = result else { return XCTFail("\(String(describing: result))") }
        XCTAssertTrue(error is CancellationError, "\(error)")
        XCTAssertEqual(session.ended, 1)
    }

    // Two windows: the page's place is the one given, not the key one.
    func testThePlaceIsTheWindowGiven() throws {
        let other = UIWindow(windowScene: try XCTUnwrap(window.windowScene))
        other.rootViewController = UIViewController()
        other.isHidden = false
        XCTAssertTrue(window.isKeyWindow)
        XCTAssertTrue(WindowPlace(other).window === other)
        let place = WindowPlace(other)
        place.stand()
        XCTAssertFalse(place.isGone)
        XCTAssertNil(WindowPlace().window)
        XCTAssertFalse(WindowPlace().isGone)
        other.isHidden = true
        XCTAssertTrue(place.isGone)
    }
}
#endif
