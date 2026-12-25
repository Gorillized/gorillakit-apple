import Foundation
#if canImport(SwiftUI)
import SwiftUI

// The way back or out of every step, in one place: each step's view
// draws the leave it is given here, so no step of either layout can be
// left without one. A step with none is one whose main button leaves
// ("Done", "Start again"); see leavesByMainButton.
extension AuthScreenViewModel {
    // closeLeave is the X of a step the window can be closed from;
    // nil where the window cannot close itself (the app embedded it
    // and gave no onCancel).
    var closeLeave: StepLeave? {
        guard closes else { return nil }
        return StepLeave(
            kind: .close, title: AuthScreenStrings.close, classic: nil, identifier: "auth.cancel",
            action: { [weak self] in self?.cancel() })
    }

    // leave(in:step:) is the leave a step's view draws. While the
    // window moves on, the view of the step before is still drawn for
    // a moment as it fades: it keeps the shape of its leave (so its
    // head does not jump), which does nothing any more.
    func leave(in layout: AuthScreenLayout, step: String) -> StepLeave? {
        if step == stepID { return leave(in: layout) }
        func gone(_ kind: StepLeave.Kind, _ classic: StepLeave.Classic?) -> StepLeave {
            StepLeave(kind: kind, title: AuthScreenStrings.back, classic: classic, identifier: "auth.gone", action: {})
        }
        switch step {
        case "code", "password": return gone(.back, .beside(AuthScreenStrings.change))
        case "mfa", "agentCode": return gone(.back, .under(AuthScreenStrings.useAnotherMethod))
        case "noAccount": return gone(.back, .under(AuthScreenStrings.useAnotherEmail))
        case "restore": return gone(.back, .under(AuthScreenStrings.cancel))
        case "identity", "otherWays", "findAccount": return gone(.back, .under(AuthScreenStrings.back))
        // The steps left by the X keep it.
        case "entry", "terms", "agentApproval":
            return closes
                ? StepLeave(
                    kind: .close, title: AuthScreenStrings.close, classic: nil, identifier: "auth.gone", action: {})
                : nil
        default: return nil
        }
    }

    // leave is the way back or out of the step on screen.
    func leave(in layout: AuthScreenLayout) -> StepLeave? {
        switch state {
        case .entry:
            if mode == .mfaEnrol { return closeLeave }
            switch entryStep {
            case .first:
                // Someone who pressed Continue on an agent's code and
                // is not signed in can go back to the code.
                if signingInForAgent {
                    return StepLeave(
                        kind: .back, title: AuthScreenStrings.agentBackToCode,
                        classic: .under(AuthScreenStrings.agentBackToCode), identifier: "auth.agent.backToCode",
                        action: { [weak self] in self?.backToAgentCode() })
                }
                return closeLeave
            case .otherWays:
                return StepLeave(
                    kind: .back, title: AuthScreenStrings.back, classic: .under(AuthScreenStrings.back),
                    identifier: "auth.back", action: { [weak self] in self?.goBack() })
            case .password:
                return StepLeave(
                    kind: .back, title: AuthScreenStrings.back, classic: .beside(AuthScreenStrings.change),
                    identifier: "auth.back", action: { [weak self] in self?.goBack() })
            }
        case .emailCode(let entry) where entry.phase == .noAccount:
            return StepLeave(
                kind: .back, title: AuthScreenStrings.back, classic: .under(AuthScreenStrings.useAnotherEmail),
                // Circles draws a Back button, and the link apart from it.
                identifier: layout.smallCard ? "auth.back" : "auth.noAccount.anotherEmail",
                action: { [weak self] in self?.goBack() })
        case .emailCode:
            return StepLeave(
                kind: .back, title: AuthScreenStrings.back, classic: .beside(AuthScreenStrings.change),
                identifier: "auth.useAnotherWay", action: { [weak self] in self?.goBack() })
        case .terms(let prompt):
            // "Start again" is the only thing left of a step that took
            // too long.
            if prompt.phase == .timedOut { return nil }
            // A new account, which then never exists, is cancelled
            // with the X; so is the step a signed-in person opened
            // from an agent's approval. An account asked to agree
            // again signs out.
            if prompt.newAccount || termsAreForAgent {
                return StepLeave(
                    kind: .close, title: AuthScreenStrings.cancel, classic: nil,
                    identifier: "auth.terms.leave", action: { [weak self] in self?.leaveTerms() })
            }
            return StepLeave(
                kind: .text, title: AuthScreenStrings.termsSignOut, classic: .under(AuthScreenStrings.termsSignOut),
                identifier: "auth.terms.leave", action: { [weak self] in self?.leaveTerms() })
        case .mfaPrompt:
            return StepLeave(
                kind: .back, title: AuthScreenStrings.back, classic: .under(AuthScreenStrings.useAnotherMethod),
                identifier: "auth.useAnotherWay", action: { [weak self] in self?.goBack() })
        case .restorePrompt:
            return StepLeave(
                kind: .back, title: AuthScreenStrings.cancel, classic: .under(AuthScreenStrings.cancel),
                identifier: "auth.restore.cancel", action: { [weak self] in self?.goBack() })
        case .identityPrompt:
            return StepLeave(
                kind: .back, title: AuthScreenStrings.back, classic: .under(AuthScreenStrings.back),
                identifier: "auth.back", action: { [weak self] in self?.goBack() })
        case .mfaEnrolPending:
            return closeLeave
        case .agentCode:
            guard let leave = agentLeave else { return nil }
            switch leave {
            case .anotherWay:
                return StepLeave(
                    kind: .back, title: AuthScreenStrings.back, classic: .under(AuthScreenStrings.useAnotherMethod),
                    identifier: "auth.useAnotherWay", action: { [weak self] in self?.leaveAgent() })
            case .cancel:
                return StepLeave(
                    kind: .close, title: AuthScreenStrings.close, classic: nil,
                    identifier: "auth.useAnotherWay", action: { [weak self] in self?.leaveAgent() })
            }
        case .agentApproval:
            return closeLeave
        case .mfaEnrolDone, .signedIn, .agentDone, .connected:
            return nil
        }
    }

    // leavesByMainButton: the step has no leave because its main
    // button is the way out: "Done" under the recovery codes, on an
    // agent's outcome and on "You're signed in" (where the window can
    // close), "Start again" on terms that took too long.
    var leavesByMainButton: Bool {
        switch state {
        case .mfaEnrolDone, .agentDone, .connected: return true
        case .signedIn: return canCloseSignedIn
        case .terms(let prompt): return prompt.phase == .timedOut
        default: return false
        }
    }

    // leaveStep is Escape, and VoiceOver's escape gesture: the step's
    // way back or out, whichever it has.
    func leaveStep(in layout: AuthScreenLayout) {
        if waitsForProvider {
            cancelProviderStep()
            return
        }
        guard activity == nil else { return }
        if let leave = leave(in: layout) {
            leave.action()
            return
        }
        switch state {
        case .agentDone: finishAgent()
        case .connected: finishConnected()
        case .signedIn: closeSignedIn()
        case .terms: leaveTerms()
        default: break
        }
    }
}

#endif
