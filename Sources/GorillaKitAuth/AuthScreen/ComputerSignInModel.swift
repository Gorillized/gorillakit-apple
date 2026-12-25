import Foundation
#if canImport(Combine)
import Combine
#endif
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

// ComputerSignInModel is the phone's side of signing a computer in with
// its QR code: what the camera read, what the server says of it, and the
// person's answer. ComputerSignInScreen draws it.
@MainActor
final class ComputerSignInModel: ObservableObject {
    enum Phase: Equatable {
        // The camera looks for a code. notACode: it read one that is
        // something else.
        case scanning(notACode: Bool)
        case looking
        case asking(Computer)
        case done(Computer)
        // It did not work, and the person can scan again.
        case failed(String)
        // An approval was sent, and nothing says whether it counted.
        case unsure
    }

    // Computer is what the person is told of the one that asks.
    struct Computer: Equatable {
        // browser is nil when the server knows no name for it.
        var browser: String?
        var address: String
        var sameNetwork: Bool
        var requestedAt: Date
    }

    // Answer is the button in flight.
    enum Answer: Equatable { case allow, deny }

    @Published private(set) var phase: Phase = .scanning(notACode: false) {
        didSet {
            switch phase {
            case .asking, .done, .failed, .unsure: sheetPhase = phase
            case .scanning, .looking: break
            }
        }
    }
    // sheetPhase is the last phase the sheet had something to say in:
    // it goes on saying it while it slides away.
    @Published private(set) var sheetPhase: Phase?
    @Published private(set) var answering: Answer?
    // problem is what went wrong with an answer that can be given again.
    @Published private(set) var problem: String?
    // email is the signed-in account's address, when it has one.
    @Published private(set) var email: String?

    private let client: AuthClient
    private let owner: OwnerCheck
    private var code: String?
    // unsure: an approval was sent and its answer never came. The
    // computer may be signed in, so nothing here says it is not.
    @Published private(set) var unsure = false
    private var emailTask: Task<Void, Never>?

    init(auth: AuthClient, owner: OwnerCheck? = nil) {
        self.client = auth
        self.owner = owner ?? DeviceOwnerCheck()
    }

    // confirmation is how this device checks that it is its owner who
    // presses Approve; nil when it has no passcode to ask for.
    var confirmation: OwnerConfirmation? { owner.confirmation }

    // scanned takes what the camera read. While a code is being looked
    // up or answered, others are ignored.
    func scanned(_ text: String) async {
        guard case .scanning = phase else { return }
        guard let code = AuthClient.qrSignInCode(scanned: text) else {
            if phase != .scanning(notACode: true) { phase = .scanning(notACode: true) }
            return
        }
        self.code = code
        problem = nil
        phase = .looking
        loadEmail()
        do {
            let view = try await client.lookUpQRSignIn(code: code)
            guard self.code == code else {
                // Closed meanwhile. The look-up took the code for this
                // person, so the computer waits for them: that is a no.
                try? await client.answerQRSignIn(code: code, allow: false)
                return
            }
            unsure = false
            phase = .asking(Computer(
                browser: view.browser.flatMap { $0.isEmpty ? nil : $0 },
                address: view.requestedIp, sameNetwork: view.sameNetwork, requestedAt: view.requestedAt))
        } catch {
            guard self.code == code else { return }
            fail(error)
        }
    }

    // allow signs the computer in, once the device's owner is confirmed.
    func allow() async {
        guard case .asking(let computer) = phase, answering == nil, let code else { return }
        answering = .allow
        problem = nil
        defer { answering = nil }
        switch await owner.confirm(reason: AuthScreenStrings.computerConfirmReason) {
        case .yes:
            break
        case .cancelled:
            return
        case .failed:
            problem = AuthScreenStrings.computerNotConfirmed
            return
        }
        // The screen was closed while the passcode was being asked for:
        // that was a no.
        guard self.code == code else { return }
        do {
            try await client.answerQRSignIn(code: code, allow: true)
            self.code = nil
            unsure = false
            phase = .done(computer)
        } catch let error as AuthError where error.isRetryable {
            unsure = true
            problem = error.errorDescription
        } catch {
            fail(error)
        }
    }

    // deny turns the computer away, and says whether the screen can
    // close: at once, since a code nobody approved signs nobody in. Only
    // where an approval may have got through before does the no have to
    // arrive; when it does not, the person is told what that can mean.
    func deny() async -> Bool {
        guard case .asking = phase, answering == nil, let code else { return false }
        guard unsure else {
            leave()
            return true
        }
        answering = .deny
        problem = nil
        defer { answering = nil }
        do {
            try await client.answerQRSignIn(code: code, allow: false)
        } catch {
            fail(error)
            return false
        }
        self.code = nil
        unsure = false
        return true
    }

    // leave is the screen going away: a computer still waiting for an
    // answer is told no, so it does not go on saying "Approve on your
    // phone".
    func leave() {
        emailTask?.cancel()
        guard let code else { return }
        self.code = nil
        let client = client
        Task { try? await client.answerQRSignIn(code: code, allow: false) }
    }

    func scanAgain() {
        guard answering == nil else { return }
        code = nil
        problem = nil
        unsure = false
        phase = .scanning(notACode: false)
    }

    private func fail(_ error: Error) {
        code = nil
        let words = (error as? AuthError)?.errorDescription ?? AuthScreenStrings.errorUnexpected
        phase = unsure ? .unsure : .failed(words)
        unsure = false
    }

    private func loadEmail() {
        guard email == nil, emailTask == nil else { return }
        let client = client
        emailTask = Task { [weak self] in
            let methods = try? await client.listSignInMethods()
            guard !Task.isCancelled else { return }
            self?.email = methods?.first { $0.kind == "email" }?.email
            self?.emailTask = nil
        }
    }
}

extension ComputerSignInModel {
    // asked is when the computer asked, in words.
    nonisolated static func asked(_ at: Date, now: Date) -> String {
        guard now.timeIntervalSince(at) >= 60 else { return AuthScreenStrings.computerAskedNow }
        return RelativeDateTimeFormatter().localizedString(for: at, relativeTo: now)
    }
}

// CodeReader decides which of the codes a camera sees, many times a
// second, are said: each once, and none while one is being answered.
struct CodeReader {
    private var last: String?
    var reading = true {
        didSet { if reading, !oldValue { last = nil } }
    }

    mutating func takes(_ text: String) -> Bool {
        guard reading, text != last else { return false }
        last = text
        return true
    }
}

// MARK: - The device's owner

enum OwnerConfirmation: Equatable { case faceID, touchID, passcode }

enum OwnerAnswer: Equatable { case yes, cancelled, failed }

// OwnerCheck asks the device whether its owner is the one holding it.
@MainActor
protocol OwnerCheck {
    var confirmation: OwnerConfirmation? { get }
    func confirm(reason: String) async -> OwnerAnswer
}

// DeviceOwnerCheck asks for Face ID or Touch ID, and for the passcode
// where neither is set up. A device without a passcode has nothing to
// ask: the button alone answers there.
struct DeviceOwnerCheck: OwnerCheck {
    #if canImport(LocalAuthentication)
    private static func hasPasscode(_ context: LAContext) -> Bool {
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) { return true }
        return error?.code != LAError.passcodeNotSet.rawValue
    }

    var confirmation: OwnerConfirmation? {
        let context = LAContext()
        guard DeviceOwnerCheck.hasPasscode(context) else { return nil }
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return .passcode }
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default: return .passcode
        }
    }

    func confirm(reason: String) async -> OwnerAnswer {
        let context = LAContext()
        guard DeviceOwnerCheck.hasPasscode(context) else { return .yes }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) ? .yes : .failed
        } catch {
            return DeviceOwnerCheck.answer(to: error)
        }
    }

    // answer reads why the device did not confirm its owner. None of the
    // reasons is a yes.
    static func answer(to error: Error) -> OwnerAnswer {
        switch (error as? LAError)?.code {
        case .userCancel, .appCancel, .systemCancel: return .cancelled
        default: return .failed
        }
    }
    #else
    var confirmation: OwnerConfirmation? { nil }
    func confirm(reason: String) async -> OwnerAnswer { .yes }
    #endif
}
