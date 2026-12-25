import Foundation

// PresentLoop shows a window that cannot always be shown at once: the
// view that asks may not be in a window yet, or the app may be in the
// middle of closing a sheet of its own, and a presentation asked for
// then is dropped without a word. The loop tries, looks whether the
// window is up, and tries again a little later; after `limit` tries it
// gives up and says so, so the app's `isPresented` goes back to false
// and its button works again.
@MainActor
final class PresentLoop {
    // wait is the time between tries; limit, how many there are (two
    // seconds in all).
    var wait: TimeInterval = 0.1
    var limit = 20
    private var run = 0
    // tries counts the tries of the run under way, for tests.
    private(set) var tries = 0

    // start begins trying. `shown` says whether the window is up;
    // `show` tries to put it up and may do nothing; `failed` is called
    // once if it never came up. Starting again drops the run before.
    func start(shown: @escaping () -> Bool, show: @escaping () -> Void, failed: @escaping () -> Void) {
        run += 1
        tries = 0
        attempt(0, run: run, shown: shown, show: show, failed: failed)
    }

    // cancel stops trying; `failed` is not called.
    func cancel() {
        run += 1
    }

    private func attempt(
        _ index: Int, run: Int, shown: @escaping () -> Bool, show: @escaping () -> Void,
        failed: @escaping () -> Void
    ) {
        // The first try waits for the end of the update that asked.
        DispatchQueue.main.asyncAfter(deadline: .now() + (index == 0 ? 0 : wait)) { [weak self] in
            guard let self, self.run == run else { return }
            if shown() { return }
            guard index < self.limit else {
                failed()
                return
            }
            self.tries = index + 1
            show()
            // The next round looks whether it took.
            self.attempt(index + 1, run: run, shown: shown, show: show, failed: failed)
        }
    }
}

// WindowLink lets the window's presenter reach the window it shows:
// `cancel` closes it as its X would (the app hears onCancel, or
// onComplete for a session opened on the way to an agent's approval).
// The presenter uses it when the window goes away from outside: the
// app's window closed under the card.
//
// `gone` tells the window that it is no longer on screen, however that
// came about: a provider's page still up goes with it. Unlike cancel,
// the app hears nothing.
@MainActor
final class WindowLink {
    var cancel: (() -> Void)?
    var gone: (() -> Void)?
    // closedByItself: the app's window under the card is one that closes
    // when it loses the focus (a menu bar app's), and it has.
    var closedByItself: (() -> Void)?
    // leftByItself is the same, found out only as the presenter closes
    // the card: a sign-in under way waits for the next opening, and the
    // app hears nothing.
    var leftByItself: (() -> Void)?
    // sheetWants: what the window asks of the iPhone's bottom sheet, as
    // its step changes.
    var sheetWants: ((SheetWants) -> Void)?
}

// SheetWants is how tall the step in the bottom sheet is, without the
// screen's own bottom inset, whether a swipe down must not close it
// (`held`): what it shows cannot be come back to, whether the window is
// drawn dark, for the system's part of the sheet to match, and whether
// that is the theme's choice, not the device's (`forced`).
struct SheetWants: Equatable {
    var height: CGFloat
    var held: Bool
    var dark = false
    var forced = false
}

#if os(macOS) && canImport(AppKit)
import AppKit

// SheetAnchor is the window a system sheet (Apple's, a passkey's) is
// shown from. The key window is the sign-in card's own see-through
// panel while the card is up: the sheet belongs to the app's window
// under it.
enum SheetAnchor {
    @MainActor
    static func window(key: NSWindow?, main: NSWindow?) -> NSWindow? {
        if let key {
            if key is CardPanel, let parent = key.parent { return parent }
            return key
        }
        return main
    }

    @MainActor
    static var current: NSWindow? {
        window(key: NSApplication.shared.keyWindow, main: NSApplication.shared.mainWindow)
    }
}
#endif
