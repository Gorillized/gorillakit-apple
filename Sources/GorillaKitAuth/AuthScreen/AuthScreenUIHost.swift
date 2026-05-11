import Foundation
#if canImport(UIKit) && canImport(SwiftUI)
import UIKit
import SwiftUI

// AuthScreenUIHostController hosts AuthScreen inside a
// UIViewController so UIKit / Storyboard / Coordinator-style apps can
// present the drop-in auth UI without adopting SwiftUI at the
// navigation layer. Typical use:
//
//     let host = AuthScreenUIHostController(
//         client: authClient,
//         onComplete: { session in self.dismiss(animated: true) },
//         onCancel:   { self.dismiss(animated: true) }
//     )
//     present(host, animated: true)
public final class AuthScreenUIHostController: UIHostingController<AuthScreen> {
    public init(
        client: AuthClient,
        mode: AuthScreenMode = .signIn,
        theme: AuthScreenTheme = .default,
        enabledFactors: Set<FactorKind> = FactorKind.all,
        onComplete: @escaping (Session) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        let screen = AuthScreen(
            client: client,
            mode: mode,
            theme: theme,
            enabledFactors: enabledFactors,
            onComplete: onComplete,
            onCancel: onCancel
        )
        super.init(rootView: screen)
        self.modalPresentationStyle = .formSheet
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not available — AuthScreenUIHostController is constructed in code")
    }
}

#endif
