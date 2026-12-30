import SwiftUI
import UniformTypeIdentifiers

// MARK: - Environment Settings

enum EnvironmentSettingsLayoutPolicy {
    static let contentMaxWidth: CGFloat = 1120
    static let bottomContentPadding: CGFloat = 96
    static let bottomViewportInset: CGFloat = 72
    static let minimumRowHeight: CGFloat = 54
    static let sectionSpacing: CGFloat = 8
    static let rowInsets = EdgeInsets(top: 4, leading: 22, bottom: 4, trailing: 22)
    static let importedActionSpacing: CGFloat = 16
    static let rowIconWidth: CGFloat = 32
    static let standardActionColumnMinWidth: CGFloat = 148
    static let importedActionColumnMinWidth: CGFloat = 184
    static let primaryActionMinWidth: CGFloat = 108
    static let deleteActionButtonSize: CGFloat = VPSpace.minTapTarget
    static let deleteActionVisualSize: CGFloat = 42
    static let roomLegibilityBackdropOpacity: Double = 0.18
}

enum EnvironmentSettingsCopyPolicy {
    static let movieWindowHelp = "Watch without a VPStudio environment. This doesn’t change the surroundings you choose on Vision Pro."
    static let movieWindowSaveFailure = "Couldn’t save Movie Window. Your environment preference hasn’t changed. Try again."
}

enum EnvironmentErrorPresentationPolicy {
    static func displayMessage(for error: Error) -> String {
        IndexerLogSanitizer.displayMessage(for: error)
    }

    static func deleteFailureMessage(for error: Error) -> String {
        "Failed to delete: \(displayMessage(for: error))"
    }
}

enum EnvironmentSettingsErrorPresentationPolicy {
    static func displayMessage(for error: Error) -> String {
        EnvironmentErrorPresentationPolicy.displayMessage(for: error)
    }
}

struct EnvironmentSettingsView: View {
    @Environment(AppState.self) private var appState
    #if os(visionOS)
    @Environment(CinemaSettings.self) private var cinemaSettings: CinemaSettings?
    @ImmersiveSpaceDismisser private var dismissImmersiveSpace
    #endif
    @State private var catalog: EnvironmentSettingsCatalog
    @State private var isImporting = false
    @State private var isImportingEnvironment = false
    @State private var environmentError: String?
    @State private var deletingAssetIDs: Set<String> = []
    @State private var playbackDefaultsReloadID = 0
    @State private var assetLoadTask: Task<Void, Never>?
    @State private var environmentActionTask: Task<Void, Never>?
    @State private var environmentImportTask: Task<Void, Never>?
    @VPConfirmation private var pendingDeletion: PendingDeletion?
    @State private var roomToRename: EnvironmentAsset?
    private let disablesAutomaticTasks: Bool
    private var assets: [EnvironmentAsset] { catalog.assets }
    private var acceptsCatalogActions: Bool { catalog.acceptsSelectionAndDeletion && !appState.isResettingAllData }

    private struct PendingDeletion: Identifiable {
        let id: String
        let name: String
    }

    init(
        initialAssets: [EnvironmentAsset] = [],
        disablesAutomaticTasks: Bool = false
    ) {
        let seededAssets = disablesAutomaticTasks || !initialAssets.isEmpty ? initialAssets : nil
        _catalog = State(initialValue: EnvironmentSettingsCatalog(confirmedAssets: seededAssets))
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    var body: some View {
        VPPageShell(
            title: "",
            bottomContentPadding: EnvironmentSettingsLayoutPolicy.bottomContentPadding,
            bottomViewportInset: EnvironmentSettingsLayoutPolicy.bottomViewportInset,
            suppressesBackgroundMaterial: true
        ) {
            VPPageSubtitle(text: "Choose an immersive environment for playback and manage imports.")

            VPSettingsSection(title: "Apple Environments", systemImage: "mountain.2") {
                EnvironmentSettingsAppleTheaterGuide()
            }

            VPSettingsSection(title: "Start Playback In", systemImage: "play.rectangle") {
                EnvironmentPlaybackStartPanel(
                    confirmed: disablesAutomaticTasks
                        ? EnvironmentPlaybackDefaults(autoOpen: nil, suggestByGenre: nil, cleared: nil)
                        : appState.environmentPlaybackPreference.confirmed,
                    pending: appState.environmentPlaybackPreference.pending,
                    failure: appState.environmentPlaybackPreference.failure,
                    isLoading: appState.environmentPlaybackPreference.isLoading || appState.isResettingAllData,
                    onSelect: savePlaybackStart,
                    onReload: { playbackDefaultsReloadID &+= 1 }
                )
            }

            VPSettingsSection(title: "VPStudio Environments", systemImage: "sparkles") {
                EnvironmentSettingsCatalogStatus(status: catalog.status, hasRetainedAssets: !assets.isEmpty,
                    isRefreshing: catalog.isRefreshing, onRetry: scheduleAssetLoad)
                EnvironmentSettingsMovieWindowRow(status: standardRoomStatus) {
                    environmentActionTask?.cancel()
                    environmentActionTask = Task { await clearActiveEnvironment() }
                }
                Divider().overlay(VPColor.specularDim)
                builtInCinemaRow

                let bundled = assets.filter { $0.sourceType == .bundled }
                if bundled.isEmpty {
                    if catalog.status == .confirmed {
                        Divider().overlay(VPColor.specularDim)
                        Text("Import \(EnvironmentImportValidationPolicy.supportedExtensionDisplayList) files to add custom environments.")
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    ForEach(bundled) { asset in
                        Divider().overlay(VPColor.specularDim)
                        environmentRow(asset)
                    }
                }
            }

            VPSettingsSection(title: "Imported Environments", systemImage: "square.and.arrow.down") {
                importEnvironmentRow
                if assets.contains(where: { $0.sourceType == .imported }) {
                    Text("Select saves a room for playback. To preview it now, use the Environments tab.")
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ForEach(assets.filter { $0.sourceType == .imported }) { asset in
                    Divider().overlay(VPColor.specularDim)
                    environmentRow(asset)
                }
            }
        }
        // The page shell paints its own background. Constraining it left bare
        // strips of window glass down both sides.
        // The page's title sits on the bar beside Back, as on Trending Now (batch 5 item 4):
        // no empty band between the back button and an in-page heading.
        .modifier(VPNavigationTitleModifier(title: "Environments"))
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            guard !disablesAutomaticTasks else { return }
            await coalescedLoadAssets()
        }
        .task(id: playbackDefaultsReloadID) {
            guard !disablesAutomaticTasks, !appState.isResettingAllData else { return }
            let settings = appState.settingsManager
            await appState.environmentPlaybackPreference.refresh {
                try await settings.environmentPlaybackDefaults()
            }
        }
        .refreshable {
            guard !disablesAutomaticTasks else { return }
            await coalescedLoadAssets()
        }
        .onChange(of: appState.isResettingAllData) { _, isResetting in
            if !isResetting && !disablesAutomaticTasks {
                playbackDefaultsReloadID &+= 1
                scheduleAssetLoad()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange)) { _ in
            guard !disablesAutomaticTasks else { return }
            scheduleAssetLoad()
            playbackDefaultsReloadID &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            cancelPendingEnvironmentTasks()
            isImporting = false
            isImportingEnvironment = false
            pendingDeletion = nil
            roomToRename = nil
            deletingAssetIDs.removeAll()
            environmentError = nil
            catalog.reset()
        }
        .onDisappear {
            cancelPendingEnvironmentTasks()
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: supportedEnvironmentTypes,
            allowsMultipleSelection: false
        ) { result in
            environmentImportTask?.cancel()
            environmentImportTask = Task { await handleFileImport(result) }
        }
        .sheet(item: $roomToRename) { room in
            EnvironmentRenameSheet(room: room) { name in
                try await appState.renameImportedEnvironment(id: room.id, expectedName: room.name, name: name)
            }
        }
        .alert(
            "Environment Error",
            isPresented: Binding(
                get: { environmentError != nil },
                set: { isPresented in
                    if !isPresented {
                        environmentError = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(environmentError ?? "Unknown error")
        }
        .vpConfirmationReplay($pendingDeletion, dialog: true)
        .confirmationDialog(
            "Delete Imported Environment?",
            isPresented: $pendingDeletion.presentation,
            titleVisibility: .visible,
            presenting: pendingDeletion
        ) { deletion in
            Button("Delete", role: .destructive) {
                pendingDeletion = nil
                environmentActionTask?.cancel()
                environmentActionTask = Task { await deleteImportedEnvironment(id: deletion.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { deletion in
            Text("Delete \(deletion.name)? This removes the imported environment from disk.")
        }
    }

    @ViewBuilder
    private var builtInCinemaRow: some View {
        #if os(visionOS)
        if let cinemaSettings {
            CinemaSetupRow(settings: cinemaSettings, status: cinemaEnvironmentStatus)
                .disabled(appState.isResettingAllData)
        }
        #else
        Label("VPStudio Cinema", systemImage: "chair.lounge")
            .font(.title3.weight(.semibold))
        environmentMetadataText("Choose a seat and preview the theater in Environments on Vision Pro.")
        #endif
    }

    private func environmentRow(_ asset: EnvironmentAsset) -> some View {
        EnvironmentSettingsAssetRow(asset: asset, status: environmentStatus(for: asset),
            isDeleting: isDeletingAsset(asset), acceptsCatalogActions: acceptsCatalogActions,
            onSelect: {
                environmentActionTask?.cancel()
                environmentActionTask = Task { await activateEnvironmentAsset(asset) }
            },
            onExit: {
                environmentActionTask?.cancel()
                environmentActionTask = Task { await clearActiveEnvironment() }
            },
            onDelete: { pendingDeletion = PendingDeletion(id: asset.id, name: asset.name) },
            onRename: {
                guard acceptsCatalogActions, asset.sourceType == .imported, !isDeletingAsset(asset) else { return }
                roomToRename = asset
            })
    }

    @ViewBuilder
    private var importEnvironmentRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                importEnvironmentButton

                if catalog.hasConfirmedNoImports {
                    Text("No imported environments yet.")
                        .font(.callout)
                        .foregroundStyle(VPColor.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                importEnvironmentButton

                if catalog.hasConfirmedNoImports {
                    Text("No imported environments yet.")
                        .font(.callout)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var importEnvironmentButton: some View {
        Button {
            isImporting = true
        } label: {
            if isImportingEnvironment {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Importing")
                }
            } else {
                Label("Import Environment", systemImage: "square.and.arrow.down")
            }
        }
        .disabled(isImportingEnvironment)
        .help("Supports \(EnvironmentImportValidationPolicy.supportedExtensionDisplayList). HDR/EXR load as skyboxes; USDZ/Reality load as scenes.")
    }

    private var standardRoomStatus: EnvironmentPreviewCardStatus {
        EnvironmentPreviewRowPolicy.standardRoomStatus(
            selectedAssetID: effectiveSelectedAssetID,
            activeEnvironment: appState.activeEnvironment,
            isImmersiveSpaceOpen: appState.isImmersiveSpaceOpen
        )
    }

    private var cinemaEnvironmentStatus: EnvironmentPreviewCardStatus {
        EnvironmentPreviewRowPolicy.cinemaStatus(
            activeEnvironment: appState.activeEnvironment,
            isImmersiveSpaceOpen: appState.isImmersiveSpaceOpen
        )
    }

    private func environmentStatus(for asset: EnvironmentAsset) -> EnvironmentPreviewCardStatus {
        EnvironmentPreviewRowPolicy.assetStatus(
            assetID: asset.id,
            selectedAssetID: effectiveSelectedAssetID,
            activeEnvironment: appState.activeEnvironment,
            isImmersiveSpaceOpen: appState.isImmersiveSpaceOpen
        )
    }

    private var effectiveSelectedAssetID: String? {
        EnvironmentPreviewRowPolicy.effectiveSelectedAssetID(
            appStateSelectedID: appState.selectedEnvironmentAsset?.id,
            assets: assets
        )
    }

    private func ensureEnvironmentAssetExists(_ asset: EnvironmentAsset) async -> Bool {
        let access = await appState.environmentCatalogManager.assetAccess(for: asset)
        guard !Task.isCancelled else { return false }
        guard let message = PlayerImmersiveTransitionPolicy.assetAccessMessage(access, assetName: asset.name) else {
            return true
        }
        if access == .missing { await coalescedLoadAssets() }
        guard !Task.isCancelled else { return false }
        environmentError = message
        return false
    }

    private func environmentMetadataText(_ value: String) -> some View {
        Text(value)
            .font(.subheadline)
            .foregroundStyle(VPColor.textSecondary)
            .lineSpacing(1)
    }

    private func isDeletingAsset(_ asset: EnvironmentAsset) -> Bool {
        deletingAssetIDs.contains(normalizedAssetID(asset.id))
    }

    private func normalizedAssetID(_ id: String) -> String {
        id.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var supportedEnvironmentTypes: [UTType] {
        let types = EnvironmentImportValidationPolicy.supportedExtensionOrder
            .compactMap { UTType(filenameExtension: $0) }
        return types.isEmpty ? [.data] : types
    }

    @MainActor
    private func handleFileImport(_ result: Result<[URL], Error>) async {
        guard !Task.isCancelled, !isImportingEnvironment else { return }
        let catalogManager = appState.environmentCatalogManager
        environmentError = nil

        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            isImportingEnvironment = true
            defer { isImportingEnvironment = false }

            let hasSecurityScope = url.startAccessingSecurityScopedResource()
            defer {
                if hasSecurityScope {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                _ = try await catalogManager.importEnvironment(from: url)
                guard !Task.isCancelled else { return }
                await coalescedLoadAssets()
            } catch {
                guard !Task.isCancelled else { return }
                environmentError = EnvironmentSettingsErrorPresentationPolicy.displayMessage(for: error)
            }

        case .failure(let error):
            environmentError = EnvironmentSettingsErrorPresentationPolicy.displayMessage(for: error)
        }
    }

    @MainActor
    private func activateEnvironmentAsset(_ asset: EnvironmentAsset) async {
        guard !Task.isCancelled, acceptsCatalogActions else { return }
        environmentError = nil
        guard await ensureEnvironmentAssetExists(asset), !Task.isCancelled else { return }
        guard acceptsCatalogActions else { return }
        guard await appState.activateEnvironmentAsset(asset) else {
            let access = await appState.environmentCatalogManager.assetAccess(for: asset)
            if access == .missing { await coalescedLoadAssets() }
            guard !Task.isCancelled else { return }
            environmentError = PlayerImmersiveTransitionPolicy.activationFailureMessage(access, assetName: asset.name)
            return
        }
        guard !Task.isCancelled else { return }
        await coalescedLoadAssets()
    }

    @MainActor
    private func dismissActiveEnvironment() async -> Bool {
        #if os(visionOS)
        if appState.isImmersiveSpaceOpen {
            guard appState.beginImmersiveTransition() else {
                environmentError = PlayerImmersiveTransitionPolicy.transitionBusyMessage
                return false
            }
            appState.stageImmersiveDismiss(reason: .userInitiated)
            await dismissImmersiveSpace()
            appState.completeImmersiveDismissIfStillPending()
        }
        #endif
        return !Task.isCancelled
    }

    @MainActor
    private func clearActiveEnvironment() async {
        guard !Task.isCancelled else { return }
        environmentError = nil
        guard await dismissActiveEnvironment() else { return }

        guard await appState.clearEnvironmentSelection() else {
            if !Task.isCancelled, !appState.isResettingAllData {
                environmentError = EnvironmentSettingsCopyPolicy.movieWindowSaveFailure
            }
            return
        }
        await coalescedLoadAssets()
    }

    @MainActor
    private func deleteImportedEnvironment(id: String) async {
        guard !Task.isCancelled, acceptsCatalogActions else { return }
        let normalizedID = normalizedAssetID(id)
        guard !normalizedID.isEmpty,
              let asset = assets.first(where: { $0.id == normalizedID && $0.sourceType == .imported }),
              !deletingAssetIDs.contains(normalizedID) else {
            return
        }

        environmentError = nil
        deletingAssetIDs.insert(normalizedID)
        defer { deletingAssetIDs.remove(normalizedID) }

        do {
            if environmentStatus(for: asset) == .active, !(await dismissActiveEnvironment()) {
                return
            }
            guard !Task.isCancelled, acceptsCatalogActions else { return }
            try await appState.removeImportedEnvironment(id: normalizedID)
            guard !Task.isCancelled else { return }
            await coalescedLoadAssets()
        } catch {
            guard !Task.isCancelled else { return }
            environmentError = EnvironmentErrorPresentationPolicy.deleteFailureMessage(for: error)
        }
    }

    @MainActor
    private func scheduleAssetLoad() {
        guard !disablesAutomaticTasks, !appState.isResettingAllData else { return }
        assetLoadTask?.cancel()
        assetLoadTask = Task { await loadAssets() }
    }

    @MainActor
    private func coalescedLoadAssets() async {
        scheduleAssetLoad()
        await assetLoadTask?.value
    }

    @MainActor
    private func loadAssets() async {
        let generation = appState.dataMutationGeneration
        let catalogManager = appState.environmentCatalogManager
        await catalog.refresh(read: {
            try await catalogManager.fetchAssets()
        }, ownsLoad: {
            generation == appState.dataMutationGeneration && !appState.isResettingAllData
        }, reconcile: { latestAssets in
            appState.reconcileEnvironmentSelection(withLoadedAssets: latestAssets)
        })
    }

    private func savePlaybackStart(_ start: EnvironmentPlaybackStart) {
        guard !disablesAutomaticTasks, !appState.isResettingAllData else { return }
        let settings = appState.settingsManager
        appState.environmentPlaybackPreference.choose(start) {
            try await settings.saveEnvironmentPlaybackStart($0)
        }
    }

    @MainActor
    private func cancelPendingEnvironmentTasks() {
        assetLoadTask?.cancel()
        assetLoadTask = nil
        catalog.cancelRefresh()
        environmentActionTask?.cancel()
        environmentActionTask = nil
        environmentImportTask?.cancel()
        environmentImportTask = nil
    }
}

struct EnvironmentRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var pendingName: String?
    @State private var failure: String?
    @State private var roomChanged = false
    let room: EnvironmentAsset
    let save: @MainActor (String) async throws -> Void

    init(room: EnvironmentAsset, save: @escaping @MainActor (String) async throws -> Void) {
        self.room = room
        self.save = save
        _name = State(initialValue: room.name)
    }

    private var submittedName: String? {
        guard pendingName == nil, !roomChanged, let cleaned = EnvironmentRenamePolicy.normalizedName(name),
              cleaned != room.name else { return nil }
        return cleaned
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                EnvironmentRenameForm(originalName: room.name, name: $name, isSaving: pendingName != nil, failure: failure)
                    .padding(VPSpace.roomy)
                    .onSubmit(submit)
            }
            .navigationTitle("Rename Imported Room")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton(pendingName == nil ? "Cancel" : "Close").buttonStyle(VPBarButtonStyle(isText: true))
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Name", action: submit).buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(submittedName == nil)
                    .accessibilityIdentifier("settings.environments.saveRoomName")
                }
            }
        }
        .frame(idealWidth: 540, idealHeight: 380)
        .presentationSizing(.fitted)
        .onChange(of: name) { _, _ in
            if !roomChanged { failure = nil }
        }
        .task(id: pendingName) {
            guard let pendingName else { return }
            do {
                try await save(pendingName)
                guard !Task.isCancelled else { return }
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                if let issue = error as? EnvironmentRenamePolicy.Failure {
                    roomChanged = issue == .changedRoom
                    failure = issue.localizedDescription
                } else {
                    failure = "Couldn’t save this room name. Try again."
                }
                self.pendingName = nil
            }
        }
    }

    private func submit() {
        guard let submittedName else { return }
        failure = nil
        pendingName = submittedName
    }
}

struct EnvironmentRenameForm: View {
    let originalName: String
    @Binding var name: String
    let isSaving: Bool
    let failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Text(originalName)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Only the display name changes. Your room files and playback default stay the same.")
                .foregroundStyle(VPColor.textSecondary)
            VPSettingsField("Room name") {
                TextField("", text: $name)
                    .vpSettingsFieldSurface(minHeight: VPSpace.minTapTarget)
                    .disabled(isSaving)
                    .accessibilityIdentifier("settings.environments.roomName")
            }
            if isSaving {
                InlineLoadingStatusView(title: "Saving name…")
            } else if let message = failure ?? (EnvironmentRenamePolicy.normalizedName(name) == nil
                ? EnvironmentRenamePolicy.Failure.invalidName.errorDescription : nil) {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EnvironmentSettingsAssetRow: View {
    let asset: EnvironmentAsset
    let status: EnvironmentPreviewCardStatus
    let isDeleting: Bool
    let acceptsCatalogActions: Bool
    let onSelect: () -> Void
    let onExit: () -> Void
    let onDelete: () -> Void
    let onRename: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacksActions = dynamicTypeSize.isAccessibilitySize
        let rowLayout = stacksActions
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        let actionColumnWidth = asset.sourceType == .imported
            ? EnvironmentSettingsLayoutPolicy.importedActionColumnMinWidth
            : EnvironmentSettingsLayoutPolicy.standardActionColumnMinWidth

        rowLayout {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: asset.sourceType == .bundled ? "sparkles" : "square.and.arrow.down")
                    .font(.title2)
                    .foregroundStyle(VPColor.textSecondary)
                    .frame(width: EnvironmentSettingsLayoutPolicy.rowIconWidth)

                VStack(alignment: .leading, spacing: 4) {
                    Text(asset.name)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(asset.sourceType == .bundled ? "Built-in" : "Imported")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(VPColor.textSecondary)
                    if asset.sourceType == .imported {
                        importedEnvironmentDetailLine(for: asset)
                    } else if let metadata = bundledEnvironmentMetadataText(for: asset) {
                        environmentMetadataText(metadata)
                        if let sourceURL = EnvironmentURLPolicy.webURL(from: asset.sourceAttributionURL) {
                            environmentSourceLink(sourceURL)
                        }
                    }
                }
                .layoutPriority(1)
            }

            if !stacksActions { Spacer(minLength: 12) }

            VStack(alignment: stacksActions ? .leading : .trailing, spacing: 8) {
                if isDeleting {
                    Label("Deleting", systemImage: "hourglass")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(VPColor.textSecondary)

                    ProgressView()
                        .controlSize(.small)
                } else if status.isHighlighted {
                    EnvironmentSettingsStatusLabel(status: status)

                    if shouldShowEnvironmentExitAction(for: status) || asset.sourceType == .imported {
                        HStack(spacing: EnvironmentSettingsLayoutPolicy.importedActionSpacing) {
                            if shouldShowEnvironmentExitAction(for: status) {
                                Button(action: onExit) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "xmark.circle")
                                        Text(environmentExitActionTitle(for: status))
                                    }
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                }
                                .buttonStyle(VPButtonStyle(kind: .secondary))
                                .controlSize(.regular)
                                .frame(minWidth: EnvironmentSettingsLayoutPolicy.primaryActionMinWidth, alignment: .trailing)
                            }

                            if asset.sourceType == .imported {
                                environmentActions(for: asset, isDeleting: isDeleting)
                            }
                        }
                    }
                } else {
                    HStack(spacing: EnvironmentSettingsLayoutPolicy.importedActionSpacing) {
                        Button("Select", action: onSelect)
                            .buttonStyle(VPButtonStyle(kind: .primary))
                            .controlSize(.regular)
                            .frame(minWidth: EnvironmentSettingsLayoutPolicy.primaryActionMinWidth, alignment: .trailing)
                            .accessibilityLabel("Select \(asset.name)")
                            .accessibilityHint("Saves this room for playback without opening a preview.")
                            .disabled(isDeleting || !acceptsCatalogActions)

                        if asset.sourceType == .imported {
                            environmentActions(for: asset, isDeleting: isDeleting)
                        }
                    }
                }
            }
            .frame(
                minWidth: stacksActions ? 0 : actionColumnWidth,
                alignment: stacksActions ? .leading : .trailing
            )
        }
        .padding(.vertical, 4)
    }

    private func shouldShowEnvironmentExitAction(for status: EnvironmentPreviewCardStatus) -> Bool {
        status == .active
    }

    private func environmentExitActionTitle(for status: EnvironmentPreviewCardStatus) -> String {
        status == .active ? "Exit" : ""
    }

    private func bundledEnvironmentMetadataText(for asset: EnvironmentAsset) -> String? {
        guard asset.sourceType == .bundled,
              let licenseName = asset.licenseName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !licenseName.isEmpty,
              licenseName.localizedCaseInsensitiveCompare("Built-in") != .orderedSame
        else {
            return nil
        }
        return licenseName
    }

    private func environmentMetadataText(_ value: String) -> some View {
        Text(value)
            .font(.subheadline)
            .foregroundStyle(VPColor.textSecondary)
            .lineSpacing(1)
    }

    @ViewBuilder
    private func importedEnvironmentDetailLine(for asset: EnvironmentAsset) -> some View {
        let detail = EnvironmentPreviewRowPolicy.assetDetailLabel(for: asset)
        if let sourceURL = EnvironmentURLPolicy.webURL(from: asset.sourceAttributionURL) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    environmentMetadataText(detail)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    environmentSourceLink(sourceURL)
                }

                VStack(alignment: .leading, spacing: 2) {
                    environmentMetadataText(detail)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    environmentSourceLink(sourceURL)
                }
            }
        } else {
            environmentMetadataText(detail)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func environmentActions(for asset: EnvironmentAsset, isDeleting: Bool) -> some View {
        Menu {
            Button("Rename", systemImage: "pencil", action: onRename)
                .accessibilityIdentifier("settings.environments.rename")
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        } label: {
            VPCompactGlassIconLabel(
                systemName: "ellipsis",
                tint: VPColor.textPrimary,
                visualDiameter: EnvironmentSettingsLayoutPolicy.deleteActionVisualSize,
                minimumHitTargetDiameter: EnvironmentSettingsLayoutPolicy.deleteActionButtonSize
            )
        }
        .buttonStyle(.plain)
        .controlSize(.regular)
        .help("More actions for \(asset.name).")
        .accessibilityLabel("More actions for \(asset.name)")
        .accessibilityHint("Rename this imported room or delete it after confirmation.")
        // VoiceOver reaches both directly from the actions rotor, without opening the menu.
        .accessibilityActions {
            Button("Rename", action: onRename)
            Button("Delete", action: onDelete)
        }
        .disabled(isDeleting || !acceptsCatalogActions)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func environmentSourceLink(_ sourceURL: URL) -> some View {
        Link(destination: sourceURL) {
            Label("Source", systemImage: "arrow.up.right")
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(VPColor.info)
    }
}

struct EnvironmentSettingsCatalogStatus: View {
    let status: EnvironmentSettingsCatalog.Status
    let hasRetainedAssets: Bool
    let isRefreshing: Bool
    let onRetry: () -> Void
    var identifierPrefix = "environment-settings.catalog"

    var body: some View {
        switch status {
        case .checking:
            Label("Checking saved environments…", systemImage: "arrow.clockwise")
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("\(identifierPrefix).checking")
        case .confirmed:
            EmptyView()
        case .unavailable:
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Couldn’t check saved environments")
                        .font(.headline)
                        .foregroundStyle(VPColor.textPrimary)
                    Text(hasRetainedAssets
                         ? "Showing the last loaded rooms. Retry before changing them."
                         : "Retry to check which rooms and imports are saved.")
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)

                Button(isRefreshing ? "Checking…" : "Retry", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(isRefreshing)
                    .accessibilityIdentifier("\(identifierPrefix).retry")
            }
            .padding(VPSpace.normal)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.card))
        }
    }
}

struct EnvironmentPlaybackStartPanel: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let confirmed: EnvironmentPlaybackDefaults?
    let pending: EnvironmentPlaybackStart?
    let failure: EnvironmentPlaybackPreference.Failure?
    let isLoading: Bool
    let onSelect: (EnvironmentPlaybackStart) -> Void
    let onReload: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            Text("Choose how new videos open in VPStudio. For Apple Environments, use Expand in Apple's player.")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if let pending {
                status("Saving \(pending.title)…")
            } else if isLoading || (confirmed == nil && failure == nil) {
                status("Loading your viewing preference…")
            }

            if let failure {
                switch failure {
                case .load:
                    Text("Couldn’t check your saved choice.").foregroundStyle(VPColor.warning)
                    Button("Retry Loading", action: onReload).buttonStyle(VPButtonStyle())
                        .disabled(isLoading)
                case .save(let start):
                    Text("Couldn’t save \(start.title). Your saved choice hasn’t changed.")
                        .foregroundStyle(VPColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry Save") { onSelect(start) }.buttonStyle(VPButtonStyle())
                        .disabled(isLoading)
                }
            }

            #if os(visionOS)
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    Grid(horizontalSpacing: VPSpace.snug, verticalSpacing: VPSpace.snug) {
                        GridRow { choice(.movieWindow); choice(.cinema) }
                        GridRow { choice(.savedRoom); choice(.smartRoom) }
                    }
                    .frame(minWidth: 700, idealWidth: 840, maxWidth: .infinity)
                }
                VStack(spacing: VPSpace.snug) {
                    ForEach(EnvironmentPlaybackStart.allCases) { start in choice(start) }
                }
            }
            #else
            ForEach(EnvironmentPlaybackStart.allCases.filter { $0 != .cinema }) { start in choice(start) }
            #endif

            if confirmed?.start == .smartRoom && confirmed?.roomWasCleared == true {
                Label("Suggestions are paused because you cleared the room. Select Smart Room again to allow them.",
                      systemImage: "pause.circle")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func status(_ title: String) -> some View {
        Label(title, systemImage: "clock")
            .font(.callout)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ start: EnvironmentPlaybackStart) -> some View {
        let selected = confirmed?.start == start
        return Button { onSelect(start) } label: {
            HStack(alignment: .top, spacing: VPSpace.normal) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: start.symbol)
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 28)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(start.title).font(.headline)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(start.summary).font(.subheadline).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? VPNavSelectionStyle.tick : VPColor.textTertiary)
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, maxHeight: .infinity, alignment: .topLeading)
            .padding(VPSpace.normal)
            // A chosen card: plum outline and tick (journey J48).
            .vpSelectableCard(selected: selected)
            .contentShape(RoundedRectangle(cornerRadius: VPRadius.control))
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(isLoading || pending != nil || confirmed == nil || failure == .load)
        .accessibilityLabel(start.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(start.summary)
        .accessibilityIdentifier("settings.environment.start.\(start.rawValue)")
    }
}

private struct EnvironmentSettingsStatusLabel: View {
    let status: EnvironmentPreviewCardStatus

    var body: some View {
        if let chip = status.chip {
            HStack(spacing: 4) {
                Image(systemName: chip.systemImage)
                Text(chip.title)
            }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(chip.tint)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("\(chip.title) environment status")
        }
    }
}

#if os(visionOS)
struct CinemaSetupRow: View {
    let settings: CinemaSettings
    let status: EnvironmentPreviewCardStatus
    var artworkBundle: Bundle = .main
    @State private var showsSettings = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        EnvironmentBrowserActionLayout {
            HStack(spacing: 16) {
                if !typeSize.isAccessibilitySize {
                    CinemaSeatView(seat: AsterSeat(settings.activeSeatingPreset))
                        .environment(\.cinemaSeatPreview, .init(bundle: artworkBundle))
                        .frame(width: 144)
                        .clipShape(RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("VPStudio Cinema")
                        .font(.title3.weight(.semibold))
                    if status.isHighlighted {
                        EnvironmentSettingsStatusLabel(status: status)
                    }
                    Text("\(AsterSeat(settings.activeSeatingPreset).preset.seatingTitle) · Lights: \(settings.lightMode.title)")
                        .font(.subheadline.weight(.medium))
                    if status != .active {
                        Text("Open Environments to preview the room without a movie.")
                            .font(.footnote)
                            .foregroundStyle(VPColor.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        } action: {
            Button("Seat & Lighting", systemImage: "slider.horizontal.3") { showsSettings = true }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("settings.cinema.setup")
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $showsSettings) {
            NavigationStack {
                CinemaSettingsPanel(settings: settings)
                    .navigationTitle("VPStudio Cinema")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsSettings = false }.buttonStyle(VPBarButtonStyle(isText: true))
                        }
                    }
            }
        }
    }
}
#endif

struct EnvironmentSettingsAppleTheaterGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if os(visionOS)
            Text(PlayerAppleTheaterPolicy.experienceTitle).font(.headline)
            Text(PlayerAppleTheaterPolicy.instructions)
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            #else
            Text("During playback on Vision Pro").font(.headline)
            Text("Open Apple Theater from a movie in Apple's player, then use the mountain button to choose Apple’s environments.")
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}

struct EnvironmentSettingsMovieWindowRow: View {
    let status: EnvironmentPreviewCardStatus
    let select: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                description
                Spacer(minLength: 8)
                action
            }
            VStack(alignment: .leading, spacing: 10) {
                description
                action
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private var description: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(EnvironmentPreviewRowPolicy.movieWindowTitle).font(.title3.weight(.semibold))
                Text(EnvironmentSettingsCopyPolicy.movieWindowHelp)
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: EnvironmentPreviewFallbackArtworkKind.standardRoom.iconName)
                .font(.title2)
                .foregroundStyle(VPColor.textSecondary)
        }
    }

    @ViewBuilder private var action: some View {
        if status.isHighlighted {
            EnvironmentSettingsStatusLabel(status: status)
        } else {
            Button(action: select) {
                Text("Use Movie Window").fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityHint("Clears the VPStudio environment selection, not the system environment.")
            .accessibilityIdentifier("settings.environments.movieWindow")
        }
    }
}
