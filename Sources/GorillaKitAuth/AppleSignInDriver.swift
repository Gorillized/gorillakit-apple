import Foundation
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

// Result of an Apple sign-in attempt. hashedNonce is what the SDK posts
// to gkit-auth as the `nonce` field of POST /v1/sessions/apple — it is
// the SHA-256 (base64url) of the per-attempt random nonce, the same
// value Apple writes back into the identity token's `nonce` claim.
// Posting the SAME hashed value the backend's apple.Verifier compares
// against the claim closes the nonce-binding loop.
internal struct AppleIdentityResult: Sendable, Equatable {
    let identityToken: String
    let hashedNonce: String
    let user: String
    let email: String?
}

// AppleSignInDriver is the seam tests stub out. Production wraps
// AuthenticationServices (`ASAuthorizationAppleIDProvider`); tests
// inject a fake driver returning a pre-canned token whose nonce claim
// matches the hashedNonce the SDK will send.
internal protocol AppleSignInDriver: Sendable {
    func signIn(hashedNonce: String) async throws -> AppleIdentityResult
}

// Generates a per-attempt random raw nonce and returns its SHA-256 in
// base64url. The raw nonce is intentionally NOT exposed — only the
// hash crosses the trust boundary, per Apple's recommended
// nonce-binding pattern.
internal enum NonceGenerator {
    static func make() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let result = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(result == errSecSuccess, "SecRandomCopyBytes failed")
        let raw = Data(bytes).base64URLEncodedString()
        return hashSHA256Base64URL(raw)
    }

    static func hashSHA256Base64URL(_ s: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(s.utf8))
        return Data(digest).base64URLEncodedString()
        #else
        return s
        #endif
    }
}

internal extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

#if canImport(AuthenticationServices) && (os(iOS) || os(macOS))

// Production AppleSignInDriver. Bridges AuthenticationServices'
// delegate-callback API into an async/throwing shape via a
// CheckedContinuation. The coordinator retains itself for the lifetime
// of the request — ASAuthorizationController only weakly references its
// delegate, so without the strong self-ref the callbacks would never
// fire.
internal final class ProductionAppleSignInDriver: AppleSignInDriver {
    let serviceID: String

    init(serviceID: String) {
        self.serviceID = serviceID
    }

    func signIn(hashedNonce: String) async throws -> AppleIdentityResult {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<AppleIdentityResult, Error>) in
            Task { @MainActor in
                let coordinator = SignInCoordinator(hashedNonce: hashedNonce)
                coordinator.start(continuation: cont)
            }
        }
    }
}

private final class SignInCoordinator: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding, @unchecked Sendable {
    private let hashedNonce: String
    private var continuation: CheckedContinuation<AppleIdentityResult, Error>?
    private var controller: ASAuthorizationController?
    private var selfRef: SignInCoordinator?

    init(hashedNonce: String) {
        self.hashedNonce = hashedNonce
    }

    func start(continuation: CheckedContinuation<AppleIdentityResult, Error>) {
        self.continuation = continuation
        self.selfRef = self
        let provider = ASAuthorizationAppleIDProvider()
        let request = provider.createRequest()
        request.requestedScopes = [.email, .fullName]
        request.nonce = hashedNonce
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        controller.performRequests()
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        defer { selfRef = nil }
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let identityToken = String(data: tokenData, encoding: .utf8) else {
            continuation?.resume(throwing: AuthError.appleSignInFailed(message: "missing identity token"))
            continuation = nil
            return
        }
        continuation?.resume(returning: AppleIdentityResult(
            identityToken: identityToken,
            hashedNonce: hashedNonce,
            user: credential.user,
            email: credential.email
        ))
        continuation = nil
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        defer { selfRef = nil }
        if let asErr = error as? ASAuthorizationError, asErr.code == .canceled {
            continuation?.resume(throwing: AuthError.appleSignInCancelled)
        } else {
            continuation?.resume(throwing: AuthError.appleSignInFailed(message: error.localizedDescription))
        }
        continuation = nil
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        #if os(iOS)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
           let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
            return window
        }
        return ASPresentationAnchor()
        #elseif os(macOS)
        return NSApplication.shared.keyWindow ?? ASPresentationAnchor()
        #else
        return ASPresentationAnchor()
        #endif
    }
}

#endif
