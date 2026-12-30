import Combine
import SwiftUI

struct YAWFViewingProfilesView: View {
    @Environment(AppState.self) private var appState
    #if DEBUG && targetEnvironment(simulator)
    @State private var qaLeave: VPLeaveRequest?
    #endif
    @State private var snapshot: YAWFViewingProfiles?
    @State private var target: YAWFViewingProfiles.Profile?
    @State private var unlock = ""
    @State private var notice: SettingsInlineNotice?
    @State private var isLoading = true
    @State private var isSwitching = false
    @State private var reloadID = UUID()
    @State private var managesNames = false
    @State private var nameEdit: YAWFProfileNameEdit?
    @State private var proposedName = ""
    @State private var savingName: Task<Void, Never>?
    @State private var deletionTarget: YAWFViewingProfiles.Profile?
    @State private var deletingProfile: Task<Void, Never>?
    @State private var settingLimit: String?
    /// There is no usable session and the app may not sign in by itself.
    @State private var needsSignIn = false
    @State private var needsSignInCode = false
    @State private var signInCode = ""
    @State private var isSigningIn = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var didExerciseQA = false
    #endif

    var body: some View {
        VPPageShell(title: deletionTarget == nil ? "Who’s Watching?" : "Delete Viewing Profile?",
                    subtitle: deletionTarget == nil ? (managesNames ? "Manage viewing profiles on this YAWF Stream account."
                        : "Switch the viewing profile on your YAWF Stream server.") : nil,
                    suppressesBackgroundMaterial: true) {
            if let notice { SettingsNoticeBanner(notice: notice) }
            if isSwitching {
                ProgressView("Confirming the server’s active profile…")
            } else if isSigningIn {
                ProgressView("Signing in…")
            } else if needsSignIn {
                signInForm
            } else if isLoading {
                ProgressView("Checking viewing profiles…")
            } else if let snapshot {
                if managesNames, snapshot.canManageNames {
                    if let nameEdit { nameForm(nameEdit, snapshot: snapshot) }
                    else if let deletionTarget { deletionForm(deletionTarget, snapshot: snapshot) }
                    else { managementList(snapshot) }
                } else if let target, snapshot.profiles.contains(target) {
                    authorize(target, snapshot: snapshot)
                } else {
                    profileList(snapshot)
                }
            }
            if target == nil && nameEdit == nil && !isLoading && !isSwitching && !managesNames && !needsSignIn
                && !isSigningIn {
                Button("Reload Profiles", systemImage: "arrow.clockwise") { reload() }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        .background { VPLeavesPage(request: qaLeave) }
        #endif
        .task(id: reloadID) { await load(id: reloadID) }
        .onReceive(NotificationCenter.default.publisher(for: .settingsDidChange)) { _ in
            if !isSwitching { reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
            if !isSwitching {
                if appState.isSwitchingYAWFViewingProfile {
                    endManagement()
                    snapshot = nil
                    target = nil
                    unlock = ""
                    notice = nil
                    isLoading = true
                } else {
                    reload()
                }
            }
        }
        .onChange(of: appState.isResettingAllData) { _, resetting in
            if resetting {
                endManagement()
                target = nil
                unlock = ""
                snapshot = nil
                notice = nil
                isLoading = true
            } else {
                reload()
            }
        }
        .onDisappear { unlock = ""; target = nil; endManagement() }
    }

    private func profileList(_ snapshot: YAWFViewingProfiles) -> some View {
        VPSettingsSection(title: "Server Profiles", systemImage: "person.2",
            footnote: "This switches server viewing history and browsing. It does not change local history, settings, or restrictions on this device.") {
            if appState.activePlayerSession != nil {
                Text("Close the player to switch profiles.").font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            ForEach(snapshot.profiles) { profile in
                let choice = snapshot.selection(for: profile)
                if choice == .active || choice == .restrictedProfile || choice == .incompatibleLocks {
                    profileLabel(profile, choice: choice)
                        .accessibilityElement(children: .combine)
                } else {
                    Button {
                        choose(profile, in: snapshot)
                    } label: {
                        profileLabel(profile, choice: choice)
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(appState.activePlayerSession != nil)
                }
            }
            if snapshot.canManageNames {
                Button("Manage Profiles", systemImage: "person.crop.circle.badge.plus") {
                    notice = nil
                    managesNames = true
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("yawf.profiles.manage")
            }
        }
    }

    private func managementList(_ snapshot: YAWFViewingProfiles) -> some View {
        VPSettingsSection(title: "Manage Profiles", systemImage: "person.2",
            footnote: "Viewing profiles belong to this account. They aren’t separate logins.") {
            if snapshot.canAddProfile {
                Button("Add Profile", systemImage: "plus") { beginNameEdit(.create) }
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityIdentifier("yawf.profiles.add")
            } else {
                Text("This account has reached its viewing profile limit.")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            ForEach(snapshot.profiles) { profile in
                managementRow(profile, snapshot: snapshot)
            }
            Button("Done", systemImage: "checkmark") { endManagement() }
                .buttonStyle(VPButtonStyle(kind: .secondary))
        }
    }

    private func managementRow(_ profile: YAWFViewingProfiles.Profile, snapshot: YAWFViewingProfiles) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(profile.displayName).font(VPFont.rowTitle)
                .accessibilityAddTraits(.isHeader)
                // The viewing limit menu's choices, for VoiceOver.
                .accessibilityActions {
                    if snapshot.canSetViewingLimit(on: profile), settingLimit == nil {
                        Button("No viewing limit") { setLimit(nil, on: profile, snapshot: snapshot) }
                        ForEach(YAWFViewingProfiles.viewingLimits, id: \.self) { limit in
                            Button("Limit to \(limit)") { setLimit(limit, on: profile, snapshot: snapshot) }
                        }
                    }
                }
            if profile.id == snapshot.current.id || profile.isDefault == true {
                Text(profile.id == snapshot.current.id
                     ? (profile.isDefault == true ? "Current · Default profile" : "Current profile")
                     : "Default profile")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            if let limit = YAWFViewingProfiles.limitDescription(profile) {
                Label(limit, systemImage: "figure.and.child.holdinghands")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            if settingLimit == profile.id {
                ProgressView("Confirming the viewing limit…")
            }
            ViewThatFits(in: .horizontal) {
                HStack { managementActions(profile, snapshot: snapshot) }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) { managementActions(profile, snapshot: snapshot) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, VPSpace.tight)
    }

    @ViewBuilder
    private func managementActions(_ profile: YAWFViewingProfiles.Profile, snapshot: YAWFViewingProfiles) -> some View {
        Button("Rename", systemImage: "pencil") { beginNameEdit(.rename(profile)) }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityLabel("Rename \(profile.displayName)")
        if snapshot.canSetViewingLimit(on: profile) {
            Menu {
                Picker("Viewing Limit", selection: Binding(
                    get: { profile.requiresRestrictedSession ? profile.maturityMax ?? "" : "" },
                    set: { setLimit($0.isEmpty ? nil : $0, on: profile, snapshot: snapshot) }
                )) {
                    Text("No Limit").tag("")
                    ForEach(YAWFViewingProfiles.viewingLimits, id: \.self) { limit in
                        Text("Kids · up to \(limit)").tag(limit)
                    }
                }
            } label: {
                Label("Viewing Limit", systemImage: "figure.and.child.holdinghands")
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(settingLimit != nil)
            .accessibilityLabel("Viewing limit for \(profile.displayName)")
            .accessibilityValue(profile.maturityMax.map { "Up to \($0)" } ?? "No limit")
            .accessibilityIdentifier("yawf.profiles.limit")
        }
        if snapshot.canDelete(profile) {
            Button("Delete…", systemImage: "trash", role: .destructive) { beginProfileDeletion(profile) }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityLabel("Delete \(profile.displayName)")
                .accessibilityHint("Opens a confirmation without deleting the profile.")
        }
    }

    private func deletionForm(_ profile: YAWFViewingProfiles.Profile, snapshot: YAWFViewingProfiles) -> some View {
        VPSettingsSection(title: profile.displayName, systemImage: "trash") {
            Text("Permanently deletes the profile and its server history, watchlist, and settings. Local history and downloads stay.")
                .font(VPFont.body)
                .fixedSize(horizontal: false, vertical: true)
            if deletingProfile != nil {
                ProgressView("Confirming the deletion…")
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { deletionActions(profile, snapshot: snapshot) }
                    VStack(alignment: .leading) { deletionActions(profile, snapshot: snapshot) }
                }
            }
        }
    }

    @ViewBuilder
    private func deletionActions(_ profile: YAWFViewingProfiles.Profile, snapshot: YAWFViewingProfiles) -> some View {
        Button("Cancel", role: .cancel) { cancelProfileDeletion() }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("yawf.profiles.cancelDelete")
        Button("Delete Profile", role: .destructive) { confirmProfileDeletion(profile, snapshot: snapshot) }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(!snapshot.canDelete(profile))
            .accessibilityIdentifier("yawf.profiles.confirmDelete")
    }

    private func setLimit(_ limit: String?, on profile: YAWFViewingProfiles.Profile, snapshot: YAWFViewingProfiles) {
        let current = profile.requiresRestrictedSession ? profile.maturityMax : nil
        guard limit != current, settingLimit == nil, snapshot.canSetViewingLimit(on: profile),
              !appState.isResettingAllData else { return }
        notice = nil
        settingLimit = profile.id
        let revision = reloadID
        Task { @MainActor in
            defer { settingLimit = nil }
            do {
                let fresh = try await appState.yawfStreamClient.setViewingProfileLimit(profile, limit: limit, from: snapshot)
                guard reloadID == revision else { return }
                self.snapshot = fresh
                notice = .success(limit.map { "\(profile.displayName) now sees titles rated \($0) and below." }
                                  ?? "\(profile.displayName) no longer has a viewing limit.")
            } catch {
                guard reloadID == revision else { return }
                notice = .warning(message(for: error))
                reload()
            }
        }
    }

    private func beginProfileDeletion(_ profile: YAWFViewingProfiles.Profile) {
        guard managesNames, nameEdit == nil, deletingProfile == nil,
              snapshot?.canDelete(profile) == true else { return }
        notice = nil
        deletionTarget = profile
    }

    private func cancelProfileDeletion() {
        guard deletingProfile == nil else { return }
        deletionTarget = nil
    }

    private func confirmProfileDeletion(_ profile: YAWFViewingProfiles.Profile, snapshot: YAWFViewingProfiles) {
        guard deletionTarget == profile, snapshot.canDelete(profile), deletingProfile == nil,
              !appState.isResettingAllData else { return }
        let revision = reloadID
        deletingProfile = Task { @MainActor in
            defer { if reloadID == revision { deletingProfile = nil } }
            do {
                let fresh = try await appState.yawfStreamClient.deleteViewingProfile(profile, from: snapshot)
                guard !Task.isCancelled, reloadID == revision else { return }
                self.snapshot = fresh
                deletionTarget = nil
                notice = .success("Deleted \(profile.displayName).")
            } catch {
                guard !Task.isCancelled, reloadID == revision else { return }
                endManagement()
                self.snapshot = nil
                notice = .warning(message(for: error))
            }
        }
    }

    private func nameForm(_ edit: YAWFProfileNameEdit, snapshot: YAWFViewingProfiles) -> some View {
        let isNew = edit == .create
        return VPSettingsSection(title: isNew ? "New Viewing Profile" : "Rename Viewing Profile", systemImage: "person.crop.circle",
            footnote: isNew ? "The new profile has its own server history. It doesn’t change who’s watching."
                : "Only the name changes. History, sign-in and viewing restrictions stay the same.") {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("Profile Name").font(VPFont.bodyEmphasis)
                TextField("Enter a name", text: $proposedName)
                    .vpSettingsFieldSurface()
                    .accessibilityLabel("Profile name")
                    .accessibilityIdentifier("yawf.profiles.name")
                    .disabled(savingName != nil)
                if !proposedName.isEmpty && YAWFProfileNameEdit.normalizedName(proposedName) == nil {
                    Text(YAWFProfileNameError.invalidName.localizedDescription)
                        .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
            }
            if savingName != nil {
                ProgressView(isNew ? "Creating profile…" : "Saving name…")
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { nameActions(edit, isNew: isNew, snapshot: snapshot) }
                    VStack(alignment: .leading) { nameActions(edit, isNew: isNew, snapshot: snapshot) }
                }
            }
        }
    }

    @ViewBuilder
    private func nameActions(_ edit: YAWFProfileNameEdit, isNew: Bool, snapshot: YAWFViewingProfiles) -> some View {
        Button(isNew ? "Create Profile" : "Save Name", systemImage: "checkmark") {
            saveName(edit, snapshot: snapshot)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .disabled(!canSubmitName(edit))
        .accessibilityIdentifier("yawf.profiles.saveName")
        Button("Cancel", role: .cancel) { nameEdit = nil; proposedName = ""; notice = nil }
            .buttonStyle(VPButtonStyle(kind: .secondary))
    }

    private func canSubmitName(_ edit: YAWFProfileNameEdit) -> Bool {
        guard let name = YAWFProfileNameEdit.normalizedName(proposedName) else { return false }
        if case .rename(let profile) = edit { return name != profile.displayName }
        return true
    }

    private func beginNameEdit(_ edit: YAWFProfileNameEdit) {
        guard managesNames, savingName == nil, snapshot?.canManageNames == true else { return }
        notice = nil
        proposedName = ""
        if case .rename(let profile) = edit { proposedName = profile.displayName }
        nameEdit = edit
    }

    private func saveName(_ edit: YAWFProfileNameEdit, snapshot: YAWFViewingProfiles) {
        guard nameEdit == edit, canSubmitName(edit), savingName == nil, !appState.isResettingAllData else { return }
        let name = proposedName
        let revision = reloadID
        savingName = Task { @MainActor in
            defer { if reloadID == revision { savingName = nil } }
            do {
                let fresh = try await appState.yawfStreamClient.editViewingProfileName(edit, name: name, from: snapshot)
                guard !Task.isCancelled, reloadID == revision else { return }
                self.snapshot = fresh
                notice = .success(edit == .create ? "Viewing profile created." : "Profile name updated.")
                proposedName = ""
                nameEdit = nil
            } catch {
                guard !Task.isCancelled, reloadID == revision else { return }
                endManagement()
                self.snapshot = nil
                notice = .warning(message(for: error))
            }
        }
    }

    private func endManagement() {
        savingName?.cancel()
        savingName = nil
        deletingProfile?.cancel()
        deletingProfile = nil
        deletionTarget = nil
        managesNames = false
        nameEdit = nil
        proposedName = ""
    }

    private func profileLabel(_ profile: YAWFViewingProfiles.Profile, choice: YAWFViewingProfiles.Selection) -> some View {
        HStack(alignment: .top, spacing: VPSpace.normal) {
            Image(systemName: symbol(for: choice))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text(profile.displayName).font(VPFont.rowTitle)
                Text(detail(for: choice)).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
    }

    private func symbol(for choice: YAWFViewingProfiles.Selection) -> String {
        switch choice {
        case .active: "checkmark.circle.fill"
        case .available: "person.crop.circle"
        default: "lock"
        }
    }

    private func detail(for choice: YAWFViewingProfiles.Selection) -> String {
        switch choice {
        case .active: "Currently watching"
        case .available: "Switch to this profile"
        case .pin: "Profile PIN required"
        case .accountPassword: "Account password required"
        case .restrictedProfile: "Protected viewing profile. Switch in YAWF Stream."
        case .incompatibleLocks: "Switch to a profile without a PIN first."
        }
    }

    private func authorize(_ profile: YAWFViewingProfiles.Profile, snapshot: YAWFViewingProfiles) -> some View {
        let isPIN = snapshot.selection(for: profile) == .pin
        return VPSettingsSection(title: profile.displayName, systemImage: "lock",
            footnote: "This entry is sent only to the saved YAWF server for this switch. VPStudio doesn’t save it.") {
            VPSettingsField(isPIN ? "Profile PIN" : "Account password") {
                SecureField("", text: $unlock).vpSettingsFieldSurface()
            }
            ViewThatFits(in: .horizontal) {
                HStack { authorizationActions(profile, snapshot: snapshot) }
                VStack(alignment: .leading) { authorizationActions(profile, snapshot: snapshot) }
            }
        }
    }

    @ViewBuilder
    private func authorizationActions(_ profile: YAWFViewingProfiles.Profile, snapshot: YAWFViewingProfiles) -> some View {
        Button("Switch Profile", systemImage: "arrow.forward.circle") { apply(profile, from: snapshot) }
            .buttonStyle(VPButtonStyle(kind: .primary))
            .disabled(unlock.isEmpty || unlock.utf8.count > 512 || appState.activePlayerSession != nil)
        Button("Cancel", role: .cancel) { unlock = ""; target = nil; notice = nil }
            .buttonStyle(VPButtonStyle(kind: .secondary))
    }

    private var signInForm: some View {
        VPSettingsSection(title: "Sign In", systemImage: "key",
            footnote: "Sends your saved YAWF Stream password and this code to your saved server. VPStudio doesn’t keep the code.") {
            // The same words as on YAWF Stream's own sign-in form.
            VPSettingsField(needsSignInCode ? "Two-factor code" : "Two-factor code (optional)") {
                TextField("", text: $signInCode)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.numberPad)
                    .vpSettingsFieldSurface()
                    .accessibilityIdentifier("yawf.profiles.signInCode")
            }
            Button("Sign In", systemImage: "checkmark.shield") { signInAgain() }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .disabled((needsSignInCode && signInCode.trimmingCharacters(in: .whitespaces).isEmpty)
                    || appState.isResettingAllData)
                .accessibilityIdentifier("yawf.profiles.signIn")
        }
    }

    private func signInAgain() {
        guard !isSigningIn, !appState.isResettingAllData else { return }
        let code = signInCode
        signInCode = ""
        notice = nil
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            do {
                try await appState.yawfStreamClient.signInAgain(code: code)
                needsSignIn = false
                // Every page that stopped for this session reads again, this one too.
                appState.invalidateYAWFDiscovery()
                NotificationCenter.default.post(name: .yawfCatalogConnectionDidChange, object: nil)
            } catch YAWFStreamError.twoFactorCodeRequired {
                needsSignInCode = true
                notice = .warning("This server requires a code. Enter the current six-digit code from your authenticator.")
            } catch YAWFStreamError.invalidTwoFactorCode {
                notice = .warning("That code wasn’t accepted. Enter the current six-digit code from your authenticator.")
            } catch YAWFStreamError.server(401, _) {
                notice = .warning("The server didn’t accept your saved password. Update it in YAWF Stream settings.")
            } catch YAWFStreamError.server(429, _) {
                notice = .warning("Too many sign-in attempts. Wait a while before trying again.")
            } catch {
                notice = .warning(message(for: error))
            }
        }
    }

    private func reload() {
        endManagement()
        snapshot = nil
        target = nil
        unlock = ""
        notice = nil
        isLoading = true
        reloadID = UUID()
    }

    private func load(id: UUID) async {
        guard !appState.isResettingAllData, !appState.isSwitchingYAWFViewingProfile else { return }
        do {
            let fresh = try await appState.yawfStreamClient.viewingProfiles()
            guard !Task.isCancelled, id == reloadID else { return }
            snapshot = fresh
            isLoading = false
            // Signed in elsewhere meanwhile, for instance in Settings.
            needsSignIn = false
            signInCode = ""
            #if DEBUG && targetEnvironment(simulator)
            try await exerciseForQA(fresh, id: id)
            #endif
        } catch {
            guard !Task.isCancelled, id == reloadID else { return }
            isLoading = false
            if error as? YAWFCatalogError == .sessionExpired {
                let need = await appState.yawfStreamClient.signInNeed()
                guard !Task.isCancelled, id == reloadID else { return }
                guard need.mustAsk else {
                    needsSignIn = false
                    notice = .warning("Your session ended. Reload to continue.")
                    return
                }
                needsSignInCode = need.needsCode
                needsSignIn = true
                notice = .warning((need.needsCode ? "Your session ended. Enter your sign-in code to continue."
                        : "You’re signed out of YAWF Stream. Sign in to continue.")
                    + (need.sessionNotRemoved ? " The ended session couldn’t be removed from this device; VPStudio won’t use it again."
                        : ""))
                return
            }
            notice = .warning(message(for: error))
        }
    }

    private func choose(_ profile: YAWFViewingProfiles.Profile, in snapshot: YAWFViewingProfiles) {
        guard !isSwitching, appState.activePlayerSession == nil else { return }
        notice = nil
        unlock = ""
        switch snapshot.selection(for: profile) {
        case .available: apply(profile, from: snapshot)
        case .pin, .accountPassword: target = profile
        default: break
        }
    }

    private func apply(_ profile: YAWFViewingProfiles.Profile, from snapshot: YAWFViewingProfiles) {
        guard !isSwitching, appState.activePlayerSession == nil else { return }
        let credential = unlock.isEmpty ? nil : unlock
        unlock = ""
        target = nil
        notice = nil
        isSwitching = true
        Task { @MainActor in
            defer { isSwitching = false }
            do {
                let confirmed = try await appState.switchYAWFViewingProfile(profile, from: snapshot, unlock: credential)
                self.snapshot = confirmed
                notice = .success("Now watching as \(confirmed.current.displayName).")
                #if DEBUG && targetEnvironment(simulator)
                if FunctionalSimulatorQA.isEnabled,
                   Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
                   ProcessInfo.processInfo.environment["VPSTUDIO_QA_YAWF_PROFILES_ACTION"] == "select" {
                    isSwitching = false
                    try? await Task.sleep(for: .seconds(6))
                    qaLeave = VPLeaveRequest(after: {})
                }
                #endif
            } catch {
                // Even a timeout can occur after the server changed profiles.
                // Don’t offer another selection from the old snapshot.
                self.snapshot = nil
                notice = .warning(message(for: error))
            }
        }
    }

    private func message(for error: any Error) -> String {
        if let known = error as? YAWFProfileNameError { return known.localizedDescription }
        if let known = error as? YAWFProfileDeletionError { return known.localizedDescription }
        if let known = error as? YAWFViewingProfilesError { return known.localizedDescription }
        if let known = error as? YAWFCatalogError { return known.localizedDescription }
        if let known = error as? YAWFStreamError,
           [.savedSessionUnreadable, .insecureHTTPLocalOnly, .credentialsRequired].contains(known) {
            return known.localizedDescription
        }
        return "Couldn’t load profiles from your saved YAWF Stream connection. Check the connection in Settings and reload."
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseForQA(_ snapshot: YAWFViewingProfiles, id: UUID) async throws {
        guard FunctionalSimulatorQA.isEnabled, !didExerciseQA,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_YAWF_PROFILES_ACTION"] else { return }
        if action == "names" {
            didExerciseQA = true
            try await exerciseProfileNamesForQA(snapshot, id: id)
            return
        }
        if action == "delete" {
            didExerciseQA = true
            try await exerciseProfileDeletionForQA(snapshot, id: id)
            return
        }
        guard
              let profile = snapshot.profiles.first(where: {
                  snapshot.selection(for: $0) == (action == "select" ? .available : .pin)
              }), ["select", "pin"].contains(action) else { return }
        didExerciseQA = true
        try await Task.sleep(for: .seconds(7))
        guard id == reloadID else { return }
        choose(profile, in: snapshot)
    }

    private func exerciseProfileDeletionForQA(_ initial: YAWFViewingProfiles, id: UUID) async throws {
        let configuration = try await YAWFStreamConfiguration.load(from: appState.settingsManager)
        let url = configuration.serverURL
        guard url.scheme == "http", url.host == "127.0.0.1", url.port != nil, url.path == "/server",
              let fixtureID = ProcessInfo.processInfo.environment["VPSTUDIO_QA_YAWF_PROFILE_DELETE_ID"],
              let profile = initial.profiles.first(where: { $0.id == fixtureID && $0.displayName == "Evening Viewer" }),
              initial.canDelete(profile) else { return }

        let qa = URL.documentsDirectory.appending(path: "QA", directoryHint: .isDirectory)
        func wait(_ condition: () -> Bool) async throws -> Bool {
            for _ in 0..<450 {
                guard id == reloadID, !Task.isCancelled else { return false }
                if condition() { return true }
                try await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        func hasMarker(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: qa.appending(path: name).path)
        }
        try await Task.sleep(for: .seconds(2))
        guard id == reloadID else { return }
        managesNames = true
        beginProfileDeletion(profile)
        guard deletionTarget == profile else { return }
        PlaybackTrace.emit("QA profile delete confirmation")
        guard try await wait({ hasMarker("profile-delete-cancel") }) else { return }
        cancelProfileDeletion()
        PlaybackTrace.emit("QA profile delete cancelled")
        guard try await wait({ hasMarker("profile-delete-open-again") }) else { return }
        beginProfileDeletion(profile)
        guard deletionTarget == profile else { return }
        PlaybackTrace.emit("QA profile delete confirmation reopened")
        guard try await wait({ hasMarker("profile-delete-confirm") }) else { return }
        confirmProfileDeletion(profile, snapshot: initial)
        guard try await wait({
            deletingProfile == nil && snapshot?.current == initial.current
                && snapshot?.profiles.contains(where: { $0.id == profile.id }) == false
        }) else { return }
        PlaybackTrace.emit("QA profile deleted and viewer retained")
    }

    private func exerciseProfileNamesForQA(_ initial: YAWFViewingProfiles, id: UUID) async throws {
        guard initial.canAddProfile, let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let qa = documents.appendingPathComponent("QA")
        func wait(_ condition: () -> Bool) async throws -> Bool {
            for _ in 0..<400 {
                guard id == reloadID, !Task.isCancelled else { return false }
                if condition() { return true }
                try await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        try await Task.sleep(for: .seconds(2))
        guard id == reloadID else { return }
        managesNames = true
        beginNameEdit(.create)
        PlaybackTrace.emit("QA profile create form")
        guard try await wait({ FileManager.default.fileExists(atPath: qa.appendingPathComponent("profile-create").path) }) else { return }
        proposedName = "Weekend Viewer"
        saveName(.create, snapshot: initial)
        guard try await wait({ savingName == nil && snapshot?.profiles.contains { $0.displayName == "Weekend Viewer" } == true }),
              let updated = snapshot, let added = updated.profiles.first(where: { $0.displayName == "Weekend Viewer" }) else { return }
        PlaybackTrace.emit("QA profile created and confirmed")
        guard try await wait({ FileManager.default.fileExists(atPath: qa.appendingPathComponent("profile-rename").path) }) else { return }
        beginNameEdit(.rename(added))
        proposedName = "Family Movie Night"
        saveName(.rename(added), snapshot: updated)
        guard try await wait({ savingName == nil && snapshot?.profiles.contains { $0.id == added.id && $0.displayName == "Family Movie Night" } == true }),
              snapshot?.current == initial.current else { return }
        PlaybackTrace.emit("QA profile renamed and viewer retained")
    }
    #endif
}
