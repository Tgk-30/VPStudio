import Combine
import SwiftUI

struct YAWFProfileCredentialsView: View {
    @Environment(AppState.self) private var appState
    @State private var snapshot: YAWFProfileCredentials?
    @State private var error: YAWFProfileCredentialError?
    @State private var requestID: UUID?
    @State private var editor: Selection?
    @State private var isVisible = false
    @State private var result: String?
    @State private var selectedScope: YAWFCredentialSummary.Scope = .profile

    private struct Selection: Identifiable {
        let id = UUID()
        let snapshot: YAWFProfileCredentials
        let row: YAWFCredentialSummary
        let target: YAWFCredentialSummary.Scope
        let removesOverride: Bool
    }

    var body: some View {
        VPPageShell(title: "YAWF Credentials", subtitle: "See the effective provider settings and choose which scope to manage.",
                    suppressesBackgroundMaterial: true) {
            if let snapshot {
                let scope = snapshot.canManageShared ? selectedScope : .profile
                VPSettingsSection(title: snapshot.identity.displayName, systemImage: "person.crop.circle.badge.checkmark",
                    footnote: scope == .profile
                        ? "Profile overrides affect only this viewing profile. Local VPStudio keys are separate."
                        : "Shared credentials can affect other viewing profiles on this server.") {
                    Text("Server: \(snapshot.serverName)").fixedSize(horizontal: false, vertical: true)
                    if !snapshot.usesHTTPS {
                        Label("Use HTTPS to change credentials.", systemImage: "lock.trianglebadge.exclamationmark")
                            .foregroundStyle(VPColor.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let result {
                        Label(result, systemImage: "checkmark.circle").fixedSize(horizontal: false, vertical: true)
                    }
                    reloadButton
                }
                if snapshot.canManageShared {
                    VPSettingsSection(title: "Manage", systemImage: "person.2") {
                        FlowLayout(spacing: VPSpace.normal) {
                            scopeButton("This Profile", for: .profile)
                            scopeButton("Shared Server", for: .server)
                        }
                    }
                }
                VPSettingsSection(title: "Effective Credentials", systemImage: "key",
                    footnote: "This shows the setting the server currently uses for each provider. Stored values are never shown.") {
                    if snapshot.rows.isEmpty { Text("The server reported no providers.") }
                    ForEach(snapshot.rows, id: \.provider) { row in
                        credentialRow(row, in: snapshot, target: scope)
                    }
                }
            } else if let error {
                VPSettingsSection(title: "Credentials unavailable", systemImage: "exclamationmark.circle") {
                    Text(error.localizedDescription).fixedSize(horizontal: false, vertical: true)
                    reloadButton
                }
            } else {
                ProgressView("Checking the active viewing profile…")
            }
        }
        .sheet(item: $editor) { selection in
            YAWFProfileCredentialEditor(snapshot: selection.snapshot, row: selection.row, target: selection.target,
                removesOverride: selection.removesOverride,
                onClose: { if editor?.id == selection.id { editor = nil } },
                onReload: { if editor?.id == selection.id { reload() } },
                onCommit: { change, value in try await commit(change, value: value, selection: selection) })
        }
        .task(id: requestID) {
            if let requestID { await load(requestID) }
        }
        .onAppear { isVisible = true; reload() }
        .onDisappear { isVisible = false; reload() }
        .onReceive(NotificationCenter.default.publisher(for: .settingsDidChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in reload() }
        .onChange(of: appState.isSwitchingYAWFViewingProfile) { _, _ in reload() }
        .onChange(of: appState.isResettingAllData) { _, _ in reload() }
    }

    private var reloadButton: some View {
        Button("Reload Credentials", systemImage: "arrow.clockwise", action: reload)
            .buttonStyle(VPButtonStyle(kind: .secondary))
    }

    private func scopeButton(_ label: String, for scope: YAWFCredentialSummary.Scope) -> some View {
        Button(label, systemImage: selectedScope == scope ? "checkmark.circle.fill" : "circle") { selectedScope = scope }
            // The chosen scope is the plum selection (J48).
            .buttonStyle(VPButtonStyle(kind: selectedScope == scope ? .selected : .secondary))
            .accessibilityAddTraits(selectedScope == scope ? .isSelected : [])
    }

    private func credentialRow(_ row: YAWFCredentialSummary, in snapshot: YAWFProfileCredentials,
                               target: YAWFCredentialSummary.Scope) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(row.provider.title).font(VPFont.rowTitle)
            Text(row.scope == .profile ? "Profile override" : row.scope == .server ? "Shared server credential" : "Not configured")
                .foregroundStyle(VPColor.textSecondary)
            if let label = row.label { Text(label).foregroundStyle(VPColor.textSecondary) }
            if target == .server && row.scope == .profile {
                Text("This profile’s override hides the shared setting. Switch to a profile without this override to manage the shared credential.")
                    .foregroundStyle(VPColor.textSecondary)
            } else if snapshot.usesHTTPS {
                FlowLayout(spacing: VPSpace.normal) {
                    let saveLabel = target == .server
                        ? (row.scope == .server ? "Replace Shared Credential" : "Add Shared Credential")
                        : (row.scope == .profile ? "Replace Override" : "Add Override")
                    Button(saveLabel, systemImage: "key") {
                        editor = .init(snapshot: snapshot, row: row, target: target, removesOverride: false)
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("yawf.credentials.save.\(row.provider.rawValue)")
                    if target == .profile && row.scope == .profile {
                        Button("Remove Override", systemImage: "minus.circle") {
                            editor = .init(snapshot: snapshot, row: row, target: target, removesOverride: true)
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("yawf.credentials.remove.\(row.provider.rawValue)")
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

    private var canShowCredentials: Bool {
        isVisible && !appState.isResettingAllData && !appState.isSwitchingYAWFViewingProfile
    }

    private func reload() {
        editor = nil
        result = nil
        snapshot = nil
        error = nil
        requestID = canShowCredentials ? UUID() : nil
    }

    private func load(_ id: UUID) async {
        let generation = appState.dataMutationGeneration
        func ownsRead() -> Bool {
            !Task.isCancelled && requestID == id && canShowCredentials && generation == appState.dataMutationGeneration
        }
        guard ownsRead() else { return }
        do {
            let loaded = try await appState.yawfStreamClient.serverProfileCredentials()
            if ownsRead() { snapshot = loaded }
        } catch {
            if ownsRead() { self.error = (error as? YAWFProfileCredentialError) ?? .connectionChanged }
        }
    }

    private func commit(_ change: YAWFProfileCredentialChange, value: String?, selection: Selection) async throws {
        let generation = appState.dataMutationGeneration
        func ownsWrite() -> Bool {
            !Task.isCancelled && editor?.id == selection.id && canShowCredentials && generation == appState.dataMutationGeneration
        }
        guard ownsWrite(), change.row == selection.row, change.target == selection.target
        else { throw YAWFProfileCredentialError.connectionChanged }
        let refreshed = try await appState.yawfStreamClient.changeYAWFCredential(change, value: value, from: selection.snapshot)
        guard ownsWrite() else { return }
        snapshot = refreshed
        if selection.removesOverride {
            result = "\(change.row.provider.title) now shows the next effective setting."
        } else if selection.target == .server {
            result = "Shared \(change.row.provider.title) credential saved. The value wasn’t tested."
        } else {
            result = "\(change.row.provider.title) override saved. The credential value wasn’t tested."
        }
        editor = nil
    }
}

private struct YAWFProfileCredentialEditor: View {
    let snapshot: YAWFProfileCredentials
    let row: YAWFCredentialSummary
    let target: YAWFCredentialSummary.Scope
    let removesOverride: Bool
    let onClose: () -> Void
    let onReload: () -> Void
    let onCommit: (YAWFProfileCredentialChange, String?) async throws -> Void
    @State private var label = ""
    @State private var secret = ""
    @State private var review: YAWFProfileCredentialChange?
    @State private var work: Task<Void, Never>?
    @State private var failure: YAWFProfileCredentialError?

    var body: some View {
        VPPageShell(title: target == .server ? "Set Shared Credential" : removesOverride ? "Remove Credential Override" : "Set Credential Override",
                    subtitle: target == .server ? "This can affect multiple viewing profiles on \(snapshot.serverName)."
                        : "This is for \(snapshot.identity.displayName) on \(snapshot.serverName).",
                    suppressesBackgroundMaterial: true) {
            if work != nil {
                ProgressView("Applying and checking the server change…")
            } else if let failure {
                VPSettingsSection(title: "Change not confirmed", systemImage: "exclamationmark.circle") {
                    Text(failure.localizedDescription).fixedSize(horizontal: false, vertical: true)
                    FlowLayout(spacing: VPSpace.normal) {
                        Button("Reload Credentials", action: onReload).buttonStyle(VPButtonStyle(kind: .primary))
                        Button("Close", action: onClose).buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            } else if let review {
                YAWFProfileCredentialReview(serverName: snapshot.serverName, profile: snapshot.identity.displayName, change: review,
                    onConfirm: { commit(review) }, onBack: {
                        if removesOverride { onClose() } else { self.review = nil }
                    })
            } else if !removesOverride {
                VPSettingsSection(title: row.provider.title, systemImage: "key") {
                    VPSettingsField("Label") { TextField("", text: $label).vpSettingsFieldSurface() }
                    VPSettingsField("New credential value") {
                        SecretField(text: $secret)
                            .autocorrectionDisabled()
                            #if !os(macOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .vpSettingsFieldSurface()
                            .privacySensitive()
                    }
                    FlowLayout(spacing: VPSpace.normal) {
                        Button(target == .server ? "Review Shared Change" : "Review Override", systemImage: "checkmark") {
                            review = .save(row, label: cleanedLabel, target: target)
                        }
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .disabled(!hasValidDraft)
                        Button("Cancel", action: onClose).buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            }
        }
        .onAppear {
            let fallback = target == .server ? "Shared" : "Personal"
            label = row.scope == target ? row.label ?? fallback : fallback
            if removesOverride { review = .remove(row) }
        }
        .onDisappear { secret = ""; work?.cancel(); work = nil }
        .interactiveDismissDisabled(work != nil)
    }

    private var cleanedLabel: String { label.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasValidDraft: Bool {
        !cleanedLabel.isEmpty && cleanedLabel.utf16.count <= 120 && cleanedLabel.rangeOfCharacter(from: .controlCharacters) == nil
            && !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && secret.utf16.count <= 8192
            && secret.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private func commit(_ change: YAWFProfileCredentialChange) {
        guard work == nil else { return }
        let value = removesOverride ? nil : secret
        secret = ""
        review = nil
        work = Task { @MainActor in
            defer { work = nil }
            do { try await onCommit(change, value) }
            catch {
                if !Task.isCancelled { failure = (error as? YAWFProfileCredentialError) ?? .connectionChanged }
            }
        }
    }
}

struct YAWFProfileCredentialReview: View {
    let serverName: String
    let profile: String
    let change: YAWFProfileCredentialChange
    let onConfirm: () -> Void
    let onBack: () -> Void

    var body: some View {
        VPSettingsSection(title: "Review Credential Change", systemImage: "checkmark.shield") {
            Text("Server: \(serverName)").fixedSize(horizontal: false, vertical: true)
            if change.target == .profile { Text("Viewing profile: \(profile)").fixedSize(horizontal: false, vertical: true) }
            Text(change.row.provider.title).font(VPFont.rowTitle)
            switch change {
            case .save(let row, let label, let target):
                if target == .server {
                    Text(row.scope == .server ? "Replace shared credential: \(label)" : "Add shared credential: \(label)")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("The new value is hidden. This can affect all viewing profiles that rely on the shared credential.")
                        .foregroundStyle(VPColor.textSecondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(row.scope == .profile ? "Replace profile override: \(label)" : "Add profile override: \(label)")
                        .fixedSize(horizontal: false, vertical: true)
                    Text("The new value is hidden. Saving will not change the shared server credential.")
                        .foregroundStyle(VPColor.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            case .remove:
                Text("Remove the current profile override. Another override, a shared credential, or no credential may take its place.")
                    .foregroundStyle(VPColor.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: VPSpace.normal) {
                Button(confirmTitle, action: onConfirm).buttonStyle(VPButtonStyle(kind: .primary))
                Button("Back", action: onBack).buttonStyle(VPButtonStyle(kind: .secondary))
            }
        }
    }

    private var confirmTitle: String {
        if case .remove = change { return "Remove Override" }
        return change.target == .server ? "Save Shared Credential" : "Save Override"
    }
}
