import SwiftUI

// MARK: - Simkl Settings

struct SimklSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var hasSavedAuthorization = false
    @VPConfirmation private var isShowingDisconnectConfirmation = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    private let disablesAutomaticTasks: Bool

    init(
        initialHasSavedAuthorization: Bool = false,
        initialIsShowingDisconnectConfirmation: Bool = false,
        initialStatusMessage: String? = nil,
        initialErrorMessage: String? = nil,
        disablesAutomaticTasks: Bool = false
    ) {
        _hasSavedAuthorization = State(initialValue: initialHasSavedAuthorization)
        _isShowingDisconnectConfirmation = VPConfirmation(wrappedValue: initialIsShowingDisconnectConfirmation)
        _statusMessage = State(initialValue: initialStatusMessage)
        _errorMessage = State(initialValue: initialErrorMessage)
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    var body: some View {
        VPPageShell(title: "Simkl", suppressesBackgroundMaterial: true) {
            statusCard

            if hasSavedAuthorization {
                savedAuthorizationCard
            }
        }
        .navigationTitle("")
        .vpConfirmationReplay($isShowingDisconnectConfirmation)
        .alert("Disconnect Simkl?", isPresented: $isShowingDisconnectConfirmation.presentation) {
            Button("Disconnect", role: .destructive) {
                disconnect()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the Simkl sign-in saved on this device.")
        }
        .task {
            guard !disablesAutomaticTasks else { return }
            await loadSavedAuthorizationState()
        }
    }

    // MARK: - Cards

    private var statusCard: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label("Sync Isn’t Available", systemImage: "pause.circle")
                    .foregroundStyle(.secondary)
                Text("VPStudio doesn’t sync with Simkl. You can remove a sign-in saved by an earlier version.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let statusMessage {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private var savedAuthorizationCard: some View {
        VPCard {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                VPSectionHeader(title: "Saved Authorization")
                Label("Saved credentials are present", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
                Button("Disconnect", role: .destructive) {
                    isShowingDisconnectConfirmation = true
                }
                .buttonStyle(VPButtonStyle(kind: .destructive))
                .accessibilityHint("Removes any saved Simkl authorization from this device.")
            }
        }
    }

    @MainActor
    private func loadSavedAuthorizationState() async {
        do {
            let clientId = (try await appState.settingsManager.getString(key: SettingsKeys.simklClientId)) ?? ""
            let accessToken = (try await appState.settingsManager.getString(key: SettingsKeys.simklAccessToken)) ?? ""
            hasSavedAuthorization = SettingsInputValidation.hasSimklCredentials(
                clientId: clientId,
                accessToken: accessToken
            )
            statusMessage = hasSavedAuthorization
                ? "A Simkl sign-in is saved on this device."
                : "No Simkl sign-in is saved."
            errorMessage = nil
        } catch {
            hasSavedAuthorization = false
            statusMessage = nil
            errorMessage = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
        }
    }

    private func disconnect() {
        Task {
            do {
                try await appState.settingsManager.setString(key: SettingsKeys.simklClientId, value: nil)
                try await appState.settingsManager.setString(key: SettingsKeys.simklAccessToken, value: nil)
                try await appState.settingsManager.setString(key: SettingsKeys.simklRefreshToken, value: nil)
                NotificationCenter.default.post(name: .settingsDidChange, object: nil)
                await loadSavedAuthorizationState()
            } catch {
                await MainActor.run {
                    errorMessage = SyncSettingsErrorPresentationPolicy.displayMessage(for: error)
                }
            }
        }
    }
}
