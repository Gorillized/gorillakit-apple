import Foundation
#if canImport(UIKit) && canImport(SwiftUI)
import UIKit

// BottomSheet is the iPhone's way to show the sign-in window: the
// system's own sheet, which slides up from the bottom, moves up with the
// keyboard and goes with a swipe down. It is as tall as the step it
// holds, which says how tall that is through WindowLink.sheetWants.
@MainActor
final class BottomSheet: NSObject, UISheetPresentationControllerDelegate {
    // fits: the device shows the window in a sheet. On an iPad it is the
    // card in the middle of the screen, as on a Mac.
    static var fits: Bool { UIDevice.current.userInterfaceIdiom == .phone }
    // width is the sheet's on a phone held on its side.
    static let width: CGFloat = 480

    // swiped: the person is closing, or closed, the sheet with a swipe.
    private(set) var swiped = false
    // onAttempt, when set, takes the swipe instead of the sheet closing
    // by itself: whoever presented the window closes it.
    private let onAttempt: (() -> Void)?
    // Until the step has said how tall it is.
    private var wants = SheetWants(height: 420, held: false)
    private weak var host: UIViewController?
    // styled: the sheet drew its controller light or dark.
    private var styled = false

    init(link: WindowLink?, onAttempt: (() -> Void)? = nil) {
        self.onAttempt = onAttempt
        super.init()
        link?.sheetWants = { [weak self] in self?.follow($0) }
    }

    // hold puts the controller in the sheet, before it is presented or
    // as it appears. UIKit makes the sheet anew for each presentation,
    // and asking for it settles the controller's presentation style, so
    // one whose style the app may still change is held as it appears.
    func hold(_ controller: UIViewController) {
        host = controller
        // The sheet's own ground shows, glass from iOS 26; the window
        // draws a solid one over it where it should (AuthScreen.onGlass).
        controller.view.backgroundColor = .clear
        controller.modalPresentationStyle = .pageSheet
        controller.isModalInPresentation = onAttempt != nil || wants.held
        controller.preferredContentSize = CGSize(width: BottomSheet.width, height: wants.height)
        guard let sheet = controller.sheetPresentationController else { return }
        // The detent keeps this object: the sheet still asks for its
        // height on its way out.
        sheet.detents = [.custom(identifier: .init("gk.step")) { [self] context in
            BottomSheet.height(wants.height, most: context.maximumDetentValue)
        }]
        sheet.prefersGrabberVisible = true
        sheet.prefersEdgeAttachedInCompactHeight = true
        sheet.widthFollowsPreferredContentSizeWhenEdgeAttached = true
        sheet.delegate = self
    }

    // letGo undoes hold, for a controller shown another way next.
    func letGo(_ controller: UIViewController) {
        host = nil
        controller.isModalInPresentation = false
        controller.preferredContentSize = .zero
        if styled { controller.overrideUserInterfaceStyle = .unspecified }
        styled = false
    }

    // height is the sheet's for a step of `step` points: never more than
    // the screen has, where the step scrolls.
    static func height(_ step: CGFloat, most: CGFloat) -> CGFloat { min(step, most) }

    func follow(_ now: SheetWants) {
        style(now)
        guard now != wants else { return }
        let resizes = now.height != wants.height
        wants = now
        host?.isModalInPresentation = onAttempt != nil || now.held
        guard resizes, let host else { return }
        host.preferredContentSize = CGSize(width: BottomSheet.width, height: now.height)
        guard let sheet = host.sheetPresentationController else { return }
        // Not up yet: it comes up at this height.
        guard host.presentingViewController != nil else { return sheet.invalidateDetents() }
        sheet.animateChanges { sheet.invalidateDetents() }
    }

    // style makes the system's part of the sheet light or dark as the
    // window is drawn. A controller of the app's own (onAttempt) already
    // has the device's, or the app's, choice: only a theme that forces
    // one changes it, or the window would keep the first it saw.
    private func style(_ now: SheetWants) {
        guard let host else { return }
        if onAttempt == nil || now.forced {
            host.overrideUserInterfaceStyle = now.dark ? .dark : .light
            styled = true
        } else if styled {
            host.overrideUserInterfaceStyle = .unspecified
            styled = false
        }
    }

    func presentationControllerWillDismiss(_ controller: UIPresentationController) {
        swiped = true
        // Let go half way, the sheet stays.
        controller.presentedViewController.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] context in
            if context.isCancelled { self?.swiped = false }
        }
    }

    func presentationControllerDidAttemptToDismiss(_ controller: UIPresentationController) {
        guard !wants.held else { return }
        onAttempt?()
    }
}
#endif
