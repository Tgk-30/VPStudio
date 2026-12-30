import Combine
import SwiftUI

struct YAWFServerAccountsView: View {
    @Environment(AppState.self) private var appState
    @State private var directory: YAWFServerAccounts?
    @State private var failure: YAWFServerAccountsError?
    @State private var query = ""
    @State private var requestID: UUID?
    @State private var isVisible = false
    @State private var showsNewAccount = false
    @State private var draft = YAWFServerAccountDraft()
    @State private var review: Review?
    @State private var creationTask: Task<Void, Never>?
    @State private var creationID: UUID?
    @State private var creationFailure: YAWFServerAccountCreationError?
    @State private var createdAccountName: String?
    @State private var editing: Editing?
    @State private var editedAccountName: String?

    private struct Review {
        let directory: YAWFServerAccounts
        let displayName: String
        let username: String
        let role: YAWFInviteRole
        let simpleMode: Bool
    }

    private struct Editing: Identifiable {
        enum Purpose: Equatable { case details, role }
        let id = UUID()
        let directory: YAWFServerAccounts
        let entry: YAWFServerAccounts.Entry
        let purpose: Purpose
    }

    var body: some View {
        VPPageShell(title: "Server Accounts",
            subtitle: "See who has access to the saved YAWF Stream server. Switch Viewing Profile changes who’s watching, not server access.",
            suppressesBackgroundMaterial: true) {
            if let directory {
                if let createdAccountName {
                    Label("Created \(createdAccountName)", systemImage: "checkmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("yawf.accounts.created")
                }
                if let editedAccountName {
                    Label("Saved \(editedAccountName)", systemImage: "checkmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("yawf.accounts.edited")
                }
                if let creationFailure {
                    Label(creationFailure.localizedDescription, systemImage: "exclamationmark.circle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("yawf.accounts.creationWarning")
                }
                if creationTask != nil {
                    ProgressView("Creating and checking the new account…")
                } else if directory.creationAuthority != nil, creationFailure == nil {
                    if let review {
                        reviewPanel(review)
                    } else if showsNewAccount {
                        YAWFServerAccountForm(directory: directory, draft: $draft,
                            onReview: { offerCreate(in: directory) }, onCancel: { resetDraft() })
                    } else {
                        Button("New Account", systemImage: "person.badge.plus") {
                            createdAccountName = nil
                            showsNewAccount = true
                        }
                        .buttonStyle(VPButtonStyle(kind: .primary))
                        .accessibilityIdentifier("yawf.accounts.new")
                    }
                }
                YAWFServerAccountsContent(directory: directory, query: $query, onReload: { reload() },
                    onEdit: showsNewAccount || creationFailure != nil ? nil : { entry in
                        offerEdit(entry, in: directory, purpose: .details)
                    }, onChangeRole: showsNewAccount || creationFailure != nil ? nil : { entry in
                        offerEdit(entry, in: directory, purpose: .role)
                    })
                    .disabled(creationTask != nil || review != nil)
            } else if let failure {
                VPSettingsSection(title: "Accounts unavailable", systemImage: "exclamationmark.circle") {
                    Text(failure.localizedDescription)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Reload Accounts", systemImage: "arrow.clockwise") { reload() }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                }
            } else {
                ProgressView("Checking the saved server…")
            }
        }
        .sheet(item: $editing) { selection in
            let close = { if editing?.id == selection.id { editing = nil } }
            let reloadAccounts = { if editing?.id == selection.id { reload() } }
            switch selection.purpose {
            case .details:
                YAWFServerAccountEditor(directory: selection.directory, entry: selection.entry,
                    onCancel: close, onReload: reloadAccounts, onSave: { edit in
                        guard edit.original == selection.entry else { throw YAWFServerAccountEditError.accountChanged }
                        try await save(selection) {
                            try await appState.yawfStreamClient.editServerAccount(edit, from: selection.directory)
                        }
                    })
            case .role:
                YAWFServerAccountRoleEditor(directory: selection.directory, entry: selection.entry,
                    onCancel: close, onReload: reloadAccounts, onSave: { change in
                        guard change.original == selection.entry else { throw YAWFServerAccountEditError.accountChanged }
                        try await save(selection) {
                            try await appState.yawfStreamClient.changeServerAccountRole(change, from: selection.directory)
                        }
                    })
            }
        }
        .task(id: requestID) {
            if let requestID { await load(requestID) }
        }
        #if DEBUG && targetEnvironment(simulator)
        .task { await runAccountCreationQAIfRequested() }
        #endif
        .onAppear {
            isVisible = true
            reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: .settingsDidChange)) { _ in reload(clearSearch: true) }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in reload(clearSearch: true) }
        .onChange(of: appState.isSwitchingYAWFViewingProfile) { _, _ in reload(clearSearch: true) }
        .onChange(of: appState.isResettingAllData) { _, _ in reload(clearSearch: true) }
        .onDisappear {
            isVisible = false
            invalidate(clearSearch: true)
        }
    }

    private func reviewPanel(_ plan: Review) -> some View {
        VPSettingsSection(title: "Review Server Account", systemImage: "checkmark.shield",
            footnote: "This person will be able to sign in to this server.") {
            Text(plan.displayName).font(VPFont.rowTitle)
            Text("@\(plan.username) · \(plan.role.title)")
                .foregroundStyle(VPColor.textSecondary)
            Text("Server: \(plan.directory.serverName)")
            Text(plan.simpleMode ? "Starts in simple mode" : "Starts in advanced mode")
                .foregroundStyle(VPColor.textSecondary)
            if !plan.directory.usesSecureTransport {
                Label("The password will be sent over unencrypted HTTP.", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: VPSpace.normal) {
                Button("Create Account", systemImage: "person.badge.plus") { create(plan) }
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityIdentifier("yawf.accounts.confirm")
                Button("Cancel", action: cancelReview)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("yawf.accounts.cancelReview")
            }
        }
    }

    private func invalidate(clearSearch: Bool) {
        creationID = nil
        creationTask?.cancel()
        creationTask = nil
        createdAccountName = nil
        editedAccountName = nil
        editing = nil
        creationFailure = nil
        resetDraft()
        requestID = nil
        directory = nil
        failure = nil
        if clearSearch { query = "" }
    }

    private func resetDraft() {
        cancelReview()
        showsNewAccount = false
        draft = .init()
    }

    private func cancelReview() { review = nil }

    private func offerCreate(in directory: YAWFServerAccounts) {
        guard self.directory == directory, creationTask == nil, directory.creationAuthority != nil,
              let submission = try? draft.submission(under: directory.identity.role) else { return }
        review = .init(directory: directory, displayName: submission.displayName, username: submission.username,
                       role: submission.role, simpleMode: submission.simpleMode)
    }

    private func create(_ plan: Review) {
        guard isVisible, creationTask == nil, directory == plan.directory, !appState.isResettingAllData,
              !appState.isSwitchingYAWFViewingProfile,
              let submission = try? draft.submission(under: plan.directory.identity.role),
              submission.displayName == plan.displayName, submission.username == plan.username,
              submission.role == plan.role, submission.simpleMode == plan.simpleMode else { return }
        let id = UUID()
        let generation = appState.dataMutationGeneration
        let pending = draft
        resetDraft()
        creationFailure = nil
        creationID = id
        creationTask = Task { @MainActor in
            @MainActor func ownsRequest() -> Bool {
                !Task.isCancelled && creationID == id && isVisible && generation == appState.dataMutationGeneration
                    && !appState.isResettingAllData && !appState.isSwitchingYAWFViewingProfile
            }
            defer {
                if creationID == id { creationTask = nil; creationID = nil }
            }
            guard ownsRequest() else { return }
            do {
                let created = try await appState.yawfStreamClient.createServerAccount(pending, from: plan.directory)
                guard ownsRequest() else { return }
                directory = created.directory
                query = created.account.username ?? ""
                createdAccountName = created.account.displayName
            } catch {
                guard ownsRequest() else { return }
                creationFailure = (error as? YAWFServerAccountCreationError) ?? .connectionChanged
            }
        }
    }

    private func reload(clearSearch: Bool = false) {
        invalidate(clearSearch: clearSearch)
        if isVisible && !appState.isResettingAllData && !appState.isSwitchingYAWFViewingProfile { requestID = UUID() }
    }

    private func offerEdit(_ entry: YAWFServerAccounts.Entry, in directory: YAWFServerAccounts, purpose: Editing.Purpose) {
        guard self.directory == directory, creationTask == nil, editing == nil, directory.canEdit(entry) else { return }
        if purpose == .role, directory.roleChoices(for: entry).isEmpty { return }
        createdAccountName = nil
        editedAccountName = nil
        editing = .init(directory: directory, entry: entry, purpose: purpose)
    }

    private func save(_ selection: Editing, write: () async throws -> YAWFServerAccounts) async throws {
        let generation = appState.dataMutationGeneration
        func ownsEdit() -> Bool {
            !Task.isCancelled && isVisible && editing?.id == selection.id && directory == selection.directory
                && generation == appState.dataMutationGeneration && !appState.isResettingAllData
                && !appState.isSwitchingYAWFViewingProfile
        }
        guard ownsEdit() else { throw YAWFServerAccountEditError.connectionChanged }
        let verified = try await write()
        guard ownsEdit() else { return }
        directory = verified
        query = selection.entry.username ?? ""
        editedAccountName = verified.entries.first { $0.id == selection.entry.id }?.displayName
        editing = nil
    }

    private func load(_ id: UUID) async {
        let generation = appState.dataMutationGeneration
        func ownsRead() -> Bool {
            !Task.isCancelled && isVisible && requestID == id && generation == appState.dataMutationGeneration
                && !appState.isResettingAllData && !appState.isSwitchingYAWFViewingProfile
        }
        guard ownsRead() else { return }
        do {
            let result = try await appState.yawfStreamClient.serverAccounts()
            guard ownsRead() else { return }
            directory = result
        } catch {
            guard ownsRead() else { return }
            failure = (error as? YAWFServerAccountsError) ?? .connectionChanged
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runAccountCreationQAIfRequested() async {
        guard Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_SERVER_ACCOUNTS"] == "1",
              let raw = try? await appState.settingsManager.getString(key: SettingsKeys.yawfStreamBaseURL),
              let url = URL(string: raw), url.scheme == "http", url.host == "127.0.0.1", url.port != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { return }
        @MainActor func wait(_ predicate: @MainActor () -> Bool) async -> Bool {
            for _ in 0..<450 {
                guard !Task.isCancelled else { return false }
                if predicate() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        @MainActor func hold(_ stage: String) async -> Bool {
            PlaybackTrace.emit("QA server accounts stage=\(stage)")
            let marker = URL.documentsDirectory.appending(path: "QA/server-accounts-\(stage)")
            return await wait { FileManager.default.fileExists(atPath: marker.path) }
        }
        guard await wait({ directory?.creationAuthority != nil }),
              let directory, directory.identity.username == "qa_owner",
              await hold("roster") else { return }
        showsNewAccount = true
        guard await hold("empty-form") else { return }
        draft.displayName = "Weekend viewer"
        draft.username = "qa_weekend"
        draft.password = "Disposable-test-password"
        draft.role = .admin
        offerCreate(in: directory)
        guard review != nil, await hold("review-cancel") else { return }
        cancelReview()
        guard await hold("cancelled") else { return }
        offerCreate(in: directory)
        guard let plan = review, await hold("review-create") else { return }
        create(plan)
        guard await wait({ createdAccountName != nil || creationFailure != nil }) else { return }
        _ = await hold(createdAccountName == nil ? "failed" : "created")
    }
    #endif
}

struct YAWFServerAccountForm: View {
    let directory: YAWFServerAccounts
    @Binding var draft: YAWFServerAccountDraft
    let onReview: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VPSettingsSection(title: "New Server Account", systemImage: "person.badge.plus",
            footnote: "This gives a person access to the server, not just a viewing profile.") {
            Text("Server: \(directory.serverName)")
                .font(VPFont.body).foregroundStyle(VPColor.textSecondary)
            if !directory.usesSecureTransport {
                Label("Unencrypted HTTP: the network can read this password.", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            VPSettingsField("Display name") {
                TextField("", text: $draft.displayName)
                    .vpSettingsFieldSurface().accessibilityIdentifier("yawf.accounts.displayName")
            }
            VPSettingsField("Username", hint: "3–64 letters, digits, periods, underscores, or hyphens.") {
                TextField("", text: $draft.username)
                    #if !os(macOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .vpSettingsFieldSurface().accessibilityIdentifier("yawf.accounts.username")
            }
            VPSettingsField("Password", hint: "8–512 characters.") {
                SecretField(text: $draft.password)
                    .vpSettingsFieldSurface().privacySensitive().accessibilityIdentifier("yawf.accounts.password")
            }
            Picker("Account role", selection: $draft.role) {
                ForEach(YAWFInviteRole.available(to: directory.identity.role)) { role in
                    Text(role.title).tag(role)
                }
            }
            if draft.role == .admin {
                Text("Administrators can manage server access and settings.")
                    .foregroundStyle(VPColor.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Start in simple mode", isOn: $draft.simpleMode)
            FlowLayout(spacing: VPSpace.normal) {
                Button("Review Account", systemImage: "checkmark", action: onReview)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .disabled((try? draft.submission(under: directory.identity.role)) == nil)
                    .accessibilityIdentifier("yawf.accounts.review")
                Button("Cancel", action: onCancel)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
        }
    }
}

private struct YAWFServerAccountEditor: View {
    let directory: YAWFServerAccounts
    let entry: YAWFServerAccounts.Entry
    let onCancel: () -> Void
    let onReload: () -> Void
    let onSave: (YAWFServerAccountEdit) async throws -> Void
    @State private var name: String
    @State private var simpleMode: Bool
    @State private var review: YAWFServerAccountEdit?
    @State private var submission: YAWFServerAccountEdit?
    @State private var failure: YAWFServerAccountEditError?

    init(directory: YAWFServerAccounts, entry: YAWFServerAccounts.Entry,
         onCancel: @escaping () -> Void, onReload: @escaping () -> Void,
         onSave: @escaping (YAWFServerAccountEdit) async throws -> Void) {
        self.directory = directory
        self.entry = entry
        self.onCancel = onCancel
        self.onReload = onReload
        self.onSave = onSave
        _name = State(initialValue: entry.displayName)
        _simpleMode = State(initialValue: entry.simpleMode ?? false)
    }

    var body: some View {
        VPPageShell(title: "Edit Server Account", subtitle: "Update how this account is shown on YAWF Stream.",
                    suppressesBackgroundMaterial: true) {
            if submission != nil {
                ProgressView("Saving and verifying the account…")
            } else if let failure {
                VPSettingsSection(title: "Edit not confirmed", systemImage: "exclamationmark.circle") {
                    Text(failure.localizedDescription).fixedSize(horizontal: false, vertical: true)
                    FlowLayout(spacing: VPSpace.normal) {
                        Button("Reload Accounts", systemImage: "arrow.clockwise", action: onReload)
                            .buttonStyle(VPButtonStyle(kind: .primary))
                        Button("Close", action: onCancel).buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            } else if let review {
                YAWFServerAccountEditReview(serverName: directory.serverName, edit: review,
                    onSave: { submission = review }, onBack: { self.review = nil })
            } else {
                VPSettingsSection(title: entry.displayName, systemImage: "person.crop.circle") {
                    if let username = entry.username { Text("@\(username) · \(entry.role.label)") }
                    VPSettingsField("Display name") {
                        TextField("", text: $name)
                            .vpSettingsFieldSurface()
                            .accessibilityIdentifier("yawf.accounts.edit.name")
                    }
                    if entry.simpleMode != nil { Toggle("Start in simple mode", isOn: $simpleMode) }
                    FlowLayout(spacing: VPSpace.normal) {
                        let edit = try? YAWFServerAccountEdit(original: entry, displayName: name,
                            simpleMode: entry.simpleMode == nil ? nil : simpleMode)
                        Button("Review Changes", systemImage: "checkmark") { review = edit }
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .disabled(edit == nil)
                            .accessibilityIdentifier("yawf.accounts.edit.review")
                        Button("Cancel", action: onCancel).buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            }
        }
        .interactiveDismissDisabled(submission != nil)
        .task(id: submission) {
            guard let submission else { return }
            do {
                try await onSave(submission)
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? YAWFServerAccountEditError) ?? .connectionChanged
                self.submission = nil
            }
        }
    }
}

struct YAWFServerAccountEditReview: View {
    let serverName: String
    let edit: YAWFServerAccountEdit
    let onSave: () -> Void
    let onBack: () -> Void

    var body: some View {
        VPSettingsSection(title: "Review Account Changes", systemImage: "checkmark.shield",
            footnote: "The username, password, role and access stay the same.") {
            Text("Server: \(serverName)").fixedSize(horizontal: false, vertical: true)
            if let username = edit.original.username {
                Text("@\(username) · \(edit.original.role.label)").fixedSize(horizontal: false, vertical: true)
            }
            if let name = edit.patch.displayName {
                Text("Display name: \(edit.original.displayName) → \(name)").fixedSize(horizontal: false, vertical: true)
            }
            if let simple = edit.patch.simpleMode {
                Text(simple ? "Viewing mode: Advanced → Simple" : "Viewing mode: Simple → Advanced")
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: VPSpace.normal) {
                Button("Save Changes", systemImage: "checkmark", action: onSave)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityIdentifier("yawf.accounts.edit.confirm")
                Button("Back to Edit", action: onBack)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("yawf.accounts.edit.back")
            }
        }
    }
}

private struct YAWFServerAccountRoleEditor: View {
    let directory: YAWFServerAccounts
    let entry: YAWFServerAccounts.Entry
    let onCancel: () -> Void
    let onReload: () -> Void
    let onSave: (YAWFServerAccountRoleChange) async throws -> Void
    @State private var role: YAWFServerRole?
    @State private var review: YAWFServerAccountRoleChange?
    @State private var submission: YAWFServerAccountRoleChange?
    @State private var failure: YAWFServerAccountEditError?

    var body: some View {
        VPPageShell(title: "Change Account Role", subtitle: "Roles control server access across this login’s viewing profiles.",
                    suppressesBackgroundMaterial: true) {
            if submission != nil {
                ProgressView("Saving and verifying the role…")
            } else if let failure {
                VPSettingsSection(title: "Role change not confirmed", systemImage: "exclamationmark.circle") {
                    Text(failure.localizedDescription).fixedSize(horizontal: false, vertical: true)
                    FlowLayout(spacing: VPSpace.normal) {
                        Button("Reload Accounts", systemImage: "arrow.clockwise", action: onReload)
                            .buttonStyle(VPButtonStyle(kind: .primary))
                        Button("Close", action: onCancel).buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            } else if let review {
                YAWFServerAccountRoleReview(serverName: directory.serverName, change: review,
                    onConfirm: { submission = review }, onBack: { self.review = nil })
            } else {
                VPSettingsSection(title: entry.displayName, systemImage: "person.badge.shield.checkmark") {
                    if let username = entry.username {
                        Text("@\(username) · Current role: \(entry.role.label)").fixedSize(horizontal: false, vertical: true)
                    }
                    FlowLayout(spacing: VPSpace.normal) {
                        ForEach(directory.roleChoices(for: entry), id: \.rawValue) { choice in
                            Button(choice.label, systemImage: role == choice ? "checkmark.circle.fill" : "circle") { role = choice }
                                // The chosen role is the plum selection (J48).
                                .buttonStyle(VPButtonStyle(kind: role == choice ? .selected : .secondary))
                                .accessibilityAddTraits(role == choice ? .isSelected : [])
                        }
                    }
                    FlowLayout(spacing: VPSpace.normal) {
                        let change = role.flatMap { try? YAWFServerAccountRoleChange(original: entry, role: $0, directory: directory) }
                        Button("Review Role Change", systemImage: "checkmark") { review = change }
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .disabled(change == nil)
                        Button("Cancel", action: onCancel).buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            }
        }
        .interactiveDismissDisabled(submission != nil)
        .task(id: submission) {
            guard let submission else { return }
            do {
                try await onSave(submission)
            } catch {
                guard !Task.isCancelled else { return }
                failure = (error as? YAWFServerAccountEditError) ?? .connectionChanged
                self.submission = nil
            }
        }
    }
}

struct YAWFServerAccountRoleReview: View {
    let serverName: String
    let change: YAWFServerAccountRoleChange
    let onConfirm: () -> Void
    let onBack: () -> Void

    var body: some View {
        VPSettingsSection(title: "Review Account Role", systemImage: "checkmark.shield",
            footnote: "The new permissions apply to this login and all its viewing profiles.") {
            Text("Server: \(serverName)").fixedSize(horizontal: false, vertical: true)
            if let username = change.original.username {
                Text("@\(username): \(change.original.role.label) → \(change.role.label)").font(VPFont.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(permissionSummary).foregroundStyle(VPColor.textSecondary).fixedSize(horizontal: false, vertical: true)
            ForEach(change.affectedProfiles.prefix(5)) { profile in
                Label(profile.displayName, systemImage: "person.crop.circle").fixedSize(horizontal: false, vertical: true)
            }
            if change.affectedProfiles.count > 5 {
                Text("And \(change.affectedProfiles.count - 5) more profiles").fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: VPSpace.normal) {
                Button("Confirm Role Change", systemImage: "checkmark", action: onConfirm)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityIdentifier("yawf.accounts.role.confirm")
                Button("Back to Role", action: onBack).buttonStyle(VPButtonStyle(kind: .secondary))
            }
        }
    }

    private var permissionSummary: String {
        switch change.role {
        case .owner: "Owner can manage other privileged accounts."
        case .admin: "Admin can manage the server, except for owner-only actions."
        case .member: "Member has regular access without server administration."
        case .restricted: "Restricted has limited server access and no administration."
        case .unknown: "These permissions aren’t recognized."
        }
    }
}

struct YAWFServerAccountsContent: View {
    let directory: YAWFServerAccounts
    @Binding var query: String
    let onReload: () -> Void
    let onEdit: ((YAWFServerAccounts.Entry) -> Void)?
    let onChangeRole: ((YAWFServerAccounts.Entry) -> Void)?

    var body: some View {
        let rows = directory.matching(query)
        VPSettingsSection(title: directory.serverName, systemImage: "person.2",
            footnote: directory.showsRoster
                ? "The server may list multiple profiles for one username."
                : "Only your signed-in profile is shown. The roster requires an unrestricted administrator session.") {
            FlowLayout(spacing: VPSpace.normal) {
                Text(directory.showsRoster ? "Server roster" : "Your account")
                    .font(VPFont.rowTitle)
                    .accessibilityAddTraits(.isHeader)
                Button("Reload Accounts", systemImage: "arrow.clockwise", action: onReload)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
            if directory.showsRoster {
                TextField("Find a name, username, or role", text: $query)
                    .vpSettingsFieldSurface()
                    .accessibilityIdentifier("yawf.accounts.search")
                Text("Showing \(rows.count) of \(directory.entries.count)")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle") { query = "" }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                }
            }
            if rows.isEmpty {
                Text("No matching entries").foregroundStyle(VPColor.textSecondary)
            }
            LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
                ForEach(rows) { row in
                    accountRow(row)
                }
            }
        }
    }

    private func accountRow(_ row: YAWFServerAccounts.Entry) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(row.displayName)
                .font(VPFont.rowTitle)
                .foregroundStyle(VPColor.textPrimary)
            FlowLayout(spacing: VPSpace.tight) {
                if let username = row.username { Text("@\(username)") }
                Text(row.role.label)
                if row.id == directory.identity.profileId { Text("You") }
                if row.disabled == true { Text("Disabled") }
                if let simple = row.simpleMode { Text(simple ? "Simple" : "Advanced") }
            }
            .font(VPFont.caption)
            .foregroundStyle(VPColor.textSecondary)
            if directory.canEdit(row), onEdit != nil || onChangeRole != nil {
                FlowLayout(spacing: VPSpace.normal) {
                    if let onEdit {
                        Button("Edit Account", systemImage: "pencil") { onEdit(row) }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityLabel("Edit account: \(row.displayName)")
                    }
                    if let onChangeRole, !directory.roleChoices(for: row).isEmpty {
                        Button("Change Role", systemImage: "person.badge.shield.checkmark") { onChangeRole(row) }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityLabel("Change role: \(row.displayName)")
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest, cornerRadius: VPRadius.control)
        .accessibilityElement(children: .contain)
    }
}
