import Foundation
#if canImport(SwiftUI) && (os(iOS) || os(macOS))
import SwiftUI

// WindowReader, in a view's background, tells `place` which window the
// view is in. It draws nothing and takes no touches.
#if os(iOS)
struct WindowReader: UIViewRepresentable {
    let place: WindowPlace

    final class Reader: UIView {
        var place: WindowPlace?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { place?.shown(self) }
        }
    }

    func makeUIView(context: Context) -> Reader {
        let view = Reader(frame: .zero)
        view.place = place
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: Reader, context: Context) {}
}
#else
struct WindowReader: NSViewRepresentable {
    let place: WindowPlace
    // watcher hears when the view is taken out of its window for good,
    // or that window closes by itself: not when the view is only
    // covered, or its window put away.
    var watcher: AuthScreenViewModel?

    final class Reader: NSView {
        var place: WindowPlace?
        var watcher: AuthScreenViewModel?
        private weak var home: NSWindow?
        private var closesByItself = false
        // closed: the window closed by itself and the sign-in waits.
        private var closed = false
        private let closing = NotificationObserver()
        private let popoverClosing = NotificationObserver()
        private let returning = NotificationObserver()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            home = window
            closesByItself = !WindowPlace.closingCounts(window) && window.sheetParent == nil
            place?.shown(self)
            if watcher != nil, closesByItself { watch(window) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        // watch listens for the window closing. SwiftUI may hold on to
        // the views of a popover it has closed, so that removed() never
        // comes; and a popover's window does not say that it closes, the
        // popover does. The same window can come back with the same view.
        private func watch(_ window: NSWindow) {
            isBack()
            let center = NotificationCenter.default
            closing.token = center.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowCloses() }
            }
            popoverClosing.token = center.addObserver(
                forName: NSPopover.willCloseNotification, object: nil, queue: .main
            ) { [weak self] note in
                let popover = note.object as? NSPopover
                MainActor.assumeIsolated {
                    guard let self, let home = self.home,
                          popover?.contentViewController?.view.window === home else { return }
                    self.windowCloses()
                }
            }
            returning.token = center.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.isBack() }
            }
        }

        private func isBack() {
            guard closed else { return }
            closed = false
            watcher?.windowShown()
        }

        private func windowCloses() {
            if watcher?.stayForNextOpening() == true { closed = true }
        }

        // removed: SwiftUI has dropped the view. In a menu bar app that
        // can be its window closing by itself: the sign-in then waits for
        // the next opening. If the window turns out to be there still, the
        // app took the screen out of it.
        func removed() {
            guard let watcher else { return }
            self.watcher = nil
            if closed { return }
            guard closesByItself else { return watcher.windowGone() }
            guard watcher.stayForNextOpening() else { return }
            let home = self.home
            Task { @MainActor [weak home] in
                try? await Task.sleep(for: .seconds(1))
                if home?.isVisible == true, watcher.nobodyWatches { watcher.windowGone() }
            }
        }
    }

    func makeNSView(context: Context) -> Reader {
        let view = Reader(frame: .zero)
        view.place = place
        view.watcher = watcher
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Reader, context: Context) {}

    static func dismantleNSView(_ view: Reader, coordinator: ()) {
        view.removed()
    }
}
#endif
#endif
