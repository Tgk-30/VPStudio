import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Settings → YAWF Stream → Two-Factor Sign-In (owners and admins).
/// The setup key is displayed once and kept only in this view's memory.
struct YAWFTwoFactorView: View {
    enum Phase: Equatable {
        case loading
        case off
        case settingUp(YAWFTwoFactorEnrollment)
        case on
        case unavailable(String)
    }

    /// What the page asks of the server. Apart from it so that the page can be shown with stand-in answers.
    struct Server {
        var status: @MainActor () async throws -> YAWFTwoFactorStatus
        var begin: @MainActor () async throws -> YAWFTwoFactorEnrollment
        var confirm: @MainActor (_ code: String) async throws -> Void
        var disable: @MainActor (_ password: String, _ code: String) async throws -> Void

        init(_ client: YAWFStreamClient) {
            status = { try await client.twoFactorStatus() }
            begin = { try await client.beginTwoFactorEnrollment() }
            confirm = { try await client.confirmTwoFactor(code: $0) }
            disable = { try await client.disableTwoFactor(password: $0, code: $1) }
        }

        init(status: @escaping @MainActor () async throws -> YAWFTwoFactorStatus,
             begin: @escaping @MainActor () async throws -> YAWFTwoFactorEnrollment,
             confirm: @escaping @MainActor (String) async throws -> Void,
             disable: @escaping @MainActor (String, String) async throws -> Void) {
            self.status = status
            self.begin = begin
            self.confirm = confirm
            self.disable = disable
        }
    }

    @Environment(AppState.self) private var appState
    @State private var phase: Phase = .loading
    @State private var code = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var notice: SettingsInlineNotice?
    /// The answer to a code that was sent. It stands beside the field: at the top of a long page nobody saw it.
    @State private var codeNotice: SettingsInlineNotice?
    @State private var reveal: VPPageReveal?
    @State private var revision = 0
    private let standIn: Server?
    private var server: Server { standIn ?? Server(appState.yawfStreamClient) }
    private static let noticeID = "yawf.totp.notice", codeNoticeID = "yawf.totp.codeNotice"

    init(standIn: Server? = nil, initialPhase: Phase = .loading, initialCode: String = "", initialPassword: String = "") {
        self.standIn = standIn
        _phase = State(initialValue: initialPhase)
        _code = State(initialValue: initialCode)
        _password = State(initialValue: initialPassword)
    }

    var body: some View {
        VPPageShell(title: "Two-Factor Sign-In",
                    subtitle: "Require a code from an authenticator app when this YAWF account signs in.",
                    suppressesBackgroundMaterial: true, reveal: reveal) {
            if let notice { SettingsNoticeBanner(notice: notice).id(Self.noticeID) }
            content
        }
        .navigationTitle("")
        .task(id: revision) {
            // Only a page shown with a stand-in opens on a later step.
            if standIn != nil, revision == 0, phase != .loading { return }
            await load()
        }
        .onDisappear {
            code = ""
            password = ""
            codeNotice = nil
            if case .settingUp = phase { phase = .loading }
        }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            ProgressView("Checking two-factor sign-in…")
        case .unavailable(let message):
            Label(message, systemImage: "lock.shield").foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try Again", systemImage: "arrow.clockwise") { revision &+= 1 }
                .buttonStyle(VPButtonStyle(kind: .secondary))
        case .off:
            VPSettingsSection(title: "Off", systemImage: "lock.open",
                              footnote: "Other devices stay signed in. They’ll need a code the next time they sign in.") {
                Text("Your account signs in with a password only.")
                Button("Set Up Two-Factor Sign-In", systemImage: "lock.shield") { start() }
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .disabled(isWorking)
                    .accessibilityIdentifier("yawf.totp.start")
            }
        case .settingUp(let enrollment):
            setup(enrollment)
        case .on:
            YAWFTwoFactorOnSection(password: $password, code: $code, isWorking: isWorking, notice: codeNotice,
                                   noticeID: Self.codeNoticeID, onTurnOff: disable)
        }
    }

    private func setup(_ enrollment: YAWFTwoFactorEnrollment) -> some View {
        VPSettingsSection(title: "Set Up", systemImage: "qrcode",
                          footnote: "Keep this key private. Anyone with it can generate your codes. Starting setup again replaces it.") {
            Text("1. Scan this code with an authenticator app on your phone, or enter the key by hand.")
                .fixedSize(horizontal: false, vertical: true)
            if let image = Self.qrImage(enrollment.otpauthUrl) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                    .padding(12)
                    .background(.white, in: .rect(cornerRadius: VPRadius.chip))
                    .accessibilityLabel("QR code for your authenticator app")
            }
            Text(enrollment.groupedSecret)
                .font(.system(.title3, design: .monospaced))
                .textSelection(.enabled)
                .accessibilityLabel("Setup key \(enrollment.secret.map(String.init).joined(separator: " "))")
                .accessibilityIdentifier("yawf.totp.secret")
            Text("2. Enter the six-digit code the app shows.")
            YAWFTwoFactorCodeField(code: $code)
            if let codeNotice { SettingsNoticeBanner(notice: codeNotice).id(Self.codeNoticeID) }
            HStack {
                Button("Turn On", systemImage: "checkmark.shield") { confirm() }
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .disabled(isWorking || !YAWFTwoFactorError.isSixDigitCode(code))
                    .accessibilityIdentifier("yawf.totp.confirm")
                Button("Cancel") { code = ""; codeNotice = nil; phase = .off }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
        }
    }

    private func load() async {
        phase = .loading
        do {
            let status = try await server.status()
            guard !Task.isCancelled else { return }
            // A setup started elsewhere can't be finished without its key.
            phase = status.enabled ? .on : .off
        } catch {
            guard !Task.isCancelled else { return }
            phase = .unavailable(Self.message(error))
        }
    }

    private func start() {
        run {
            let enrollment = try await server.begin()
            code = ""
            phase = .settingUp(enrollment)
        }
    }

    private func confirm() {
        let entered = code
        run(answersCode: true) {
            try await server.confirm(entered)
            code = ""
            phase = .on
            tell(.success("Two-factor sign-in is on."))
        }
    }

    private func disable() {
        let entered = code, secret = password
        run(answersCode: true) {
            try await server.disable(secret, entered)
            code = ""
            password = ""
            phase = .off
            tell(.success("Two-factor sign-in is off."))
        }
    }

    /// `answersCode`: a failure belongs beside the code that was sent.
    private func run(answersCode: Bool = false, _ work: @escaping @MainActor () async throws -> Void) {
        guard !isWorking, !appState.isResettingAllData else { return }
        isWorking = true
        notice = nil
        codeNotice = nil
        Task { @MainActor in
            defer { isWorking = false }
            do { try await work() } catch { tell(.warning(Self.message(error)), besideCode: answersCode) }
        }
    }

    private func tell(_ words: SettingsInlineNotice, besideCode: Bool = false) {
        if besideCode { codeNotice = words } else { notice = words }
        reveal = VPPageReveal(id: besideCode ? Self.codeNoticeID : Self.noticeID)
    }

    static func message(_ error: any Error) -> String {
        if let error = error as? YAWFTwoFactorError { return error.localizedDescription }
        switch error {
        case YAWFCatalogError.sessionExpired: return "Your YAWF sign-in expired. Sign in again above, then return here."
        case YAWFCatalogError.connectionChanged: return "The YAWF connection changed. Try again."
        default: return "Couldn’t reach your YAWF server. Check the connection and try again."
        }
    }

    static func qrImage(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: .init(scaleX: 8, y: 8)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// The page once the second step is on: password and code, both needed to turn it off. Apart from the page so that it can be
/// shown without a server.
struct YAWFTwoFactorOnSection: View {
    @Binding var password: String
    @Binding var code: String
    let isWorking: Bool
    var notice: SettingsInlineNotice?
    var noticeID = ""
    let onTurnOff: () -> Void

    var body: some View {
        VPSettingsSection(title: "On", systemImage: "lock.shield.fill",
                          footnote: "Turning this off needs your password and a current code, so a lost authenticator can’t be used to remove it.") {
            Text("Sign-ins to this account ask for a six-digit code.")
            VPSettingsField("Account password") {
                SecureField("", text: $password)
                    .textContentType(.password)
                    .vpSettingsFieldSurface()
                    .accessibilityIdentifier("yawf.totp.password")
            }
            YAWFTwoFactorCodeField(code: $code)
            if let notice { SettingsNoticeBanner(notice: notice).id(noticeID) }
            Button("Turn Off", systemImage: "lock.open", role: .destructive, action: onTurnOff)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isWorking || password.isEmpty || !YAWFTwoFactorError.isSixDigitCode(code))
                .accessibilityIdentifier("yawf.totp.disable")
        }
    }
}

private struct YAWFTwoFactorCodeField: View {
    @Binding var code: String

    var body: some View {
        VPSettingsField("Six-digit code") {
            TextField("", text: Binding(get: { code }, set: { code = String($0.filter(\.isNumber).prefix(6)) }))
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(.body, design: .monospaced))
                .vpSettingsFieldSurface()
                .accessibilityIdentifier("yawf.totp.code")
        }
    }
}
