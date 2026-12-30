import SwiftUI
import UniformTypeIdentifiers

struct IndexerSettingsOperation {
    enum Kind: Equatable {
        case loading
        case saving
        case updating
        case testing(String)
    }

    private(set) var kind: Kind?
    private var ticket: UUID?

    var isBusy: Bool { kind != nil }

    mutating func begin(_ kind: Kind) -> UUID? {
        guard !isBusy else { return nil }
        let ticket = UUID()
        self.kind = kind
        self.ticket = ticket
        return ticket
    }

    mutating func finish(_ ticket: UUID) -> Bool {
        guard self.ticket == ticket else { return false }
        clear()
        return true
    }

    mutating func clear() {
        ticket = nil
        kind = nil
    }
}

// MARK: - Indexer Settings

struct IndexerSettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var configs: [IndexerConfig] = []
    @State private var isShowingEditor = false
    @State private var draft = IndexerDraft.new()
    @State private var surfaceError: AppError?
    @State private var notice: SettingsInlineNotice?
    @State private var hasLoadedConfigs: Bool
    @State private var requiresRuntimeReload = false
    @State private var operation = IndexerSettingsOperation()
    @State private var connectionResults = ConnectionResults()
    /// Brings a Test Connection result into view when it arrives (batch 6).
    @State private var reveal: VPPageReveal?
    @VPConfirmation private var pendingDeletion: PendingDeletion?
    @State private var operationTask: Task<Void, Never>?
    private let disablesAutomaticTasks: Bool

    private struct PendingDeletion: Identifiable {
        let id: String
        let name: String
    }

    /// Each row keeps its own last Test Connection result until it is tested
    /// again or its connection settings change (Turn AA). Reordering and
    /// turning a source on or off keep it.
    struct ConnectionResults {
        private var entries: [String: (tested: [String?], notice: SettingsInlineNotice)] = [:]

        static func testedSettings(_ config: IndexerConfig) -> [String?] {
            [config.indexerType.rawValue, config.baseURL, config.endpointPath, config.apiKey,
             config.apiKeyTransport.rawValue, config.categoryFilter]
        }

        func notice(for config: IndexerConfig) -> SettingsInlineNotice? {
            guard let entry = entries[config.id], entry.tested == Self.testedSettings(config) else { return nil }
            return entry.notice
        }

        mutating func begin(_ config: IndexerConfig) { entries[config.id] = nil }

        mutating func record(_ notice: SettingsInlineNotice, for config: IndexerConfig) {
            entries[config.id] = (Self.testedSettings(config), notice)
        }

        /// Drops results for rows that are gone or whose connection settings changed.
        mutating func retain(_ configs: [IndexerConfig]) {
            let current = Dictionary(configs.map { ($0.id, Self.testedSettings($0)) }, uniquingKeysWith: { first, _ in first })
            entries = entries.filter { current[$0.key] == $0.value.tested }
        }

        mutating func removeAll() { entries = [:] }
    }

    init(
        initialConfigs: [IndexerConfig] = [],
        initialIsShowingEditor: Bool = false,
        initialDraft: IndexerDraft = .new(),
        initialSurfaceError: AppError? = nil,
        initialNotice: SettingsInlineNotice? = nil,
        initialTestingConfigID: String? = nil,
        disablesAutomaticTasks: Bool = false
    ) {
        _configs = State(initialValue: initialConfigs)
        _isShowingEditor = State(initialValue: initialIsShowingEditor)
        _draft = State(initialValue: initialDraft)
        _surfaceError = State(initialValue: initialSurfaceError)
        _notice = State(initialValue: initialNotice)
        _hasLoadedConfigs = State(initialValue: disablesAutomaticTasks || !initialConfigs.isEmpty)
        if let initialTestingConfigID {
            var seeded = IndexerSettingsOperation()
            _ = seeded.begin(.testing(initialTestingConfigID))
            _operation = State(initialValue: seeded)
        }
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    var body: some View {
        indexerList
            // The page's title sits on the bar beside Back, as on Trending Now (batch 5 item 4):
            // no empty band between the back button and an in-page heading.
            .modifier(VPNavigationTitleModifier(title: "Search Providers"))
            #if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .task {
                guard !disablesAutomaticTasks else { return }
                await scheduleOperation(.loading) { await loadConfigs(using: $0) }?.value
            }
            .refreshable {
                await scheduleOperation(.loading) { await loadConfigs(using: $0) }?.value
            }
            .sheet(isPresented: $isShowingEditor) {
                editorSheet
            }
            .vpConfirmationReplay($pendingDeletion, dialog: true)
            .confirmationDialog(
                "Delete Indexer?",
                isPresented: $pendingDeletion.presentation,
                titleVisibility: .visible,
                presenting: pendingDeletion
            ) { deletion in
                Button("Delete", role: .destructive) {
                    scheduleOperation { manager in
                        await delete(configID: deletion.id, using: manager)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { deletion in
                Text("Delete \(deletion.name)? This removes the indexer and stored API key.")
            }
            .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
                operationTask?.cancel()
                operationTask = nil
                operation.clear()
                connectionResults.removeAll()
                configs = []
                hasLoadedConfigs = false
                requiresRuntimeReload = false
                surfaceError = nil
                notice = nil
                isShowingEditor = false
                pendingDeletion = nil
            }
            .onDisappear {
                // Writes may already have committed. Let them reconcile search
                // configuration even if Settings has been closed.
                if isTestingConnection {
                    operationTask?.cancel()
                }
            }
    }

    private var indexerList: some View {
        VPPageShell(title: "", suppressesBackgroundMaterial: true, reveal: reveal) {
            VPPageSubtitle(text: "Search sources VPStudio queries to find streams.")
            if let notice {
                VPCard {
                    SettingsNoticeBanner(notice: notice)
                }
            }

            if let surfaceError {
                VPCard {
                    SettingsErrorBanner(error: surfaceError)
                }
            }

            VPSettingsSection(title: "Search sources", systemImage: "magnifyingglass.circle") {
                if !hasLoadedConfigs && (operation.kind == .loading || appState.isResettingAllData) {
                    ProgressView("Loading search sources…")
                } else if !hasLoadedConfigs {
                    Button(surfaceError == nil ? "Load Search Sources" : "Retry", systemImage: "arrow.clockwise") {
                        scheduleOperation(.loading) { await loadConfigs(using: $0) }
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(operation.isBusy)
                } else if configs.isEmpty {
                    Text("No search sources configured")
                        .font(VPFont.body)
                        .foregroundStyle(VPColor.textSecondary)
                } else {
                    Text(Self.enabledSourceSummary(configs))
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                    ForEach(Array(configs.enumerated()), id: \.element.id) { index, config in
                        indexerRow(config)
                        if index < configs.count - 1 {
                            Divider().overlay(VPColor.specularDim)
                        }
                    }
                }
            }
            if hasLoadedConfigs {
                addCustomSection
                reAddBuiltInsSection
            }
        }
    }



    private var addCustomSection: some View {
        VPCard {
            Button("Add Custom Indexer", systemImage: "plus") {
                openEditor(.new())
            }
            .buttonStyle(VPButtonStyle(kind: .primary))
            .disabled(operation.isBusy)
        }
    }

    @ViewBuilder
    private var reAddBuiltInsSection: some View {
        let missing = IndexerDefaultRanking.deletedBuiltIns(from: configs)
        if !missing.isEmpty {
            VPSettingsSection(title: "Re-add Built-in Indexer", systemImage: "arrow.uturn.backward.circle") {
                ForEach(Array(missing.enumerated()), id: \.element.id) { index, definition in
                    HStack {
                        VStack(alignment: .leading, spacing: VPSpace.micro) {
                            Text(definition.name)
                                .font(VPFont.rowTitle)
                                .foregroundStyle(VPColor.textPrimary)
                            Text(definition.type.displayName)
                                .font(VPFont.caption)
                                .foregroundStyle(VPColor.textSecondary)
                        }
                        Spacer()
                        Button("Add") {
                            scheduleOperation { manager in
                                await addBuiltIn(definition, using: manager)
                            }
                        }
                        // .secondary, not .primary: this renders once per deleted
                        // built-in, and several competing white hero pills would
                        // over-elevate a low-frequency restorative action.
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(operation.isBusy)
                    }
                    if index < missing.count - 1 {
                        Divider().overlay(VPColor.specularDim)
                    }
                }
            }
        }
    }

    private var editorSheet: some View {
        NavigationStack {
            Form {
                if let surfaceError {
                    SettingsErrorBanner(error: surfaceError)
                }

                if operation.kind == .saving {
                    ProgressView("Saving indexer…")
                }

                VPSettingsField("Name") { TextField("", text: $draft.name).vpSettingsFieldSurface() }

                Picker("Type", selection: $draft.indexerType) {
                    Text("Jackett").tag(IndexerConfig.IndexerType.jackett)
                    Text("Prowlarr").tag(IndexerConfig.IndexerType.prowlarr)
                    Text("Torznab").tag(IndexerConfig.IndexerType.torznab)
                    Text("Zilean").tag(IndexerConfig.IndexerType.zilean)
                    Text("Stremio Addon").tag(IndexerConfig.IndexerType.stremio)
                }
                .onChange(of: draft.indexerType) { _, newType in
                    draft.applyDefaults(for: newType)
                }

                VPSettingsField("Base URL") { TextField("", text: $draft.baseURL).vpSettingsFieldSurface() }

                if draft.showsAPIKeyField {
                    HStack(alignment: .bottom) {
                        VPSettingsField("API Key") { SecureField("", text: $draft.apiKey).vpSettingsFieldSurface() }
                        PasteFieldButton { draft.apiKey = $0 }
                    }
                }

                if draft.showsAPIKeyTransportField {
                    Picker("API Key Transport", selection: $draft.apiKeyTransport) {
                        Text("Query Param").tag(IndexerConfig.APIKeyTransport.query)
                        Text("Header").tag(IndexerConfig.APIKeyTransport.header)
                    }
                }

                if draft.showsEndpointPathField {
                    VPSettingsField("Endpoint Path") { TextField("", text: $draft.endpointPath).vpSettingsFieldSurface() }
                }

                if draft.showsCategoryField {
                    VPSettingsField("Category Filter (optional)") {
                        TextField("", text: $draft.categoryFilter).vpSettingsFieldSurface()
                    }
                }

                Toggle("Enabled", isOn: $draft.isActive)

                if let validationError = draft.validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .disabled(operation.isBusy)
            .navigationTitle(draft.editingID == nil ? "Add Indexer" : "Edit Indexer")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        isShowingEditor = false
                        surfaceError = nil
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(operation.isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        scheduleOperation(.saving) { manager in
                            await saveDraft(using: manager)
                        }
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(operation.isBusy || draft.validationError != nil)
                }
            }
        }
        .interactiveDismissDisabled(operation.isBusy)
    }

    @ViewBuilder
    private func indexerRow(_ config: IndexerConfig) -> some View {
        let displayEndpoint = Self.displayEndpoint(for: config)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(config.name)
                        .font(.headline)
                    Text(Self.sourceDescription(config))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let baseURL = displayEndpoint.baseURL, !baseURL.isEmpty {
                        Text(baseURL)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if let endpointPath = displayEndpoint.endpointPath, !endpointPath.isEmpty {
                        Text(endpointPath)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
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
                .accessibilityLabel("\(config.name) enabled")
                .accessibilityValue(config.isActive ? "On" : "Off")
                .accessibilityHint("Turns this indexer on or off.")
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(operation.isBusy)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.snug) { rowActions(config) }
                VStack(alignment: .leading, spacing: VPSpace.snug) { rowActions(config) }
            }
            .disabled(operation.isBusy)

            if operation.kind == .testing(config.id) {
                ProgressView("Checking \(config.name)…")
            } else if let notice = connectionResults.notice(for: config) {
                SettingsNoticeBanner(notice: notice)
                    .id(Self.feedbackID(config.id))
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func rowActions(_ config: IndexerConfig) -> some View {
        Button("Test Connection", systemImage: "bolt.horizontal.circle") {
            scheduleOperation(.testing(config.id)) { _ in await testConnection(for: config) }
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Test connection to \(config.name)")

        Menu {
            if Self.isEditable(config) {
                Button("Edit", systemImage: "pencil") { openEditor(.from(config)) }
            }
            Button("Move Up", systemImage: "arrow.up") {
                scheduleOperation { manager in
                    await move(configID: config.id, direction: .up, using: manager)
                }
            }
            .disabled(configs.first?.id == config.id)
            .accessibilityLabel("Move indexer up")
            .accessibilityHint("Moves this source up in the list.")

            Button("Move Down", systemImage: "arrow.down") {
                scheduleOperation { manager in
                    await move(configID: config.id, direction: .down, using: manager)
                }
            }
            .disabled(configs.last?.id == config.id)
            .accessibilityLabel("Move indexer down")
            .accessibilityHint("Moves this source down in the list.")

            Divider()

            Button(role: .destructive) {
                pendingDeletion = PendingDeletion(id: config.id, name: config.name)
            } label: {
                Label("Delete Indexer", systemImage: "trash")
            }
        } label: {
            VPCompactGlassIconLabel(systemName: "ellipsis", tint: VPColor.textPrimary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More actions for \(config.name)")
        // VoiceOver reaches these from the actions rotor without opening the menu.
        .accessibilityActions {
            if Self.isEditable(config) {
                Button("Edit") { openEditor(.from(config)) }
            }
            if configs.first?.id != config.id {
                Button("Move Up") {
                    scheduleOperation { manager in await move(configID: config.id, direction: .up, using: manager) }
                }
            }
            if configs.last?.id != config.id {
                Button("Move Down") {
                    scheduleOperation { manager in await move(configID: config.id, direction: .down, using: manager) }
                }
            }
            Button("Delete Indexer") { pendingDeletion = PendingDeletion(id: config.id, name: config.name) }
        }
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private var isTestingConnection: Bool {
        if case .testing = operation.kind { return true }
        return false
    }

    private func openEditor(_ value: IndexerDraft) {
        guard !operation.isBusy, !appState.isResettingAllData else { return }
        surfaceError = nil
        notice = nil
        draft = value
        isShowingEditor = true
    }

    private func loadConfigs(using manager: IndexerManager, savedMessage: String? = nil) async {
        do {
            if requiresRuntimeReload {
                try await manager.initialize()
                try Task.checkCancellation()
                requiresRuntimeReload = false
                NotificationCenter.default.post(name: .indexersDidChange, object: appState)
            } else {
                try await manager.ensureInitialized()
            }
            try Task.checkCancellation()
            let fetched = try await appState.database.fetchAllIndexerConfigs()
            let hydrated = try await hydrateConfigsForDisplay(fetched, using: manager)
            try Task.checkCancellation()
            let sorted = hydrated.sorted { $0.priority < $1.priority }
            connectionResults.retain(sorted)
            configs = sorted
            hasLoadedConfigs = true
            surfaceError = nil
            notice = savedMessage.map { .success($0) }
        } catch {
            guard !Task.isCancelled else { return }
            hasLoadedConfigs = false
            surfaceError = AppError(error)
            if savedMessage != nil {
                notice = .warning("Your change was saved. Retry to reload search sources.")
            }
        }
    }

    private func saveDraft(using manager: IndexerManager) async {
        guard draft.validationError == nil else {
            notice = .warning(draft.validationError ?? "Indexer validation failed.")
            surfaceError = nil
            return
        }

        let config: IndexerConfig
        if let editID = draft.editingID {
            guard let existing = configs.first(where: { $0.id == editID }), Self.isEditable(existing) else {
                surfaceError = .unknown("This source can no longer be edited. Close the editor and reload Indexers.")
                return
            }
            config = draft.configuration(id: editID, priority: existing.priority,
                hiddenStremioKey: existing.indexerType == .stremio ? existing.apiKey : nil)
        } else {
            config = draft.configuration(id: UUID().uuidString, priority: nextPriority)
        }

        do {
            try await manager.persistConfigurations([config])
            guard !Task.isCancelled else { return }
            isShowingEditor = false
            await finishMutation(using: manager, message: "Indexer settings saved.")
        } catch {
            guard !Task.isCancelled else { return }
            surfaceError = AppError(error)
            notice = nil
        }
    }

    private func setActive(_ active: Bool, for id: String, using manager: IndexerManager) async {
        guard var updated = configs.first(where: { $0.id == id }), updated.isActive != active else { return }
        updated.isActive = active
        do {
            try await manager.persistConfigurations([updated])
            await finishMutation(using: manager, message: active ? "Indexer enabled." : "Indexer disabled.")
        } catch {
            guard !Task.isCancelled else { return }
            surfaceError = AppError(error)
            notice = nil
        }
    }

    private func delete(configID: String, using manager: IndexerManager) async {
        do {
            try await manager.deleteConfiguration(id: configID)
            await finishMutation(using: manager, message: "Indexer removed.")
        } catch {
            guard !Task.isCancelled else { return }
            surfaceError = AppError(error)
            notice = nil
        }
    }

    private enum MoveDirection {
        case up
        case down
    }

    private func move(configID: String, direction: MoveDirection, using manager: IndexerManager) async {
        guard let sourceIndex = configs.firstIndex(where: { $0.id == configID }) else { return }
        let targetIndex: Int
        switch direction {
        case .up:
            targetIndex = sourceIndex - 1
        case .down:
            targetIndex = sourceIndex + 1
        }
        guard configs.indices.contains(targetIndex) else { return }

        var reordered = configs
        let moving = reordered.remove(at: sourceIndex)
        reordered.insert(moving, at: targetIndex)
        do {
            try await saveConfigs(reordered, using: manager)
            await finishMutation(using: manager, message: "Indexer order updated.")
        } catch {
            guard !Task.isCancelled else { return }
            surfaceError = AppError(error)
            notice = nil
        }
    }

    private func testConnection(for config: IndexerConfig) async {
        connectionResults.begin(config)
        let notice = await Self.connectionCheck(for: config)
        guard !Task.isCancelled else { return }
        connectionResults.record(notice, for: config)
        reveal = VPPageReveal(id: Self.feedbackID(config.id))
    }

    static func feedbackID(_ configID: String) -> String { "indexer.feedback.\(configID)" }

    /// What Test Connection shows: the pass, or why it failed and what to change.
    /// Never throws, so a failure can't fall back to a generic "Try again" line.
    static func connectionCheck(for config: IndexerConfig, session: URLSession = IndexerHTTPSession.hardened) async -> SettingsInlineNotice {
        do {
            return try await connectionStatus(for: config, session: session)
        } catch {
            return connectionFailureNotice(for: error, config: config)
        }
    }

    static func connectionStatus(for config: IndexerConfig, session: URLSession = IndexerHTTPSession.hardened) async throws -> SettingsInlineNotice {
        let result = try await IndexerConnectivityTester.testConnection(for: config, session: session)
        if config.indexerType == .stremio, let discoveredName = result.discoveredName,
           let name = StremioRemoteContentPolicy.normalizedManifestName(discoveredName), name != config.name {
            return .success("Connection succeeded. Addon reports the name “\(name)”.")
        }
        return .success("Connection succeeded.")
    }

    nonisolated static func connectionFailureNotice(for error: Error, config: IndexerConfig) -> SettingsInlineNotice {
        let name = config.name
        let kind = config.indexerType.displayName
        let components = config.baseURL.flatMap { URLComponents(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let host = components?.host ?? name
        let address = components?.port.map { "\(host):\($0)" } ?? host

        if let error = error as? IndexerConnectivityError {
            switch error {
            case .missingAPIKey:
                return .warning("Nothing was sent: \(name) has no API key saved. Choose Edit and paste the API key from your \(kind) server.")
            case .invalidBaseURL:
                let key = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let baseURL = config.baseURL,
                   IndexerURLSecurityPolicy.permitsBaseURL(baseURL),
                   !IndexerURLSecurityPolicy.permitsAPIKeyTransport(baseURL: baseURL, apiKey: key) {
                    return .warning("Nothing was sent: \(name) would send its API key without encryption. \(IndexerURLSecurityPolicy.apiKeyTransportValidationMessage)")
                }
                if config.indexerType == .stremio, let baseURL = config.baseURL,
                   IndexerURLSecurityPolicy.permitsBaseURL(baseURL),
                   !IndexerURLSecurityPolicy.permitsStremioEndpointTransport(baseURL: baseURL, endpointPath: config.endpointPath) {
                    return .warning("Nothing was sent. \(IndexerURLSecurityPolicy.protectedStremioTransportValidationMessage)")
                }
                return .warning("Nothing was sent: \(name)'s address can't be used. \(IndexerURLSecurityPolicy.validationMessage)")
            case .badStatusCode(let code) where code == 401 || code == 403:
                return .warning("\(name) refused the API key (HTTP \(code)). Copy the key again from your \(kind) server and save it with Edit.")
            case .badStatusCode(404):
                return .warning("\(address) answered, but has no \(kind) endpoint at this path (HTTP 404). Check the address and endpoint path with Edit.")
            case .badStatusCode(let code):
                return .warning("\(name) answered with HTTP \(code). Check that your \(kind) server is working, then test again.")
            case .invalidResponse:
                return .warning("\(address) answered, but not as a \(kind) server. Check the address and endpoint path with Edit.")
            case .incompatibleManifest:
                return .warning(error.errorDescription ?? "This addon can't be used for search.")
            }
        }

        if let reply = error as? TorznabErrorReply {
            if reply.refusesKey {
                return .warning("\(name) refused the API key: \(reply.reason ?? "no reason given"). Copy the key again from your \(kind) server and save it with Edit.")
            }
            return .warning("\(name) answered with an error: \(reply.detail). Check your \(kind) server, then test again.")
        }

        if let error = error as? IndexerRequestError {
            switch error {
            case .blockedRedirect:
                return .warning("\(name) sent VPStudio to a different address, which is blocked to keep your API key safe. Enter the server's final address with Edit.")
            case .rateLimited:
                return .warning("\(name) is limiting requests. Wait a minute, then test again.")
            }
        }

        if let error = error as? URLError {
            switch error.code {
            case .cannotConnectToHost:
                return .warning("Nothing answered at \(address). Check that \(kind) is running and that the address and port are right.")
            case .timedOut:
                return .warning("\(address) didn't answer in time. Check that \(kind) is running and reachable from this device.")
            case .cannotFindHost, .dnsLookupFailed:
                return .warning("\(host) couldn't be found. Check the address with Edit.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return .warning("\(host) didn't present a certificate this device trusts. Use an HTTPS address with a valid certificate.")
            case .notConnectedToInternet:
                // Offline mode and the QA loopback-only launch explain themselves here.
                return .warning(IndexerLogSanitizer.displayText(error.localizedDescription))
            default:
                return .warning("Couldn't reach \(address): \(IndexerLogSanitizer.displayText(error.localizedDescription))")
            }
        }

        let fallback = AppError(error)
        return .warning(fallback.errorDescription ?? "The connection test failed.")
    }

    private func finishMutation(using manager: IndexerManager, message: String) async {
        guard !Task.isCancelled else { return }
        requiresRuntimeReload = true
        await loadConfigs(using: manager, savedMessage: message)
    }

    private func saveConfigs(_ input: [IndexerConfig], using manager: IndexerManager) async throws {
        let normalized = reindexed(input)
        _ = try await manager.persistConfigurations(normalized)
    }

    nonisolated static func normalizePrioritiesPreservingOrder(_ input: [IndexerConfig]) -> [IndexerConfig] {
        IndexerDefaultRanking.normalizePriorities(input)
    }

    nonisolated static func isEditable(_ config: IndexerConfig) -> Bool {
        !config.indexerType.isBuiltIn && !IndexerDefaultRanking.rankedDefinitions.contains { $0.id == config.id }
    }

    nonisolated static func sourceDescription(_ config: IndexerConfig) -> String {
        isEditable(config) ? config.indexerType.displayName : "Built-in · \(config.indexerType.displayName)"
    }

    nonisolated static func enabledSourceSummary(_ configs: [IndexerConfig]) -> String {
        "\(configs.count(where: \.isActive)) of \(configs.count) enabled"
    }

    struct DisplayEndpoint: Equatable, Sendable {
        var baseURL: String?
        var endpointPath: String?
    }

    nonisolated static func displayEndpoint(for config: IndexerConfig) -> DisplayEndpoint {
        guard config.indexerType == .stremio,
              StremioEndpointSecretPolicy.requiresProtection(
                baseURL: config.baseURL,
                endpointPath: config.endpointPath
              ) else {
            return DisplayEndpoint(
                baseURL: config.baseURL,
                endpointPath: config.endpointPath.isEmpty ? nil : config.endpointPath
            )
        }

        return DisplayEndpoint(
            baseURL: config.baseURL.flatMap { StremioEndpointSecretPolicy.publicOrigin(from: $0) },
            endpointPath: "Protected addon configuration"
        )
    }

    private func addBuiltIn(
        _ definition: IndexerDefaultRanking.Definition,
        using manager: IndexerManager
    ) async {
        let config = definition.makeConfig(priority: nextPriority, isActive: false)
        do {
            try await manager.persistConfigurations([config])
            await finishMutation(using: manager, message: "Built-in indexer added. Turn it on to use it in searches.")
        } catch {
            guard !Task.isCancelled else { return }
            surfaceError = AppError(error)
            notice = nil
        }
    }

    private var nextPriority: Int {
        let highest = configs.last?.priority ?? -1
        return highest == Int.max ? highest : highest + 1
    }

    private func reindexed(_ input: [IndexerConfig]) -> [IndexerConfig] {
        Self.normalizePrioritiesPreservingOrder(input)
    }

    private func hydrateConfigsForDisplay(
        _ fetched: [IndexerConfig],
        using manager: IndexerManager
    ) async throws -> [IndexerConfig] {
        try await manager.resolvedConfigurationsForDisplay(
            Self.sanitizedStremioNamesForPersistence(fetched)
        )
    }

    nonisolated static func sanitizedStremioNamesForPersistence(
        _ input: [IndexerConfig]
    ) -> [IndexerConfig] {
        input.map { config in
            guard config.indexerType == .stremio else { return config }
            var sanitized = config
            sanitized.name = StremioRemoteContentPolicy.normalizedManifestName(config.name)
                ?? StremioRemoteContentPolicy.recoveredManifestName
            return sanitized
        }
    }

    @discardableResult
    private func scheduleOperation(
        _ kind: IndexerSettingsOperation.Kind = .updating,
        _ operation: @escaping @MainActor (IndexerManager) async -> Void
    ) -> Task<Void, Never>? {
        guard !appState.isResettingAllData, let ticket = self.operation.begin(kind) else { return nil }
        let manager = appState.indexerManager
        let task = Task { @MainActor in
            defer {
                if self.operation.finish(ticket) { operationTask = nil }
            }
            guard !Task.isCancelled else { return }
            await operation(manager)
        }
        operationTask = task
        return task
    }

    struct IndexerDraft {
        var editingID: String?
        var name: String
        var indexerType: IndexerConfig.IndexerType
        var baseURL: String
        var apiKey: String
        var isActive: Bool
        var endpointPath: String
        var categoryFilter: String
        var apiKeyTransport: IndexerConfig.APIKeyTransport

        func configuration(id: String, priority: Int, hiddenStremioKey: String? = nil) -> IndexerConfig {
            IndexerConfig(id: id, name: normalizedName, indexerType: indexerType, baseURL: normalizedURL,
                apiKey: showsAPIKeyField ? normalizedAPIKey : (indexerType == .stremio ? hiddenStremioKey : nil),
                isActive: isActive, priority: priority,
                providerSubtype: providerSubtype, endpointPath: normalizedEndpointPath,
                categoryFilter: showsCategoryField ? normalizedCategoryFilter : nil, apiKeyTransport: apiKeyTransport)
        }

        static func new() -> Self {
            Self(
                editingID: nil,
                name: "",
                indexerType: .jackett,
                baseURL: "",
                apiKey: "",
                isActive: true,
                endpointPath: "/api/v2.0/indexers/all/results/torznab/api",
                categoryFilter: "",
                apiKeyTransport: .header
            )
        }

        static func from(_ config: IndexerConfig) -> Self {
            Self(
                editingID: config.id,
                name: config.name,
                indexerType: config.indexerType,
                baseURL: config.baseURL ?? "",
                apiKey: config.apiKey ?? "",
                isActive: config.isActive,
                endpointPath: config.endpointPath,
                categoryFilter: config.categoryFilter ?? "",
                apiKeyTransport: config.apiKeyTransport
            )
        }

        mutating func applyDefaults(for type: IndexerConfig.IndexerType) {
            endpointPath = defaultEndpointPath(for: type)
            apiKeyTransport = defaultTransport(for: type)
            if !showsCategoryField {
                categoryFilter = ""
            }
        }

        var showsAPIKeyField: Bool {
            switch indexerType {
            case .jackett, .prowlarr, .torznab:
                return true
            default:
                return false
            }
        }

        var showsAPIKeyTransportField: Bool {
            switch indexerType {
            case .jackett, .prowlarr, .torznab:
                return true
            default:
                return false
            }
        }

        var showsEndpointPathField: Bool {
            !indexerType.isBuiltIn
        }

        var showsCategoryField: Bool {
            switch indexerType {
            case .jackett, .torznab:
                return true
            default:
                return false
            }
        }

        var providerSubtype: IndexerConfig.ProviderSubtype {
            switch indexerType {
            case .jackett:
                return .jackett
            case .prowlarr:
                return .prowlarr
            case .stremio:
                return .stremioAddon
            case .apiBay, .yts, .eztv:
                return .builtIn
            case .torznab, .zilean:
                return .customTorznab
            }
        }

        var normalizedName: String {
            name.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var normalizedURL: String? {
            let value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                return nil
            }
            if indexerType == .stremio {
                return StremioAddonURLBuilder.normalizedAddonURLString(value)
            }
            return value
        }

        var normalizedAPIKey: String? {
            let value = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }

        var normalizedEndpointPath: String {
            let value = endpointPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                return defaultEndpointPath(for: indexerType)
            }
            return value.hasPrefix("/") ? value : "/\(value)"
        }

        var normalizedCategoryFilter: String? {
            let value = categoryFilter.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }

        var validationError: String? {
            if normalizedName.isEmpty {
                return "Indexer name is required."
            }
            if indexerType == .stremio,
               !StremioRemoteContentPolicy.permitsManifestName(normalizedName) {
                return "Stremio addon names must be 120 characters or fewer."
            }

            guard let urlString = normalizedURL else {
                return "Base URL is required."
            }
            guard IndexerURLSecurityPolicy.permitsBaseURL(urlString) else {
                return IndexerURLSecurityPolicy.validationMessage
            }

            if showsAPIKeyField {
                guard let normalizedAPIKey, !normalizedAPIKey.isEmpty else {
                    return "API key is required for \(indexerType.displayName)."
                }
                guard IndexerURLSecurityPolicy.permitsAPIKeyTransport(
                    baseURL: urlString,
                    apiKey: normalizedAPIKey
                ) else {
                    return IndexerURLSecurityPolicy.apiKeyTransportValidationMessage
                }
            }

            if indexerType == .stremio {
                guard IndexerURLSecurityPolicy.permitsStremioEndpointTransport(
                    baseURL: urlString,
                    endpointPath: normalizedEndpointPath
                ) else {
                    return IndexerURLSecurityPolicy.protectedStremioTransportValidationMessage
                }
                if normalizedEndpointPath.lowercased().contains("manifest") == false {
                    return "Stremio endpoint should usually point to /manifest.json."
                }
            }

            return nil
        }

        private func defaultEndpointPath(for type: IndexerConfig.IndexerType) -> String {
            switch type {
            case .jackett:
                return "/api/v2.0/indexers/all/results/torznab/api"
            case .prowlarr:
                return "/api/v1/search"
            case .torznab, .zilean:
                return "/api"
            case .stremio:
                return "/manifest.json"
            case .apiBay, .yts, .eztv:
                return ""
            }
        }

        private func defaultTransport(for type: IndexerConfig.IndexerType) -> IndexerConfig.APIKeyTransport {
            switch type {
            case .jackett, .prowlarr, .torznab:
                return .header
            default:
                return .query
            }
        }
    }
}

/// A page's one-line description at the top of its content, for pages whose title sits on the
/// navigation bar (batch 5 item 4). Same type as VPPageHeading's subtitle.
struct VPPageSubtitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(VPFont.caption)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
