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

// Result of an Apple sign-in attempt. hashedNonce is the value the
// driver handed to Apple, which Apple writes into the identity token's
// `nonce` claim. It is NOT what the SDK posts to gkit-auth: the SDK
// posts the raw nonce (see AppleNonce), and the server hashes it and
// compares the result with the claim.
internal struct AppleIdentityResult: Sendable, Equatable {
    let identityToken: String
    let hashedNonce: String
    let user: String
    let email: String?
    // authorizationCode is the short-lived code Apple returns with the
    // token. The server redeems it for Apple's refresh token so it can
    // revoke the app's access when the account is deleted.
    var authorizationCode: String? = nil
}

// AppleSignInDriver is the seam tests stub out. Production wraps
// AuthenticationServices (`ASAuthorizationAppleIDProvider`); tests
// inject a fake driver returning a pre-canned token whose nonce claim
// is the hashedNonce the driver was given. The SDK then posts the raw
// nonce, never the hash.
internal protocol AppleSignInDriver: Sendable {
    func signIn(hashedNonce: String) async throws -> AppleIdentityResult
}

// One sign-in attempt's nonce, in its two forms.
//
// `hashed` goes to Apple, which copies it into the identity token.
// `raw` goes only to gkit-auth, in the body of POST /v1/sessions/apple.
// The server hashes the raw value and compares it with the token's
// claim, so someone who captured the identity token (and with it the
// hash) still cannot sign in: they do not have the raw value.
internal struct AppleNonce: Sendable, Equatable {
    let raw: String
    let hashed: String
}

// Generates a per-attempt random nonce. The hash is the lowercase hex
// SHA-256 of the raw nonce's UTF-8 bytes, which is what the server
// computes (apple.HashNonce in the Go code).
internal enum NonceGenerator {
    static func make() -> AppleNonce {
        var bytes = [UInt8](repeating: 0, count: 32)
        let result = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(result == errSecSuccess, "SecRandomCopyBytes failed")
        let raw = Data(bytes).base64URLEncodedString()
        return AppleNonce(raw: raw, hashed: hashSHA256Hex(raw))
    }

    static func hashSHA256Hex(_ s: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(s.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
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
            email: credential.email,
            authorizationCode: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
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
        // Not the sign-in card's own panel: the app's window under it.
        return SheetAnchor.current ?? ASPresentationAnchor()
        #else
        return ASPresentationAnchor()
        #endif
    }
}

#endif
