import Foundation
#if canImport(SwiftUI)
import SwiftUI

// The three steps of connecting an AI agent, as the hosted page
// /ui/connect draws them: the agent's code, the approval, the outcome.
// The view model decides everything; these only draw its state.

// MARK: - The agent's code

struct AgentCodeView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    private var style = WindowStyle()
    @State private var copied = false

    init(viewModel: AuthScreenViewModel) {
        self.viewModel = viewModel
    }

    // The field's text lives in the view model, which cleans it.
    private var code: Binding<String> {
        Binding(get: { viewModel.agentCode.formatted }, set: { viewModel.agentCodeChanged(to: $0) })
    }

    private var checking: Bool { viewModel.activity == .agent }

    var body: some View {
        StepFrame(
            icon: .glyph(.agent),
            title: AuthScreenStrings.agentTitle,
            sub: Text(AuthScreenStrings.agentSub),
            leave: viewModel.leave(in: style.layout, step: "agentCode"),
            identifier: "auth.agent.code"
        ) {
            if style.isCircles, let address = viewModel.agentDocURL {
                noCodeLine(address)
                    .padding(.top, 16)
            }
        } bottom: {
            if style.isCircles {
                circles
            } else {
                classic
            }
        }
    }

    @ViewBuilder
    private var circles: some View {
        if let message = viewModel.error?.errorDescription {
            ErrorLine(message)
                .padding(.bottom, 10)
        }
        if style.isSimple {
            // The full-width button every field of simple has under it.
            VStack(alignment: .leading, spacing: 12) {
                input
                continueButton()
            }
        } else {
            besideTheCode
        }
    }

    private func continueButton(height: CGFloat? = nil) -> some View {
        MainButton(
            title: checking ? AuthScreenStrings.codeChecking : AuthScreenStrings.continueButton,
            busy: checking, dimmed: !viewModel.agentCode.isComplete,
            height: height, identifier: "auth.primary", action: submit)
    }

    private var besideTheCode: some View {
        HStack(spacing: style.compact ? 8 : 12) {
            input
                .layoutPriority(1)
            if style.compact {
                Spacer(minLength: 0)
                ArrowButton(
                    size: 44, busy: checking, dimmed: !viewModel.agentCode.isComplete,
                    label: AuthScreenStrings.continueButton, action: submit)
            } else {
                continueButton(height: style.scaled(44))
            }
        }
    }

    @ViewBuilder
    private var classic: some View {
        Text(AuthScreenStrings.agentCodeLabel)
            .font(style.fieldLabel)
            .foregroundStyle(style.palette.ink)
            .padding(.top, 22)
            .accessibilityHidden(true)
        input
            .padding(.top, 7)
        if let message = viewModel.error?.errorDescription {
            ErrorLine(message)
                .padding(.top, 10)
        }
        continueButton()
            .padding(.top, 16)
        if let address = viewModel.agentDocURL {
            noCodeBox(address)
                .padding(.top, 20)
        }
    }

    private var input: some View {
        AgentCodeInput(
            code: code,
            letters: viewModel.agentCode.letters,
            invalid: viewModel.error == .agentUserCodeInvalid,
            onSubmit: submit)
    }

    // "No code yet?": the address a person gives their agent, which
    // then asks for a code, and the button that copies it. Side by
    // side where they fit, else the button on a line of its own.
    private func noCodeLine(_ address: String) -> some View {
        let words = (Text(AuthScreenStrings.agentNoCodeInline + " ")
            + Text(AgentCodeView.shown(address)).foregroundColor(style.palette.ink).fontWeight(.medium))
            .font(style.small)
            .foregroundStyle(style.palette.muted)
            .accessibilityIdentifier("auth.agent.doc")
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                words.lineLimit(1)
                Text("\u{00B7}")
                    .font(style.small)
                    .foregroundStyle(style.palette.muted)
                    .accessibilityHidden(true)
                copyLink
            }
            VStack(alignment: .leading, spacing: 2) {
                words.fixedSize(horizontal: false, vertical: true)
                copyLink
            }
        }
    }

    private var copyLink: some View {
        TextLink(
            copied ? AuthScreenStrings.agentCopied : AuthScreenStrings.agentCopy,
            identifier: "auth.agent.doc.copy", font: style.small.weight(.medium), action: copy)
            .accessibilityLabel(copied ? AuthScreenStrings.agentCopied : AuthScreenStrings.agentCopyAccessibility)
    }

    private func noCodeBox(_ address: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(AuthScreenStrings.agentNoCodeBox)
                .font(style.font(14))
                .foregroundStyle(style.palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .firstTextBaseline) {
                Text(AgentCodeView.shown(address))
                    .font(style.font(15, .medium))
                    .foregroundStyle(style.palette.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("auth.agent.doc")
                Spacer(minLength: 8)
                TextLink(
                    copied ? AuthScreenStrings.agentCopied : AuthScreenStrings.agentCopy,
                    identifier: "auth.agent.doc.copy", action: copy)
                    .accessibilityLabel(
                        copied ? AuthScreenStrings.agentCopied : AuthScreenStrings.agentCopyAccessibility)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style.palette.hairline, lineWidth: 1)
        }
    }

    // shown is the address as the window writes it: without the
    // scheme. Copy gives the whole address.
    static func shown(_ address: String) -> String {
        for scheme in ["https://", "http://"] where address.hasPrefix(scheme) {
            return String(address.dropFirst(scheme.count))
        }
        return address
    }

    private func copy() {
        guard let address = viewModel.agentDocURL else { return }
        Pasteboard.copy(address)
        copied = true
        AccessibilityNotification.Announcement(AuthScreenStrings.agentCopied).post()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    private func submit() {
        Task { await viewModel.continueWithAgentCode() }
    }
}

// AgentCodeInput is the agent's code: eight letters, shown as
// XXXX-XXXX. In circles it is eight small circles in two groups of
// four over one text field; in classic, one outlined field. It draws
// the binding's text and cleans nothing: the binding's owner does.
struct AgentCodeInput: View {
    @Binding var code: String
    // letters are the code's letters, for the circles and for
    // VoiceOver to spell.
    let letters: String
    var invalid: Bool = false
    var onSubmit: () -> Void = {}
    private var style = WindowStyle()
    @FocusState private var focused: Bool

    // The field is never disabled while the code is looked up: it
    // would give up the keyboard. What is typed meanwhile is dropped
    // by the binding's owner.
    init(code: Binding<String>, letters: String, invalid: Bool = false, onSubmit: @escaping () -> Void = {}) {
        self._code = code
        self.letters = letters
        self.invalid = invalid
        self.onSubmit = onSubmit
    }

    var body: some View {
        Group {
            if style.isCircles {
                slots
                    .accessibilityHidden(true)
                    .frame(minHeight: WindowStyle.minTap)
                    .overlay {
                        field
                            .foregroundStyle(Color.clear)
                            .tint(Color.clear)
                            #if os(macOS)
                            .opacity(0.02)
                            #endif
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
            } else {
                ZStack(alignment: .leading) {
                    if code.isEmpty {
                        Text(AuthScreenStrings.agentCodePlaceholder)
                            .font(style.input)
                            .tracking(3)
                            .foregroundStyle(style.palette.faint)
                            .accessibilityHidden(true)
                    }
                    field
                        .tracking(3)
                        .foregroundStyle(style.palette.ink)
                        .tint(style.link)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: max(style.fieldHeight, WindowStyle.minTap))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(
                        invalid ? style.palette.error : (focused ? style.focusRing : style.palette.hairline),
                        lineWidth: focused || invalid ? 1.5 : 1)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        // A whole code is already there when the app passed one in, or
        // after a sign-in: the keyboard stays down, and on a Mac the
        // code is not selected for the next key to replace.
        .onAppear { focused = letters.count < AgentUserCode.length }
    }

    private var field: some View {
        TextField("", text: $code)
            .textFieldStyle(.plain)
            .autocorrectionDisabled(true)
            #if canImport(UIKit)
            .textInputAutocapitalization(.characters)
            .keyboardType(.asciiCapable)
            .submitLabel(.continue)
            #endif
            .font(style.input)
            .focused($focused)
            .onSubmit(onSubmit)
            .accessibilityLabel(AuthScreenStrings.agentCodeAccessibility)
            .accessibilityValue(letters.map(String.init).joined(separator: " "))
            .accessibilityIdentifier("auth.agent.code.field")
    }

    private var slots: some View {
        let gap: CGFloat = style.compact ? 4 : 5
        return HStack(spacing: gap + (style.compact ? 6 : 10)) {
            ForEach(0..<2, id: \.self) { group in
                HStack(spacing: gap) {
                    ForEach(0..<4, id: \.self) { place in
                        slot(group * 4 + place)
                    }
                }
            }
        }
    }

    private func slot(_ index: Int) -> some View {
        let typed = Array(letters)
        let side = style.scaled(style.compact ? 28 : 30)
        let active = index == typed.count && focused
        return Circle()
            .fill(style.palette.fill)
            .overlay {
                Text(index < typed.count ? String(typed[index]) : " ")
                    .font(style.font(style.compact ? 13 : 14, .semibold))
                    .foregroundStyle(invalid ? style.palette.error : style.palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .overlay {
                Circle().strokeBorder(
                    invalid ? style.palette.error : (active ? style.focusRing : Color.clear), lineWidth: 1.5)
            }
            .frame(minWidth: 18, maxWidth: side, minHeight: 18, maxHeight: side)
            .aspectRatio(1, contentMode: .fit)
    }
}

// MARK: - The approval

// AgentApprovalView asks whether the agent may use the account. It is
// laid out as a consent screen: the agent's mark and the app's, “name”
// would like to access your account, what it asks for, Deny and Allow
// side by side. Every permission starts on and can be turned off,
// except a required one. "Switch account" asks before it signs the
// person out.
struct AgentApprovalView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let approval: AgentApproval
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, approval: AgentApproval) {
        self.viewModel = viewModel
        self.approval = approval
    }

    // The name is in quotes: it is the agent's claim, and a name such
    // as "your bank" must not read as the window's own words.
    private var title: String {
        style.appName.isEmpty
            ? String(format: AuthScreenStrings.agentAccessTitle, approval.name)
            : String(format: AuthScreenStrings.agentAccessTitleNamed, approval.name, style.appName)
    }

    private var close: StepLeave? { viewModel.leave(in: style.layout, step: "agentApproval") }

    var body: some View {
        Group {
            if style.isCircles {
                circles
            } else {
                classic
            }
        }
        .accessibilityIdentifier("auth.agent.approval")
    }

    // MARK: circles

    private var circles: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                marks(size: 40)
                Spacer(minLength: 8)
                if let close {
                    RoundButton(
                        .close, label: close.title, identifier: "auth.cancel", cancels: true, action: close.action)
                        .disabled(viewModel.isBusy)
                }
            }
            titleText(size: 19)
                .padding(.top, 14)
            Text(AuthScreenStrings.agentApproveSub)
                .font(style.font(14))
                .foregroundStyle(style.palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            FlowRow(spacing: 8, lineSpacing: 8) {
                ForEach(Array(approval.tools.enumerated()), id: \.offset) { _, tool in
                    chip(tool)
                }
            }
            .padding(.top, 12)
            .disabled(viewModel.isBusy)
            claim
                .font(style.font(12))
                .padding(.top, 10)
            if let message {
                ErrorLine(message)
                    .padding(.top, 10)
            }
            Spacer(minLength: 12)
            if viewModel.agentSwitchAsked {
                switchQuestion
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        account
                        Spacer(minLength: 0)
                        answers(width: 96)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        account
                        HStack(spacing: 10) { answers(width: nil) }
                    }
                }
            }
        }
    }

    // account is who is signed in. Tapping it is "Switch account".
    @ViewBuilder
    private var account: some View {
        if let email = approval.account, !email.isEmpty {
            Button {
                viewModel.askSwitchAccount()
            } label: {
                Text(email)
                    .font(style.font(13))
                    .underline()
                    .foregroundStyle(style.palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(minHeight: WindowStyle.minTap)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressDim())
            .disabled(viewModel.isBusy)
            .accessibilityLabel(String(format: AuthScreenStrings.agentSignedInAs, email))
            .accessibilityHint(AuthScreenStrings.agentSwitchAccount)
            .accessibilityIdentifier("auth.agent.account")
        }
    }

    // switchQuestion takes the place of Deny and Allow after "Switch
    // account": answering as someone else signs this account out of
    // the app, so the person is asked first.
    private var switchQuestion: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                switchWords
                Spacer(minLength: 0)
                switchAnswers(width: 96)
            }
            VStack(alignment: .leading, spacing: 10) {
                switchWords
                HStack(spacing: 10) { switchAnswers(width: nil) }
            }
        }
    }

    private var switchWords: some View {
        Text(AuthScreenStrings.agentSwitchQuestion)
            .font(style.font(13))
            .foregroundStyle(style.palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("auth.agent.switch.question")
    }

    @ViewBuilder
    private func switchAnswers(width: CGFloat?) -> some View {
        MainButton(
            title: AuthScreenStrings.cancel, dimmed: viewModel.isBusy, secondary: true, takesReturn: false,
            width: width, height: style.scaled(style.isCircles ? 44 : 46), identifier: "auth.agent.switch.cancel"
        ) { viewModel.cancelSwitchAccount() }
        MainButton(
            title: AuthScreenStrings.agentSwitchSignOut, busy: viewModel.activity == .agent, takesReturn: false,
            width: width, height: style.scaled(style.isCircles ? 44 : 46), identifier: "auth.agent.switch.signOut"
        ) { Task { await viewModel.switchAccountForAgent() } }
    }

    private func chip(_ tool: AgentTool) -> some View {
        let on = approval.isOn(tool)
        return Button {
            viewModel.setAgentTool(tool.pattern, on: !on)
        } label: {
            HStack(spacing: 7) {
                TickMark(on: on, round: true, locked: !approval.canTurnOff(tool), size: 18)
                Text(tool.title)
                    .font(tool.label == nil
                        ? .system(size: style.scaled(13), design: .monospaced) : style.font(14))
                    .foregroundStyle(on ? style.palette.ink : style.palette.muted)
                    .lineLimit(1)
                if tool.required {
                    Text(AuthScreenStrings.agentRequired)
                        .font(style.font(12))
                        .foregroundStyle(style.palette.muted)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .frame(minHeight: style.scaled(32))
            .background(Capsule().fill(style.palette.fill))
            // The chip is 32 tall; its tap target is 44.
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .padding(.vertical, -6)
        .disabled(!approval.canTurnOff(tool))
        .accessibilityLabel(tool.title)
        .accessibilityValue(toolValue(tool, on: on))
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("auth.agent.tool")
    }

    // MARK: classic

    private var classic: some View {
        VStack(alignment: .leading, spacing: 0) {
            ClassicBrand(close: close)
            marks(size: 46)
                .padding(.top, 20)
            titleText(size: 21)
                .padding(.top, 18)
            Text(AuthScreenStrings.agentApproveSub)
                .font(style.font(15))
                .foregroundStyle(style.palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            VStack(spacing: 0) {
                ForEach(Array(approval.tools.enumerated()), id: \.offset) { index, tool in
                    if index > 0 {
                        Rectangle().fill(style.palette.hairline).frame(height: 1)
                    }
                    row(tool)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(style.palette.hairline, lineWidth: 1)
            }
            .padding(.top, 20)
            .disabled(viewModel.isBusy)
            if let message {
                ErrorLine(message)
                    .padding(.top, 12)
            }
            if viewModel.agentSwitchAsked {
                switchWords
                    .padding(.top, 18)
                HStack(spacing: 10) { switchAnswers(width: nil) }
                    .padding(.top, 10)
            } else {
                HStack(spacing: 10) { answers(width: nil) }
                    .padding(.top, 18)
            }
            claim
                .font(style.font(13))
                .padding(.top, 14)
            if let email = approval.account, !email.isEmpty {
                signedIn(email)
                    .padding(.top, 22)
            }
        }
    }

    private func row(_ tool: AgentTool) -> some View {
        let on = approval.isOn(tool)
        return Button {
            viewModel.setAgentTool(tool.pattern, on: !on)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                TickMark(on: on, round: false, locked: !approval.canTurnOff(tool), size: 22)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(tool.title)
                        .font(tool.label == nil
                            ? .system(size: style.scaled(14), design: .monospaced) : style.font(15))
                        .foregroundStyle(style.palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    if tool.required {
                        Text(AuthScreenStrings.agentRequired)
                            .font(style.tag)
                            .foregroundStyle(style.palette.muted)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(style.outline, lineWidth: 1))
                            .fixedSize()
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(minHeight: WindowStyle.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .disabled(!approval.canTurnOff(tool))
        .accessibilityLabel(tool.title)
        .accessibilityValue(toolValue(tool, on: on))
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("auth.agent.tool")
    }

    // signedIn is the band along the card's bottom edge: who is
    // signed in, and the way to answer as someone else.
    private func signedIn(_ email: String) -> some View {
        FooterBand {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 4) { signedInParts(email, dot: true) }
                VStack(spacing: 2) { signedInParts(email, dot: false) }
            }
        }
        .disabled(viewModel.isBusy || viewModel.agentSwitchAsked)
    }

    @ViewBuilder
    private func signedInParts(_ email: String, dot: Bool) -> some View {
        Text(String(format: AuthScreenStrings.agentSignedInAs, email) + (dot ? " \u{00B7}" : ""))
            .font(style.font(13))
            .foregroundStyle(style.palette.muted)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityIdentifier("auth.agent.account")
        TextLink(
            AuthScreenStrings.agentSwitchAccount, identifier: "auth.agent.switchAccount",
            font: style.font(13, .medium)
        ) { viewModel.askSwitchAccount() }
        .fixedSize()
    }

    // MARK: shared

    // marks: the agent's mark, dots, the app's mark.
    private func marks(size: CGFloat) -> some View {
        HStack(spacing: style.isCircles ? 8 : 12) {
            ZStack {
                if style.isCircles {
                    Circle().fill(style.palette.fill)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(style.palette.hairline, lineWidth: 1)
                }
                GlyphIcon(.agent)
                    .frame(width: size * 0.46, height: size * 0.46)
                    .foregroundStyle(style.palette.ink)
            }
            .frame(width: size, height: size)
            if let logo = style.logo {
                Text(style.isCircles ? "\u{00B7}\u{00B7}\u{00B7}" : "\u{00B7}\u{00B7}\u{00B7}\u{00B7}")
                    .font(.system(size: 18, weight: .bold))
                    .tracking(2)
                    .foregroundStyle(style.dark ? style.palette.faint : AuthScreenPalette.hex(0xA9AFB8))
                LogoView(logo, size: size)
            }
        }
        .accessibilityHidden(true)
    }

    private func titleText(size: CGFloat) -> some View {
        Text(title)
            .font(style.font(size, .semibold, title: true))
            .tracking(-0.01 * style.scaled(size))
            .foregroundStyle(style.palette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("auth.title")
    }

    // answers are Deny and Allow, side by side. Return presses
    // neither. With nothing left ticked there is nothing to allow.
    @ViewBuilder
    private func answers(width: CGFloat?) -> some View {
        let buttons = AgentApprovalView.answerButtons(
            allowBusy: viewModel.activity == .agentAllow,
            denyBusy: viewModel.activity == .agentDeny,
            allowDimmed: approval.granted.isEmpty || (viewModel.isBusy && viewModel.activity != .agentAllow),
            denyDimmed: viewModel.isBusy && viewModel.activity != .agentDeny,
            width: width, height: style.scaled(style.isCircles ? 44 : 46),
            allow: { Task { await viewModel.allowAgent() } },
            deny: { Task { await viewModel.denyAgent() } })
        buttons.deny
        if approval.blocked == nil {
            buttons.allow
        }
    }

    // answerButtons makes the two. Neither takes the Return key: a
    // Return held a moment too long on the step before must not give
    // an agent the account.
    static func answerButtons(
        allowBusy: Bool, denyBusy: Bool, allowDimmed: Bool, denyDimmed: Bool, width: CGFloat?, height: CGFloat,
        allow: @escaping () -> Void, deny: @escaping () -> Void
    ) -> (allow: MainButton, deny: MainButton) {
        (
            MainButton(
                title: AuthScreenStrings.agentAllow, busy: allowBusy, dimmed: allowDimmed,
                takesReturn: false, width: width, height: height, identifier: "auth.primary", action: allow),
            MainButton(
                title: AuthScreenStrings.agentDeny, busy: denyBusy, dimmed: denyDimmed,
                secondary: true, takesReturn: false, width: width, height: height,
                identifier: "auth.agent.deny", action: deny)
        )
    }

    private func toolValue(_ tool: AgentTool, on: Bool) -> String {
        if tool.required { return AuthScreenStrings.agentRequired }
        return on ? AuthScreenStrings.agentToolOn : AuthScreenStrings.agentToolOff
    }

    private var message: String? { AgentApprovalView.message(for: approval, error: viewModel.error) }

    // message is the one line the approval says: a refusal, why Allow
    // is not offered, or that the permissions were read again.
    static func message(for approval: AgentApproval, error: AuthError?) -> String? {
        if let error { return error.errorDescription }
        if approval.blocked == .secondFactorNeeded { return AuthScreenStrings.agentSecondFactorNeeded }
        if approval.changed {
            return approval.choosable ? AuthScreenStrings.agentToolsChanged : AuthScreenStrings.agentToolsFixed
        }
        // Ticks locked from the first lookup (which permissions are
        // required could not be read): say why none can be turned off.
        if !approval.choosable, approval.tools.contains(where: { !$0.required }) {
            return AuthScreenStrings.agentToolsFixed
        }
        return nil
    }

    // claim says that the name is only the agent's word, and when and
    // from where it asked.
    private var claim: some View {
        let format = approval.requestedIP == nil
            ? AuthScreenStrings.agentClaimNoAddress : AuthScreenStrings.agentClaim
        return RichText.text(format, [
            Text(approval.name),
            Text(AgentApprovalView.asked(approval.requestedAt, now: Date())),
            Text(approval.requestedIP ?? ""),
        ])
        .foregroundStyle(style.palette.muted)
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("auth.agent.claim")
    }

    // asked says how long ago the agent asked, in words. A clock that
    // disagrees with the server's reads as "just now".
    static func asked(_ at: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(at) / 60)
        switch minutes {
        case ..<1: return AuthScreenStrings.agentAskedNow
        case 1: return AuthScreenStrings.agentAskedMinute
        default: return String(format: AuthScreenStrings.agentAskedMinutes, minutes)
        }
    }

}

// RichText fills a format's numbered places (%1$@, %2$@ …) with
// pieces of text, so a translation may move them. A numbered place
// there is no piece for (an app's own wording written for an older
// version with more places) is left out, never printed raw.
enum RichText {
    // Piece is a part of the format: words as written, or the place
    // of a numbered piece.
    enum Piece: Equatable {
        case words(String)
        case place(Int)
    }

    static func pieces(_ format: String) -> [Piece] {
        var out: [Piece] = []
        var rest = Substring(format)
        while let percent = rest.firstIndex(of: "%") {
            let after = rest[rest.index(after: percent)...]
            let digits = after.prefix { $0.isNumber }
            let tail = after.dropFirst(digits.count)
            if let n = Int(digits), tail.hasPrefix("$@") {
                out.append(.words(String(rest[..<percent])))
                out.append(.place(n))
                rest = tail.dropFirst(2)
            } else {
                out.append(.words(String(rest[...percent])))
                rest = after
            }
        }
        out.append(.words(String(rest)))
        return out
    }

    static func text(_ format: String, _ parts: [Text]) -> Text {
        pieces(format).reduce(Text("")) { out, piece in
            switch piece {
            case .words(let words): return out + Text(words)
            case .place(let n): return n >= 1 && n <= parts.count ? out + parts[n - 1] : out
            }
        }
    }

    // plain is the same filling, as a string.
    static func plain(_ format: String, _ parts: [String]) -> String {
        pieces(format).reduce("") { out, piece in
            switch piece {
            case .words(let words): return out + words
            case .place(let n): return n >= 1 && n <= parts.count ? out + parts[n - 1] : out
            }
        }
    }
}

// MARK: - The outcome

struct AgentDoneView: View {
    @ObservedObject var viewModel: AuthScreenViewModel
    let outcome: AgentConnectOutcome
    private var style = WindowStyle()

    init(viewModel: AuthScreenViewModel, outcome: AgentConnectOutcome) {
        self.viewModel = viewModel
        self.outcome = outcome
    }

    private var words: (icon: HeadIcon, title: String, sub: String) {
        switch outcome {
        case .connected(let name):
            return (.done, String(format: AuthScreenStrings.agentConnectedTitle, name),
                    AuthScreenStrings.agentConnectedSub)
        case .denied:
            return (.glyph(.agent), AuthScreenStrings.agentDeniedTitle, AuthScreenStrings.agentDeniedSub)
        case .expired:
            return (.glyph(.symbol("clock")), AuthScreenStrings.agentExpiredTitle,
                    AuthScreenStrings.agentExpiredSub)
        }
    }

    // declined says what the person turned off, so they see what the
    // agent did not get.
    private var declined: String? {
        guard case .connected = outcome, !viewModel.agentDeclined.isEmpty else { return nil }
        return String(
            format: AuthScreenStrings.agentNotAllowed,
            viewModel.agentDeclined.map(\.title).joined(separator: ", "))
    }

    var body: some View {
        let words = self.words
        StepFrame(
            icon: words.icon,
            title: words.title,
            sub: Text(words.sub),
            classicMark: outcome == .denied || outcome == .expired ? nil : .done,
            identifier: "auth.agent.done"
        ) {
            if let declined {
                Text(declined)
                    .font(style.small)
                    .foregroundStyle(style.palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, style.isCircles ? 14 : 12)
                    .accessibilityIdentifier("auth.agent.declined")
            }
        } bottom: {
            MainButton(title: AuthScreenStrings.doneButton, identifier: "auth.primary") {
                viewModel.finishAgent()
            }
            .padding(.top, style.isCircles ? 0 : 24)
            if outcome == .expired {
                TextLink(AuthScreenStrings.agentAnotherCode, identifier: "auth.agent.anotherCode") {
                    viewModel.enterAnotherAgentCode()
                }
                .frame(maxWidth: style.isCircles ? nil : .infinity)
                .padding(.top, style.isCircles ? 12 : 16)
            }
        }
    }
}

#endif
