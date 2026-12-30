import SwiftUI
import UniformTypeIdentifiers

// MARK: - Trakt Settings

enum TraktSettingsPolicy {
    static let connectedStatusMessage = "Connected to Trakt."
    static let autoScrobbleDescription =
        "With Auto-Scrobble, a film or episode you watch to the end is marked as watched at Trakt, even when Sync Watch History is off."
    static let authorizationTimedOutMessage = "Authorization timed out. Please try again."
    static let cannotSyncMissingCredentialsMessage = "Cannot sync: Trakt credentials are missing."
    static let missingCredentialsHelpMessage =
        "Enter your Trakt Client ID and Secret in the Advanced section below to enable login."

    static func shouldShowMissingCredentialsHelp(
        hasCredentials: Bool,
        hasBundledCredentials: Bool
    ) -> Bool {
        !hasCredentials && !hasBundledCredentials
    }

    static func advancedCredentialsDescription(hasBundledCredentials: Bool) -> String {
        hasBundledCredentials
            ? "Optional: override the built-in Trakt API credentials with your own."
            : "Register an app at trakt.tv/oauth/applications to get these. Use `urn:ietf:wg:oauth:2.0:oob` as the redirect URI."
    }

    static func initialPollInterval(_ interval: Int) -> Int {
        max(interval, 1)
    }

    enum DevicePollDecision: Equatable {
        case continuePolling(nextInterval: Int)
        case authorized(access: String, refresh: String?)
    }

    static func devicePollDecision(
        for result: DevicePollResult,
        currentInterval: Int
    ) -> DevicePollDecision {
        switch result {
        case .pending:
            return .continuePolling(nextInterval: currentInterval)
        case .slowDown:
            return .continuePolling(nextInterval: currentInterval + 1)
        case .success(let access, let refresh):
            return .authorized(access: access, refresh: refresh)
        }
    }

    static func formattedSyncDate(
        _ isoString: String,
        now: Date = Date()
    ) -> String {
        let formatter = ISO8601DateFormatter()
        let date =
            formatter.date(from: isoString)
            ?? {
                let fractional = ISO8601DateFormatter()
                fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                return fractional.date(from: isoString)
            }()
        guard let date else { return isoString }
        let relative = RelativeDateTimeFormatter()
        relative.unitsStyle = .abbreviated
        return relative.localizedString(for: date, relativeTo: now)
    }
}

struct TrustedTraktDeviceCode: Sendable {
    let response: DeviceCodeResponse
    let verificationURL: URL
}

@MainActor
enum TraktDeviceCodeFlowRunner {
    typealias Request = @MainActor () async throws -> DeviceCodeResponse

    static func requestTrustedDeviceCode(
        shouldContinue: @MainActor () -> Bool,
        request: Request
    ) async throws -> TrustedTraktDeviceCode? {
        guard shouldContinue(), !Task.isCancelled else { return nil }
        let response = try await request()
        guard shouldContinue(), !Task.isCancelled else { return nil }
        guard let verificationURL = TraktVerificationURLPolicy.trustedURL(
            from: response.verificationUrl
        ) else {
            throw TraktError.untrustedVerificationURL
        }
        return TrustedTraktDeviceCode(
            response: response,
            verificationURL: verificationURL
        )
    }
}

enum SyncSettingsErrorPresentationPolicy {
    static func displayMessage(for error: Error) -> String {
        IndexerLogSanitizer.displayMessage(for: error)
    }
}

struct TraktSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL
    @State private var isConnected = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var autoScrobble = false
    @State private var syncWatchlist = true
    @State private var syncHistory = true
    @State private var syncRatings = true
    @State private var syncFolders = false
    @State private var isSyncing = false
    @State private var lastSyncDate: String?
    @State private var syncResultMessage: String?

    // Device code flow
    @State private var isAuthenticating = false
    @State private var deviceUserCode: String?
    @State private var deviceVerificationURL: String?
    @State private var pollTask: Task<Void, Never>?

    // Advanced (manual credentials)
    @State private var showAdvanced = false
    @State private var clientId = ""
    @State private var clientSecret = ""
    /// Debounced client ID / secret saves (see DebouncedSettingWriter).
    @State private var credentialWriterBox = TraktCredentialWriterBox()
    @State private var resetInvalidated = false
    @State private var savedValues = SavedSettingValues()
    @VPConfirmation private var confirmDisconnect = false
    private let disablesAutomaticReload: Bool

    init(
        initialIsConnected: Bool = false,
        initialStatusMessage: String? = nil,
        initialAutoScrobble: Bool = false,
        initialSyncWatchlist: Bool = true,
        initialSyncHistory: Bool = true,
        initialSyncRatings: Bool = true,
        initialSyncFolders: Bool = false,
        initialIsSyncing: Bool = false,
        initialLastSyncDate: String? = nil,
        initialSyncResultMessage: String? = nil,
        initialIsAuthenticating: Bool = false,
        initialDeviceUserCode: String? = nil,
        initialDeviceVerificationURL: String? = nil,
        initialShowAdvanced: Bool = false,
        initialClientId: String = "",
        initialClientSecret: String = "",
        disablesAutomaticReload: Bool = false
    ) {
        _isConnected = State(initialValue: initialIsConnected)
        _statusMessage = State(initialValue: initialStatusMessage)
        _autoScrobble = State(initialValue: initialAutoScrobble)
        _syncWatchlist = State(initialValue: initialSyncWatchlist)
        _syncHistory = State(initialValue: initialSyncHistory)
        _syncRatings = State(initialValue: initialSyncRatings)
        _syncFolders = State(initialValue: initialSyncFolders)
        _isSyncing = State(initialValue: initialIsSyncing)
        _lastSyncDate = State(initialValue: initialLastSyncDate)
        _syncResultMessage = State(initialValue: initialSyncResultMessage)
        _isAuthenticating = State(initialValue: initialIsAuthenticating)
        _deviceUserCode = State(initialValue: initialDeviceUserCode)
        _deviceVerificationURL = State(initialValue: initialDeviceVerificationURL)
        _showAdvanced = State(initialValue: initialShowAdvanced)
        _clientId = State(initialValue: initialClientId)
        _clientSecret = State(initialValue: initialClientSecret)
        self.disablesAutomaticReload = disablesAutomaticReload
    }

    var body: some View {
        VPPageShell(title: "Trakt", suppressesBackgroundMaterial: true) {
            connectionSection
            if isConnected {
                syncSection
            }
            syncOptionsSection
            advancedSection
        }
        .navigationTitle("")
        .task {
            guard !disablesAutomaticReload else { return }
            await reloadPersistedState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .settingsDidChange)) { _ in
            guard !disablesAutomaticReload else { return }
            Task { await reloadPersistedState() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appDidResetAllData)) { _ in
            guard !disablesAutomaticReload else { return }
            resetInvalidated = false
            Task { await reloadPersistedState() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            resetInvalidated = true
            pollTask?.cancel()
            pollTask = nil
            isAuthenticating = false
            credentialWriterBox.writer?.cancelAll()
        }
        .onDisappear {
            pollTask?.cancel()
            pollTask = nil
            // pollForAuthorization's cancellation returns never clear the
            // in-progress flag; reset it here so a retained view can't stay
            // wedged in the authenticating state.
            isAuthenticating = false
            guard !disablesAutomaticReload else { return }
            if !resetInvalidated { credentialWriterBox.writer?.flush() }
        }
        .onChange(of: autoScrobble) { _, newValue in
            guard savedValues.isViewersChange(newValue, SettingsKeys.traktAutoScrobble) else { return }
            let manager = appState.settingsManager
            Task { await persistBool(newValue, key: SettingsKeys.traktAutoScrobble, settingsManager: manager) }
        }
        .onChange(of: syncWatchlist) { _, newValue in
            guard savedValues.isViewersChange(newValue, SettingsKeys.traktSyncWatchlist) else { return }
            let manager = appState.settingsManager
            Task { await persistBool(newValue, key: SettingsKeys.traktSyncWatchlist, settingsManager: manager) }
        }
        .onChange(of: syncHistory) { _, newValue in
            guard savedValues.isViewersChange(newValue, SettingsKeys.traktSyncHistory) else { return }
            let manager = appState.settingsManager
            Task { await persistBool(newValue, key: SettingsKeys.traktSyncHistory, settingsManager: manager) }
        }
        .onChange(of: syncRatings) { _, newValue in
            guard savedValues.isViewersChange(newValue, SettingsKeys.traktSyncRatings) else { return }
            let manager = appState.settingsManager
            Task { await persistBool(newValue, key: SettingsKeys.traktSyncRatings, settingsManager: manager) }
        }
        .onChange(of: syncFolders) { _, newValue in
            guard savedValues.isViewersChange(newValue, SettingsKeys.traktSyncFolders) else { return }
            let manager = appState.settingsManager
            Task { await persistBool(newValue, key: SettingsKeys.traktSyncFolders, settingsManager: manager) }
        }
        .alert(
            "Trakt Error",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "Unknown error")
        }
        .vpConfirmationReplay($confirmDisconnect, dialog: true)
        .confirmationDialog(
            "Disconnect Trakt?",
            isPresented: $confirmDisconnect.presentation,
            titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) {
                disconnect()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops Trakt sync and scrobbling for this app until you sign in again.")
        }
    }

    // MARK: - Connection

    @ViewBuilder
    private var connectionSection: some View {
        VPCard {
          VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Account")
            if isConnected {
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(VPColor.success)
                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Disconnect", role: .destructive) {
                    confirmDisconnect = true
                }
                .buttonStyle(VPButtonStyle(kind: .destructive))
            } else if isAuthenticating,
                      let code = deviceUserCode,
                      let urlString = deviceVerificationURL,
                      let verificationURL = TraktVerificationURLPolicy.trustedURL(from: urlString) {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Waiting for authorization\u{2026}", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.medium))

                    Text("Go to the link below and enter this code:")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 16) {
                        Text(code)
                            .vpScaledFont(28, weight: .bold, design: .monospaced)
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)

                        Button {
                            #if canImport(UIKit)
                            UIPasteboard.general.string = code
                            #elseif canImport(AppKit)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(code, forType: .string)
                            #endif
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityLabel("Copy Trakt device code")
                        .accessibilityHint("Copies the authorization code to the clipboard.")
                    }

                    Button {
                        openURL(verificationURL)
                    } label: {
                        Label("Open verification page", systemImage: "safari")
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))

                    ProgressView()
                        .controlSize(.small)
                }

                Button("Cancel", role: .cancel) {
                    cancelDeviceFlow()
                }
            } else {
                Button {
                    beginDeviceCodeFlow()
                } label: {
                    Label("Login with Trakt", systemImage: "person.crop.circle.badge.checkmark")
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .disabled(!hasCredentials)

                if TraktSettingsPolicy.shouldShowMissingCredentialsHelp(
                    hasCredentials: hasCredentials,
                    hasBundledCredentials: TraktDefaults.hasBundledCredentials
                ) {
                    Text(TraktSettingsPolicy.missingCredentialsHelpMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
          }
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        VPCard {
          VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Sync")
            Button {
                Task { await performSync() }
            } label: {
                HStack {
                    if isSyncing {
                        ProgressView()
                            .controlSize(.small)
                        Text("Syncing\u{2026}")
                    } else {
                        Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            .disabled(isSyncing)

            if let lastSyncDate {
                HStack {
                    Text("Last synced")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(formattedSyncDate(lastSyncDate))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            }

            if let syncResultMessage {
                Text(syncResultMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
          }
        }
    }

    private var syncOptionsSection: some View {
        VPCard {
          VStack(alignment: .leading, spacing: VPSpace.normal) {
            VPSectionHeader(title: "Sync Options")
            Toggle("Auto-Scrobble", isOn: $autoScrobble)
            Text(TraktSettingsPolicy.autoScrobbleDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Sync Watchlist", isOn: $syncWatchlist)
            Toggle("Sync Watch History", isOn: $syncHistory)
            Toggle("Sync Ratings", isOn: $syncRatings)
            Toggle("Sync Folders as Trakt Lists", isOn: $syncFolders)
          }
        }
    }

    // MARK: - Advanced

    @ViewBuilder
    private var advancedSection: some View {
        VPCard {
            DisclosureGroup("Trakt API Credentials", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    HStack(alignment: .bottom) {
                        VPSettingsField("Trakt client ID") { TextField("", text: $clientId).vpSettingsFieldSurface() }
                        PasteFieldButton { clientId = $0 }
                            .accessibilityLabel("Paste Trakt client ID from clipboard")
                            .accessibilityHint("Pastes the Trakt client ID into the field.")
                    }
                    HStack(alignment: .bottom) {
                        VPSettingsField("Trakt client secret") { SecureField("", text: $clientSecret).vpSettingsFieldSurface() }
                        PasteFieldButton { clientSecret = $0 }
                            .accessibilityLabel("Paste Trakt client secret from clipboard")
                            .accessibilityHint("Pastes the Trakt client secret into the field.")
                    }

                    Text(
                        TraktSettingsPolicy.advancedCredentialsDescription(
                            hasBundledCredentials: TraktDefaults.hasBundledCredentials
                        )
                    )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, VPSpace.tight)
            }
            .tint(VPColor.textPrimary)
        }
        .onChange(of: clientId) { _, newValue in
            guard savedValues.isViewersChange(newValue, SettingsKeys.traktClientId) else { return }
            savedValues.schedule(newValue, SettingsKeys.traktClientId, with: credentialWriter)
        }
        .onChange(of: clientSecret) { _, newValue in
            guard savedValues.isViewersChange(newValue, SettingsKeys.traktClientSecret) else { return }
            savedValues.schedule(newValue, SettingsKeys.traktClientSecret, with: credentialWriter)
        }
    }

    // MARK: - Device Code Flow

    /// Effective credentials: user-entered override or bundled defaults.
    private var resolvedCredentials: (clientId: String, clientSecret: String)? {
        TraktDefaults.resolvedCredentials(
            userClientId: clientId,
            userClientSecret: clientSecret
        )
    }

    private var hasCredentials: Bool {
        resolvedCredentials != nil
    }

    @MainActor
    private func beginDeviceCodeFlow() {
        guard !resetInvalidated, !appState.isResettingAllData else { return }
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            await startDeviceCodeFlow()
        }
    }

    @MainActor
    private func startDeviceCodeFlow() async {
        guard !Task.isCancelled,
              !resetInvalidated,
              !appState.isResettingAllData,
              let creds = resolvedCredentials else {
            return
        }
        let settingsManager = appState.settingsManager

        let service = TraktSyncService(clientId: creds.clientId, clientSecret: creds.clientSecret)

        do {
            guard let trustedDeviceCode = try await TraktDeviceCodeFlowRunner.requestTrustedDeviceCode(
                shouldContinue: {
                    !resetInvalidated && !appState.isResettingAllData
                },
                request: {
                    try await service.requestDeviceCode()
                }
            ) else {
                return
            }
            let deviceCode = trustedDeviceCode.response
            let verificationURL = trustedDeviceCode.verificationURL
            errorMessage = nil
            isAuthenticating = true
            deviceUserCode = deviceCode.userCode
            deviceVerificationURL = verificationURL.absoluteString

            openURL(verificationURL)

            await pollForAuthorization(
                service: service,
                deviceCode: deviceCode.deviceCode,
                interval: deviceCode.interval,
                expiresIn: deviceCode.expiresIn,
                settingsManager: settingsManager
            )
        } catch {
            guard !Task.isCancelled, !resetInvalidated else { return }
            errorMessage = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
        }
    }

    @MainActor
    private func pollForAuthorization(
        service: TraktSyncService,
        deviceCode: String,
        interval: Int,
        expiresIn: Int,
        settingsManager: SettingsManager
    ) async {
        let deadline = Date().addingTimeInterval(TimeInterval(expiresIn))
        var pollInterval = TraktSettingsPolicy.initialPollInterval(interval)

        while Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(pollInterval))
            guard !Task.isCancelled,
                  !resetInvalidated,
                  !appState.isResettingAllData else {
                return
            }

            do {
                let result = try await service.pollDeviceToken(deviceCode: deviceCode)
                guard !Task.isCancelled,
                      !resetInvalidated,
                      !appState.isResettingAllData else {
                    return
                }
                switch TraktSettingsPolicy.devicePollDecision(
                    for: result,
                    currentInterval: pollInterval
                ) {
                case .continuePolling(let nextInterval):
                    pollInterval = nextInterval
                    continue
                case .authorized(let access, let refresh):
                    do {
                        guard !Task.isCancelled,
                              !resetInvalidated,
                              !appState.isResettingAllData else {
                            return
                        }
                        try await settingsManager.setTraktTokenPair(
                            accessToken: access,
                            refreshToken: refresh
                        )
                        NotificationCenter.default.post(name: .settingsDidChange, object: nil)
                        errorMessage = nil
                        isConnected = true
                        isAuthenticating = false
                        deviceUserCode = nil
                        deviceVerificationURL = nil
                        statusMessage = TraktSettingsPolicy.connectedStatusMessage
                        return
                    } catch {
                        guard !Task.isCancelled, !resetInvalidated else { return }
                        isAuthenticating = false
                        deviceUserCode = nil
                        deviceVerificationURL = nil
                        errorMessage = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
                        return
                    }
                }
            } catch {
                guard !Task.isCancelled, !resetInvalidated else { return }
                isAuthenticating = false
                deviceUserCode = nil
                deviceVerificationURL = nil
                errorMessage = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
                return
            }
        }

        if !Task.isCancelled {
            isAuthenticating = false
            deviceUserCode = nil
            deviceVerificationURL = nil
            errorMessage = TraktSettingsPolicy.authorizationTimedOutMessage
        }
    }

    private func cancelDeviceFlow() {
        pollTask?.cancel()
        pollTask = nil
        isAuthenticating = false
        deviceUserCode = nil
        deviceVerificationURL = nil
    }

    private func disconnect() {
        pollTask?.cancel()
        pollTask = nil
        Task {
            do {
                try await appState.disconnectTrakt()
                await MainActor.run {
                    isConnected = false
                    isAuthenticating = false
                    deviceUserCode = nil
                    deviceVerificationURL = nil
                    statusMessage = nil
                    errorMessage = nil
                }
            } catch {
                await MainActor.run {
                    errorMessage = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
                }
            }
        }
    }

    @MainActor
    private func reloadPersistedState() async {
        let reload = savedValues.beginReload(), settings = appState.settingsManager
        let savedID = await savedText(SettingsKeys.traktClientId)
        let savedSecret = await savedText(SettingsKeys.traktClientSecret)
        let tokenPair = try? await settings.getTraktTokenPair()
        // Never set is off, as the player treats it.
        let scrobble = await savedSwitch(SettingsKeys.traktAutoScrobble, default: false)
        let watchlist = await savedSwitch(SettingsKeys.traktSyncWatchlist)
        let history = await savedSwitch(SettingsKeys.traktSyncHistory)
        let ratings = await savedSwitch(SettingsKeys.traktSyncRatings)
        let folders = await savedSwitch(SettingsKeys.traktSyncFolders, default: false)
        let syncDate = try? await settings.getString(key: SettingsKeys.traktLastSyncDate)
        // A reload that began later knows more.
        guard savedValues.isLatest(reload) else { return }

        clientId = savedValues.take(savedID, SettingsKeys.traktClientId, shown: clientId)
        clientSecret = savedValues.take(savedSecret, SettingsKeys.traktClientSecret, shown: clientSecret)
        autoScrobble = savedValues.take(scrobble, SettingsKeys.traktAutoScrobble, shown: autoScrobble)
        syncWatchlist = savedValues.take(watchlist, SettingsKeys.traktSyncWatchlist, shown: syncWatchlist)
        syncHistory = savedValues.take(history, SettingsKeys.traktSyncHistory, shown: syncHistory)
        syncRatings = savedValues.take(ratings, SettingsKeys.traktSyncRatings, shown: syncRatings)
        syncFolders = savedValues.take(folders, SettingsKeys.traktSyncFolders, shown: syncFolders)
        lastSyncDate = syncDate

        if let tokenPair, tokenPair.isConnected {
            isConnected = true
            statusMessage = TraktSettingsPolicy.connectedStatusMessage
        } else {
            isConnected = false
            statusMessage = nil
            isAuthenticating = false
            deviceUserCode = nil
            deviceVerificationURL = nil
        }
    }

    /// Nil when it can't be read; what is shown then stays.
    private func savedSwitch(_ key: String, default value: Bool = true) async -> Bool? {
        try? await appState.settingsManager.getBool(key: key, default: value)
    }

    /// Empty when never set, nil when it can't be read.
    private func savedText(_ key: String) async -> String? {
        do { return try await appState.settingsManager.getString(key: key) ?? "" } catch { return nil }
    }

    /// Half a second after typing stops, or on leaving the page.
    private var credentialWriter: DebouncedSettingWriter {
        if let writer = credentialWriterBox.writer { return writer }
        let settingsManager = appState.settingsManager
        let writer = DebouncedSettingWriter(delay: .milliseconds(500),
                                            isSuspended: { [appState] in appState.isResettingAllData },
                                            onError: { _ in }) { key, value in
            // persistString shows its own error message.
            await persistString(value, key: key, settingsManager: settingsManager)
        }
        credentialWriterBox.writer = writer
        return writer
    }

    // MARK: - Sync

    @MainActor
    private func performSync() async {
        isSyncing = true
        syncResultMessage = nil
        defer { isSyncing = false }

        guard let result = await appState.performTraktSyncAndRefreshLocalState() else {
            syncResultMessage = TraktSettingsPolicy.cannotSyncMissingCredentialsMessage
            return
        }

        let unread = TraktSyncOrchestrator.unreadSwitchMessage
        syncResultMessage = result.errors.contains(unread) ? "\(result.summary) \(unread)" : result.summary
        lastSyncDate = try? await appState.settingsManager.getString(key: SettingsKeys.traktLastSyncDate)
    }

    private func formattedSyncDate(_ isoString: String) -> String {
        TraktSettingsPolicy.formattedSyncDate(isoString)
    }

    private func persistBool(_ value: Bool, key: String, settingsManager: SettingsManager) async {
        do {
            await MainActor.run {
                errorMessage = nil
            }
            try await settingsManager.setBool(key: key, value: value)
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        } catch {
            await MainActor.run {
                errorMessage = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
            }
        }
    }

    private func persistString(_ value: String?, key: String, settingsManager: SettingsManager) async {
        do {
            await MainActor.run {
                errorMessage = nil
            }
            try await settingsManager.setString(key: key, value: value)
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        } catch {
            await MainActor.run {
                errorMessage = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
            }
        }
    }
}

@MainActor
final class TraktCredentialWriterBox {
    var writer: DebouncedSettingWriter?
}
