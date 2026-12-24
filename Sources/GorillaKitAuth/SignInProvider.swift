import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

// SignInProvider is a service a person can sign in with on its own web
// page: GitHub, X, Claude and ChatGPT. Unlike Apple (the system's
// sheet) and Google (the app's own provider), the SDK runs these
// itself, in the system's web sign-in sheet; see
// AuthClient.authorizeWithProvider and AuthConfig.signInReturnURL.
//
// The raw value is the method's name as auth has it.
public enum SignInProvider: String, CaseIterable, Sendable, Hashable {
    case github
    case x
    case claude
    case chatgpt

    // name is the provider's own name, as its button says it.
    public var name: String {
        switch self {
        case .github: return AuthScreenStrings.providerGitHub
        case .x: return AuthScreenStrings.providerX
        case .claude: return AuthScreenStrings.providerClaude
        case .chatgpt: return AuthScreenStrings.providerChatGPT
        }
    }
}

// ProviderPurpose is what the person goes to the provider for: to sign
// in, or to add the provider to the account they are signed in to. The
// credential of one does not work for the other, and one made to link
// works only for the account that was signed in as it was made.
public enum ProviderPurpose: String, Sendable, Hashable {
    case signIn = "sign_in"
    case link
}

// ProviderCredential is what a person comes back from the provider's
// page with: auth's ticket, and the verifier that proves the ticket is
// this attempt's. It lives in memory only, works for ten minutes, and
// is used up when it opens a session (or leads to the terms step).
// Keep it while the sign-in waits for an authenticator code or the
// restore of an account: the same one is sent again.
public struct ProviderCredential: Sendable, Equatable {
    public let provider: SignInProvider
    internal let ticket: String
    internal let verifier: String
}

// Printing a credential, or anything that carries one, shows neither
// its ticket nor its verifier.
extension ProviderCredential: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "ProviderCredential(\(provider.rawValue), <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["provider": provider]) }
}

// ProviderVerifier makes an attempt's verifier and its challenge
// (RFC 7636, S256): only the challenge is sent as the attempt starts.
internal enum ProviderVerifier {
    static func make() -> (verifier: String, challenge: String) {
        // 32 random bytes in base64url.
        let verifier = NonceGenerator.make().raw
        return (verifier, challenge(for: verifier))
    }

    static func challenge(for verifier: String) -> String {
        #if canImport(CryptoKit)
        return Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
        #else
        return verifier
        #endif
    }
}

// ProviderReturn reads the URL the web step came back with.
internal enum ProviderReturn: Equatable {
    case ticket(String)
    case cancelled
    case failed(String)

    // read takes only a URL that is the app's return URL, for the
    // provider the attempt went to.
    static func read(_ url: URL, expecting returnURL: URL, provider: SignInProvider) -> ProviderReturn {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let expected = URLComponents(url: returnURL, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == expected.scheme?.lowercased(),
              (parts.host ?? "").lowercased() == (expected.host ?? "").lowercased(),
              path(parts) == path(expected) else {
            return .failed("came back to another address")
        }
        // Said twice, there is no telling which is auth's.
        for name in ["gk_provider", "gk_ticket", "gk_signin_error"]
        where (parts.queryItems ?? []).filter({ $0.name == name }).count > 1 {
            return .failed("came back with more than one \(name)")
        }
        func value(_ name: String) -> String? {
            parts.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard value("gk_provider") == provider.rawValue else {
            return .failed("came back from another provider")
        }
        if let error = value("gk_signin_error") {
            return error == "cancelled" ? .cancelled : .failed("the provider refused")
        }
        guard let ticket = value("gk_ticket") else {
            return .failed("came back without a ticket")
        }
        return .ticket(ticket)
    }

    // path without the slash a server may add to an address that is
    // only a host.
    private static func path(_ parts: URLComponents) -> String {
        parts.path == "/" ? "" : parts.path
    }
}
