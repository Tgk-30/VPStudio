import Combine
import SwiftUI

struct YAWFServerInvitesView: View {
    @Environment(AppState.self) private var appState
    @State private var snapshot: YAWFInviteAdministration?
    @State private var draft = YAWFInviteDraft()
    @State private var created: YAWFCreatedInvite?
    @State private var warning: YAWFInviteError?
    @State private var notice: String?
    @State private var isLoading = true
    @State private var change: Task<Void, Never>?
    @State private var reloadID = UUID()
    @State private var snapshotID = UUID()
    @VPConfirmation private var proposal: Proposal?

    private struct Proposal {
        enum Operation {
            case create(YAWFInviteDraft)
            case revoke(YAWFServerInvite)
        }

        let operation: Operation
        let snapshotID: UUID

        var title: String {
            switch operation {
            case .create: "Create a server invitation?"
            case .revoke: "Revoke this invitation?"
            }
        }

        var confirmation: String {
            switch operation {
            case .create(let draft): "This link can create up to \(draft.maxUses) \(draft.role.title.lowercased()) accounts in \(draft.expiresDays) days."
            case .revoke(let invite): "People can no longer use “\(invite.title)”. Accounts already created with it keep their access."
            }
        }
    }

    var body: some View {
        VPPageShell(title: "Server Invitations",
            subtitle: "Create time-limited links for new YAWF Stream accounts.", suppressesBackgroundMaterial: true) {
            if let warning {
                Label(warning.localizedDescription, systemImage: "exclamationmark.circle")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("yawf.invites.warning")
            }
            if let notice {
                Text(notice).font(VPFont.body).foregroundStyle(VPColor.textSecondary)
            }
            if isLoading {
                ProgressView("Checking the saved server…")
            } else if let snapshot {
                serverActions(snapshot)
            }
            Button("Reload Invitations", systemImage: "arrow.clockwise") { resetAndReload() }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isLoading || change != nil)
        }
        .task(id: reloadID) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .settingsDidChange)) { _ in resetAndReload() }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in
            if appState.isSwitchingYAWFViewingProfile { invalidate() } else { resetAndReload() }
        }
        .onChange(of: appState.isResettingAllData) { _, resetting in
            if resetting { invalidate() } else { resetAndReload() }
        }
        .onDisappear { invalidate() }
        .vpConfirmationReplay($proposal, dialog: true)
        .confirmationDialog(proposal?.title ?? "Confirm invitation change", isPresented: $proposal.presentation,
                            titleVisibility: .visible, presenting: proposal) { plan in
            switch plan.operation {
            case .create:
                Button("Create Invite") { apply(plan) }
            case .revoke:
                Button("Revoke Invite", role: .destructive) { apply(plan) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text(plan.confirmation)
        }
    }

    @ViewBuilder
    private func serverActions(_ snapshot: YAWFInviteAdministration) -> some View {
        VPSettingsSection(title: snapshot.serverName, systemImage: "server.rack",
            footnote: "Only share invitations with people you intend to give server access.") {
            Text("\(snapshot.identity.displayName) · \(snapshot.identity.role.label)")
                .font(VPFont.body).foregroundStyle(VPColor.textSecondary)
        }
        if let created {
            VPSettingsSection(title: "Invite ready to share", systemImage: "link",
                footnote: "The server only gives out the link once. Share it before leaving or reloading this page.") {
                Text(created.invite.title).font(VPFont.rowTitle)
                // Share text, not a link-preview request for this credential.
                ShareLink(item: created.shareURL.absoluteString) {
                    Label("Share Invite", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .disabled(change != nil)
                .accessibilityIdentifier("yawf.invites.share")
                Button("Hide Link") { self.created = nil }
            }
        }
        VPSettingsSection(title: "New Invitation", systemImage: "person.badge.plus",
            footnote: "Different roles grant different permissions. Only the owner can invite administrators.") {
            VPSettingsField("Label (optional)") { TextField("", text: $draft.label).vpSettingsFieldSurface() }
            Picker("Account role", selection: $draft.role) {
                ForEach(YAWFInviteRole.available(to: snapshot.identity.role)) { role in
                    Text(role.title).tag(role)
                }
            }
            Toggle("Start in simple mode", isOn: $draft.simpleMode)
            Stepper("Maximum uses: \(draft.maxUses)", value: $draft.maxUses, in: 1...100)
            Picker("Expires after", selection: $draft.expiresDays) {
                ForEach(1...30, id: \.self) { days in
                    Text(days == 1 ? "1 day" : "\(days) days").tag(days)
                }
            }
            Button("Create Invite…", systemImage: "plus.circle") { offer(.create(draft)) }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .disabled((try? draft.submission()) == nil || change != nil)
                .accessibilityIdentifier("yawf.invites.create")
            if change != nil { ProgressView("Confirming the server change…") }
        }
        let active = snapshot.invites.filter(\.active)
        let inactive = snapshot.invites.filter { !$0.active }
        VPSettingsSection(title: "Invitations", systemImage: "list.bullet",
            footnote: "Shows up to 100 recent invitations from this server.") {
            if active.isEmpty {
                Text("No active invitations.").foregroundStyle(VPColor.textSecondary)
            }
            ForEach(active) { invite in
                YAWFInviteRow(invite: invite, canRevoke: change == nil, revoke: { offer(.revoke(invite)) })
            }
            if !inactive.isEmpty {
                DisclosureGroup("Inactive invitations (\(inactive.count))") {
                    ForEach(inactive) { invite in
                        YAWFInviteRow(invite: invite, canRevoke: false, revoke: {})
                    }
                }
            }
        }
    }

    private func offer(_ operation: Proposal.Operation) {
        guard snapshot != nil, change == nil, !isLoading else { return }
        proposal = .init(operation: operation, snapshotID: snapshotID)
    }

    private func load() async {
        let ticket = reloadID
        guard !appState.isResettingAllData else { return }
        isLoading = true
        defer { if reloadID == ticket && !Task.isCancelled { isLoading = false } }
        do {
            let result = try await appState.yawfStreamClient.serverInvites()
            guard !Task.isCancelled, reloadID == ticket, !appState.isResettingAllData else { return }
            snapshot = result
            if !YAWFInviteRole.available(to: result.identity.role).contains(draft.role) { draft.role = .member }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, reloadID == ticket else { return }
            warning = (error as? YAWFInviteError) ?? .unavailable
        }
    }

    private func apply(_ proposal: Proposal) {
        guard let current = snapshot, snapshotID == proposal.snapshotID, change == nil, !isLoading,
              !appState.isResettingAllData else { return }
        warning = nil
        notice = nil
        change = Task { @MainActor in
            defer { if snapshotID == proposal.snapshotID { change = nil } }
            do {
                switch proposal.operation {
                case .create(let draft):
                    let result = try await appState.yawfStreamClient.createServerInvite(draft, from: current)
                    guard !Task.isCancelled, snapshotID == proposal.snapshotID else { return }
                    created = result
                    snapshot = result.administration
                    self.draft.label = ""
                case .revoke(let invite):
                    let result = try await appState.yawfStreamClient.revokeServerInvite(invite, from: current)
                    guard !Task.isCancelled, snapshotID == proposal.snapshotID else { return }
                    if created?.invite.id == invite.id { created = nil }
                    snapshot = result
                    notice = result.invites.contains(where: { $0.id == invite.id && $0.revokedAt != nil })
                        ? "Invitation revoked." : "That invitation is no longer active."
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, snapshotID == proposal.snapshotID else { return }
                warning = (error as? YAWFInviteError) ?? .unconfirmed
                // Force a fresh list before retrying a potentially committed change.
                created = nil
                snapshot = nil
            }
        }
    }

    private func resetAndReload() {
        invalidate()
        isLoading = true
    }

    private func invalidate() {
        change?.cancel()
        change = nil
        snapshotID = UUID()
        reloadID = UUID()
        proposal = nil
        snapshot = nil
        created = nil
        warning = nil
        notice = nil
    }
}

struct YAWFInviteRow: View {
    let invite: YAWFServerInvite
    let canRevoke: Bool
    let revoke: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                summary.fixedSize(horizontal: true, vertical: true)
                Spacer(minLength: 0)
                action
            }
            VStack(alignment: .leading, spacing: 10) {
                summary
                action
            }
        }
        .padding(.vertical, 8)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(invite.title).font(.headline)
            Text("\(invite.role.title) · \(invite.status.rawValue) · \(invite.usedCount) of \(invite.maxUses) used")
                .font(.subheadline).foregroundStyle(.secondary)
            if let expiry = YAWFServerReportPolicy.date(invite.expiresAt) {
                Text("Expires \(expiry.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var action: some View {
        if invite.active {
            Button("Revoke…", systemImage: "link.badge.minus", action: revoke)
                .buttonStyle(.bordered)
                .disabled(!canRevoke)
                .accessibilityLabel("Revoke invitation: \(invite.title)")
        }
    }
}
