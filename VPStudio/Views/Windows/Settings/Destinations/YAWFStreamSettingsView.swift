import SwiftUI

enum YAWFStreamSettingsPolicy {
    static func normalizedCredential(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedServerURL(
        _ value: String,
        allowsInsecureHTTP: Bool
    ) throws -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try YAWFStreamURLPolicy.normalizedServerURL(
            trimmed,
            allowsInsecureHTTP: allowsInsecureHTTP
        )
    }

    /// What Save asks for. Turning the connection off always works: an address
    /// that can't be used is then left out, and `refusedAddress` says why.
    static func draft(
        isEnabled: Bool,
        signsIn: Bool,
        serverURL: String,
        username: String,
        password: String,
        allowsInsecureHTTP: Bool
    ) throws -> (connection: YAWFStreamConnectionDraft, refusedAddress: (any Error)?) {
        var address: URL?
        var refusal: (any Error)?
        do {
            address = try normalizedServerURL(serverURL, allowsInsecureHTTP: allowsInsecureHTTP)
        } catch {
            guard !isEnabled, !signsIn else { throw error }
            refusal = error
        }
        return (.init(isEnabled: isEnabled, serverURL: address, username: normalizedCredential(username),
                      password: normalizedCredential(password), allowsInsecureHTTP: allowsInsecureHTTP,
                      leavesSavedAddress: refusal != nil), refusal)
    }

    static func canConnect(
        serverURL: String,
        username: String,
        password: String,
        allowsInsecureHTTP: Bool
    ) -> Bool {
        guard (try? normalizedServerURL(
            serverURL,
            allowsInsecureHTTP: allowsInsecureHTTP
        )) != nil else {
            return false
        }
        return normalizedCredential(username) != nil && normalizedCredential(password) != nil
    }
}

struct YAWFStreamSettingsView: View {
    @Environment(\.browsingExperience) private var experience
    @Environment(AppState.self) private var appState
    @State private var isEnabled = false
    @State private var serverURL = ""
    @State private var username = ""
    @State private var password = ""
    @State private var allowsInsecureHTTP = false
    @State private var totpCode = ""
    @State private var codeChallenge: YAWFStreamError?
    @FocusState private var isCodeFocused: Bool
    @State private var notice: SettingsInlineNotice?
    @State private var hasLoadedSettings = false
    @State private var hasSavedServer = false
    @State private var isLoadingSettings = false
    @State private var isWorking = false
    @State private var operationID: UUID?
    @State private var operationTask: Task<Void, Never>?
    private let disablesAutomaticTasks: Bool

    private var addressNeedsHTTPS: Bool {
        do {
            _ = try YAWFStreamSettingsPolicy.normalizedServerURL(serverURL, allowsInsecureHTTP: true)
            return false
        } catch {
            return error as? YAWFStreamError == .insecureHTTPLocalOnly
        }
    }

    private var canConnect: Bool {
        YAWFStreamSettingsPolicy.canConnect(
            serverURL: serverURL,
            username: username,
            password: password,
            allowsInsecureHTTP: allowsInsecureHTTP
        )
    }

    init(
        initialEnabled: Bool = false,
        initialServerURL: String = "",
        initialUsername: String = "",
        initialPassword: String = "",
        initialAllowsInsecureHTTP: Bool = false,
        initialTOTPCode: String = "",
        initialNotice: SettingsInlineNotice? = nil,
        disablesAutomaticTasks: Bool = false
    ) {
        _isEnabled = State(initialValue: initialEnabled)
        _serverURL = State(initialValue: initialServerURL)
        _username = State(initialValue: initialUsername)
        _password = State(initialValue: initialPassword)
        _allowsInsecureHTTP = State(initialValue: initialAllowsInsecureHTTP)
        _totpCode = State(initialValue: initialTOTPCode)
        _notice = State(initialValue: initialNotice)
        _hasLoadedSettings = State(initialValue: disablesAutomaticTasks)
        _hasSavedServer = State(initialValue: (try? YAWFStreamSettingsPolicy.normalizedServerURL(
            initialServerURL, allowsInsecureHTTP: initialAllowsInsecureHTTP)) != nil)
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    var body: some View {
        VPPageShell(
            title: "YAWF Stream Server",
            subtitle: "Use your YAWF Stream (formerly DebridStreamer) server as a unified source and resolver.",
            suppressesBackgroundMaterial: true
        ) {
            if let notice {
                SettingsNoticeBanner(notice: notice)
            }

            if hasLoadedSettings {
                connectionForm
                if hasSavedServer {
                    savedConnectionDestinations
                }
            } else {
                VPSettingsSection(title: "Saved Connection", systemImage: "server.rack") {
                    if isLoadingSettings || notice == nil {
                        ProgressView("Loading saved connection")
                    } else {
                        Button("Reload Saved Connection") { Task { await loadSettings() } }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            }
        }
        .navigationTitle("")
        .task {
            guard !disablesAutomaticTasks, !hasLoadedSettings else { return }
            await loadSettings()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            operationTask?.cancel()
            operationTask = nil
            operationID = nil
            isWorking = false
            password = ""
            clearCodeChallenge()
            hasLoadedSettings = false
            hasSavedServer = false
            notice = .info("Reload the saved connection after reset.")
        }
        .onDisappear {
            operationTask?.cancel()
            totpCode = ""
        }
        .onChange(of: serverURL) { _, _ in clearCodeChallenge() }
        .onChange(of: username) { _, _ in clearCodeChallenge() }
    }

    @ViewBuilder
    private var connectionForm: some View {
        Group {
            VPSettingsSection(
                title: "Server",
                systemImage: "server.rack",
                footnote: "VPStudio signs in with a cookie session, but playback receives only YAWF's short-lived, single-stream capability. Your account cookie and password are never sent to the player."
            ) {
                Toggle(isOn: $isEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Use YAWF Stream")
                            .font(VPFont.rowTitle)
                            .foregroundStyle(VPColor.textPrimary)
                        Text("Merge server results into the source picker and resolve them through YAWF.")
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                    }
                }
                .frame(minHeight: VPSpace.minTapTarget)

                Divider().overlay(VPColor.specularDim)

                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("Server URL")
                        .font(VPFont.captionEmph)
                        .foregroundStyle(VPColor.textSecondary)
                    TextField("https://stream.example.com", text: $serverURL)
                        // Filled fields have no name of their own: VoiceOver would read only the value.
                        .accessibilityLabel("YAWF server URL")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .vpSettingsFieldSurface()
                        .accessibilityHint("Enter the root URL of your YAWF Stream server.")
                }

                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("Username")
                        .font(VPFont.captionEmph)
                        .foregroundStyle(VPColor.textSecondary)
                    TextField("YAWF username", text: $username)
                        .accessibilityLabel("YAWF username")
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .vpSettingsFieldSurface()
                }

                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("Password")
                        .font(VPFont.captionEmph)
                        .foregroundStyle(VPColor.textSecondary)
                    HStack(spacing: VPSpace.tight) {
                        SecureField("YAWF password", text: $password)
                            .accessibilityLabel("YAWF password")
                        PasteFieldButton { password = $0 }
                            .accessibilityLabel("Paste YAWF Stream password")
                    }
                    .vpSettingsFieldSurface()
                }
            }

            VPSettingsSection(
                title: "Connection Security",
                systemImage: allowsInsecureHTTP ? "lock.open.trianglebadge.exclamationmark" : "lock.shield"
            ) {
                Toggle(isOn: $allowsInsecureHTTP) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Allow insecure local HTTP")
                            .font(VPFont.rowTitle)
                            .foregroundStyle(VPColor.textPrimary)
                        Text("Only on a network you trust: others on it can read your password and session, and on another network the same address can be someone else’s device. Works with a private IP address, a name without a dot such as nas, or a name ending in .local.")
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                    }
                }
                .frame(minHeight: VPSpace.minTapTarget)

                if addressNeedsHTTPS {
                    SettingsNoticeBanner(notice: .warning(YAWFStreamError.insecureHTTPLocalOnly.localizedDescription))
                } else if allowsInsecureHTTP {
                    SettingsNoticeBanner(
                        notice: .warning(
                            "HTTP exposes sign-in traffic to anyone who can observe that network. Prefer HTTPS or a trusted private tunnel."
                        )
                    )
                }
            }
        }
        .disabled(isWorking)

        VPSettingsSection(title: "Sign In", systemImage: "checkmark.shield",
            footnote: "Sign In & Save verifies your account before replacing the saved connection. Your one-time code is never saved.") {
            if let codeChallenge {
                SettingsNoticeBanner(notice: .warning(codeChallenge == .twoFactorCodeRequired
                    ? "This server requires a code. Enter the current six-digit code from your authenticator."
                    : "That code didn’t work. Enter a fresh six-digit code."))
            }

            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text(codeChallenge == nil ? "Two-factor code (optional)" : "Two-factor code")
                    .font(VPFont.captionEmph)
                    .foregroundStyle(VPColor.textSecondary)
                SecureField("Six-digit code", text: $totpCode)
                    .accessibilityLabel("Two-factor code")
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($isCodeFocused)
                    .vpSettingsFieldSurface()
                    .disabled(isWorking)
            }

            YAWFConnectionActions(isWorking: isWorking, canSignIn: canConnect,
                canSaveWithoutSignIn: !isEnabled || canConnect,
                onSignIn: { scheduleOperation(signIn: true) }, onSave: { scheduleOperation(signIn: false) })
        }
    }

    @ViewBuilder
    private var savedConnectionDestinations: some View {
        VPSettingsSection(title: "Server Website", systemImage: "globe",
            footnote: "Open your saved server on the web or share its address with another device.") {
            NavigationLink {
                YAWFServerWebsiteView()
                    .modifier(VPNavigationTitleModifier(replacesBackButton: true))
            } label: {
                Label("Open & Share Address", systemImage: "arrow.up.right.square")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isWorking)
            .accessibilityIdentifier("yawf.website.destination")
        }

        VPSettingsSection(title: "Viewing Profile", systemImage: "person.2",
            footnote: "Uses the saved YAWF connection. Local history and settings stay on this device.") {
            NavigationLink {
                YAWFViewingProfilesView()
                    .modifier(VPNavigationTitleModifier(replacesBackButton: true))
            } label: {
                Label("Switch Viewing Profile", systemImage: "person.2")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isWorking)
            if experience == .advanced {
                NavigationLink {
                    YAWFServerAccountsView()
                        .modifier(VPNavigationTitleModifier(replacesBackButton: true))
                } label: {
                    Label("View Server Accounts", systemImage: "person.text.rectangle")
                        .frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isWorking)
                .accessibilityIdentifier("yawf.accounts.destination")
            }
            NavigationLink {
                YAWFProfileCredentialsView()
                    .modifier(VPNavigationTitleModifier(replacesBackButton: true))
            } label: {
                Label("Manage YAWF Credentials", systemImage: "key")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isWorking)
            .accessibilityIdentifier("yawf.credentials.destination")
            if experience == .advanced {
                NavigationLink {
                    YAWFTwoFactorView()
                        .modifier(VPNavigationTitleModifier(replacesBackButton: true))
                } label: {
                    Label("Two-Factor Sign-In", systemImage: "lock.shield")
                        .frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isWorking)
                .accessibilityIdentifier("yawf.totp.destination")
            }
        }

        VPSettingsSection(title: "Activity & Usage", systemImage: "chart.bar",
            footnote: "Uses your saved server connection. Save connection changes below before opening reports.") {
            NavigationLink {
                YAWFServerOverviewView()
                    .modifier(VPNavigationTitleModifier(replacesBackButton: true))
            } label: {
                Label("Open Server Activity", systemImage: "server.rack")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isWorking)
            Text("Check server activity, data usage, and open streams, or sign out other devices on your account. Administrator reports follow your permissions.")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            NavigationLink {
                YAWFTitleRequestsView()
                    .modifier(VPNavigationTitleModifier(replacesBackButton: true))
            } label: {
                Label("Household Requests", systemImage: "tray.full")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isWorking)
            .accessibilityIdentifier("yawf.requests.destination")
            NavigationLink {
                YAWFServerLibraryView()
                    .modifier(VPNavigationTitleModifier(replacesBackButton: true))
            } label: {
                Label("YAWF Library", systemImage: "folder.circle")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isWorking)
            .accessibilityIdentifier("yawf.library.destination")
            if experience == .advanced {
                NavigationLink {
                    YAWFServerInvitesView()
                        .modifier(VPNavigationTitleModifier(replacesBackButton: true))
                } label: {
                    Label("Manage Server Invitations", systemImage: "person.badge.plus")
                        .frame(minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isWorking)
            }
        }
    }

    private func scheduleOperation(signIn: Bool) {
        guard hasLoadedSettings, operationID == nil, !appState.isResettingAllData else { return }
        let draft: YAWFStreamConnectionDraft
        let refusedAddress: (any Error)?
        do {
            (draft, refusedAddress) = try YAWFStreamSettingsPolicy.draft(isEnabled: isEnabled, signsIn: signIn,
                serverURL: serverURL, username: username, password: password, allowsInsecureHTTP: allowsInsecureHTTP)
        } catch {
            notice = .warning(IndexerLogSanitizer.displayMessage(for: error))
            return
        }
        let intent: YAWFStreamClient.ConnectionSaveIntent = signIn ? .signIn(code: totpCode) : .settingsOnly
        let client = appState.yawfStreamClient
        let generation = appState.dataMutationGeneration
        let id = UUID()
        operationID = id
        notice = nil
        clearCodeChallenge()
        isWorking = true
        operationTask = Task { @MainActor in
            @MainActor func ownsSettings() -> Bool {
                generation == appState.dataMutationGeneration && !appState.isResettingAllData
            }
            defer {
                if operationID == id {
                    operationID = nil
                    isWorking = false
                    operationTask = nil
                }
            }
            do {
                try await client.saveConnection(draft, intent: intent)
                let sessionNotRemoved = await client.savedSessionNotRemoved
                guard ownsSettings() else { return }
                if refusedAddress == nil { hasSavedServer = draft.serverURL != nil }
                notifyConnectionChanged()
                guard operationID == id, !Task.isCancelled else { return }
                if let url = draft.serverURL { serverURL = url.absoluteString }
                if signIn, sessionNotRemoved {
                    notice = .warning("Signed in and saved, but an earlier session couldn’t be removed from this device. VPStudio won’t use it again.")
                } else if signIn {
                    notice = .success(draft.isEnabled
                        ? "Signed in and saved. Confirm your viewing profile before browsing."
                        : "Signed in and saved. Turn on Use YAWF Stream and save to include server results.")
                } else if let refusedAddress {
                    notice = .info("YAWF Stream is disabled and its session is removed from this device. The saved server address was not changed. "
                        + IndexerLogSanitizer.displayMessage(for: refusedAddress))
                } else {
                    notice = .success(draft.isEnabled
                        ? "YAWF Stream settings saved without testing sign-in."
                        : "YAWF Stream is disabled and its session is removed from this device. Your server details remain saved.")
                }
            } catch is CancellationError {
                return
            } catch let error as YAWFStreamError where error == .twoFactorCodeRequired || error == .invalidTwoFactorCode {
                guard operationID == id, ownsSettings(), !Task.isCancelled else { return }
                codeChallenge = error
                isCodeFocused = true
            } catch {
                guard operationID == id, ownsSettings() else { return }
                if error is YAWFConnectionUpdateError {
                    hasLoadedSettings = false
                    notifyConnectionChanged()
                    notice = .warning(IndexerLogSanitizer.displayMessage(for: error))
                } else if !Task.isCancelled {
                    let message = IndexerLogSanitizer.displayMessage(for: error)
                    notice = .warning(signIn ? "Not saved. " + message : message)
                }
            }
        }
    }

    private func clearCodeChallenge() {
        totpCode = ""
        codeChallenge = nil
        isCodeFocused = false
    }

    private func notifyConnectionChanged() {
        appState.invalidateYAWFDiscovery()
        NotificationCenter.default.post(name: .settingsDidChange, object: nil)
        NotificationCenter.default.post(name: .yawfCatalogConnectionDidChange, object: nil)
    }

    private func loadSettings() async {
        guard !isLoadingSettings, !appState.isResettingAllData else { return }
        let generation = appState.dataMutationGeneration
        isLoadingSettings = true
        defer { isLoadingSettings = false }
        let manager = appState.settingsManager
        do {
            async let storedEnabled = manager.getBool(key: SettingsKeys.yawfStreamEnabled)
            async let storedURL = manager.getString(key: SettingsKeys.yawfStreamBaseURL)
            async let storedUsername = manager.getString(key: SettingsKeys.yawfStreamUsername)
            async let storedPassword = manager.getString(key: SettingsKeys.yawfStreamPassword)
            async let storedHTTP = manager.getBool(key: SettingsKeys.yawfStreamAllowInsecureHTTP)
            let values = try await (
                storedEnabled,
                storedURL,
                storedUsername,
                storedPassword,
                storedHTTP
            )
            guard !Task.isCancelled, generation == appState.dataMutationGeneration, !appState.isResettingAllData else { return }
            isEnabled = values.0
            serverURL = values.1 ?? ""
            username = values.2 ?? ""
            password = values.3 ?? ""
            allowsInsecureHTTP = values.4
            hasSavedServer = (try? YAWFStreamSettingsPolicy.normalizedServerURL(serverURL,
                allowsInsecureHTTP: allowsInsecureHTTP)) != nil
            hasLoadedSettings = true
            notice = nil
        } catch {
            guard !Task.isCancelled, generation == appState.dataMutationGeneration, !appState.isResettingAllData else { return }
            notice = .warning(IndexerLogSanitizer.displayMessage(for: error))
        }
    }
}

struct YAWFConnectionActions: View {
    let isWorking: Bool
    let canSignIn: Bool
    let canSaveWithoutSignIn: Bool
    let onSignIn: () -> Void
    let onSave: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                signInButton
                saveButton
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                signInButton
                saveButton
            }
        }
    }

    private var signInButton: some View {
        Button(action: onSignIn) {
            Label(isWorking ? "Working…" : "Sign In & Save",
                systemImage: isWorking ? "hourglass" : "checkmark.shield")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .disabled(isWorking || !canSignIn)
        .accessibilityIdentifier("yawf.connection.signInAndSave")
    }

    private var saveButton: some View {
        Button(action: onSave) {
            Label("Save Without Signing In", systemImage: "tray.and.arrow.down")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .disabled(isWorking || !canSaveWithoutSignIn)
        .accessibilityIdentifier("yawf.connection.saveWithoutSignIn")
    }
}
