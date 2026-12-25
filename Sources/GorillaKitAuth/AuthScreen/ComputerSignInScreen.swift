#if os(iOS)
@preconcurrency import AVFoundation
import SwiftUI
import UIKit

public extension View {
    // gkComputerSignIn opens the screen that signs a computer in: the
    // camera reads the QR code the sign-in window shows there, and the
    // person approves it here. For someone signed in, in a project with
    // qr_sign_in on. The app's Info.plist needs
    // NSCameraUsageDescription and NSFaceIDUsageDescription.
    //
    // onSignedIn is called once for each computer the person approved.
    func gkComputerSignIn(
        isPresented: Binding<Bool>,
        auth: AuthClient,
        theme: AuthScreenTheme = .default,
        onSignedIn: @escaping () -> Void = {}
    ) -> some View {
        modifier(ComputerSignInCover(isPresented: isPresented, auth: auth, theme: theme, onSignedIn: onSignedIn))
    }
}

private struct ComputerSignInCover: ViewModifier {
    @Binding var isPresented: Bool
    let auth: AuthClient
    let theme: AuthScreenTheme
    let onSignedIn: () -> Void
    // The app's light or dark, for the sheet: the camera's screen under
    // it is always dark, and would say so to the sheet.
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented) {
            ComputerSignInScreen(
                model: ComputerSignInModel(auth: auth), auth: auth, theme: theme, scheme: scheme,
                onSignedIn: onSignedIn, onClose: { isPresented = false })
        }
    }
}

// ComputerSignInButton opens it. It takes the app's own button style;
// its label is "Sign in on a computer" unless another is given.
public struct ComputerSignInButton<Label: View>: View {
    private let auth: AuthClient
    private let theme: AuthScreenTheme
    private let onSignedIn: () -> Void
    private let label: Label
    @State private var presented = false

    public init(
        auth: AuthClient,
        theme: AuthScreenTheme = .default,
        onSignedIn: @escaping () -> Void = {},
        @ViewBuilder label: () -> Label
    ) {
        self.auth = auth
        self.theme = theme
        self.onSignedIn = onSignedIn
        self.label = label()
    }

    public var body: some View {
        Button(action: { presented = true }) { label }
            .tapFeedback(on: presented)
            .gkComputerSignIn(isPresented: $presented, auth: auth, theme: theme, onSignedIn: onSignedIn)
    }
}

public extension ComputerSignInButton where Label == Text {
    init(auth: AuthClient, theme: AuthScreenTheme = .default, onSignedIn: @escaping () -> Void = {}) {
        self.init(auth: auth, theme: theme, onSignedIn: onSignedIn) {
            Text(AuthScreenStrings.computerButton)
        }
    }
}

// MARK: - The screen

struct ComputerSignInScreen: View {
    @StateObject private var model: ComputerSignInModel
    @StateObject private var camera = CodeCamera()
    @ObservedObject private var auth: AuthClient
    private let appTheme: AuthScreenTheme
    private let onSignedIn: () -> Void
    private let onClose: () -> Void
    @State private var look: SignInLook?
    @State private var sheetHeight: CGFloat = 420
    private let scheme: ColorScheme
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    init(
        model: @autoclosure @escaping () -> ComputerSignInModel, auth: AuthClient, theme: AuthScreenTheme,
        scheme: ColorScheme, onSignedIn: @escaping () -> Void, onClose: @escaping () -> Void
    ) {
        _model = StateObject(wrappedValue: model())
        self.auth = auth
        self.appTheme = theme
        self.scheme = scheme
        self.onSignedIn = onSignedIn
        self.onClose = onClose
    }

    private var theme: AuthScreenTheme { appTheme.resolving(look) }

    private var isScanning: Bool {
        if case .scanning = model.phase { return true }
        return false
    }

    // showsSheet: there is something to answer or to read.
    private var showsSheet: Bool {
        switch model.phase {
        case .asking, .done, .failed, .unsure: return true
        case .scanning, .looking: return false
        }
    }

    var body: some View {
        screen
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
            .sheet(isPresented: sheetShown) { sheet }
            .task {
                look = auth.cachedSignInLook
                let model = model
                camera.onCode = { text in Task { await model.scanned(text) } }
                await camera.start()
            }
            .task {
                // Someone signed in since an earlier launch: nothing has
                // asked how the project looks yet.
                guard auth.cachedSignInOptions == nil else { return }
                _ = try? await auth.signInOptions()
                look = auth.cachedSignInLook
            }
            .onChange(of: model.phase) { _, now in changed(to: now) }
            .onChange(of: scenePhase) { _, now in
                // Back from Settings, where the camera may have been allowed.
                if now == .active, camera.state != .running { Task { await camera.start() } }
            }
            .onDisappear {
                camera.stop()
                model.leave()
            }
            .sensoryFeedback(.success, trigger: isDone) { _, done in done }
    }

    private var isDone: Bool {
        if case .done = model.phase { return true }
        return false
    }

    private func changed(to phase: ComputerSignInModel.Phase) {
        if isScanning {
            // Once the sheet is gone: a code still in view is read again
            // at once, and may bring the next sheet.
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                if isScanning { camera.reading = true }
            }
        } else {
            camera.reading = false
        }
        if isDone { onSignedIn() }
    }

    // Swiping the sheet away closes the screen, which says no for a
    // question that was not answered. Nothing can be swiped away while
    // an answer is on its way.
    private var sheetShown: Binding<Bool> {
        Binding(get: { showsSheet }, set: { shown in
            if !shown, showsSheet { close() }
        })
    }

    private var sheet: some View {
        let drawn = theme.resolved(scheme)
        // It scrolls where it is taller than the screen: large text, or a
        // phone on its side.
        return ScrollView {
            ComputerSheet(model: model, onDone: close)
                .background {
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { sheetHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, height in sheetHeight = height }
                    }
                }
        }
            .scrollBounceBehavior(.basedOnSize)
            .environment(\.authScreenTheme, theme)
            .environment(\.authScreenCompact, true)
            .interactiveDismissDisabled(model.answering != nil || model.unsure)
            .presentationDetents([.height(sheetHeight)])
            .presentationBackground(theme.palette(for: scheme).sheet)
            .presentationCornerRadius(28)
            .environment(\.colorScheme, drawn)
            .preferredColorScheme(drawn)
    }

    private var screen: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if camera.state == .running {
                CameraPicture(session: camera.session)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                // The words stay readable over a bright picture.
                LinearGradient(
                    stops: [.init(color: .black.opacity(0.7), location: 0), .init(color: .clear, location: 0.45)],
                    startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    closeButton
                }
                head.padding(.top, 24)
                Spacer(minLength: 24)
                if camera.state == .running {
                    ScanFrame(looking: model.phase == .looking)
                        .frame(maxWidth: 240, maxHeight: 240)
                        .aspectRatio(1, contentMode: .fit)
                }
                Spacer(minLength: 24)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
        }
    }

    private var closeButton: some View {
        Button(action: close) {
            GlyphIcon(.close)
                .frame(width: 18, height: 18)
                .foregroundStyle(.white)
                .frame(width: WindowStyle.minTap, height: WindowStyle.minTap)
                .background(Circle().fill(.black.opacity(0.55)))
                .contentShape(Circle())
        }
        .buttonStyle(PressDim())
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel(AuthScreenStrings.close)
        .accessibilityIdentifier("auth.computer.close")
    }

    private var line: String {
        switch camera.state {
        case .denied: return AuthScreenStrings.computerCameraOff
        case .interrupted: return AuthScreenStrings.computerCameraBusy
        case .missing: return AuthScreenStrings.computerNoCamera
        case .starting, .running:
            return model.phase == .scanning(notACode: true) ? AuthScreenStrings.computerNotACode : AuthScreenStrings.computerSub
        }
    }

    private var head: some View {
        VStack(spacing: 8) {
            Text(AuthScreenStrings.computerTitle)
                .font(.title.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(line)
                .font(.body)
                .foregroundStyle(.white.opacity(0.85))
                .accessibilityIdentifier("auth.computer.line")
            if camera.state == .denied {
                Button(AuthScreenStrings.computerOpenSettings) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .font(.body.weight(.semibold))
                .frame(minHeight: WindowStyle.minTap)
                .padding(.top, 8)
                .accessibilityIdentifier("auth.computer.settings")
            }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: line) { _, new in AccessibilityNotification.Announcement(new).post() }
    }

    private func close() {
        model.leave()
        onClose()
    }
}

// ScanFrame is the four corners the code goes between.
private struct ScanFrame: View {
    let looking: Bool

    var body: some View {
        ZStack {
            Corners()
                .stroke(.white, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                .shadow(color: .black.opacity(0.45), radius: 3)
            if looking {
                WindowSpinner(color: .white, size: 32)
                    .padding(18)
                    .background(Circle().fill(.black.opacity(0.6)))
            }
        }
        .accessibilityHidden(!looking)
    }

    private struct Corners: Shape {
        func path(in rect: CGRect) -> Path {
            let radius: CGFloat = 18
            let arm: CGFloat = 40
            var path = Path()
            for (x, y, dx, dy) in [
                (rect.minX, rect.minY, 1.0, 1.0), (rect.maxX, rect.minY, -1.0, 1.0),
                (rect.maxX, rect.maxY, -1.0, -1.0), (rect.minX, rect.maxY, 1.0, -1.0),
            ] {
                path.move(to: CGPoint(x: x, y: y + dy * arm))
                path.addLine(to: CGPoint(x: x, y: y + dy * radius))
                path.addQuadCurve(to: CGPoint(x: x + dx * radius, y: y), control: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x + dx * arm, y: y))
            }
            return path
        }
    }
}

// MARK: - The sheet

// ComputerSheet asks the person, and says how it ended.
struct ComputerSheet: View {
    @ObservedObject var model: ComputerSignInModel
    let onDone: () -> Void
    private var style = WindowStyle()

    init(model: ComputerSignInModel, onDone: @escaping () -> Void) {
        self.model = model
        self.onDone = onDone
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            switch model.sheetPhase {
            case .asking(let computer):
                asking(computer)
            case .done(let computer):
                head(.done, AuthScreenStrings.computerDoneTitle, computer.browser)
                words(AuthScreenStrings.computerDoneSub)
                MainButton(title: AuthScreenStrings.doneButton, identifier: "auth.computer.done", action: onDone)
            case .failed(let message):
                head(.glyph(.close), AuthScreenStrings.computerFailedTitle, nil)
                words(message)
                MainButton(title: AuthScreenStrings.computerScanAgain, identifier: "auth.computer.again") {
                    model.scanAgain()
                }
            case .unsure:
                head(.glyph(.close), AuthScreenStrings.computerUnsureTitle, nil)
                words(AuthScreenStrings.computerUnsure)
                MainButton(title: AuthScreenStrings.doneButton, identifier: "auth.computer.done", action: onDone)
            case .scanning, .looking, nil:
                EmptyView()
            }
        }
        .onChange(of: model.sheetPhase) { _, now in
            // What had VoiceOver's focus is gone with the last words.
            if let said = ComputerSheet.title(of: now) { AccessibilityNotification.Announcement(said).post() }
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 12)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func title(of phase: ComputerSignInModel.Phase?) -> String? {
        switch phase {
        case .asking: return AuthScreenStrings.computerAskTitle
        case .done: return AuthScreenStrings.computerDoneTitle
        case .failed: return AuthScreenStrings.computerFailedTitle
        case .unsure: return AuthScreenStrings.computerUnsureTitle
        case .scanning, .looking, nil: return nil
        }
    }

    // The X says no to a question, and only closes anything else.
    private func pressedClose() {
        guard case .asking = model.phase else { return onDone() }
        Task { if await model.deny() { onDone() } }
    }

    private func head(_ icon: HeadIcon, _ title: String, _ sub: String?) -> some View {
        HStack(alignment: .center, spacing: 12) {
            HeadIconView(icon, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(style.font(20, .semibold, title: true))
                    .foregroundStyle(style.palette.ink)
                    .accessibilityAddTraits(.isHeader)
                if let sub {
                    Text(sub)
                        .font(style.font(15))
                        .foregroundStyle(style.palette.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            RoundButton(.close, label: AuthScreenStrings.close, identifier: "auth.computer.sheet.close", cancels: true, action: pressedClose)
                .disabled(model.answering != nil)
        }
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(style.font(15))
            .foregroundStyle(style.palette.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func asking(_ computer: ComputerSignInModel.Computer) -> some View {
        head(.logo, AuthScreenStrings.computerAskTitle, model.email)
        VStack(spacing: 0) {
            row(AuthScreenStrings.computerBrowser, computer.browser ?? AuthScreenStrings.computerBrowserUnknown)
            line
            row(AuthScreenStrings.computerNetwork, computer.sameNetwork ? AuthScreenStrings.computerNetworkSame : computer.address)
            line
            TimelineView(.periodic(from: .now, by: 30)) { context in
                row(AuthScreenStrings.computerAsked, ComputerSignInModel.asked(computer.requestedAt, now: context.date))
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(style.palette.fill))
        words(AuthScreenStrings.computerWarning)
        if let problem = model.problem {
            ErrorLine(problem)
        }
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                MainButton(
                    title: AuthScreenStrings.computerDeny, busy: model.answering == .deny,
                    dimmed: model.answering == .allow, secondary: true, identifier: "auth.computer.deny"
                ) {
                    Task {
                        if await model.deny() { onDone() }
                    }
                }
                MainButton(
                    title: AuthScreenStrings.computerApprove, busy: model.answering == .allow,
                    dimmed: model.answering == .deny, takesReturn: false, identifier: "auth.computer.approve"
                ) {
                    Task { await model.allow() }
                }
            }
            if let confirms {
                Text(confirms)
                    .font(style.font(13))
                    .foregroundStyle(style.palette.muted)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var confirms: String? {
        switch model.confirmation {
        case .faceID: return AuthScreenStrings.computerConfirmFaceID
        case .touchID: return AuthScreenStrings.computerConfirmTouchID
        case .passcode: return AuthScreenStrings.computerConfirmPasscode
        case nil: return nil
        }
    }

    private var line: some View {
        Rectangle().fill(style.palette.hairline).frame(height: 1)
    }

    // A name and its value: side by side, one over the other where the
    // text is too large for that.
    private func row(_ name: String, _ value: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(name).foregroundStyle(style.palette.muted)
                Spacer(minLength: 0)
                Text(value).foregroundStyle(style.palette.ink).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(style.palette.muted)
                Text(value).foregroundStyle(style.palette.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(style.font(16))
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - The camera

// CodeCamera runs the back camera and says what QR code it sees.
@MainActor
final class CodeCamera: NSObject, ObservableObject {
    // interrupted: another app has the camera, or the app shares the
    // screen where the camera is not allowed.
    enum State: Equatable { case starting, running, interrupted, denied, missing }

    @Published private(set) var state: State = .starting
    // onCode is told each code once.
    var onCode: ((String) -> Void)?
    private var reader = CodeReader()
    // reading is off while a code is being answered.
    var reading: Bool {
        get { reader.reading }
        set { reader.reading = newValue }
    }
    private var watching: [NSObjectProtocol] = []

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.gkit.auth.camera")
    private var ready = false
    private var wanted = false

    func start() async {
        wanted = true
        // Without its reason in Info.plist, asking for the camera ends
        // the app.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
            #if DEBUG
            print("GorillaKitAuth: gkComputerSignIn needs NSCameraUsageDescription in Info.plist")
            #endif
            state = .missing
            return
        }
        guard AVCaptureDevice.default(for: .video) != nil else {
            state = .missing
            return
        }
        guard await AVCaptureDevice.requestAccess(for: .video) else {
            state = .denied
            return
        }
        guard wanted else { return }
        guard ready || prepare() else {
            state = .missing
            return
        }
        watch()
        let session = session
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                if !session.isRunning { session.startRunning() }
                done.resume()
            }
        }
        guard wanted else {
            stop()
            return
        }
        // Not running although asked to: the camera is somebody else's
        // now, and the session says when it is free.
        state = session.isRunning ? .running : .interrupted
    }

    // watch follows what happens to a running camera.
    private func watch() {
        guard watching.isEmpty else { return }
        func on(_ name: Notification.Name, _ act: @escaping @MainActor (CodeCamera, Int?) -> Void) {
            watching.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: .main) { [weak self] note in
                let reason = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int
                MainActor.assumeIsolated { if let self, self.wanted { act(self, reason) } }
            })
        }
        on(AVCaptureSession.wasInterruptedNotification) { camera, reason in
            // The app went to the background: nobody else has the camera.
            let away = reason == AVCaptureSession.InterruptionReason.videoDeviceNotAvailableInBackground.rawValue
            camera.state = away ? .starting : .interrupted
        }
        on(AVCaptureSession.interruptionEndedNotification) { camera, _ in Task { await camera.start() } }
        on(AVCaptureSession.runtimeErrorNotification) { camera, _ in
            camera.state = .interrupted
            Task {
                try? await Task.sleep(for: .seconds(1))
                if camera.wanted { await camera.start() }
            }
        }
    }

    func stop() {
        watching.forEach(NotificationCenter.default.removeObserver)
        watching = []
        wanted = false
        let session = session
        queue.async { if session.isRunning { session.stopRunning() } }
    }

    private func prepare() -> Bool {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }
        let output = AVCaptureMetadataOutput()
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        guard session.canAddInput(input), session.canAddOutput(output) else { return false }
        session.addInput(input)
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else {
            session.removeInput(input)
            session.removeOutput(output)
            return false
        }
        output.metadataObjectTypes = [.qr]
        output.setMetadataObjectsDelegate(self, queue: .main)
        ready = true
        return true
    }
}

extension CodeCamera: AVCaptureMetadataOutputObjectsDelegate {
    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection
    ) {
        let text = objects.lazy.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }.first
        guard let text else { return }
        // The delegate's queue is the main one.
        MainActor.assumeIsolated {
            if reader.takes(text) { onCode?(text) }
        }
    }
}

private struct CameraPicture: UIViewRepresentable {
    let session: AVCaptureSession

    final class Picture: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer? { layer as? AVCaptureVideoPreviewLayer }
        private var turning: AVCaptureDevice.RotationCoordinator?
        private var turned: NSKeyValueObservation?

        func show(_ session: AVCaptureSession) {
            guard let preview, preview.session !== session else { return }
            preview.session = session
            preview.videoGravity = .resizeAspectFill
            if let device = (session.inputs.first as? AVCaptureDeviceInput)?.device {
                let turning = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
                self.turning = turning
                // A half turn of an iPad changes no size, so no layout
                // comes with it.
                turned = turning.observe(\.videoRotationAngleForHorizonLevelPreview) { [weak self] _, _ in
                    DispatchQueue.main.async { self?.setNeedsLayout() }
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            // An iPad, or a phone on its side: the picture stays upright.
            guard let angle = turning?.videoRotationAngleForHorizonLevelPreview,
                  let connection = preview?.connection, connection.isVideoRotationAngleSupported(angle) else { return }
            connection.videoRotationAngle = angle
        }
    }

    func makeUIView(context: Context) -> Picture {
        let view = Picture()
        view.show(session)
        return view
    }

    func updateUIView(_ view: Picture, context: Context) {
        view.show(session)
    }
}
#endif
