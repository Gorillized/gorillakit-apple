import Foundation
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

// PasskeyAttestationResult is the verbatim browser-shaped attestation
// payload the iOS-side AuthenticationServices ceremony produces. The SDK
// posts it to /v1/factors/webauthn/registration/finish without further
// re-shaping — the gkit-auth side parses the standard WebAuthn JSON
// response.
internal struct PasskeyAttestationResult: Sendable, Equatable {
    let credentialID: String
    let attestationObject: String
    let clientDataJSON: String
    let rawJSON: Data
}

// PasskeyAssertionResult mirrors PasskeyAttestationResult for the
// authentication ceremony.
internal struct PasskeyAssertionResult: Sendable, Equatable {
    let credentialID: String
    let authenticatorData: String
    let clientDataJSON: String
    let signature: String
    let userHandle: String?
    let rawJSON: Data
    // fromAnotherDevice: the passkey is another device's, which scanned a
    // QR code, or a security key's.
    var fromAnotherDevice = false
}

// PasskeyDriver is the seam tests stub out. Production wraps
// AuthenticationServices'
// ASAuthorizationPlatformPublicKeyCredentialProvider; tests inject a
// fake driver returning a pre-canned payload whose challenge matches
// the value the SDK forwarded from the server.
internal protocol PasskeyDriver: Sendable {
    func register(
        rpID: String,
        userID: Data,
        userName: String,
        challenge: Data
    ) async throws -> PasskeyAttestationResult

    func assert(
        rpID: String,
        challenge: Data,
        allowCredentials: [Data]
    ) async throws -> PasskeyAssertionResult

    // assertHere is `assert` with the passkeys this device holds only:
    // with none it throws .passkeyCancelled and shows nothing, instead
    // of a QR code for another device to scan.
    func assertHere(
        rpID: String,
        challenge: Data,
        allowCredentials: [Data]
    ) async throws -> PasskeyAssertionResult
}

extension PasskeyDriver {
    func assertHere(rpID: String, challenge: Data, allowCredentials: [Data]) async throws -> PasskeyAssertionResult {
        try await assert(rpID: rpID, challenge: challenge, allowCredentials: allowCredentials)
    }
}

#if canImport(AuthenticationServices) && (os(iOS) || os(macOS))

// ProductionPasskeyDriver bridges AuthenticationServices'
// delegate-callback API into an async/throwing shape via a
// CheckedContinuation. Pattern matches ProductionAppleSignInDriver.
internal final class ProductionPasskeyDriver: PasskeyDriver {
    func register(
        rpID: String,
        userID: Data,
        userName: String,
        challenge: Data
    ) async throws -> PasskeyAttestationResult {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<PasskeyAttestationResult, Error>) in
            Task { @MainActor in
                let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rpID)
                let request = provider.createCredentialRegistrationRequest(
                    challenge: challenge,
                    name: userName,
                    userID: userID
                )
                // A platform passkey is always discoverable; require the
                // person's face, finger or passcode too, which auth
                // insists on for every new passkey.
                request.userVerificationPreference = .required
                let coordinator = PasskeyCoordinator(mode: .register, continuation: cont)
                coordinator.run(request: request)
            }
        }
    }

    func assert(
        rpID: String,
        challenge: Data,
        allowCredentials: [Data]
    ) async throws -> PasskeyAssertionResult {
        try await assert(rpID: rpID, challenge: challenge, allowCredentials: allowCredentials, options: [])
    }

    func assertHere(
        rpID: String,
        challenge: Data,
        allowCredentials: [Data]
    ) async throws -> PasskeyAssertionResult {
        try await assert(
            rpID: rpID, challenge: challenge, allowCredentials: allowCredentials,
            options: .preferImmediatelyAvailableCredentials)
    }

    private func assert(
        rpID: String,
        challenge: Data,
        allowCredentials: [Data],
        options: ASAuthorizationController.RequestOptions
    ) async throws -> PasskeyAssertionResult {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<PasskeyAssertionResult, Error>) in
            Task { @MainActor in
                let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rpID)
                let request = provider.createCredentialAssertionRequest(challenge: challenge)
                request.allowedCredentials = allowCredentials.map {
                    ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0)
                }
                let coordinator = PasskeyCoordinator(mode: .assert, continuation: cont)
                coordinator.run(request: request, options: options)
            }
        }
    }
}

private final class PasskeyCoordinator: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding, @unchecked Sendable {
    enum Mode { case register, assert }

    private let mode: Mode
    private var attestationCont: CheckedContinuation<PasskeyAttestationResult, Error>?
    private var assertionCont: CheckedContinuation<PasskeyAssertionResult, Error>?
    private var controller: ASAuthorizationController?
    private var selfRef: PasskeyCoordinator?

    init(mode: Mode, continuation: CheckedContinuation<PasskeyAttestationResult, Error>) {
        self.mode = mode
        self.attestationCont = continuation
    }

    init(mode: Mode, continuation: CheckedContinuation<PasskeyAssertionResult, Error>) {
        self.mode = mode
        self.assertionCont = continuation
    }

    func run(request: ASAuthorizationRequest, options: ASAuthorizationController.RequestOptions = []) {
        self.selfRef = self
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        controller.performRequests(options: options)
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        defer { selfRef = nil }
        switch mode {
        case .register:
            guard let cred = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration,
                  let attestation = cred.rawAttestationObject else {
                attestationCont?.resume(throwing: AuthError.passkeyFailed(message: "registration response missing attestation"))
                attestationCont = nil
                return
            }
            let raw: [String: Any] = [
                "id": cred.credentialID.base64URLEncodedString(),
                "rawId": cred.credentialID.base64URLEncodedString(),
                "type": "public-key",
                "response": [
                    "attestationObject": attestation.base64URLEncodedString(),
                    "clientDataJSON": cred.rawClientDataJSON.base64URLEncodedString(),
                ],
            ]
            let data = (try? JSONSerialization.data(withJSONObject: raw)) ?? Data()
            attestationCont?.resume(returning: PasskeyAttestationResult(
                credentialID: cred.credentialID.base64URLEncodedString(),
                attestationObject: attestation.base64URLEncodedString(),
                clientDataJSON: cred.rawClientDataJSON.base64URLEncodedString(),
                rawJSON: data
            ))
            attestationCont = nil
        case .assert:
            guard let cred = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion else {
                assertionCont?.resume(throwing: AuthError.passkeyFailed(message: "assertion response missing credential"))
                assertionCont = nil
                return
            }
            var resp: [String: Any] = [
                "authenticatorData": cred.rawAuthenticatorData.base64URLEncodedString(),
                "clientDataJSON": cred.rawClientDataJSON.base64URLEncodedString(),
                "signature": cred.signature.base64URLEncodedString(),
            ]
            if let uh = cred.userID {
                resp["userHandle"] = uh.base64URLEncodedString()
            }
            let raw: [String: Any] = [
                "id": cred.credentialID.base64URLEncodedString(),
                "rawId": cred.credentialID.base64URLEncodedString(),
                "type": "public-key",
                "response": resp,
            ]
            let data = (try? JSONSerialization.data(withJSONObject: raw)) ?? Data()
            assertionCont?.resume(returning: PasskeyAssertionResult(
                credentialID: cred.credentialID.base64URLEncodedString(),
                authenticatorData: cred.rawAuthenticatorData.base64URLEncodedString(),
                clientDataJSON: cred.rawClientDataJSON.base64URLEncodedString(),
                signature: cred.signature.base64URLEncodedString(),
                userHandle: cred.userID?.base64URLEncodedString(),
                rawJSON: data,
                fromAnotherDevice: cred.attachment == .crossPlatform
            ))
            assertionCont = nil
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        defer { selfRef = nil }
        let mapped: AuthError
        if let asErr = error as? ASAuthorizationError, asErr.code == .canceled {
            mapped = .passkeyCancelled
        } else {
            mapped = .passkeyFailed(message: error.localizedDescription)
        }
        attestationCont?.resume(throwing: mapped); attestationCont = nil
        assertionCont?.resume(throwing: mapped); assertionCont = nil
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        #if os(iOS)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
           let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
            return window
        }
        return ASPresentationAnchor()
        #elseif os(macOS)
        // Not the sign-in card's own panel: the app's window under it.
        return SheetAnchor.current ?? ASPresentationAnchor()
        #else
        return ASPresentationAnchor()
        #endif
    }
}

#endif

// UnsupportedPasskeyDriver compiles on Linux test runners where
// AuthenticationServices is unavailable.
internal struct UnsupportedPasskeyDriver: PasskeyDriver {
    func register(rpID: String, userID: Data, userName: String, challenge: Data) async throws -> PasskeyAttestationResult {
        throw AuthError.passkeyFailed(message: "AuthenticationServices is not available on this platform")
    }

    func assert(rpID: String, challenge: Data, allowCredentials: [Data]) async throws -> PasskeyAssertionResult {
        throw AuthError.passkeyFailed(message: "AuthenticationServices is not available on this platform")
    }
}
