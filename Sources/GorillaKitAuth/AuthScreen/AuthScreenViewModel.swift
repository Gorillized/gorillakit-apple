import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(SwiftUI)
import SwiftUI
#endif

// AuthScreenViewModel is the state machine behind AuthScreen. The view
// reads `state` and `error` and otherwise calls into the model via
// async methods that wrap the AuthClient round-trip for each factor.
//
// Concurrency: `@MainActor` keeps every state mutation on the main
// queue so SwiftUI observers see a consistent snapshot. Long-running
// network calls await on the AuthClient task continuation; the UI
// shows `.loading(factor:)` while they're in flight.
//
// Magic-link flow: when the user taps "Send" the view transitions to
// `.magicLinkSent(email:)`. The view model registers an
// `AuthClient.magicLinkReceivedNotification` observer at construction
// so a Universal-Link arrival anywhere in the app feeds the token back
// here, the view model calls `redeemMagicLink`, and the state
// transitions to `.signedIn`.
@MainActor
public final class AuthScreenViewModel: ObservableObject {
    public enum State: Equatable, Sendable {
        case factorSelection
        case loading(factor: FactorKind)
        case magicLinkSent(email: String)
        case mfaPrompt(pending: PrimaryPending)
        case mfaEnrolPending(enrolment: TOTPEnrolmentArtefacts)
        case mfaEnrolDone(recoveryCodes: [String])
        case signedIn(Session)
        case error(AuthError)
    }

    public struct TOTPEnrolmentArtefacts: Equatable, Sendable {
        public let enrolmentToken: String
        public let provisioningURI: String
        public let secretBase32: String
        public let qrCodePngBase64: String
    }

    @Published public private(set) var state: State = .factorSelection
    @Published public private(set) var error: AuthError?

    public let mode: AuthScreenMode
    public let enabledFactors: Set<FactorKind>
    public let onComplete: (Session) -> Void
    public let onCancel: (() -> Void)?

    private let client: AuthClient
    private var notificationObserver: NSObjectProtocol?

    public init(
        client: AuthClient,
        mode: AuthScreenMode,
        enabledFactors: Set<FactorKind>,
        onComplete: @escaping (Session) -> Void,
        onCancel: (() -> Void)?
    ) {
        self.client = client
        self.mode = mode
        self.enabledFactors = enabledFactors
        self.onComplete = onComplete
        self.onCancel = onCancel
        if case .mfaEnrol = mode {
            // MFA enrol mode launches straight into beginning the
            // enrolment so the user lands on the QR-code step without
            // an extra tap on a factor card.
            Task { [weak self] in await self?.beginTOTPEnrolment() }
        }
        registerMagicLinkObserver()
    }

    deinit {
        if let obs = notificationObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    // MARK: - Public actions

    public func selectAppleFactor() async {
        state = .loading(factor: .apple)
        error = nil
        do {
            try await client.signInWithApple()
            try await emitSignedIn()
        } catch AuthError.mfaRequired {
            // The account has an authenticator: the same Apple
            // credential goes again with the code (submitMFA).
            state = .mfaPrompt(pending: PrimaryPending(factorKind: .apple, email: ""))
        } catch let err as AuthError {
            handle(err)
        } catch {
            handle(AuthError.appleSignInFailed(message: "\(error)"))
        }
    }

    public func selectPasskeyFactor() async {
        state = .loading(factor: .passkey)
        error = nil
        do {
            try await client.signInWithPasskey()
            try await emitSignedIn()
        } catch let err as AuthError {
            handle(err)
        } catch {
            handle(AuthError.passkeyFailed(message: "\(error)"))
        }
    }

    public func submitMagicLink(email: String) async {
        state = .loading(factor: .magicLink)
        error = nil
        let kind: String = (mode == .signUp) ? "signup" : "signin"
        do {
            try await client.requestMagicLink(email: email, kind: kind)
            state = .magicLinkSent(email: email)
        } catch let err as AuthError {
            handle(err)
        } catch {
            handle(AuthError.network(code: -1))
        }
    }

    public func submitPassword(email: String, password: String) async {
        state = .loading(factor: .password)
        error = nil
        do {
            try await client.signInWithPassword(email: email, password: password)
            try await emitSignedIn()
        } catch AuthError.mfaRequired {
            state = .mfaPrompt(
                pending: PrimaryPending(factorKind: .password, email: email, password: password)
            )
        } catch let err as AuthError {
            handle(err)
        } catch {
            handle(AuthError.network(code: -1))
        }
    }

    public func submitMFA(code: String) async {
        guard case .mfaPrompt(let pending) = state else { return }
        state = .loading(factor: pending.factorKind)
        error = nil
        switch pending.factorKind {
        case .password:
            guard let password = pending.password else {
                handle(AuthError.malformedRequest)
                return
            }
            await retryWithCode(pending) {
                try await self.client.signInWithPassword(
                    email: pending.email,
                    password: password,
                    mfaCode: code
                )
            }
        case .apple:
            await retryWithCode(pending) {
                try await self.client.completeSignInWithApple(mfaCode: code)
            }
        case .magicLink:
            guard let token = pending.magicLinkToken else {
                handle(AuthError.malformedRequest)
                return
            }
            await retryWithCode(pending) {
                _ = try await self.client.redeemMagicLink(token: token, mfaCode: code)
            }
        case .passkey:
            // No code retry is wired for passkeys yet.
            handle(AuthError.malformedRequest)
        }
    }

    // retryWithCode runs a sign-in that carries the authenticator code.
    // A wrong code keeps the prompt up with the error shown.
    private func retryWithCode(_ pending: PrimaryPending, _ attempt: () async throws -> Void) async {
        do {
            try await attempt()
            try await emitSignedIn()
        } catch let err as AuthError {
            if case .mfaInvalid = err {
                state = .mfaPrompt(pending: pending)
                self.error = err
            } else {
                handle(err)
            }
        } catch {
            handle(AuthError.network(code: -1))
        }
    }

    public func beginTOTPEnrolment(accountName: String? = nil) async {
        state = .loading(factor: .password)
        error = nil
        do {
            let resp = try await client.beginTOTPEnrolment(accountName: accountName)
            state = .mfaEnrolPending(enrolment: TOTPEnrolmentArtefacts(
                enrolmentToken: resp.enrolmentToken,
                provisioningURI: resp.provisioningUri,
                secretBase32: resp.secretBase32,
                qrCodePngBase64: resp.qrCodePngBase64
            ))
        } catch let err as AuthError {
            handle(err)
        } catch {
            handle(AuthError.network(code: -1))
        }
    }

    public func finishTOTPEnrolment(code: String) async {
        guard case .mfaEnrolPending(let enrolment) = state else { return }
        error = nil
        do {
            let resp = try await client.finishTOTPEnrolment(
                enrolmentToken: enrolment.enrolmentToken,
                code: code
            )
            state = .mfaEnrolDone(recoveryCodes: resp.recoveryCodes)
        } catch let err as AuthError {
            // On mfaInvalid / totp-invalid, stay on the QR view so the
            // user can re-enter the code without restarting enrolment.
            self.error = err
        } catch {
            self.error = AuthError.network(code: -1)
        }
    }

    public func retry() {
        state = .factorSelection
        error = nil
    }

    public func cancel() {
        onCancel?()
    }

    public func didReceiveMagicLinkToken(_ token: String) async {
        guard case .magicLinkSent(let email) = state else { return }
        do {
            let resp = try await client.redeemMagicLink(token: token)
            // password_reset kind does not mint a session — fall through
            // to factor selection so the host app can launch its
            // password-reset UI separately.
            if resp.kind == "password_reset" {
                state = .factorSelection
                return
            }
            try await emitSignedIn()
        } catch AuthError.mfaRequired {
            state = .mfaPrompt(pending: PrimaryPending(
                factorKind: .magicLink, email: email, magicLinkToken: token
            ))
        } catch let err as AuthError {
            handle(err)
        } catch {
            handle(AuthError.network(code: -1))
        }
    }

    // MARK: - Internal helpers

    private func emitSignedIn() async throws {
        guard let session = client.session else {
            throw AuthError.noSession
        }
        state = .signedIn(session)
        onComplete(session)
    }

    private func handle(_ err: AuthError) {
        self.error = err
        self.state = .error(err)
    }

    // Test-only state pokers — internal so the rendering tests can
    // jump the state machine to any branch without driving through a
    // network round-trip. Production callers go through the public
    // async actions.
    internal func setStateForTesting(_ s: State) {
        self.state = s
    }

    internal func setErrorForTesting(_ e: AuthError) {
        self.error = e
    }

    private func registerMagicLinkObserver() {
        // Scope the observer to THIS view-model's AuthClient instance.
        // Two coexisting AuthClient instances (e.g. test harness +
        // production) would otherwise cross-route notifications and
        // surface a magic-link token the receiving view-model has no
        // session context for.
        notificationObserver = NotificationCenter.default.addObserver(
            forName: AuthClient.magicLinkReceivedNotification,
            object: client,
            queue: nil
        ) { [weak self] note in
            guard let self else { return }
            guard let token = note.userInfo?[AuthClient.magicLinkTokenKey] as? String else { return }
            Task { @MainActor [weak self] in
                await self?.didReceiveMagicLinkToken(token)
            }
        }
    }
}
