import SwiftUI

struct DebridCloudView: View {
    @Environment(AppState.self) private var appState
    @State private var rows: [DebridCloudPolicy.AccountRow] = []
    @State private var transferAccounts: [DebridCloudTransferAccount]
    @State private var failures: [String] = []
    @State private var isLoading = false
    @State private var surfaceError: AppError?
    @State private var refreshID: UUID?
    private let disablesAutomaticTasks: Bool

    init(
        initialRows: [DebridCloudPolicy.AccountRow] = [],
        initialFailures: [String] = [],
        initialTransferAccounts: [DebridCloudTransferAccount] = [],
        initialIsLoading: Bool = false,
        initialSurfaceError: AppError? = nil,
        disablesAutomaticTasks: Bool = false
    ) {
        _rows = State(initialValue: initialRows)
        _failures = State(initialValue: initialFailures)
        _transferAccounts = State(initialValue: initialTransferAccounts)
        _isLoading = State(initialValue: initialIsLoading)
        _surfaceError = State(initialValue: initialSurfaceError)
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    var body: some View {
        VPPageShell(
            title: "Debrid Cloud",
            subtitle: "Check your connected accounts and browse transfers stored by your provider.",
            suppressesBackgroundMaterial: true
        ) {
            if let surfaceError {
                VPCard {
                    SettingsErrorBanner(error: surfaceError)
                }
            }

            if !transferAccounts.isEmpty {
                VPSettingsSection(title: "Cloud Transfers", systemImage: "tray.full",
                                  footnote: "Share a list or review one from YAWF Stream. Adding or removing transfers requires confirmation.") {
                    ForEach(transferAccounts) { account in
                        let label = transferAccountLabel(account)
                        NavigationLink {
                            DebridCloudTransfersView(account: account, accountLabel: label)
                                .modifier(VPNavigationTitleModifier(replacesBackButton: true))
                        } label: {
                            VStack(alignment: .leading, spacing: VPSpace.micro) {
                                Label("\(account.service.displayName) Transfers", systemImage: "cloud")
                                if let label {
                                    Text(label)
                                        .font(VPFont.caption)
                                        .foregroundStyle(VPColor.textSecondary)
                                }
                            }
                            .frame(minHeight: VPSpace.minTapTarget, alignment: .leading)
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                    }
                }
            }

            VPSettingsSection(title: "Cloud Accounts", systemImage: "cloud") {
                if isLoading {
                    InlineLoadingStatusView(title: "Refreshing cloud accounts...")
                } else if rows.isEmpty && (!failures.isEmpty || surfaceError != nil) {
                    ContentUnavailableView("Account Status Unavailable", systemImage: "cloud")
                        .frame(maxWidth: .infinity)
                } else if rows.isEmpty {
                    ContentUnavailableView(
                        "No Cloud Accounts",
                        systemImage: "cloud",
                        description: Text("Connect a debrid provider first, then refresh this page to see cloud account status.")
                    )
                    .frame(maxWidth: .infinity)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        accountRow(row)
                        if index < rows.count - 1 {
                            Divider().overlay(VPColor.specularDim)
                        }
                    }
                }
            }

            if !failures.isEmpty {
                VPSettingsSection(title: "Needs Attention", systemImage: "exclamationmark.triangle") {
                    ForEach(failures, id: \.self) { failure in
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .font(VPFont.body)
                            .foregroundStyle(VPColor.warning)
                    }
                }
            }

            VPSettingsSection(
                title: "Refresh",
                systemImage: "arrow.clockwise",
                footnote: "Cloud status is read-only. Provider tokens remain stored in the secure credential store."
            ) {
                Button {
                    Task { await refresh() }
                } label: {
                    Label(isLoading ? "Refreshing..." : "Refresh Cloud Status", systemImage: "arrow.clockwise")
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isLoading)
            }
        }
        .navigationTitle("")
        .task {
            guard !disablesAutomaticTasks else { return }
            await refresh()
        }
        .refreshable {
            await refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            refreshID = nil
            isLoading = false
            transferAccounts = []
            rows = []
            failures = []
            surfaceError = nil
        }
    }

    private func transferAccountLabel(_ account: DebridCloudTransferAccount) -> String? {
        let related = transferAccounts.filter { $0.service == account.service }
        guard related.count > 1, let index = related.firstIndex(of: account) else { return nil }
        let ordinal = "Account \(index + 1)"
        if !isLoading, let row = rows.first(where: { $0.id == account.id }) {
            return "\(ordinal) · \(row.username)"
        }
        return ordinal
    }

    private func accountRow(_ row: DebridCloudPolicy.AccountRow) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            HStack {
                Label(row.serviceName, systemImage: "cloud.fill")
                    .font(VPFont.rowTitle)
                    .foregroundStyle(VPColor.textPrimary)
                Spacer()
                GlassTag(
                    text: row.premiumSummary,
                    tintColor: row.needsAttention ? .orange : .green,
                    symbol: row.needsAttention ? "exclamationmark.circle" : "checkmark.circle"
                )
            }

            Text(row.username)
                .font(VPFont.body)
                .foregroundStyle(VPColor.textPrimary)
            if let email = row.email, !email.isEmpty {
                Text(email)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .padding(.vertical, VPSpace.micro)
    }

    @MainActor
    private func refresh() async {
        guard refreshID == nil, !Task.isCancelled, !appState.isResettingAllData else { return }
        let attempt = UUID()
        refreshID = attempt
        let generation = appState.dataMutationGeneration
        func ownsRefresh() -> Bool {
            !Task.isCancelled && refreshID == attempt && generation == appState.dataMutationGeneration
        }
        isLoading = true
        surfaceError = nil
        failures = []
        defer {
            if refreshID == attempt {
                isLoading = false
                refreshID = nil
            }
        }

        do {
            let configs = try await appState.database.fetchAllDebridConfigs()
                .filter(\.isActive)
                .filter(\.supportsSharedMagnetResolveFlow)
                .sorted { $0.priority < $1.priority }
            guard ownsRefresh() else { return }
            // Transfer browsing has its own provider request and shouldn't
            // wait for a slow or unavailable account-status endpoint.
            transferAccounts = configs.compactMap { DebridCloudTransferAccount(config: $0) }

            var nextRows: [DebridCloudPolicy.AccountRow] = []
            var nextFailures: [String] = []

            for config in configs {
                guard ownsRefresh() else { return }
                do {
                    guard let token = try await config.resolvedToken(using: appState.secretStore) else {
                        nextFailures.append("\(config.serviceType.displayName): missing token")
                        continue
                    }
                    let service = DebridSettingsPolicy.makeDebridService(type: config.serviceType, token: token)
                    let account = try await service.getAccountInfo()
                    nextRows.append(DebridCloudPolicy.accountRow(config: config, account: account))
                } catch {
                    let message = AppError(error).errorDescription ?? "Account status couldn't be loaded."
                    nextFailures.append("\(config.serviceType.displayName): \(message)")
                }
            }

            guard ownsRefresh() else { return }
            rows = nextRows
            failures = nextFailures
        } catch {
            guard ownsRefresh() else { return }
            surfaceError = AppError(error)
        }
    }
}
