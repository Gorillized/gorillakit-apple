import Foundation
#if canImport(UIKit) && canImport(SwiftUI)
import UIKit
import SwiftUI

// AuthScreenUIHostController hosts the sign-in window in a
// UIViewController, for apps whose navigation is UIKit:
//
//     let host = AuthScreenUIHostController(
//         auth: authClient,
//         onComplete: { _ in self.dismiss(animated: true) },
//         onCancel:   { self.dismiss(animated: true) }
//     )
//     present(host, animated: true)
//
// Presented as it is made, on an iPhone it is the system's bottom sheet,
// as tall as its step. On an iPad it covers the screen with the app
// dimmed behind the card (`.overFullScreen`, a cross-fade). Its steps
// always have an X: the app's onCancel, or, where the app gave none, the
// controller dismissing itself; a swipe down on the sheet does the same
// (the sheet's delegate and detents are the controller's own).
// An app may set another modalPresentationStyle before presenting; in a
// sheet of an iPad's the card stands on the sheet's own ground, without
// the dim.
// Pushed on a navigation stack or embedded as a child it fills its
// place on the system's grouped background, and shows an X only if
// the app gave onCancel.
public final class AuthScreenUIHostController: UIHostingController<AuthScreen> {
    let viewModel: AuthScreenViewModel
    private let theme: AuthScreenTheme
    // settled is how the controller last drew itself.
    private(set) var settled: Setting?
    private let link = WindowLink()
    // sheet is the iPhone's bottom sheet. The app closes what it
    // presented, so a swipe is passed on as the X.
    private lazy var sheet = BottomSheet(link: link) { [weak self] in self?.viewModel.swipedAway() }

    public init(
        auth: AuthClient,
        mode: AuthScreenMode = .signIn,
        theme: AuthScreenTheme = .default,
        methods: Set<FactorKind>? = nil,
        methodOrder: [AuthScreenMethod]? = nil,
        google: GoogleSignInProvider? = nil,
        agentCode: String? = nil,
        onAgentOutcome: ((AgentConnectOutcome) -> Void)? = nil,
        onComplete: @escaping (Session) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        let viewModel = AuthScreenViewModel(
            auth: auth,
            mode: mode,
            methods: methods,
            methodOrder: methodOrder,
            google: google,
            agentCode: agentCode,
            onComplete: onComplete,
            onCancel: onCancel
        )
        viewModel.onAgentOutcome = onAgentOutcome
        self.viewModel = viewModel
        self.theme = theme
        super.init(rootView: AuthScreen(viewModel: viewModel, theme: theme, loadsOptions: true).overDimmedBackdrop())
        if BottomSheet.fits {
            // settle makes the sheet: until then the app may choose
            // another style.
            self.modalPresentationStyle = .pageSheet
        } else {
            // The card is centred over the dimmed app.
            self.modalPresentationStyle = .overFullScreen
            self.modalTransitionStyle = .crossDissolve
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not available — AuthScreenUIHostController is constructed in code")
    }

    // Setting is how the controller is shown.
    enum Setting: Equatable {
        // overApp: presented over the app, which shows behind it.
        case overApp
        // bottomSheet: an iPhone's sheet, as tall as the step.
        case bottomSheet
        // sheet: presented in a sheet or a full-screen cover of its own.
        case sheet
        // embedded: pushed, or a child of another controller.
        case embedded
    }

    // setting reads how a controller is shown from what UIKit says of
    // it.
    static func setting(
        presented: Bool, hasParent: Bool, style: UIModalPresentationStyle, phone: Bool
    ) -> Setting {
        guard presented, !hasParent else { return .embedded }
        switch style {
        case .pageSheet where phone: return .bottomSheet
        case .overFullScreen, .overCurrentContext, .custom: return .overApp
        default: return .sheet
        }
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.windowShown()
        settle()
    }

    // shownIn is the window it was last seen in: covered, it is in none.
    private weak var shownIn: UIWindow?

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        shownIn = view.window
    }

    // Dismissed or popped, not only covered: a provider's page over the
    // window ends with it.
    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let around = Array(sequence(first: self as UIViewController) { $0.parent })
        let leaving = around.contains { $0.isBeingDismissed || $0.isMovingFromParent }
        // Covered by a full-screen controller it disappears too, and is
        // still presented, or still in its window's root.
        let stays = around.last.map {
            $0.presentingViewController != nil || $0 === shownIn?.rootViewController
        } ?? false
        if leaving || !stays {
            viewModel.windowGone()
        }
    }

    // settle draws the window for the way it is shown: the dim only
    // over the app, an opaque ground everywhere else, and the
    // controller's own way to close wherever it was presented.
    func settle() {
        let setting = AuthScreenUIHostController.setting(
            presented: presentingViewController != nil, hasParent: parent != nil, style: modalPresentationStyle,
            phone: BottomSheet.fits)
        let screen = AuthScreen(viewModel: viewModel, theme: theme, loadsOptions: true)
        if settled == .bottomSheet, setting != .bottomSheet { sheet.letGo(self) }
        switch setting {
        case .overApp:
            view.backgroundColor = .clear
            rootView = screen.overDimmedBackdrop()
        case .bottomSheet:
            sheet.hold(self)
            rootView = screen.linked(link).inBottomSheet()
        case .sheet, .embedded:
            view.backgroundColor = .systemGroupedBackground
            rootView = screen.overDimmedBackdrop(false)
        }
        settled = setting
        if setting == .embedded {
            viewModel.hostClose = nil
        } else {
            viewModel.hostClose = { [weak self] in
                self?.presentingViewController?.dismiss(animated: true)
            }
        }
    }
}

#endif
