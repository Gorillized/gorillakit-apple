import Foundation
#if os(macOS) && canImport(SwiftUI)
import SwiftUI
import AppKit

// On a Mac the sign-in window is the card itself: a borderless,
// see-through panel over the app's window, in which nothing is drawn
// but the card and its shadow. It is not a SwiftUI sheet: a sheet draws
// the system's own opaque rounded panel around its content, and clips
// the card's turn at its edge.
//
// The panel is a child of the app's window, as large as that window
// (and never smaller than the card needs), so the card is centred over
// it, moves with it, has room to turn over and room to grow. The app's
// window is dimmed and takes no clicks while the card is up.

// CardPanel is the panel. A borderless window does not take the
// keyboard unless it says it can.
final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// ShadeView dims the app's window behind the card and swallows the
// clicks meant for what is under it.
final class ShadeView: NSView {
    var onClick: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not available")
    }

    func tint(dark: Bool) {
        layer?.backgroundColor = NSColor.black.withAlphaComponent(dark ? 0.5 : 0.28).cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick() }
    override func rightMouseDown(with event: NSEvent) { onClick() }
    override func scrollWheel(with event: NSEvent) {}
}

// MacCardPresenter shows `dialog` in the card's panel while
// isPresented is true. It sits, invisible, in the view that presents.
struct MacCardPresenter<Dialog: View>: NSViewRepresentable {
    @Binding var isPresented: Bool
    var link: WindowLink?
    @ViewBuilder let dialog: () -> Dialog

    func makeCoordinator() -> MacCardCoordinator { MacCardCoordinator() }

    func makeNSView(context: Context) -> NSView {
        let anchor = NSView(frame: .zero)
        anchor.setAccessibilityElement(false)
        return anchor
    }

    func updateNSView(_ anchor: NSView, context: Context) {
        let coordinator = context.coordinator
        let binding = $isPresented
        coordinator.onGaveUp = { binding.wrappedValue = false }
        // The app's window closed under the card: the window is
        // cancelled as by its X, so the app hears of it.
        coordinator.onParentClosed = { [link] in
            link?.cancel?()
            binding.wrappedValue = false
        }
        coordinator.onParentClosedByItself = { [link] in
            link?.closedByItself?()
            binding.wrappedValue = false
        }
        coordinator.onLeftByItself = { [link] in link?.leftByItself?() }
        coordinator.onGone = { [link] in link?.gone?() }
        if isPresented {
            coordinator.show(AnyView(dialog()), from: anchor)
        } else {
            coordinator.close()
        }
    }

    static func dismantleNSView(_ anchor: NSView, coordinator: MacCardCoordinator) {
        coordinator.close(animated: false)
    }
}

// MacCardCoordinator owns the panel.
@MainActor
final class MacCardCoordinator {
    // The least room the panel gives the card: the card, the room its
    // turn takes above and below it, and its shadow.
    static let leastSize = CGSize(width: 600, height: 480)
    static let fade: TimeInterval = 0.18

    private(set) var panel: CardPanel?
    private var hosting: NSHostingView<AnyView>?
    private var shade: ShadeView?
    private weak var parent: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var appearance: NSKeyValueObservation?
    private var waiting: AnyView?
    // What the app's window said of its content to VoiceOver before
    // the card hid it.
    private var contentWasHidden: Bool?
    // sheetUp: the app's window shows a sheet of its own (Apple's, a
    // passkey's, the app's): the card stands aside until it ends.
    private(set) var sheetUp = false
    let loop = PresentLoop()
    // onGaveUp: the panel could not be shown.
    var onGaveUp: () -> Void = {}
    // onParentClosed: the app's window closed under the card.
    var onParentClosed: () -> Void = {}
    // onParentClosedByItself: it closed because it lost the focus, as a
    // menu bar app's window does.
    var onParentClosedByItself: () -> Void = {}
    // onLeftByItself: the panel is closing, and the app's window under it
    // had gone by itself without closing (it was only put out of sight).
    var onLeftByItself: () -> Void = {}
    // onGone: the panel is closing, whoever closed it, unless the app's
    // window went by itself.
    var onGone: () -> Void = {}

    var isShown: Bool { panel != nil }

    func show(_ root: AnyView, from anchor: NSView) {
        if let hosting {
            hosting.rootView = root
            return
        }
        let starting = waiting == nil
        waiting = root
        guard starting else { return }
        loop.start(
            shown: { [weak self] in self?.panel != nil },
            show: { [weak self, weak anchor] in
                guard let self, let window = anchor?.window, let root = self.waiting else { return }
                self.open(root, over: window)
            },
            failed: { [weak self] in
                self?.waiting = nil
                self?.onGaveUp()
            })
    }

    // frame is the panel's place: over the app's window, centred on
    // it, and at least leastSize.
    static func frame(over parent: NSRect) -> NSRect {
        let width = max(parent.width, leastSize.width)
        let height = max(parent.height, leastSize.height)
        return NSRect(
            x: (parent.midX - width / 2).rounded(), y: (parent.midY - height / 2).rounded(),
            width: width, height: height)
    }

    private func open(_ root: AnyView, over parent: NSWindow) {
        waiting = nil
        let panel = CardPanel(
            contentRect: MacCardCoordinator.frame(over: parent.frame),
            styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card draws its own shadow: the window's would be cut to
        // the card's shape only once, and not follow its turn.
        panel.hasShadow = false
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.setAccessibilityRole(.sheet)
        panel.setAccessibilityModal(true)
        // Light or dark as the app's window is, and with it.
        panel.appearance = parent.effectiveAppearance

        let hosting = NSHostingView(rootView: root)
        // The panel's size is the app's window's, not the card's: the
        // hosting view must not size the panel to what it draws.
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: panel.frame.size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        var shade: ShadeView?
        if let content = parent.contentView {
            let view = ShadeView(frame: content.bounds)
            view.tint(dark: parent.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            view.onClick = { [weak panel] in panel?.makeKey() }
            content.addSubview(view, positioned: .above, relativeTo: nil)
            shade = view
            // VoiceOver stays in the card: what is behind it is not
            // read while it is up.
            contentWasHidden = content.isAccessibilityHidden()
            content.setAccessibilityHidden(true)
        }

        self.panel = panel
        self.hosting = hosting
        self.shade = shade
        self.parent = parent

        // A sheet the app's window shows already has told of its start
        // before anyone listened: the card waits for it unseen.
        let aside = parent.attachedSheet != nil
        panel.alphaValue = 0
        shade?.alphaValue = 0
        parent.addChildWindow(panel, ordered: .above)
        if aside {
            sheetUp = true
            panel.ignoresMouseEvents = true
            panel.orderFront(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = MacCardCoordinator.fade
            if !aside { panel.animator().alphaValue = 1 }
            shade?.animator().alphaValue = 1
        }

        appearance = parent.observe(\.effectiveAppearance) { [weak self] window, _ in
            MainActor.assumeIsolated {
                self?.panel?.appearance = window.effectiveAppearance
                self?.shade?.tint(dark: window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            }
        }

        let center = NotificationCenter.default
        observers = [
            // A sheet on the app's window (Apple's or a passkey's, or
            // one of the app's own) would come up under or beside the
            // card: the card stands aside while it is up.
            center.addObserver(forName: NSWindow.willBeginSheetNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.standAside(true) }
            },
            // A critical sheet can end with the one it covered still up.
            center.addObserver(forName: NSWindow.didEndSheetNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.standAside(self.parent?.attachedSheet != nil)
                }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: parent, queue: .main) { [weak self] _ in
                // The card is the thing to answer: it keeps the keys.
                MainActor.assumeIsolated {
                    guard let self, !self.sheetUp else { return }
                    self.panel?.makeKey()
                }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.panel != nil else { return }
                    let byItself = self.parent.map { !WindowPlace.closingCounts($0) } ?? false
                    let closed = byItself ? self.onParentClosedByItself : self.onParentClosed
                    self.close(animated: false, parentClosing: true)
                    closed()
                }
            },
        ]
    }

    // standAside hides the card while the app's window shows a sheet,
    // and brings it back when the sheet ends.
    func standAside(_ aside: Bool) {
        guard let panel, sheetUp != aside else { return }
        sheetUp = aside
        panel.ignoresMouseEvents = aside
        panel.alphaValue = aside ? 0 : 1
        if !aside { panel.makeKey() }
    }

    private func follow() {
        guard let panel, let parent else { return }
        panel.setFrame(MacCardCoordinator.frame(over: parent.frame), display: true)
    }

    func close(animated: Bool = true, parentClosing: Bool = false) {
        loop.cancel()
        waiting = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        appearance?.invalidate()
        appearance = nil
        guard let panel else { return }
        if let hidden = contentWasHidden {
            parent?.contentView?.setAccessibilityHidden(hidden)
            contentWasHidden = nil
        }
        sheetUp = false
        let shade = self.shade
        let parent = self.parent
        self.panel = nil
        self.hosting = nil
        self.shade = nil
        self.parent = nil
        let byItself = parent.map {
            !WindowPlace.closingCounts($0) && (parentClosing || !$0.isVisible)
        } ?? false
        if !byItself {
            onGone()
        } else if !parentClosing {
            onLeftByItself()
        }
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            shade?.removeFromSuperview()
        }
        guard animated else {
            finish()
            parent?.makeKey()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = MacCardCoordinator.fade
            panel.animator().alphaValue = 0
            shade?.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated { finish() }
        })
        // AppKit may run no animation at all (the display is asleep),
        // and then never says it has ended.
        DispatchQueue.main.asyncAfter(deadline: .now() + MacCardCoordinator.fade + 0.3) { finish() }
        // The keys go back to the app's window at once.
        parent?.makeKey()
    }
}

#endif
