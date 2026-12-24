import Foundation
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(UIKit)
import UIKit
import SafariServices
#endif
#if canImport(AppKit)
import AppKit
#endif

// WebSignInDriver is the seam for the web step of a provider sign-in.
// Production shows the system's web sign-in sheet
// (ASWebAuthenticationSession); tests stand in for it.
//
// authorize shows url and returns the address the page ends on, the
// first with callbackScheme. It throws CancellationError when the
// person closes the sheet, or when the task is cancelled, which also
// takes the sheet away, or when what the sheet stands on goes away.
// place is where the person asked.
internal protocol WebSignInDriver: Sendable {
    func authorize(url: URL, callbackScheme: String, place: WindowPlace) async throws -> URL
}

// ProviderSignInWindow is the window a provider's page is shown from:
// a UIWindow or an NSWindow.
#if os(iOS) || os(macOS)
public typealias ProviderSignInWindow = ASPresentationAnchor
#else
public typealias ProviderSignInWindow = Never
#endif

// WindowPlace is where a person pressed a provider's button: a window,
// or a view, whose window is read as the sign-in starts. An empty one
// leaves the choice of the window to the driver.
//
// It also says when that place is gone, and only when it surely is: a
// sign-in cancelled under a person who is still at it is worse than
// one that ends a little late.
@MainActor
internal final class WindowPlace {
    // left: the sign-in window said it was taken off the screen (its
    // own view may take a moment longer, fading out).
    var left = false

    #if os(iOS)
    typealias PlaceView = UIView
    #elseif os(macOS)
    typealias PlaceView = NSView
    #endif

    #if os(iOS) || os(macOS)
    private weak var given: ProviderSignInWindow?
    private weak var view: PlaceView?
    // home is the window the sign-in stands on, once it has started.
    private(set) weak var home: ProviderSignInWindow?
    private var stands = false
    #if os(iOS)
    // owner is the outermost view controller around the view: the one
    // that is presented, or the window's root.
    private weak var owner: UIViewController?
    private var hasOwner = false
    #else
    private var closed = false
    private var wasSheet = false
    private let closing = NotificationObserver()
    #endif

    init(_ window: ProviderSignInWindow? = nil) {
        given = window
    }

    // shown notes the view, once it is in a window.
    func shown(_ view: PlaceView) {
        self.view = view
    }

    // window is the window to show a sheet from: on a Mac the app's
    // window under the sign-in card, not the card's own panel.
    var window: ProviderSignInWindow? {
        guard let window = view?.window ?? given else { return home }
        #if os(macOS)
        return SheetAnchor.window(key: window, main: nil)
        #else
        return window
        #endif
    }

    // stand notes, as a sign-in starts, what must stay for it to go on.
    func stand() {
        stands = false
        home = nil
        #if os(iOS)
        owner = nil
        hasOwner = false
        #endif
        guard let window else { return }
        stand(on: window)
        #if os(iOS)
        let around = view.flatMap(WindowPlace.outermostController(of:))
        if let around, WindowPlace.controllers(in: window).contains(where: { $0 === around }) {
            owner = around
            hasOwner = true
        }
        #endif
    }

    func stand(on window: ProviderSignInWindow) {
        home = window
        stands = true
        #if os(macOS)
        closed = false
        wasSheet = window.sheetParent != nil
        closing.token = nil
        guard WindowPlace.closingCounts(window) else { return }
        closing.token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closed = true }
        }
        #endif
    }

    // isGone: what the sign-in stands on is no longer there. Being
    // covered, hidden or put away is not being gone.
    var isGone: Bool {
        if left { return true }
        guard stands else { return false }
        guard let home else { return true }
        #if os(iOS)
        if home.isHidden || home.windowScene == nil { return true }
        guard hasOwner else { return false }
        guard let owner else { return true }
        return !WindowPlace.controllers(in: home).contains { $0 === owner }
        #else
        return closed || (wasSheet && home.sheetParent == nil && !home.isVisible)
        #endif
    }

    #if os(iOS)
    // controllers is the window's root and what is presented over it,
    // bottom to top.
    static func controllers(in window: UIWindow) -> [UIViewController] {
        guard let root = window.rootViewController else { return [] }
        return Array(sequence(first: root) { $0.presentedViewController })
    }

    private static func outermostController(of view: UIView) -> UIViewController? {
        let around = sequence(first: view as UIResponder) { $0.next }
            .lazy.compactMap { $0 as? UIViewController }.first
        return around.flatMap { sequence(first: $0) { $0.parent }.reversed().first }
    }
    #else
    // closingCounts: closing this window means the person is done with
    // it. A menu bar app's window and a popover close by themselves as
    // soon as the browser with the provider's page comes forward.
    static func closingCounts(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !window.styleMask.contains(.nonactivatingPanel)
    }
    #endif
    #else
    init(_ window: ProviderSignInWindow? = nil) {}
    func stand() {}
    #endif
}

// WebSignInError is a web step that could not be shown or finished.
internal struct WebSignInError: Error, CustomStringConvertible {
    let description: String
}

internal struct UnsupportedWebSignInDriver: WebSignInDriver {
    func authorize(url: URL, callbackScheme: String, place: WindowPlace) async throws -> URL {
        throw WebSignInError(description: "web sign-in is not available on this platform")
    }
}

#if canImport(AuthenticationServices) && (os(iOS) || os(macOS))

internal struct ProductionWebSignInDriver: WebSignInDriver {
    func authorize(url: URL, callbackScheme: String, place: WindowPlace) async throws -> URL {
        let step = await WebSignInStep(place: place)
        return try await withTaskCancellationHandler {
            try await step.run(url: url, callbackScheme: callbackScheme)
        } onCancel: {
            Task { @MainActor in step.cancel() }
        }
    }
}

// SheetWatch says when nothing can come of the web sheet any more. The
// system does not: a sheet taken away with the view controller, or the
// window, under it goes without a word to the one who asked for it.
//
// What an app presents and dismisses meanwhile is its own business. On
// iOS only the web sheet itself counts, once it was seen; before that
// (the system first asks whether to open the page) whatever goes, the
// sheet can still come up over what is left. A sheet that cannot be
// told apart is never missed, and the step goes on.
@MainActor
internal final class SheetWatch {
    private let place: WindowPlace
    #if os(iOS)
    private let isWebSheet: (UIViewController) -> Bool
    private var saw = false

    init(place: WindowPlace, isWebSheet: @escaping (UIViewController) -> Bool = { SheetWatch.isTheSystems(type(of: $0)) }) {
        self.place = place
        self.isWebSheet = isWebSheet
    }

    // isTheSystems: the class is the web sign-in sheet's, which comes
    // from the system's own web frameworks. So does Safari's controller,
    // which an app can show itself; the sheet's is a class under it.
    nonisolated static func isTheSystems(_ kind: AnyClass) -> Bool {
        guard kind != SFSafariViewController.self else { return false }
        let from = Bundle(for: kind).bundleIdentifier
        return from == Bundle(for: SFSafariViewController.self).bundleIdentifier
            || from == Bundle(for: ASWebAuthenticationSession.self).bundleIdentifier
    }
    #else
    init(place: WindowPlace) {
        self.place = place
    }
    #endif

    var isGone: Bool {
        if place.isGone { return true }
        #if os(iOS)
        guard let home = place.home else { return false }
        if WindowPlace.controllers(in: home).contains(where: isWebSheet) {
            saw = true
            return false
        }
        return saw
        #else
        return false
        #endif
    }
}

// WebSession is the part of ASWebAuthenticationSession a step uses, so
// that tests can stand in for it.
@MainActor
internal protocol WebSession: AnyObject {
    func begin(from step: WebSignInStep) -> Bool
    func end()
}

private final class SystemWebSession: WebSession {
    private let session: ASWebAuthenticationSession

    init(url: URL, callbackScheme: String, done: @escaping @Sendable (URL?, Error?) -> Void) {
        session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme, completionHandler: done)
        // The person's own browser session: someone signed in to the
        // provider there need not type a password again.
        session.prefersEphemeralWebBrowserSession = false
    }

    func begin(from step: WebSignInStep) -> Bool {
        session.presentationContextProvider = step
        return session.start()
    }

    func end() { session.cancel() }
}

// WebSignInStep is one showing of the sheet. It holds the session,
// which nothing else keeps alive, and answers once: the system may not
// call back for a session the app itself cancelled.
@MainActor
internal final class WebSignInStep: NSObject, ASWebAuthenticationPresentationContextProviding {
    typealias MakeSession = @MainActor (URL, String, @escaping @Sendable (URL?, Error?) -> Void) -> WebSession

    private var session: WebSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private let place: WindowPlace
    private var anchor: ASPresentationAnchor?
    private var watching: Task<Void, Never>?

    // look is the time between two looks at whether the sheet is gone.
    private let look: Duration
    private let makeSession: MakeSession
    private let makeWatch: @MainActor (WindowPlace) -> SheetWatch

    init(
        place: WindowPlace, look: Duration = .seconds(1),
        makeSession: @escaping MakeSession = { SystemWebSession(url: $0, callbackScheme: $1, done: $2) },
        makeWatch: @escaping @MainActor (WindowPlace) -> SheetWatch = { SheetWatch(place: $0) }
    ) {
        self.place = place
        self.look = look
        self.makeSession = makeSession
        self.makeWatch = makeWatch
    }

    func run(url: URL, callbackScheme: String) async throws -> URL {
        try Task.checkCancellation()
        // The window went while auth was asked for the page.
        if place.isGone { throw CancellationError() }
        let anchor = place.window ?? WebSignInStep.activeWindow
        self.anchor = anchor
        if place.home == nil, let anchor {
            place.stand(on: WebSignInStep.standing(anchor))
        }
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            // The system may call back on another thread.
            let done: @Sendable (URL?, Error?) -> Void = { url, error in
                let result = WebSignInStep.result(url: url, error: error)
                Task { @MainActor in self.finish(result) }
            }
            let session = makeSession(url, callbackScheme, done)
            self.session = session
            if !session.begin(from: self) {
                finish(.failure(WebSignInError(description: "the web sign-in sheet could not be shown")))
            } else {
                watch()
            }
        }
    }

    // watch ends the step as cancelled once what it stands on is gone.
    // It looks twice to be sure, so that a sheet closing with an answer
    // has given it.
    private func watch() {
        let watch = makeWatch(place), look = self.look
        watching = Task { [weak self] in
            var gone = 0
            while gone < 2 {
                try? await Task.sleep(for: look)
                guard !Task.isCancelled, self != nil else { return }
                gone = watch.isGone ? gone + 1 : 0
            }
            self?.cancel()
        }
    }

    func cancel() {
        session?.end()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<URL, Error>) {
        session = nil
        watching?.cancel()
        watching = nil
        continuation?.resume(with: result)
        continuation = nil
    }

    nonisolated static func result(url: URL?, error: Error?) -> Result<URL, Error> {
        if let url { return .success(url) }
        if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
            return .failure(CancellationError())
        }
        return .failure(WebSignInError(description: error?.localizedDescription ?? "no answer"))
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        anchor ?? ASPresentationAnchor()
    }

    // standing is the window to watch for one nobody named. A sheet may
    // be closing itself as it starts the sign-in, so on a Mac the
    // window under it is watched.
    private static func standing(_ anchor: ASPresentationAnchor) -> ASPresentationAnchor {
        #if os(macOS)
        return sequence(first: anchor) { $0.sheetParent }.reversed().first ?? anchor
        #else
        return anchor
        #endif
    }

    // activeWindow is the best guess where nobody said which window.
    private static var activeWindow: ASPresentationAnchor? {
        #if os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        // The scene the person is using, on an iPad with several.
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        #else
        // Not the sign-in card's own panel: the app's window under it.
        return SheetAnchor.current
        #endif
    }
}

#endif
