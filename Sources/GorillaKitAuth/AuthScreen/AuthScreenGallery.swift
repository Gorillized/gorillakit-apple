import Foundation
#if canImport(SwiftUI) && DEBUG
import SwiftUI

// AuthScreenGallery builds the sign-in window in each of its states,
// with no server: for Xcode's previews below and for the test that
// renders every state to a picture (AuthScreenPictureTests).
@MainActor
enum AuthScreenGallery {
    struct Item: Identifiable {
        let name: String
        let configure: @MainActor (AuthScreenViewModel) -> Void
        var id: String { name }
    }

    static let terms = ProjectTerms(
        version: "2026-12-23",
        termsURL: "https://example.com/terms",
        privacyURL: "https://example.com/privacy"
    )

    private static let email = "alex@example.com"
    private static let agentDoc = "https://auth.example.com/auth.md"

    static func approval() -> AgentApproval {
        AgentApproval(
            name: "Claude", agentID: "claude-desktop", agentVersion: "1.2",
            tools: [
                AgentTool(pattern: "gkit.dives.read", label: "Read dives"),
                AgentTool(pattern: "gkit.plans.read", label: "Read plans"),
            ],
            requestedAt: Date().addingTimeInterval(-125), requestedIP: "203.0.113.9",
            account: "pat@example.com")
    }

    // An approval with a required permission and one turned off.
    static func approvalWithChoices() -> AgentApproval {
        var approval = AgentApproval(
            name: "Claude", agentID: "claude-desktop", agentVersion: "1.2",
            tools: [
                AgentTool(pattern: "gkit.dives.read", label: "Read dives", required: true),
                AgentTool(pattern: "gkit.plans.read", label: "Read plans"),
                AgentTool(pattern: "gkit.plans.write", label: "Add dive plans"),
            ],
            requestedAt: Date().addingTimeInterval(-125), requestedIP: "203.0.113.9",
            account: "pat@example.com")
        approval.setTool("gkit.plans.write", on: false)
        return approval
    }

    private static let allMethods: Set<FactorKind> = [.apple, .google, .passkey, .magicLink]

    private static func code(_ phase: EmailCodeEntry.Phase, typed: String, resent: Bool = false)
        -> @MainActor (AuthScreenViewModel) -> Void {
        { vm in
            vm.setStateForTesting(.emailCode(EmailCodeEntry(
                email: email, sentAt: Date(), phase: phase, resent: resent)))
            vm.setCodeForTesting(typed)
        }
    }

    private static let everyWay: [AuthScreenMethod] = [
        .apple, .google, .github, .x, .claude, .chatgpt, .passkey, .magicLink, .agent,
    ]

    // offerEveryWay offers every way there is, in the usual order.
    private static func offerEveryWay(_ vm: AuthScreenViewModel) {
        vm.setOptionsForTesting(methods: Set(everyWay.compactMap(\.factor)), terms: terms)
        vm.setAgentForTesting(offered: true, docURL: agentDoc)
        vm.setLookForTesting(nil, order: everyWay)
    }

    private static func identity(
        _ kind: FactorKind, exists: Bool, _ methods: [String] = []
    ) -> @MainActor (AuthScreenViewModel) -> Void {
        { vm in
            offerEveryWay(vm)
            vm.setStateForTesting(.identityPrompt(IdentityPrompt(
                pending: PrimaryPending(factorKind: kind, email: ""),
                identity: IdentityWithoutAccount(email: email, accountExists: exists, methods: methods))))
        }
    }

    // finding is "Find it".
    private static func finding(_ vm: AuthScreenViewModel) {
        identity(.google, exists: false)(vm)
        vm.findAccount()
    }

    private static func codeForGmail(_ vm: AuthScreenViewModel) {
        var entry = EmailCodeEntry(email: "alex@gmail.com", sentAt: Date())
        entry.offersGoogle = true
        vm.setStateForTesting(.emailCode(entry))
        vm.setCodeForTesting("482")
    }

    static let items: [Item] = [
        Item(name: "sign-in-every-way") { vm in
            offerEveryWay(vm)
        },
        Item(name: "sign-in-every-way-last-used") { vm in
            offerEveryWay(vm)
            vm.setLastUsedForTesting(.claude)
        },
        Item(name: "sign-in-every-way-last-used-github") { vm in
            offerEveryWay(vm)
            vm.setLastUsedForTesting(.github)
        },
        Item(name: "sign-in-provider-waiting") { vm in
            offerEveryWay(vm)
            vm.setActivityForTesting(.provider(.github))
        },
        Item(name: "sign-in-provider-failed") { vm in
            offerEveryWay(vm)
            vm.setErrorForTesting(.providerSignInFailed(.x, message: ""), of: .x)
        },
        Item(name: "sign-up-every-way") { vm in
            offerEveryWay(vm)
            vm.setViewForTesting(.signUp)
        },
        Item(name: "no-account", configure: code(.noAccount, typed: "482915")),
        Item(name: "no-account-creating") { vm in
            code(.noAccount, typed: "482915")(vm)
            vm.setActivityForTesting(.code)
        },
        Item(name: "no-account-error") { vm in
            code(.noAccount, typed: "482915")(vm)
            vm.setErrorForTesting(.network(code: -1009))
        },
        Item(name: "identity-new", configure: identity(.google, exists: false)),
        Item(name: "identity-new-creating") { vm in
            identity(.google, exists: false)(vm)
            vm.setActivityForTesting(.createAccount)
        },
        Item(name: "identity-known", configure: identity(.google, exists: true, ["apple", "magic_link"])),
        Item(name: "identity-known-provider-error") { vm in
            identity(.github, exists: true, ["google", "passkey", "magic_link"])(vm)
            vm.setErrorForTesting(.network(code: -1009))
        },
        Item(name: "identity-new-provider", configure: identity(.github, exists: false)),
        Item(name: "find-account", configure: finding),
        Item(name: "find-account-error") { vm in
            finding(vm)
            vm.email = "pat@example.com"
            vm.setErrorForTesting(.rateLimited(retryAfter: 120))
        },
        Item(name: "find-account-provider") { vm in
            identity(.github, exists: false)(vm)
            vm.setOptionsForTesting(methods: [.apple, .google, .github, .magicLink], terms: terms)
            vm.findAccount()
        },
        Item(name: "find-account-none") { vm in
            var entry = EmailCodeEntry(email: email, sentAt: Date(), phase: .noAccount)
            entry.findsAccount = true
            offerEveryWay(vm)
            vm.setStateForTesting(.emailCode(entry))
        },
        Item(name: "other-ways") { vm in
            offerEveryWay(vm)
            vm.setLastUsedForTesting(.google)
            vm.setEntryStepForTesting(.otherWays)
        },
        Item(name: "other-ways-no-passkey") { vm in
            offerEveryWay(vm)
            vm.setEntryStepForTesting(.otherWays)
            vm.setNoPasskeyHereForTesting()
        },
        Item(name: "identity-connected") { vm in
            vm.setStateForTesting(.connected(ConnectedIdentity(before: .apple, added: .google)))
        },
        Item(name: "sign-in") { vm in
            vm.email = email
            vm.setAgentForTesting(offered: true, docURL: agentDoc)
        },
        Item(name: "sign-in-last-used") { vm in
            vm.setAgentForTesting(offered: true, docURL: agentDoc)
            vm.setLastUsedForTesting(.apple)
        },
        Item(name: "sign-in-last-used-passkey") { vm in
            offerEveryWay(vm)
            vm.setLastUsedForTesting(.passkey)
        },
        Item(name: "sign-in-last-used-passkey-typed") { vm in
            offerEveryWay(vm)
            vm.setLastUsedForTesting(.passkey)
            vm.email = email
        },
        Item(name: "sign-in-last-used-no-passkey") { vm in
            offerEveryWay(vm)
            vm.setLastUsedForTesting(.passkey)
            vm.setNoPasskeyHereForTesting()
        },
        Item(name: "sign-in-last-used-no-email") { vm in
            vm.setOptionsForTesting(methods: [.apple, .google, .passkey], terms: nil)
            vm.setLastUsedForTesting(.passkey)
        },
        Item(name: "sign-in-last-used-nothing-behind") { vm in
            vm.setOptionsForTesting(methods: [.apple, .passkey, .magicLink], terms: nil)
            vm.setLastUsedForTesting(.passkey)
        },
        Item(name: "sign-in-last-used-google") { vm in
            offerEveryWay(vm)
            vm.setLastUsedForTesting(.google)
        },
        Item(name: "sign-in-last-used-email") { vm in
            vm.setLastUsedForTesting(.magicLink)
        },
        Item(name: "sign-in-email-last") { vm in
            vm.setLookForTesting(nil, order: [.apple, .google, .passkey, .magicLink])
            vm.setLastUsedForTesting(.google)
        },
        Item(name: "sign-in-email-first") { vm in
            vm.setAgentForTesting(offered: true, docURL: agentDoc)
            vm.setLookForTesting(nil, order: [.magicLink, .apple, .google, .passkey, .agent])
            vm.setLastUsedForTesting(.apple)
        },
        Item(name: "sign-in-error") { vm in
            vm.setErrorForTesting(.network(code: -1009))
        },
        Item(name: "sign-up") { vm in
            vm.email = email
            vm.agreesToTerms = true
            vm.setViewForTesting(.signUp)
        },
        Item(name: "sign-in-empty") { vm in
            vm.setAgentForTesting(offered: true, docURL: agentDoc)
        },
        Item(name: "email-typed") { vm in
            vm.email = email
        },
        Item(name: "email-not-valid") { vm in
            vm.email = "alex@example"
            vm.setEntryProblemForTesting(.invalidEmail)
        },
        Item(name: "sign-in-no-email") { vm in
            vm.setOptionsForTesting(methods: [.apple, .google, .passkey], terms: nil)
        },
        Item(name: "sign-in-email-only") { vm in
            vm.setOptionsForTesting(methods: [.magicLink], terms: nil)
        },
        Item(name: "password") { vm in
            vm.email = email
            vm.setOptionsForTesting(methods: [.apple, .magicLink, .password], terms: terms)
            vm.setEntryStepForTesting(.password)
        },
        Item(name: "password-wrong") { vm in
            vm.email = email
            vm.setOptionsForTesting(methods: [.apple, .magicLink, .password], terms: terms)
            vm.setEntryStepForTesting(.password)
            vm.setErrorForTesting(.unauthorized)
        },
        Item(name: "sign-in-loading") { vm in
            vm.setOptionsForTesting(methods: nil, terms: nil)
        },
        Item(name: "code", configure: code(.entering, typed: "482")),
        Item(name: "code-hint") { vm in
            vm.setStateForTesting(.emailCode(EmailCodeEntry(
                email: email, sentAt: Date(), mailService: "icloud", showsMailHint: true)))
        },
        Item(name: "code-gmail", configure: codeForGmail),
        Item(name: "code-gmail-google-failed") { vm in
            codeForGmail(vm)
            vm.setErrorForTesting(.googleSignInFailed(message: ""))
        },
        // The request failed: the whole code waits for its button.
        Item(name: "code-not-sent") { vm in
            code(.entering, typed: "482915")(vm)
            vm.setErrorForTesting(.network(code: -1009))
        },
        Item(name: "code-wrong", configure: code(.wrong, typed: "")),
        Item(name: "code-expired", configure: code(.expired, typed: "482915")),
        Item(name: "code-checking") { vm in
            code(.entering, typed: "482915")(vm)
            vm.setActivityForTesting(.code)
        },
        Item(name: "code-resend-wait") { vm in
            code(.entering, typed: "")(vm)
            vm.setErrorForTesting(.rateLimited(retryAfter: 120))
        },
        Item(name: "terms-new") { vm in
            vm.setStateForTesting(.terms(TermsPrompt(
                ticket: "t", terms: terms, newAccount: true, ticked: true)))
        },
        Item(name: "terms-updated") { vm in
            vm.setStateForTesting(.terms(TermsPrompt(
                ticket: "t", terms: terms, newAccount: false, ticked: false)))
        },
        Item(name: "terms-changed") { vm in
            vm.setStateForTesting(.terms(TermsPrompt(
                ticket: "t", terms: terms, newAccount: true, ticked: false, phase: .changed)))
        },
        Item(name: "terms-took-too-long") { vm in
            vm.setStateForTesting(.terms(TermsPrompt(
                ticket: "t", terms: terms, newAccount: true, ticked: false, phase: .timedOut)))
        },
        Item(name: "authenticator-code") { vm in
            vm.setStateForTesting(.mfaPrompt(pending: PrimaryPending(factorKind: .apple, email: "")))
        },
        Item(name: "authenticator-code-passkey") { vm in
            vm.setStateForTesting(.mfaPrompt(pending: PrimaryPending(factorKind: .passkey, email: "")))
        },
        Item(name: "authenticator-code-wrong") { vm in
            vm.setStateForTesting(.mfaPrompt(pending: PrimaryPending(factorKind: .apple, email: "")))
            vm.setErrorForTesting(.mfaInvalid)
        },
        Item(name: "restore-account") { vm in
            vm.setStateForTesting(.restorePrompt(pending: PrimaryPending(factorKind: .apple, email: "")))
        },
        Item(name: "authenticator-setup") { vm in
            vm.setStateForTesting(.mfaEnrolPending(enrolment: AuthScreenViewModel.TOTPEnrolmentArtefacts(
                enrolmentToken: "t",
                provisioningURI: "otpauth://totp/Example:alex@example.com",
                secretBase32: "JBSWY3DPEHPK3PXP JBSWY3DPEHPK3PXP",
                qrCodePngBase64: ""
            )))
        },
        Item(name: "sign-in-for-agent") { vm in
            vm.setAgentForTesting(offered: true, docURL: agentDoc, code: "BCDFGHJK", signingIn: true)
        },
        Item(name: "agent-code") { vm in
            vm.setAgentForTesting(offered: true, docURL: agentDoc)
            vm.setStateForTesting(.agentCode)
        },
        Item(name: "agent-code-typed") { vm in
            vm.setAgentForTesting(offered: true, docURL: agentDoc, code: "bcdf ghjk")
            vm.setStateForTesting(.agentCode)
        },
        Item(name: "agent-code-wrong") { vm in
            vm.setAgentForTesting(offered: true, docURL: agentDoc)
            vm.setStateForTesting(.agentCode)
            vm.setErrorForTesting(.agentUserCodeInvalid)
        },
        Item(name: "agent-code-wait") { vm in
            vm.setAgentForTesting(offered: true, docURL: agentDoc, code: "BCDFGHJK")
            vm.setStateForTesting(.agentCode)
            vm.setErrorForTesting(.rateLimited(retryAfter: 300))
        },
        Item(name: "agent-approval") { vm in
            vm.setStateForTesting(.agentApproval(approval()))
        },
        Item(name: "agent-approval-choices") { vm in
            vm.setStateForTesting(.agentApproval(approvalWithChoices()))
        },
        Item(name: "agent-approval-long") { vm in
            vm.setStateForTesting(.agentApproval(AgentApproval(
                name: "An assistant with a very long name that it chose itself, sixty",
                agentID: "com.example.assistant.desktop", agentVersion: "12.4.1-beta",
                tools: [
                    AgentTool(pattern: "gkit.dives.read", label: "Read your dives and plans"),
                    AgentTool(pattern: "gkit.plans.write"),
                    AgentTool(pattern: "gkit.survey.*", label: "Answer surveys for you"),
                ],
                requestedAt: Date().addingTimeInterval(-60), requestedIP: "2001:db8:85a3::8a2e:370:7334")))
        },
        Item(name: "agent-approval-blocked") { vm in
            var blocked = approval()
            blocked.blocked = .secondFactorNeeded
            vm.setStateForTesting(.agentApproval(blocked))
        },
        Item(name: "agent-approval-changed") { vm in
            var changed = approvalWithChoices()
            changed.changed = true
            vm.setStateForTesting(.agentApproval(changed))
        },
        Item(name: "agent-approval-locked") { vm in
            var locked = approvalWithChoices()
            locked.choosable = false
            vm.setStateForTesting(.agentApproval(locked))
        },
        Item(name: "agent-approval-switch") { vm in
            vm.setStateForTesting(.agentApproval(approval()))
            vm.setAgentSwitchAskedForTesting(true)
        },
        Item(name: "agent-done-connected") { vm in
            vm.setStateForTesting(.agentDone(.connected(name: "Claude")))
        },
        Item(name: "agent-done-connected-partly") { vm in
            vm.setAgentDeclinedForTesting([AgentTool(pattern: "gkit.plans.write", label: "Add dive plans")])
            vm.setStateForTesting(.agentDone(.connected(name: "Claude")))
        },
        Item(name: "agent-done-denied") { vm in
            vm.setStateForTesting(.agentDone(.denied))
        },
        Item(name: "agent-done-expired") { vm in
            vm.setStateForTesting(.agentDone(.expired))
        },
        Item(name: "recovery-codes") { vm in
            vm.setStateForTesting(.mfaEnrolDone(recoveryCodes: [
                "4F7K-92QD", "8MX2-TT0P", "C1ZR-6H3W", "Q9LB-5NYE",
            ]))
        },
    ]

    // previewClient talks to no one: every state above is set by hand.
    static func previewClient() -> AuthClient {
        AuthClient(config: AuthConfig(
            baseURL: URL(string: "https://auth.invalid")!,
            keychainService: "com.gorillakit.auth.preview",
            signInReturnURL: URL(string: "example://sign-in")
        ))
    }

    // model is a view model in the state `item` describes.
    static func model(
        _ item: Item,
        theme: AuthScreenTheme,
        client: AuthClient? = nil,
        closable: Bool = true
    ) -> AuthScreenViewModel {
        let client = client ?? previewClient()
        let vm = AuthScreenViewModel(
            auth: client,
            mode: .signIn,
            methods: nil,
            google: { _ in GoogleCredential(idToken: "preview") },
            onComplete: { _ in },
            onCancel: closable ? {} : nil
        )
        vm.setOptionsForTesting(methods: allMethods, terms: terms)
        vm.mergesSignUp = theme.effectiveLayout.smallCard
        item.configure(vm)
        return vm
    }

    // screen is the window in the state `item` describes.
    static func screen(
        _ item: Item,
        theme: AuthScreenTheme,
        client: AuthClient? = nil,
        closable: Bool = true
    ) -> AuthScreen {
        AuthScreen(viewModel: model(item, theme: theme, client: client, closable: closable), theme: theme)
    }

    static func previewTheme(
        _ layout: AuthScreenLayout = .circles, dark: Bool = false, accent: Bool = true
    ) -> AuthScreenTheme {
        AuthScreenTheme(
            appName: "Example",
            logo: .symbol("circle.hexagongrid.fill"),
            accent: accent ? AuthScreenPalette.hex(0x1F3A7A) : nil,
            accentDark: accent ? AuthScreenPalette.hex(0xC9E6FF) : nil,
            appearance: dark ? .dark : .light,
            layout: layout
        )
    }
}

struct AuthScreen_Previews: PreviewProvider {
    static var previews: some View {
        ForEach(AuthScreenGallery.items) { item in
            ForEach(AuthScreenLayout.allCases, id: \.self) { layout in
                AuthScreenGallery.screen(item, theme: AuthScreenGallery.previewTheme(layout))
                    .overDimmedBackdrop()
                    .previewDisplayName(item.name + ", " + layout.rawValue)
                AuthScreenGallery.screen(item, theme: AuthScreenGallery.previewTheme(layout, dark: true))
                    .overDimmedBackdrop()
                    .previewDisplayName(item.name + ", " + layout.rawValue + ", dark")
            }
        }
    }
}

#endif
