import Foundation
#if canImport(SwiftUI)
import SwiftUI

// AuthScreen is the sign-in window: one view an app presents (see
// `View.gkSignIn` for the one-line way) that carries a person from
// "Sign in" to a session. It draws the step the view model is on, as
// a card centred in the space it is given, or, presented on an iPhone,
// alone in the system's bottom sheet.
//
// There are three layouts (AuthScreenLayout). `simple`, the default,
// is a small card: the step's title at the top left, a round X or back
// button at the top right, one field with a full-width button under it,
// and the other ways to sign in behind "Other ways"; on a Mac the card
// turns over between steps, on iPhone and iPad the steps cross-fade.
// `circles` is the same card with a row of round buttons, one per way.
// `classic` is a taller card with a labelled field and full-width
// buttons, and separate Sign in and Sign up views. The layout, the
// app's name, logo and accent come from `theme`, and what it leaves
// unset from the project's own settings.
//
// When the session opens, `onComplete` gets it; an app closes the
// window there. `onCancel`, when given, adds the close button; it is
// never called after `onComplete`.
public struct AuthScreen: View {
    @StateObject private var viewModel: AuthScreenViewModel
    public let theme: AuthScreenTheme
    private let loadsOptions: Bool
    // dimmed: draw a dimmed backdrop behind the card, for a window
    // presented over the app. Without it the backdrop is clear.
    private var dimmed = false
    // floating: the card is a window of its own (the Mac's panel) and
    // throws a shadow.
    private var floating = false
    // sheet: the window stands in the iPhone's bottom sheet: no card, no
    // dim, and as tall as its step.
    private var sheet = false
    // link: how the presenter cancels the window from outside.
    private var link: WindowLink?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    // shown is the step the card shows. It trails the view model's
    // step for the length of the card's turn.
    @State private var shown: StepSnapshot?
    @State private var angle: Double = 0
    @State private var turning = false

    // methods, when given, are the ways to sign in to show; otherwise
    // the window asks auth what the project offers. methodOrder is the
    // same with an order: the ways to show, drawn in that order; it
    // wins over methods. google is the app's Google provider (see
    // GoogleSignInProvider); without one the window has no Google
    // button. agentCode, when given, opens the window on the agent's
    // code step with that code in the field (a code from a link the
    // app was opened with); the person still presses Continue and
    // Allow. onAgentOutcome hears how connecting an agent ended.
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
        self.theme = theme
        self.loadsOptions = true
        _viewModel = StateObject(wrappedValue: AuthScreenViewModel.forWindow(
            auth: auth,
            mode: mode,
            methods: methods,
            methodOrder: methodOrder,
            google: google,
            agentCode: agentCode,
            onAgentOutcome: onAgentOutcome,
            onComplete: onComplete,
            onCancel: onCancel
        ))
    }

    @available(*, deprecated, renamed: "init(auth:mode:theme:methods:google:onComplete:onCancel:)")
    public init(
        client: AuthClient,
        mode: AuthScreenMode = .signIn,
        theme: AuthScreenTheme = .default,
        enabledFactors: Set<FactorKind>? = nil,
        onComplete: @escaping (Session) -> Void,
        onCancel: (() -> Void)? = nil
    ) {
        self.init(
            auth: client, mode: mode, theme: theme, methods: enabledFactors,
            onComplete: onComplete, onCancel: onCancel)
    }

    // screenID tells this view from another of the same view model.
    @State private var screenID = UUID()

    // For tests and previews: a view model already in the state to
    // draw, and no request for the project's options.
    internal init(viewModel: AuthScreenViewModel, theme: AuthScreenTheme = .default, loadsOptions: Bool = false) {
        self.theme = theme
        self.loadsOptions = loadsOptions
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    // overDimmedBackdrop is the window as a dialog: the card over a
    // dimmed backdrop that fills the space. `gkSignIn` presents it so;
    // an app that presents AuthScreen itself, over its own screen with
    // a clear background, can do the same.
    public func overDimmedBackdrop(_ dimmed: Bool = true) -> AuthScreen {
        var copy = self
        copy.dimmed = dimmed
        return copy
    }

    // linked gives the window's presenter a way to cancel it.
    internal func linked(_ link: WindowLink) -> AuthScreen {
        var copy = self
        copy.link = link
        return copy
    }

    // floatingCard is the window as the Mac presents it: the card
    // alone, with a shadow, in a panel of its own.
    internal func floatingCard(_ floating: Bool = true) -> AuthScreen {
        var copy = self
        copy.floating = floating
        return copy
    }

    // inBottomSheet is the window as an iPhone presents it: the step
    // alone, on the ground of the system's sheet, which asks it for its
    // height (WindowLink.sheetWants).
    internal func inBottomSheet(_ sheet: Bool = true) -> AuthScreen {
        var copy = self
        copy.sheet = sheet
        return copy
    }

    // showsCredit: the "Powered by gkit" line hangs under the card.
    // Only on the first screen (the one screen of the small card; classic's
    // Sign in and Sign up views), and not where the app or the project
    // turned it off.
    static func showsCredit(step: String, layout: AuthScreenLayout, theme: AuthScreenTheme) -> Bool {
        guard theme.creditShown else { return false }
        return step == "entry"
    }

    // fitsStep: the card is as tall as the step, not at least the small
    // card's own height. In simple, but for the first screen, whose card
    // must not grow as the ways to sign in arrive.
    static func fitsStep(_ step: String, in layout: AuthScreenLayout) -> Bool {
        layout == .simple && step != "entry"
    }

    // turnAway is the angle at which the step that was is edge-on. Below
    // zero the card's right edge comes forward and goes over to the left.
    static func turnAway(back: Bool) -> Double { back ? 90 : -90 }

    // flips: the card turns over between steps. The small card on a
    // Mac, and not with Reduce Motion.
    private func flips(_ layout: AuthScreenLayout) -> Bool {
        layout.smallCard && WindowStyle.flips && !reduceMotion
    }

    public var body: some View {
        let resolved = viewModel.resolving(theme)
        let glass = sheet && AuthScreen.onGlass(resolved, scheme)
        let look = glass ? resolved.onGlass() : resolved
        let layout = look.effectiveLayout
        let live = StepSnapshot(id: viewModel.stepID, state: viewModel.state)
        // Changes inside a step draw at once; a change of step waits
        // for the card's turn.
        let drawn = shown.flatMap { $0.id == live.id ? nil : $0 } ?? live
        Group {
            if sheet {
                sheetBody(drawn, layout: layout, look: look)
            } else {
                cardBody(drawn, live: live, layout: layout, look: look)
            }
        }
        .environment(\.authScreenTheme, look)
        .environment(\.authScreenOnGlass, glass)
        .environment(\.colorScheme, look.resolved(scheme))
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { viewModel.leaveStep(in: layout) }
        .onAppear {
            shown = live
            viewModel.windowShown()
            link?.cancel = { [weak viewModel = viewModel] in viewModel?.cancel() }
            link?.closedByItself = { [weak viewModel = viewModel] in viewModel?.windowClosedByItself() }
            link?.leftByItself = { [weak viewModel = viewModel] in viewModel?.stayForNextOpening() }
            link?.gone = { [weak viewModel = viewModel] in viewModel?.windowGone() }
            viewModel.screenAppeared(screenID)
        }
        .onDisappear { viewModel.screenDisappeared(screenID) }
        #if os(iOS)
        .background(WindowReader(place: viewModel.place).frame(width: 0, height: 0))
        #elseif os(macOS)
        // With a presenter (link) it is the presenter that says so.
        .background(WindowReader(place: viewModel.place, watcher: link == nil ? viewModel : nil)
            .frame(width: 0, height: 0))
        #endif
        .onChange(of: live.id) { _, _ in turn(flips: flips(layout), layout: layout) }
        .onChange(of: layout, initial: true) { _, now in
            // One screen signs in and signs up on the small card.
            viewModel.mergesSignUp = now.smallCard
        }
        .task {
            if loadsOptions {
                await viewModel.loadOptions()
            }
        }
    }

    // reveal scrolls a part of the step above the keyboard, after it has
    // come up.
    private static func reveal(_ proxy: ScrollViewProxy) -> @MainActor (String) -> Void {
        { id in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation(.easeInOut(duration: WindowStyle.motion)) {
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        }
    }

    // glassTint is how much of the card's colour lies on the glass: the
    // grey words stay readable over a strong colour of the app's behind it.
    // `simple` has more of it in dark, for the light veil of its buttons.
    static func glassTint(dark: Bool, layout: AuthScreenLayout) -> Double {
        dark ? (layout == .simple ? 0.86 : 0.7) : 0.55
    }

    // onGlass: the sheet keeps the system's own glass as its ground, from
    // iOS 26. A theme with a ground of its own colour gets that colour.
    static func onGlass(_ theme: AuthScreenTheme, _ scheme: ColorScheme) -> Bool {
        #if os(iOS)
        guard #available(iOS 26, *) else { return false }
        let plain: AuthScreenPalette = theme.resolved(scheme) == .dark ? .standardDark : .standardLight
        return theme.palette(for: scheme).sheet == plain.sheet
        #else
        return false
        #endif
    }

    // sheetBody is the window in the iPhone's bottom sheet. It scrolls
    // only where the step is taller than the screen leaves room for.
    private func sheetBody(
        _ drawn: StepSnapshot, layout: AuthScreenLayout, look: AuthScreenTheme
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                SheetStep(credit: AuthScreen.showsCredit(step: drawn.id, layout: layout, theme: look)) {
                    step(drawn, layout: layout)
                        .id(drawn.id)
                }
                .onGeometryChange(for: SheetWants.self) { geo in
                    SheetWants(
                        height: geo.size.height.rounded(.up), held: viewModel.holdsSheet,
                        dark: look.resolved(scheme) == .dark,
                        forced: look.appearance != .system)
                } action: { wants in
                    link?.sheetWants?(wants)
                }
                .environment(\.authScreenReveal, AuthScreen.reveal(proxy))
            }
            .scrollBounceBehavior(.basedOnSize)
            #if canImport(UIKit)
            .scrollDismissesKeyboard(.interactively)
            #endif
        }
        .background {
            look.palette(for: scheme).sheet
                .opacity(AuthScreen.onGlass(look, scheme)
                    ? AuthScreen.glassTint(dark: look.resolved(scheme) == .dark, layout: layout) : 1)
                .ignoresSafeArea()
        }
        .environment(\.authScreenCompact, true)
    }

    private func cardBody(
        _ drawn: StepSnapshot, live: StepSnapshot, layout: AuthScreenLayout, look: AuthScreenTheme
    ) -> some View {
        // short: a phone held on its side.
        let short = verticalSizeClass == .compact
        return GeometryReader { geo in
            let compact = WindowCard.compact(width: geo.size.width, short: short)
            let width = WindowCard.width(layout, short: short, in: geo.size.width)
            let minHeight = WindowCard.minHeight(
                layout, compact: compact, width: width, available: geo.size.height)
            ScrollViewReader { proxy in
                ScrollView {
                    let credit = AuthScreen.showsCredit(step: live.id, layout: layout, theme: look)
                    CardPlace(
                        fixedHeight: layout.smallCard ? minHeight : nil, available: geo.size.height,
                        countsUnder: credit
                    ) {
                        CardBox(
                            minHeight: AuthScreen.fitsStep(drawn.id, in: layout) ? 0 : minHeight, width: width, angle: angle, floating: floating,
                            fades: !flips(layout)
                        ) {
                            step(drawn, layout: layout)
                                .id(drawn.id)
                        }
                        // The line under the card fades with the
                        // change of step; it does not turn with the card.
                        GkitCredit(onDim: dimmed || floating)
                            .opacity(credit ? 1 : 0)
                            .allowsHitTesting(credit)
                            .disabled(!credit)
                            .accessibilityHidden(!credit)
                            .animation(.easeInOut(duration: WindowStyle.fade), value: credit)
                    }
                    .frame(maxWidth: .infinity)
                    .environment(\.authScreenCompact, compact)
                    .environment(\.authScreenReveal, AuthScreen.reveal(proxy))
                }
                .scrollBounceBehavior(.basedOnSize)
                #if canImport(UIKit)
                .scrollDismissesKeyboard(.interactively)
                #endif
            }
        }
        .background {
            if dimmed {
                Color.black.opacity(look.resolved(scheme) == .dark ? 0.6 : 0.34).ignoresSafeArea()
            }
        }
    }

    // turn shows the view model's step. On a Mac the small card
    // turns over: the first half hides the step that was, the second
    // half shows the new one on its back, and the card's height changes
    // with it. Forward it turns from right to left, as to the next page
    // of a book; going back turns the other way. On iPhone and iPad, with
    // Reduce Motion, and in classic, the steps cross-fade.
    private func turn(flips: Bool, layout: AuthScreenLayout) {
        guard !turning else { return }
        let target = StepSnapshot(id: viewModel.stepID, state: viewModel.state)
        guard shown?.id != target.id else { return }
        guard flips else {
            let time = layout.smallCard ? WindowStyle.fade : WindowStyle.motion
            withAnimation(.easeInOut(duration: time)) { shown = target }
            AccessibilityNotification.ScreenChanged().post()
            return
        }
        turning = true
        let away = AuthScreen.turnAway(back: viewModel.goesBack)
        withAnimation(.easeIn(duration: WindowStyle.flip / 2)) {
            angle = away
        } completion: {
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) { angle = -away }
            // The next run of the loop, so the card is drawn edge-on
            // from the other side before it opens.
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: WindowStyle.flip / 2)) {
                    shown = StepSnapshot(id: viewModel.stepID, state: viewModel.state)
                    angle = 0
                } completion: {
                    turning = false
                    // The window's content was replaced: VoiceOver
                    // starts again from its top.
                    AccessibilityNotification.ScreenChanged().post()
                    // A step that changed again during the turn.
                    turn(flips: flips, layout: layout)
                }
            }
        }
    }

    @ViewBuilder
    private func step(_ drawn: StepSnapshot, layout: AuthScreenLayout) -> some View {
        switch drawn.state {
        case .entry:
            switch drawn.id {
            case "enrolStart": EnrolStartView(viewModel: viewModel)
            case "otherWays": OtherWaysView(viewModel: viewModel)
            case "password": PasswordStepView(viewModel: viewModel)
            default: FirstView(viewModel: viewModel)
            }
        case .emailCode(let entry):
            if entry.phase == .noAccount {
                NoAccountView(viewModel: viewModel, entry: entry)
            } else {
                EmailCodeView(viewModel: viewModel, entry: entry)
            }
        case .terms(let prompt):
            TermsStepView(viewModel: viewModel, prompt: prompt)
        case .mfaPrompt(let pending):
            SecondFactorView(viewModel: viewModel, passkeyAgain: pending.factorKind == .passkey)
        case .restorePrompt:
            RestoreView(viewModel: viewModel)
        case .identityPrompt(let prompt):
            if prompt.findsAccount {
                FindAccountView(viewModel: viewModel, prompt: prompt)
            } else {
                IdentityPromptView(viewModel: viewModel, prompt: prompt)
            }
        case .connected(let connected):
            ConnectedView(viewModel: viewModel, connected: connected)
        case .mfaEnrolPending(let enrolment):
            EnrolView(viewModel: viewModel, enrolment: enrolment)
        case .mfaEnrolDone(let codes):
            RecoveryCodesView(viewModel: viewModel, codes: codes)
        case .signedIn:
            // An app closes the window from onComplete; until it
            // does, the window says so.
            SignedInView(viewModel: viewModel)
        case .agentCode:
            AgentCodeView(viewModel: viewModel)
        case .agentApproval(let approval):
            AgentApprovalView(viewModel: viewModel, approval: approval)
        case .agentDone(let outcome):
            AgentDoneView(viewModel: viewModel, outcome: outcome)
        }
    }
}

// StepSnapshot is a step as the card shows it: its name and what it
// holds.
struct StepSnapshot: Equatable {
    let id: String
    let state: AuthScreenViewModel.State
}

// SheetStep is a step as the bottom sheet holds it, with the "Powered by
// gkit" line under it on the first screen. A new step fades in where the
// one before was: that one goes at once, so the sheet moves straight to
// the new step's height.
private struct SheetStep<Content: View>: View {
    let credit: Bool
    @ViewBuilder var content: () -> Content
    private var style = WindowStyle()

    init(credit: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.credit = credit
        self.content = content
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                content()
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            if credit {
                GkitCredit(onDim: false, inSheet: true)
                    .padding(.top, 14)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, style.cardPadH)
        // Under the sheet's grabber.
        .padding(.top, 20)
        .padding(.bottom, 14)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// CardBox is the card itself: the step on the card's ground, with the
// card's corners and padding, at least `minHeight` tall and as tall as
// the step needs.
private struct CardBox<Content: View>: View {
    let minHeight: CGFloat
    let width: CGFloat
    let angle: Double
    let floating: Bool
    // fades: a change of step cross-fades (the card does not turn).
    let fades: Bool
    @ViewBuilder var content: () -> Content
    private var style = WindowStyle()

    init(
        minHeight: CGFloat, width: CGFloat, angle: Double, floating: Bool, fades: Bool,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.minHeight = minHeight
        self.width = width
        self.angle = angle
        self.floating = floating
        self.fades = fades
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.cardRadius, style: .continuous)
        GrowingCard(minHeight: minHeight) {
            ZStack(alignment: .topLeading) {
                content()
                    .transition(fades ? .opacity : .identity)
            }
            .padding(.horizontal, style.cardPadH)
            .padding(.vertical, style.cardPadV)
        }
        .frame(width: width)
        .background(shape.fill(style.palette.sheet))
        .overlay {
            if !style.isCircles {
                shape.strokeBorder(style.palette.hairline, lineWidth: 1)
            }
        }
        .clipShape(shape)
        .shadow(color: Color.black.opacity(floating ? 0.28 : 0), radius: floating ? 28 : 0, y: floating ? 12 : 0)
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
    }
}

// MARK: - The first screen

// FirstView is where a sign-in starts. In simple it is SimpleFirstView.
// In circles it is one screen for
// signing in and signing up: the app's icon, "Sign in to <App>", the
// email field (where the project signs in by email), a line with "or",
// and a row of round buttons, one per other way, in the order given.
// In classic it is the
// Sign in view or the Sign up view: the email field with its button,
// "or", and a full-width button per way; the email comes first or last
// as it does in the order.
struct FirstView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()
    // lastUsedAtStart is the way last used as this screen opened: a
    // sign-in that succeeds records its own, and the buttons must not
    // change places under the person while the window goes on.
    @State private var lastUsedAtStart: AuthScreenMethod?

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
        _lastUsedAtStart = State(initialValue: viewModel.lastUsed)
    }

    private var signUp: Bool { viewModel.view == .signUp }

    var body: some View {
        Group {
            if style.isSimple {
                SimpleFirstView(viewModel: viewModel)
            } else if style.isCircles {
                circles
            } else {
                classic
            }
        }
        .animation(.easeInOut(duration: WindowStyle.motion), value: viewModel.view)
        .animation(.easeInOut(duration: WindowStyle.motion), value: viewModel.methods)
    }

    private var leave: StepLeave? { viewModel.leave(in: style.layout, step: "entry") }

    private var message: String? {
        switch viewModel.entryProblem {
        case .invalidEmail: return AuthScreenStrings.errorInvalidEmail
        case .missingPassword: return AuthScreenStrings.errorMissingPassword
        case nil: return viewModel.error?.errorDescription
        }
    }

    // MARK: circles

    // firstTitle is the head of the circles screen.
    static func firstTitle(appName: String) -> String {
        appName.isEmpty ? AuthScreenStrings.signInTitle : String(format: AuthScreenStrings.firstTitle, appName)
    }

    // split takes the way last used out of the row of circles: it is
    // the big button above everything. The email is a field and stays
    // one, and the agent is never a way last used.
    static func split(
        _ ways: [AuthScreenMethod], lastUsed: AuthScreenMethod?
    ) -> (first: AuthScreenMethod?, others: [AuthScreenMethod]) {
        let buttons = ways.filter { !$0.isEmail }
        guard let lastUsed, lastUsed != .agent, buttons.contains(lastUsed) else { return (nil, buttons) }
        return (lastUsed, buttons.filter { $0 != lastUsed })
    }

    // focusesEmail: the field takes the keyboard as the window opens.
    // Not where the keyboard is on the screen: it must not jump up
    // over the app before the person chose to type.
    static var focusesEmail: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    private var circles: some View {
        let line = viewModel.signingInForAgent ? AuthScreenStrings.agentSignInSub : AuthScreenStrings.firstSub
        let invalid = viewModel.entryProblem == .invalidEmail
        return StepFrame(
            icon: .logo,
            title: FirstView.firstTitle(appName: style.appName),
            sub: Text(line),
            leave: leave,
            identifier: "auth.entry"
        ) {
            // Room around everything pressed: a thumb must not find two
            // of them at once.
            VStack(alignment: .leading, spacing: 18) {
                if !invalid, let message {
                    ErrorLine(message)
                }
                if viewModel.methods == nil {
                    WindowSpinner(color: style.palette.muted)
                        .accessibilityLabel(AuthScreenStrings.loadingOptions)
                        .frame(height: style.methodCircle)
                } else if viewModel.orderedWays.isEmpty {
                    Text(AuthScreenStrings.noMethods)
                        .font(style.small)
                        .foregroundStyle(style.palette.muted)
                } else {
                    let split = FirstView.split(viewModel.orderedWays, lastUsed: lastUsedAtStart)
                    let others = split.others
                    if let way = split.first {
                        LastUsedButton(
                            way: way,
                            title: FirstView.fullName(way),
                            busy: viewModel.isBusy(with: way),
                            identifier: FirstView.identifier(way),
                            action: { viewModel.press(way) })
                            .disabled(viewModel.isBusy)
                        if way == .passkey, viewModel.noPasskeyHere {
                            NoPasskeyNote(viewModel: viewModel)
                        }
                        if viewModel.showsEmail || !others.isEmpty {
                            OrDivider()
                        }
                    }
                    // The field is above the circles whatever the
                    // order; the order orders the circles.
                    if viewModel.showsEmail {
                        StepField(
                            label: AuthScreenStrings.fieldEmail,
                            text: $viewModel.email,
                            kind: .email,
                            placeholder: AuthScreenStrings.fieldEmail,
                            invalid: invalid,
                            busy: viewModel.activity == .email,
                            dimmed: viewModel.email.isEmpty,
                            error: invalid ? AuthScreenStrings.errorInvalidEmail : nil,
                            errorBelow: true,
                            buttonTitle: AuthScreenStrings.continueButton,
                            identifier: "auth.email",
                            focuses: FirstView.focusesEmail,
                            lastUsed: lastUsedAtStart?.isEmail ?? false,
                            onSubmit: { Task { await viewModel.submitEmail() } })
                            .disabled(viewModel.isBusy && viewModel.activity != .email)
                        if !others.isEmpty && split.first == nil {
                            OrDivider()
                        }
                    }
                    if !others.isEmpty {
                        // The row wraps where the circles do not fit
                        // side by side (large text, a narrow phone).
                        // Each line's first circle starts at the
                        // card's left edge, however wide the name
                        // under it; on a phone the lines are centred.
                        FlowRow(
                            spacing: style.controls.columnGap, lineSpacing: 12, overhang: style.cardPadH - 4,
                            centred: style.compact, roomiest: style.controls.columnRoom
                        ) {
                            ForEach(others, id: \.self) { way in
                                circle(way)
                            }
                        }
                        .disabled(viewModel.isBusy)
                    }
                    if viewModel.noPasskeyHere && split.first != .passkey {
                        NoPasskeyNote(viewModel: viewModel)
                    }
                }
            }
            // More above, so the first button stands clear of the title.
            .padding(.top, 14)
            .padding(.bottom, 6)
        }
    }

    private func circle(_ way: AuthScreenMethod) -> some View {
        MethodCircle(
            way: way,
            label: FirstView.shortName(way),
            accessibilityLabel: FirstView.spokenName(way),
            busy: viewModel.isBusy(with: way),
            identifier: FirstView.identifier(way),
            action: { viewModel.press(way) })
    }

    // MARK: classic

    private var classic: some View {
        let ways = viewModel.orderedWays
        let buttons = ways.filter { !$0.isEmail }
        let emailFirst = ways.first?.isEmail ?? false
        let title = signUp
            ? (style.appName.isEmpty ? AuthScreenStrings.signUpSub : String(format: AuthScreenStrings.welcomeTo, style.appName))
            : AuthScreenStrings.signInTitle
        return StepFrame(
            title: title,
            sub: viewModel.signingInForAgent ? Text(AuthScreenStrings.agentSignInSub) : nil,
            leave: leave,
            identifier: "auth.entry"
        ) {
            if viewModel.methods == nil {
                WindowSpinner(color: style.palette.muted)
                    .accessibilityLabel(AuthScreenStrings.loadingOptions)
                    .padding(.top, 26)
            } else if ways.isEmpty {
                Text(AuthScreenStrings.noMethods)
                    .font(style.small)
                    .foregroundStyle(style.palette.muted)
                    .padding(.top, 22)
            } else {
                if viewModel.showsEmail && emailFirst {
                    emailBlock
                        .padding(.top, 22)
                    if !buttons.isEmpty {
                        OrDivider()
                            .padding(.top, 18)
                            .padding(.bottom, 8)
                    }
                }
                // What went wrong with a button is said over the
                // buttons: with many of them the email field may be
                // off the screen.
                if buttonsMessage, !buttons.isEmpty, let message {
                    ErrorLine(message)
                        .padding(.top, viewModel.showsEmail && emailFirst ? 4 : 16)
                }
                ForEach(buttons, id: \.self) { way in
                    ClassicMethodButton(
                        way: way, title: FirstView.fullName(way), lastUsed: viewModel.isLastUsed(way),
                        busy: viewModel.isBusy(with: way), identifier: FirstView.identifier(way), action: { viewModel.press(way) })
                        .padding(.top, way == buttons.first && !(viewModel.showsEmail && emailFirst) && !buttonsMessage ? 22 : 10)
                        .disabled(viewModel.isBusy)
                        .transition(.opacity)
                }
                if viewModel.noPasskeyHere {
                    NoPasskeyNote(viewModel: viewModel)
                        .padding(.top, 12)
                }
                if !viewModel.showsEmail || emailFirst {
                    if !viewModel.showsEmail, !buttonsMessage, let message {
                        ErrorLine(message)
                            .padding(.top, 12)
                    }
                } else {
                    if !buttons.isEmpty {
                        OrDivider()
                            .padding(.top, 18)
                    }
                    emailBlock
                        .padding(.top, buttons.isEmpty ? 22 : 12)
                }
            }
        } bottom: {
            // The line that changes between Sign in and Sign up, in
            // a band along the card's bottom edge.
            if viewModel.methods != nil, !viewModel.signingInForAgent {
                FooterBand {
                    ClassicSwitcher(viewModel: viewModel)
                }
                .padding(.top, 24)
            }
        }
    }

    // buttonsMessage: `message` is about one of the buttons.
    private var buttonsMessage: Bool { viewModel.entryProblem == nil && viewModel.errorIsOfAButton }

    private var emailBlock: some View {
        StepField(
            label: AuthScreenStrings.fieldEmail,
            text: $viewModel.email,
            kind: .email,
            placeholder: AuthScreenStrings.emailPlaceholder,
            invalid: viewModel.entryProblem == .invalidEmail,
            busy: viewModel.activity == .email,
            dimmed: viewModel.isBusy && viewModel.activity != .email,
            error: buttonsMessage ? nil : message,
            buttonTitle: signUp ? AuthScreenStrings.createAccountButton : AuthScreenStrings.continueButton,
            identifier: "auth.email",
            focuses: false,
            lastUsed: viewModel.isLastUsed(.magicLink),
            onSubmit: { Task { await viewModel.submitEmail() } }
        ) {
            if viewModel.showsTermsTick, let terms = viewModel.terms {
                TermsRow(ticked: $viewModel.agreesToTerms, terms: terms)
                    .padding(.top, 16)
                    .transition(.opacity)
            }
        }
    }

    // MARK: the ways

    static func identifier(_ way: AuthScreenMethod) -> String {
        switch way {
        case .apple: return "auth.row.apple"
        case .google: return "auth.row.google"
        case .github, .x, .claude, .chatgpt: return "auth.row." + way.rawValue
        case .passkey: return "auth.row.passkey"
        case .magicLink, .password: return "auth.row.email"
        case .agent: return "auth.row.agent"
        }
    }

    // shortName is the word under a circle.
    static func shortName(_ way: AuthScreenMethod) -> String {
        switch way {
        case .apple: return AuthScreenStrings.rowApple
        case .google: return AuthScreenStrings.rowGoogle
        case .github, .x, .claude, .chatgpt: return way.provider?.name ?? ""
        case .passkey: return AuthScreenStrings.rowPasskey
        case .magicLink, .password: return AuthScreenStrings.wayEmail
        case .agent: return AuthScreenStrings.rowAgent
        }
    }

    // spokenName is what VoiceOver says for a circle.
    static func spokenName(_ way: AuthScreenMethod) -> String {
        switch way {
        case .apple: return String(format: AuthScreenStrings.rowSignInWith, AuthScreenStrings.rowApple)
        case .google, .github, .x, .claude, .chatgpt:
            return String(format: AuthScreenStrings.rowSignInWith, shortName(way))
        case .passkey: return AuthScreenStrings.wayPasskeyAccessibility
        case .magicLink, .password: return AuthScreenStrings.wayEmailAccessibility
        case .agent: return AuthScreenStrings.rowAgentAccessibility
        }
    }

    // fullName is the wording of a classic button.
    static func fullName(_ way: AuthScreenMethod) -> String {
        switch way {
        case .apple: return String(format: AuthScreenStrings.continueWith, AuthScreenStrings.rowApple)
        case .google, .github, .x, .claude, .chatgpt:
            return String(format: AuthScreenStrings.continueWith, shortName(way))
        case .passkey: return AuthScreenStrings.continueWithPasskey
        case .magicLink, .password: return AuthScreenStrings.wayEmailAccessibility
        case .agent: return AuthScreenStrings.connectAgentButton
        }
    }
}

// NoPasskeyNote is said where the QR code would have been shown.
struct NoPasskeyNote: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(AuthScreenStrings.noPasskeyHere)
                .font(style.small)
                .foregroundStyle(style.palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("auth.passkey.none")
                .onAppear { AccessibilityNotification.Announcement(AuthScreenStrings.noPasskeyHere).post() }
            TextLink(
                AuthScreenStrings.passkeyFromAnotherDevice, identifier: "auth.passkey.anotherDevice",
                action: { Task { await viewModel.signInWithPasskey(fromAnotherDevice: true) } })
        }
        .disabled(viewModel.isBusy)
    }
}

extension AuthScreenViewModel {
    // isBusy(with:): the request of this way's button is in flight.
    func isBusy(with way: AuthScreenMethod) -> Bool {
        switch way {
        case .apple: return activity == .apple
        case .google: return activity == .google
        case .github, .x, .claude, .chatgpt:
            return way.provider.map { activity == .provider($0) } ?? false
        case .passkey: return activity == .passkey
        case .magicLink, .password, .agent: return false
        }
    }

    // press is a way's button on the first screen, or behind "Other ways".
    func press(_ way: AuthScreenMethod) {
        switch way {
        case .apple: Task { await signInWithApple() }
        case .google: Task { await signInWithGoogle() }
        case .github, .x, .claude, .chatgpt:
            if let provider = way.provider {
                Task { await signInWithProvider(provider) }
            }
        case .passkey: Task { await signInWithPasskey() }
        // Email has no button: its field is on the screen.
        case .magicLink, .password: break
        case .agent: connectAgent()
        }
    }
}

// ClassicSwitcher is the line in the classic card's footer band that
// changes between the Sign in and the Sign up view.
struct ClassicSwitcher: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        let signUp = viewModel.view == .signUp
        let question = signUp
            ? AuthScreenStrings.footerHaveAccount
            : (style.appName.isEmpty
                ? AuthScreenStrings.footerNoAccount : String(format: AuthScreenStrings.newTo, style.appName))
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 5) { parts(question, signUp: signUp) }
            VStack(spacing: 2) { parts(question, signUp: signUp) }
        }
        .disabled(viewModel.isBusy)
    }

    @ViewBuilder
    private func parts(_ question: String, signUp: Bool) -> some View {
        Text(question)
            .font(style.font(14))
            .foregroundStyle(style.palette.muted)
            .lineLimit(1)
        TextLink(
            signUp ? AuthScreenStrings.footerSignIn : AuthScreenStrings.createAccountLink,
            identifier: "auth.switch", font: style.font(14, .medium)
        ) {
            viewModel.show(signUp ? .signIn : .signUp)
        }
    }
}

// MARK: - The password step

// PasswordStepView asks for the password of the address typed on the
// step before. It is always a step of its own.
struct PasswordStepView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    @State private var password = ""
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
    }

    private var address: String {
        viewModel.email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        StepFrame(
            icon: style.isSimple ? .logo : .glyph(.lock),
            title: AuthScreenStrings.passwordTitle,
            sub: Text(address),
            classicTitle: AuthScreenStrings.passwordTitleClassic,
            leave: viewModel.leave(in: style.layout, step: "password"),
            identifier: "auth.passwordStep"
        ) {
            StepField(
                label: AuthScreenStrings.fieldPassword,
                text: $password,
                kind: .password,
                invalid: viewModel.entryProblem == .missingPassword,
                busy: viewModel.activity == .password,
                error: message,
                buttonTitle: AuthScreenStrings.passwordButton,
                identifier: "auth.password",
                onSubmit: submit)
                .padding(.top, style.isCircles ? 0 : 22)
            if viewModel.offersEmailCode {
                TextLink(AuthScreenStrings.emailCodeInstead, identifier: "auth.emailCodeInstead") {
                    Task { await viewModel.continueWithEmail() }
                }
                .frame(maxWidth: style.isCircles ? nil : .infinity)
                .padding(.top, style.isCircles ? 12 : 16)
                .disabled(viewModel.isBusy)
            }
        }
    }

    private var message: String? {
        if viewModel.entryProblem == .missingPassword { return AuthScreenStrings.errorMissingPassword }
        return viewModel.error?.errorDescription
    }

    private func submit() {
        let password = self.password
        Task { await viewModel.submitPassword(password) }
    }
}

// MARK: - The emailed code

struct EmailCodeView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let entry: EmailCodeEntry
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, entry: EmailCodeEntry) {
        self.viewModel = viewModel
        self.entry = entry
    }

    // The field's text lives in the view model, which cleans it and
    // decides when to send it; nothing here reacts to its changes.
    private var code: Binding<String> {
        Binding(get: { viewModel.code }, set: { viewModel.codeChanged(to: $0) })
    }

    private var expired: Bool { entry.phase == .expired }
    @Environment(\.verticalSizeClass) private var height
    private var checking: Bool { viewModel.activity == .code }
    private var sending: Bool { viewModel.activity == .resend }
    private var whole: Bool { viewModel.code.count == CodeSlots.length }

    var body: some View {
        StepFrame(
            icon: style.isSimple ? .logo : .glyph(.mail),
            title: expired
                ? AuthScreenStrings.codeExpiredTitle
                : (style.isSimple ? AuthScreenStrings.codeTitle : AuthScreenStrings.codeTitleShort),
            sub: sub(short: !style.isSimple),
            subLink: style.isSimple ? nil : resend,
            classicTitle: expired ? AuthScreenStrings.codeExpiredTitle : AuthScreenStrings.codeTitle,
            classicSub: sub(short: false),
            leave: viewModel.leave(in: style.layout, step: "code"),
            identifier: "auth.code"
        ) {
            if style.isSimple {
                simple
            } else if style.isCircles {
                circles
            } else {
                classic
            }
        }
    }

    // In circles the line under the title is followed by the link that
    // sends a new code (on a line of its own where the two do not fit
    // side by side); in classic by "Change", and the link to send a new
    // code is under the button.
    private func sub(short: Bool) -> Text {
        if expired {
            return WindowText.filled(AuthScreenStrings.codeExpiredSub, entry.email, ink: style.palette.ink)
        }
        if short {
            let sent = String(
                format: entry.resent ? AuthScreenStrings.codeNewSentTo : AuthScreenStrings.codeSentTo, entry.email)
            return Text(sending ? sent + " \u{00B7} " + AuthScreenStrings.codeSending : sent)
        }
        return Text(String(
            format: entry.resent ? AuthScreenStrings.codeNewSentToLong : AuthScreenStrings.codeSentToLong,
            entry.email))
    }

    // resend is the circles layout's "Send a new code" beside the line
    // under the title. An expired code has the main button for it.
    private var resend: StepLink? {
        guard !expired, !sending else { return nil }
        return StepLink(
            title: AuthScreenStrings.codeResend, identifier: "auth.code.resend", enabled: !viewModel.isBusy,
            action: { Task { await viewModel.resendCode() } })
    }

    private var message: String? {
        if entry.phase == .wrong { return AuthScreenStrings.codeWrong }
        return viewModel.error?.errorDescription
    }

    // hint is where else to look for the email, once the step has waited
    // a while with nothing typed.
    private var hint: String? {
        guard entry.showsMailHint, entry.phase == .entering, message == nil else { return nil }
        switch entry.mailService {
        case "icloud":
            return style.appName.isEmpty
                ? AuthScreenStrings.codeHintICloudPlain
                : String(format: AuthScreenStrings.codeHintICloud, style.appName)
        case "gmail": return AuthScreenStrings.codeHintGmail
        default: return AuthScreenStrings.codeHintOther
        }
    }

    private var slots: some View {
        CodeSlots(
            code: code,
            look: expired ? .off : (entry.phase == .wrong ? .wrong : .normal),
            onSubmit: { Task { await viewModel.submitCode() } })
    }

    @ViewBuilder
    private var circles: some View {
        if let message {
            ErrorLine(message)
                .padding(.bottom, 10)
        }
        if let hint {
            HintLine(hint)
                .padding(.bottom, 10)
        }
        if expired {
            MainButton(
                title: sending ? AuthScreenStrings.codeSending : AuthScreenStrings.codeResend,
                busy: sending, identifier: "auth.primary"
            ) { Task { await viewModel.resendCode() } }
        } else if style.compact {
            // The six digits take the phone card's whole width; the
            // button is under them. Its room is kept, as the arrow's is,
            // but not on a phone on its side, where the keyboard leaves
            // no room to keep.
            VStack(spacing: 12) {
                slots
                    .frame(maxWidth: .infinity, alignment: .leading)
                if whole || checking || height != .compact {
                    MainButton(
                        title: checking ? AuthScreenStrings.codeChecking : AuthScreenStrings.continueButton,
                        busy: checking, dimmed: sending, identifier: "auth.primary"
                    ) { Task { await viewModel.submitCode() } }
                    .opacity(whole || checking ? 1 : 0)
                    .disabled(sending || !(whole || checking))
                    .accessibilityHidden(!(whole || checking))
                }
            }
        } else {
            HStack(spacing: 10) {
                slots
                    .layoutPriority(1)
                Spacer(minLength: 0)
                // The whole code goes by itself as the sixth digit is
                // typed; the arrow is for the times it did not (the
                // same digits again, a request that failed).
                ArrowButton(busy: checking, dimmed: sending, label: AuthScreenStrings.continueButton) {
                    Task { await viewModel.submitCode() }
                }
                // Its room is kept, so the circles do not move as it
                // comes.
                .opacity(whole || checking ? 1 : 0)
                .disabled(!(whole || checking))
                .accessibilityHidden(!(whole || checking))
            }
        }
    }

    // simple: the code, Google for a Gmail address, and the link that
    // sends a new code. The whole code goes by itself; the button comes
    // only where it did not (a request that failed, the refused code typed
    // again), as nothing else on the screen would send it.
    private var simple: some View {
        VStack(spacing: 14) {
            if let message {
                ErrorLine(message)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let hint {
                HintLine(hint)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if expired {
                MainButton(
                    title: sending ? AuthScreenStrings.codeSending : AuthScreenStrings.codeResend,
                    busy: sending, identifier: "auth.primary"
                ) { Task { await viewModel.resendCode() } }
            } else {
                slots
                    .frame(maxWidth: .infinity, alignment: .leading)
                if viewModel.codeNeedsButton {
                    MainButton(title: AuthScreenStrings.continueButton, identifier: "auth.primary") {
                        Task { await viewModel.submitCode() }
                    }
                }
            }
            if viewModel.offersGoogle(entry, in: style.layout) {
                WayButton(
                    way: .google, title: FirstView.fullName(.google), busy: viewModel.isBusy(with: .google),
                    identifier: "auth.code.google"
                ) { Task { await viewModel.signInWithGoogleInstead() } }
                .disabled(viewModel.isBusy)
            }
            if !expired {
                if checking || sending {
                    // In the link's place, so that nothing moves.
                    HStack(spacing: 8) {
                        WindowSpinner(color: style.palette.muted, size: 14)
                        Text(checking ? AuthScreenStrings.codeChecking : AuthScreenStrings.codeSending)
                            .font(style.linkFont)
                            .foregroundStyle(style.palette.muted)
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.top, 6)
                } else {
                    TextLink(AuthScreenStrings.codeResend, identifier: "auth.code.resend") {
                        Task { await viewModel.resendCode() }
                    }
                    .padding(.top, 6)
                    .disabled(viewModel.isBusy)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var classic: some View {
        Text(AuthScreenStrings.codeLabel)
            .font(style.fieldLabel)
            .foregroundStyle(style.palette.ink)
            .padding(.top, 22)
            .accessibilityHidden(true)
        slots
            .padding(.top, 7)
        if let message {
            ErrorLine(message)
                .padding(.top, 10)
        }
        if let hint {
            HintLine(hint)
                .padding(.top, 10)
        }
        if expired {
            MainButton(
                title: sending ? AuthScreenStrings.codeSending : AuthScreenStrings.codeResend,
                busy: sending, identifier: "auth.primary"
            ) { Task { await viewModel.resendCode() } }
            .padding(.top, 16)
        } else {
            MainButton(
                title: checking ? AuthScreenStrings.codeChecking : AuthScreenStrings.continueButton,
                busy: checking, dimmed: !whole || sending, identifier: "auth.primary"
            ) { Task { await viewModel.submitCode() } }
            .padding(.top, 16)
            TextLink(
                sending ? AuthScreenStrings.codeSending : AuthScreenStrings.codeResend,
                identifier: "auth.code.resend"
            ) { Task { await viewModel.resendCode() } }
            .frame(maxWidth: .infinity)
            .padding(.top, 16)
            .disabled(viewModel.isBusy)
        }
    }
}

// MARK: - No account for the address

// NoAccountView follows a right code for an address that has no
// account: it asks whether to make one. Whoever is finding the account
// they have is told so instead, and tries another address.
struct NoAccountView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let entry: EmailCodeEntry
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, entry: EmailCodeEntry) {
        self.viewModel = viewModel
        self.entry = entry
    }

    // createButton makes the account, on this step and on the same
    // question after Apple, Google or a provider. It agrees to the terms:
    // not by a Return meant for the code or the field.
    static func createButton(busy: Bool, action: @escaping () -> Void) -> MainButton {
        MainButton(
            title: AuthScreenStrings.createAccount, busy: busy, takesReturn: false, identifier: "auth.primary",
            action: action)
    }

    // title heads this step, and the same question after Apple, Google
    // or a provider.
    static func title(appName: String) -> String {
        appName.isEmpty
            ? AuthScreenStrings.noAccountTitle : String(format: AuthScreenStrings.noAccountTitleNamed, appName)
    }

    var body: some View {
        StepFrame(
            icon: style.isSimple ? .logo : .glyph(.symbol("person.badge.plus")),
            title: entry.findsAccount
                ? AuthScreenStrings.identityFindTitle : NoAccountView.title(appName: style.appName),
            sub: WindowText.filled(AuthScreenStrings.noAccountSub, entry.email, ink: style.palette.ink),
            leave: viewModel.leave(in: style.layout, step: "noAccount"),
            identifier: "auth.noAccount"
        ) {
            if let message = viewModel.error?.errorDescription {
                ErrorLine(message)
                    .padding(.top, 16)
            }
        } bottom: {
            if entry.findsAccount {
                MainButton(
                    title: AuthScreenStrings.identityFindAnother, takesReturn: false, identifier: "auth.primary"
                ) { viewModel.goBack() }
                .padding(.top, style.isCircles ? 0 : 24)
            } else {
                create
            }
        }
    }

    @ViewBuilder
    private var create: some View {
        NoAccountView.createButton(busy: viewModel.activity == .code || viewModel.activity == .resend) {
            Task { await viewModel.createAccount() }
        }
        .padding(.top, style.isCircles ? 0 : 24)
        if let terms = viewModel.terms {
            AgreesLine(terms: terms).padding(.top, 12)
        }
        // Classic draws the step's leave as this link itself.
        if style.isCircles {
            TextLink(AuthScreenStrings.useAnotherEmail, identifier: "auth.noAccount.anotherEmail") {
                viewModel.goBack()
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .disabled(viewModel.isBusy)
        }
    }
}

// MARK: - The terms step

struct TermsStepView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let prompt: TermsPrompt
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, prompt: TermsPrompt) {
        self.viewModel = viewModel
        self.prompt = prompt
    }

    private var sub: String {
        if prompt.newAccount { return AuthScreenStrings.termsNewSub }
        return style.appName.isEmpty
            ? AuthScreenStrings.termsUpdatedSub
            : String(format: AuthScreenStrings.termsUpdatedSubNamed, style.appName)
    }

    var body: some View {
        StepFrame(
            icon: .logo,
            title: prompt.newAccount ? AuthScreenStrings.termsNewTitle : AuthScreenStrings.termsUpdatedTitle,
            sub: Text(sub),
            leave: viewModel.leave(in: style.layout, step: "terms"),
            identifier: "auth.terms"
        ) {
            if prompt.phase == .timedOut {
                ErrorLine(AuthScreenStrings.termsTimedOut)
                    .padding(.top, style.isCircles ? 16 : 22)
            } else {
                TermsRow(
                    ticked: Binding(get: { prompt.ticked }, set: { viewModel.setTermsTicked($0) }),
                    terms: prompt.terms
                )
                .padding(.top, style.isCircles ? 16 : 22)
                .disabled(viewModel.isBusy)
                if let message {
                    ErrorLine(message)
                        .padding(.top, 10)
                }
            }
        } bottom: {
            if prompt.phase == .timedOut {
                MainButton(title: AuthScreenStrings.termsStartAgain, identifier: "auth.primary") {
                    viewModel.leaveTerms()
                }
                .padding(.top, style.isCircles ? 0 : 20)
            } else {
                MainButton(
                    title: AuthScreenStrings.termsAgreeButton,
                    busy: viewModel.activity == .terms,
                    dimmed: !prompt.ticked,
                    identifier: "auth.primary"
                ) { Task { await viewModel.agreeToTerms() } }
                .padding(.top, style.isCircles ? 0 : 20)
            }
        }
    }

    private var message: String? {
        if let error = viewModel.error { return error.errorDescription }
        return prompt.phase == .changed ? AuthScreenStrings.termsChanged : nil
    }
}

// MARK: - The authenticator code

struct SecondFactorView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    // After the code the system asks for the passkey once more.
    private let passkeyAgain: Bool
    @State private var code = ""
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, passkeyAgain: Bool) {
        self.viewModel = viewModel
        self.passkeyAgain = passkeyAgain
    }

    var body: some View {
        StepFrame(
            icon: .glyph(.symbol("lock.shield")),
            title: AuthScreenStrings.mfaPromptTitle,
            sub: Text(passkeyAgain ? AuthScreenStrings.mfaPromptPasskeyBody : AuthScreenStrings.mfaPromptBody),
            leave: viewModel.leave(in: style.layout, step: "mfa"),
            identifier: "auth.totp"
        ) {
            StepField(
                label: AuthScreenStrings.mfaCodeField, text: $code, kind: .oneTimeCode,
                invalid: viewModel.error == .mfaInvalid,
                busy: viewModel.activity == .mfa,
                dimmed: trimmed.count < 6,
                error: viewModel.error?.errorDescription,
                buttonTitle: AuthScreenStrings.continueButton,
                identifier: "auth.totp.code", onSubmit: submit)
                .padding(.top, style.isCircles ? 0 : 22)
        }
    }

    private var trimmed: String { code.filter { !$0.isWhitespace } }

    private func submit() {
        let code = trimmed
        guard code.count >= 6 else { return }
        Task { await viewModel.submitMFA(code: code) }
    }
}

// MARK: - Restoring a deleted account

struct RestoreView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        StepFrame(
            icon: .glyph(.symbol("arrow.uturn.backward")),
            title: AuthScreenStrings.restoreTitle,
            sub: Text(AuthScreenStrings.restoreSub),
            leave: viewModel.leave(in: style.layout, step: "restore"),
            identifier: "auth.restore"
        ) {
            if let message = viewModel.error?.errorDescription {
                ErrorLine(message)
                    .padding(.top, style.isCircles ? 0 : 16)
                    .padding(.bottom, style.isCircles ? 10 : 0)
            }
            MainButton(
                title: AuthScreenStrings.restoreButton,
                busy: viewModel.activity == .restore,
                identifier: "auth.primary"
            ) { Task { await viewModel.restoreAccount() } }
            .padding(.top, style.isCircles ? 0 : 24)
        }
    }
}

// MARK: - Signed in

// SignedInView says the sign-in worked. An app that closes the window
// from onComplete never shows it for longer than the closing takes.
struct SignedInView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        let address = viewModel.email.trimmingCharacters(in: .whitespacesAndNewlines)
        StepFrame(
            icon: .done,
            title: AuthScreenStrings.signedInTitle,
            sub: address.isEmpty ? nil : Text(address),
            classicMark: .done,
            identifier: "auth.signedIn"
        ) {
            // The app has heard onComplete and closes the window; Done
            // is for a window whose presenter can close it meanwhile.
            if viewModel.canCloseSignedIn {
                MainButton(title: AuthScreenStrings.doneButton, identifier: "auth.primary") {
                    viewModel.closeSignedIn()
                }
                .padding(.top, style.isCircles ? 0 : 24)
            }
        }
    }
}

// MARK: - Setting up an authenticator

struct EnrolView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let enrolment: AuthScreenViewModel.TOTPEnrolmentArtefacts
    @State private var code = ""
    @ScaledMetric(relativeTo: .body) private var qrSide: CGFloat = 148
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, enrolment: AuthScreenViewModel.TOTPEnrolmentArtefacts) {
        self.viewModel = viewModel
        self.enrolment = enrolment
    }

    var body: some View {
        StepFrame(
            icon: .glyph(.symbol("qrcode")),
            title: AuthScreenStrings.mfaEnrolTitle,
            sub: Text(AuthScreenStrings.mfaEnrolBody),
            leave: viewModel.closeLeave,
            identifier: "auth.totp"
        ) {
            HStack(alignment: .top, spacing: 14) {
                qr
                    .frame(width: qrSide, height: qrSide)
                    .accessibilityLabel(AuthScreenStrings.mfaQrAccessibility)
                VStack(alignment: .leading, spacing: 4) {
                    Text(AuthScreenStrings.mfaEnrolKey)
                        .font(style.fieldLabel)
                        .foregroundStyle(style.palette.muted)
                    Text(enrolment.secretBase32)
                        .font(.system(size: style.scaled(13), weight: .regular, design: .monospaced))
                        .foregroundStyle(style.palette.ink)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("auth.totp.secret")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 16)
            .padding(.bottom, style.isCircles ? 2 : 0)
        } bottom: {
            StepField(
                label: AuthScreenStrings.mfaCodeField, text: $code, kind: .oneTimeCode,
                placeholder: style.isCircles ? AuthScreenStrings.mfaCodeField : "",
                invalid: viewModel.error != nil,
                busy: viewModel.activity == .enrol,
                dimmed: trimmed.count < 6,
                error: viewModel.error?.errorDescription,
                buttonTitle: AuthScreenStrings.mfaEnrolFinishButton,
                identifier: "auth.totp.code", onSubmit: submit)
                .padding(.top, style.isCircles ? 0 : 20)
        }
    }

    private var trimmed: String { code.filter { !$0.isWhitespace } }

    private func submit() {
        let code = trimmed
        guard code.count >= 6 else { return }
        Task { await viewModel.finishTOTPEnrolment(code: code) }
    }

    @ViewBuilder
    private var qr: some View {
        if let image = EnrolView.image(base64: enrolment.qrCodePngBase64) {
            // On white whatever the appearance: a QR code needs its
            // quiet zone to scan.
            image
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .padding(8)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(style.palette.fill)
        }
    }

    static func image(base64: String) -> Image? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        #if canImport(UIKit)
        return UIImage(data: data).map { Image(uiImage: $0) }
        #elseif canImport(AppKit)
        return NSImage(data: data).map { Image(nsImage: $0) }
        #else
        return nil
        #endif
    }
}

// EnrolStartView is the moment before the QR code arrives, and where a
// failure to fetch it is said.
struct EnrolStartView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
    }

    var body: some View {
        StepFrame(
            icon: .glyph(.symbol("qrcode")),
            title: AuthScreenStrings.mfaEnrolTitle,
            sub: Text(AuthScreenStrings.mfaEnrolBody),
            leave: viewModel.closeLeave,
            identifier: "auth.totp.start"
        ) {
            if let message = viewModel.error?.errorDescription {
                ErrorLine(message)
                    .padding(.top, style.isCircles ? 0 : 20)
                    .padding(.bottom, style.isCircles ? 10 : 0)
                MainButton(title: AuthScreenStrings.tryAgain, identifier: "auth.primary") {
                    Task { await viewModel.beginTOTPEnrolment() }
                }
                .padding(.top, style.isCircles ? 0 : 16)
            } else {
                WindowSpinner(color: style.palette.muted)
                    .padding(.top, style.isCircles ? 0 : 26)
            }
        }
    }
}

// RecoveryCodesView shows the recovery codes once; "Done" finishes the
// window (AuthScreenViewModel.finishEnrolment).
struct RecoveryCodesView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let codes: [String]
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, codes: [String]) {
        self.viewModel = viewModel
        self.codes = codes
    }

    var body: some View {
        StepFrame(
            icon: .glyph(.key),
            title: AuthScreenStrings.recoveryCodesHeadline,
            sub: Text(AuthScreenStrings.recoveryCodesBody),
            identifier: "auth.totp.recoveryCodes"
        ) {
            LazyVGrid(
                columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                alignment: .leading, spacing: 8
            ) {
                ForEach(codes, id: \.self) { code in
                    Text(code)
                        .font(.system(size: style.scaled(14), weight: .medium, design: .monospaced))
                        .foregroundStyle(style.palette.ink)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("auth.totp.recoveryCode")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .background {
                if style.isCircles {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).fill(style.palette.fill)
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(style.palette.hairline, lineWidth: 1)
                }
            }
            .padding(.top, style.isCircles ? 16 : 22)
        } bottom: {
            MainButton(title: AuthScreenStrings.doneButton, identifier: "auth.primary") {
                viewModel.finishEnrolment()
            }
            .padding(.top, style.isCircles ? 0 : 20)
        }
    }
}

#endif
