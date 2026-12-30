import SwiftUI
import UniformTypeIdentifiers

// MARK: - Debrid Settings

enum DebridSettingsPolicy {
    static let sharedStreamingServiceTypes: [DebridServiceType] = DebridServiceType.allCases.filter { type in
        type != .easyNews
    }

    static func trimmedApiKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func canSaveNewService(apiKey: String) -> Bool {
        !trimmedApiKey(apiKey).isEmpty
    }

    static func supportedConfigs(from configs: [DebridConfig]) -> [DebridConfig] {
        configs.filter(\.supportsSharedMagnetResolveFlow)
    }

    static func unsupportedConfigs(from configs: [DebridConfig]) -> [DebridConfig] {
        configs.filter { !$0.supportsSharedMagnetResolveFlow }
    }

    static func successMessage(for serviceType: DebridServiceType) -> String {
        "\(serviceType.displayName) token is valid."
    }

    static func rejectedMessage(for serviceType: DebridServiceType) -> String {
        "\(serviceType.displayName) token was rejected."
    }

    static func fallbackToken(from apiTokenRef: String) -> String? {
        let token = trimmedApiKey(apiTokenRef)
        return token.isEmpty ? nil : token
    }

    static func normalizePriorities(_ input: [DebridConfig], updatedAt: Date) -> [DebridConfig] {
        input
            .sorted { lhs, rhs in lhs.priority < rhs.priority }
            .enumerated()
            .map { offset, config in
                var copy = config
                copy.priority = offset
                copy.updatedAt = updatedAt
                return copy
            }
    }

    /// Settings, the setup wizard and the Cloud page's account rows build
    /// their clients here. It is the streaming factory, so in a QA launch the
    /// debrid fixture stands in for its service here too and a pressed session
    /// never reaches the provider it replaces (Turn AA: 20 refused
    /// api.real-debrid.com requests). Outside a QA launch it is unchanged.
    static func makeDebridService(type: DebridServiceType, token: String) -> any DebridServiceProtocol {
        DebridManager.liveServiceFactory(type: type, token: token)
    }
}

struct DebridSettingsView: View {
    nonisolated static let sharedStreamingServiceTypes = DebridSettingsPolicy.sharedStreamingServiceTypes

    @Environment(AppState.self) private var appState
    @State private var configs: [DebridConfig] = []
    @State private var showingAddSheet = false
    @State private var newServiceType: DebridServiceType = .realDebrid
    @State private var newApiKey = ""
    @State private var surfaceError: AppError?
    @State private var testingConfigID: String?
    @State private var updatingConfigID: String?
    @State private var connectivityStatusByConfigID: [String: ConnectivityStatus] = [:]
    @State private var reveal: VPPageReveal?
    @VPConfirmation private var pendingDeletion: PendingDeletion?
    @State private var operationTask: Task<Void, Never>?
    private let disablesAutomaticTasks: Bool

    private enum ConnectivityStatus {
        case success(String)
        case failure(AppError)
    }

    private struct PendingDeletion: Identifiable {
        let id: String
        let serviceName: String
    }

    private var trimmedNewApiKey: String {
        DebridSettingsPolicy.trimmedApiKey(newApiKey)
    }

    private var canSaveNewService: Bool {
        DebridSettingsPolicy.canSaveNewService(apiKey: newApiKey)
    }

    private var supportedConfigs: [DebridConfig] {
        DebridSettingsPolicy.supportedConfigs(from: configs)
    }

    private var unsupportedConfigs: [DebridConfig] {
        DebridSettingsPolicy.unsupportedConfigs(from: configs)
    }

    init(
        initialConfigs: [DebridConfig] = [],
        initialShowingAddSheet: Bool = false,
        initialNewServiceType: DebridServiceType = .realDebrid,
        initialNewApiKey: String = "",
        initialSurfaceError: AppError? = nil,
        initialTestingConfigID: String? = nil,
        initialUpdatingConfigID: String? = nil,
        initialValidationSuccessMessagesByConfigID: [String: String] = [:],
        initialValidationErrorMessagesByConfigID: [String: String] = [:],
        disablesAutomaticTasks: Bool = false
    ) {
        _configs = State(initialValue: initialConfigs)
        _showingAddSheet = State(initialValue: initialShowingAddSheet)
        _newServiceType = State(initialValue: initialNewServiceType)
        _newApiKey = State(initialValue: initialNewApiKey)
        _surfaceError = State(initialValue: initialSurfaceError)
        _testingConfigID = State(initialValue: initialTestingConfigID)
        _updatingConfigID = State(initialValue: initialUpdatingConfigID)
        let validationStatuses = initialValidationSuccessMessagesByConfigID
            .mapValues { ConnectivityStatus.success($0) }
            .merging(
                initialValidationErrorMessagesByConfigID.mapValues { ConnectivityStatus.failure(.unknown($0)) },
                uniquingKeysWith: { _, failure in failure }
            )
        _connectivityStatusByConfigID = State(initialValue: validationStatuses)
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    var body: some View {
        VPPageShell(
            title: "Streaming Providers",
            subtitle: "Connect debrid providers so VPStudio can resolve playable streams.",
            suppressesBackgroundMaterial: true,
            reveal: reveal
        ) {
            if let surfaceError {
                VPCard {
                    SettingsErrorBanner(error: surfaceError)
                }
            }

            VPSettingsSection(title: "Configured Services", systemImage: "externaldrive.connected.to.line.below") {
                if supportedConfigs.isEmpty {
                    VStack(alignment: .leading, spacing: VPSpace.micro) {
                        Text("No streaming providers connected yet")
                            .font(VPFont.body)
                            .foregroundStyle(VPColor.textSecondary)
                        Text("Connect a provider (like Real-Debrid) so VPStudio can resolve playable streams.")
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                    }
                } else {
                    ForEach(Array(supportedConfigs.enumerated()), id: \.element.id) { index, config in
                        debridRow(config)
                        if index < supportedConfigs.count - 1 {
                            Divider().overlay(VPColor.specularDim)
                        }
                    }
                }
            }

            if !unsupportedConfigs.isEmpty {
                VPSettingsSection(title: "Unsupported in Shared Streaming", systemImage: "exclamationmark.triangle") {
                    Text(EasyNewsService.sharedStreamingExclusionReason)
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)

                    ForEach(unsupportedConfigs, id: \.id) { config in
                        Divider().overlay(VPColor.specularDim)
                        unsupportedDebridRow(config)
                    }
                }
            }

            VPCard {
                Button("Add Debrid Service", systemImage: "plus") {
                    surfaceError = nil
                    if let firstSupported = Self.sharedStreamingServiceTypes.first {
                        newServiceType = firstSupported
                    }
                    showingAddSheet = true
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
            }
        }
        .navigationTitle("")
        .task {
            guard !disablesAutomaticTasks else { return }
            await loadConfigs()
        }
        .refreshable {
            await loadConfigs()
        }
        .sheet(isPresented: $showingAddSheet, onDismiss: { surfaceError = nil }) {
            NavigationStack {
                Form {
                    Picker("Service", selection: $newServiceType) {
                        ForEach(Self.sharedStreamingServiceTypes) { service in
                            Text(service.displayName).tag(service)
                        }
                    }

                    HStack(alignment: .bottom) {
                        VPSettingsField("\(newServiceType.displayName) API key") {
                            SecureField("", text: $newApiKey).vpSettingsFieldSurface()
                        }
                        PasteFieldButton { newApiKey = $0 }
                            .accessibilityLabel("Paste debrid API key from clipboard")
                            .accessibilityHint("Pastes the debrid API key into the add service form.")
                    }

                    Section {
                        Button("Save") {
                            scheduleOperation { manager in
                                await saveDebridConfig(using: manager)
                            }
                        }
                        .disabled(!canSaveNewService)
                    }
                }
                .navigationTitle("Add Service")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingAddSheet = false }.buttonStyle(VPBarButtonStyle(isText: true))
                    }
                }
            }
        }
        .vpConfirmationReplay($pendingDeletion, dialog: true)
        .confirmationDialog(
            "Delete Debrid Service?",
            isPresented: $pendingDeletion.presentation,
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { deletion in
            Button("Delete", role: .destructive) {
                guard let config = configs.first(where: { $0.id == deletion.id }) else { return }
                scheduleOperation { manager in
                    await delete(config, using: manager)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { deletion in
            Text("Delete \(deletion.serviceName)? This removes the provider and stored API key.")
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            operationTask?.cancel()
            operationTask = nil
            showingAddSheet = false
            pendingDeletion = nil
        }
        .onDisappear {
            operationTask?.cancel()
            operationTask = nil
        }
    }

    @ViewBuilder
    private func debridRow(_ config: DebridConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(config.serviceType.displayName)
                        .font(.headline)
                    Text(config.isActive ? "Active" : "Inactive")
                        .font(.caption)
                        .foregroundStyle(config.isActive ? .green : .secondary)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { config.isActive },
                    set: { newValue in
                        scheduleOperation { manager in
                            await setActive(newValue, for: config.id, using: manager)
                        }
                    }
                ))
                .accessibilityLabel("\(config.serviceType.displayName) active")
                .accessibilityHint("Turns this provider on or off.")
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(updatingConfigID == config.id)
            }

            HStack(spacing: 8) {
                Button(testingConfigID == config.id ? "Testing..." : "Validate Token") {
                    scheduleOperation { manager in
                        await validateConnection(for: config, using: manager)
                    }
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(testingConfigID == config.id || updatingConfigID == config.id)

                Button(role: .destructive) {
                    pendingDeletion = PendingDeletion(id: config.id, serviceName: config.serviceType.displayName)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(VPButtonStyle(kind: .destructive))
                .disabled(updatingConfigID == config.id)

                Spacer()

                Text("#\(config.priority + 1)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let status = connectivityStatusByConfigID[config.id] {
                Group {
                    switch status {
                    case .success(let message):
                        Label(message, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(VPColor.success)
                    case .failure(let error):
                        AppErrorInlineView(error: error)
                    }
                }
                .id(Self.statusID(config.id))
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func unsupportedDebridRow(_ config: DebridConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(config.serviceType.displayName)
                .font(.headline)

            Text("Saved for validation only. This provider is not used by shared streaming in the current runtime.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Button(testingConfigID == config.id ? "Testing..." : "Validate Token") {
                    scheduleOperation { manager in
                        await validateConnection(for: config, using: manager)
                    }
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(testingConfigID == config.id || updatingConfigID == config.id)

                Button(role: .destructive) {
                    pendingDeletion = PendingDeletion(id: config.id, serviceName: config.serviceType.displayName)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(VPButtonStyle(kind: .destructive))
                .disabled(updatingConfigID == config.id)

                Spacer()
            }

            if let status = connectivityStatusByConfigID[config.id] {
                Group {
                    switch status {
                    case .success(let message):
                        Label(message, systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(VPColor.success)
                    case .failure(let error):
                        AppErrorInlineView(error: error)
                    }
                }
                .id(Self.statusID(config.id))
            }
        }
        .padding(.vertical, 4)
    }

    private func loadConfigs() async {
        do {
            let fetched = try await appState.database.fetchAllDebridConfigs()
            configs = fetched
            let validIDs = Set(fetched.map(\.id))
            connectivityStatusByConfigID = connectivityStatusByConfigID.filter { validIDs.contains($0.key) }
            surfaceError = nil
        } catch {
            surfaceError = AppError(error)
        }
    }

    private func saveDebridConfig(using manager: DebridManager) async {
        let normalizedApiKey = trimmedNewApiKey
        guard !normalizedApiKey.isEmpty else { return }

        let configId = UUID().uuidString
        do {
            let config = DebridConfig(
                id: configId,
                serviceType: newServiceType,
                apiTokenRef: "",
                isActive: true,
                priority: configs.count,
                createdAt: Date(),
                updatedAt: Date()
            )
            _ = try await manager.persistConfiguration(config, token: normalizedApiKey)
            try await manager.initialize()
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
            await loadConfigs()
            newApiKey = ""
            showingAddSheet = false
            surfaceError = nil
        } catch {
            surfaceError = AppError(error)
        }
    }

    private func setActive(_ active: Bool, for configID: String, using manager: DebridManager) async {
        guard let index = configs.firstIndex(where: { $0.id == configID }) else { return }
        updatingConfigID = configID
        defer { updatingConfigID = nil }

        var updated = configs
        updated[index].isActive = active

        do {
            try await saveConfigs(updated, using: manager)
            try await manager.initialize()
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
            connectivityStatusByConfigID[configID] = nil
            await loadConfigs()
        } catch {
            surfaceError = AppError(error)
        }
    }

    private func delete(_ config: DebridConfig, using manager: DebridManager) async {
        updatingConfigID = config.id
        defer { updatingConfigID = nil }

        do {
            try await manager.deleteConfiguration(id: config.id)

            let remaining = try await appState.database.fetchAllDebridConfigs()
            try await saveConfigs(remaining, using: manager)
            try await manager.initialize()
            guard !Task.isCancelled else { return }
            NotificationCenter.default.post(name: .settingsDidChange, object: nil)
            connectivityStatusByConfigID[config.id] = nil
            await loadConfigs()
        } catch {
            surfaceError = AppError(error)
        }
    }

    private func validateConnection(for config: DebridConfig, using manager: DebridManager) async {
        testingConfigID = config.id
        defer {
            testingConfigID = nil
            // Bring the result into view (batch 6: one rule for an action's result).
            if connectivityStatusByConfigID[config.id] != nil { reveal = VPPageReveal(id: Self.statusID(config.id)) }
        }

        do {
            guard let token = try await manager.token(for: config) else {
                connectivityStatusByConfigID[config.id] = .failure(.unknown("No API token found for this configuration."))
                return
            }

            let service = makeDebridService(type: config.serviceType, token: token)
            let isValid = try await service.validateToken()
            guard !Task.isCancelled else { return }
            if isValid {
                connectivityStatusByConfigID[config.id] = .success(DebridSettingsPolicy.successMessage(for: config.serviceType))
            } else {
                connectivityStatusByConfigID[config.id] = .failure(.unknown(DebridSettingsPolicy.rejectedMessage(for: config.serviceType)))
            }
        } catch {
            connectivityStatusByConfigID[config.id] = .failure(AppError(error))
        }
    }

    static func statusID(_ configID: String) -> String { "debrid.status.\(configID)" }

    private func saveConfigs(_ input: [DebridConfig], using manager: DebridManager) async throws {
        let normalized = DebridSettingsPolicy.normalizePriorities(input, updatedAt: Date())
        _ = try await manager.persistConfigurations(normalized)
    }

    private func scheduleOperation(
        _ operation: @escaping @MainActor (DebridManager) async -> Void
    ) {
        guard !appState.isResettingAllData else { return }
        let manager = appState.debridManager
        operationTask?.cancel()
        operationTask = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation(manager)
        }
    }

    private func makeDebridService(type: DebridServiceType, token: String) -> any DebridServiceProtocol {
        DebridSettingsPolicy.makeDebridService(type: type, token: token)
    }
}
