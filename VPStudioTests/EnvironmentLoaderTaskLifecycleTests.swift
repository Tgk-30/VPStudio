import Foundation
import Testing
@testable import VPStudio

@Suite("Environment Loader Task Lifecycle")
struct EnvironmentLoaderTaskLifecycleTests {
    @Test
    func environmentsTabViewCoalescesNotificationDrivenLoadsAndCancelsOnDisappear() throws {
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        #expect(source.contains("@State private var environmentLoadTask: Task<Void, Never>?"))
        #expect(source.contains("guard !disablesAutomaticTasks else { return }"))
        #expect(source.contains("await coalescedLoadEnvironments()"))
        #expect(source.contains(".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))"))
        #expect(source.contains("@State private var environmentOperationTask: Task<Void, Never>?"))
        #expect(source.contains("guard !appState.isResettingAllData else { return }"))
        #expect(source.contains("let manager = appState.environmentCatalogManager"))
        #expect(source.contains("environmentLoadTask?.cancel()"))
        #expect(source.contains("environmentLoadTask = Task { await loadEnvironments(using: manager) }"))
        #expect(source.contains("scheduleEnvironmentLoad()"))
        #expect(source.contains("await environmentLoadTask?.value"))
        #expect(source.contains(".onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData))"))
        #expect(source.contains(".onDisappear"))
        #expect(source.contains("environmentLoadTask = nil"))
        #expect(source.contains("environmentOperationTask?.cancel()"))
        #expect(source.contains("environmentOperationTask = nil"))
    }

    @Test
    func environmentPickerSheetCoalescesNotificationDrivenLoadsAndCancelsOnDisappear() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Discover/EnvironmentPreviewRow.swift")
        #expect(source.contains("@State private var environmentLoadTask: Task<Void, Never>?"))
        #expect(source.contains("static let bottomContentPadding: CGFloat"))
        #expect(source.contains(".padding(.bottom, EnvironmentPreviewLayoutPolicy.bottomContentPadding)"))
        #expect(source.contains("guard !disablesAutomaticTasks else { return }"))
        #expect(source.contains("await coalescedLoadEnvironments()"))
        #expect(source.contains(".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))"))
        #expect(source.contains("environmentLoadTask?.cancel()"))
        #expect(source.contains("environmentLoadTask = Task { await loadEnvironments() }"))
        #expect(source.contains("await catalog.refresh(read: { try await manager.fetchAssets() }"))
        #expect(source.contains("appState.reconcileEnvironmentSelection(withLoadedAssets: latestEnvironments)"))
        #expect(source.contains("importError = nil"))
        #expect(source.contains("importError = EnvironmentErrorPresentationPolicy.displayMessage(for: error)"))
        #expect(!source.contains("let latestEnvironments = (try? await appState.environmentCatalogManager.fetchAssets()) ?? []"))
        #expect(source.contains(".onDisappear"))
        #expect(source.contains("environmentLoadTask = nil"))
        #expect(source.contains("catalog.cancelRefresh()"))
    }

    @Test
    func playerPickerOnlyClaimsNoImportsAfterConfirmationAndKeepsFailuresSeparate() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Discover/EnvironmentPreviewRow.swift")
        let picker = try section(from: "struct EnvironmentPickerSheet: View {", to: "// MARK: - Card", in: source)
        #expect(picker.contains("if catalog.hasConfirmedNoImports {"))
        #expect(picker.contains("EnvironmentSettingsCatalogStatus(status: catalog.status"))
        #expect(picker.contains("onRetry: scheduleEnvironmentLoad"))
        #expect(picker.contains(".disabled(!acceptsCatalogActions)"))
        let read = try section(from: "private func loadEnvironments() async {",
            to: "private func handleFileImport", in: picker)
        #expect(read.contains("await catalog.refresh("))
        #expect(!read.contains("importError ="), "A list refresh must not replace a file, download, or deletion error.")
    }

    @Test
    func environmentSettingsViewCoalescesNotificationDrivenLoadsAndCancelsOnDisappear() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Settings/Destinations/EnvironmentSettingsView.swift")
        #expect(source.contains("@State private var assetLoadTask: Task<Void, Never>?"))
        #expect(source.contains("await coalescedLoadAssets()"))
        #expect(source.contains(".onReceive(NotificationCenter.default.publisher(for: .environmentsDidChange))"))
        #expect(source.contains("assetLoadTask?.cancel()"))
        #expect(source.contains("assetLoadTask = Task { await loadAssets() }"))
        #expect(source.contains("appState.reconcileEnvironmentSelection(withLoadedAssets: latestAssets)"))
        #expect(source.contains(".onDisappear"))
        #expect(source.contains("assetLoadTask = nil"))
    }

    @Test
    func environmentSurfacesCancelGenerationBoundWorkBeforeReset() throws {
        let settingsSource = try contents(
            of: "VPStudio/Views/Windows/Settings/Destinations/EnvironmentSettingsView.swift"
        )
        let pickerSource = try contents(
            of: "VPStudio/Views/Windows/Discover/EnvironmentPreviewRow.swift"
        )

        for source in [settingsSource, pickerSource] {
            #expect(source.contains(".appWillResetAllData"))
            #expect(source.contains("cancelPendingEnvironmentTasks()"))
            #expect(source.contains("let catalogManager = appState.environmentCatalogManager"))
            #expect(source.contains("guard !Task.isCancelled"))
        }

        #expect(settingsSource.contains("appState.environmentPlaybackPreference.choose(start)"))
        #expect(settingsSource.contains("let settings = appState.settingsManager"))
        #expect(settingsSource.contains("settings.saveEnvironmentPlaybackStart($0)"))
        let appStateSource = try contents(of: "VPStudio/App/AppState.swift")
        #expect(appStateSource.contains("environmentPlaybackPreference.invalidate()"))
        #expect(settingsSource.contains("generation == appState.dataMutationGeneration"))
        #expect(settingsSource.contains("environmentImportTask?.cancel()"))
        #expect(settingsSource.contains("environmentActionTask?.cancel()"))
        #expect(pickerSource.contains("environmentImportTask?.cancel()"))
        #expect(pickerSource.contains("for task in environmentMutationTasks.values"))
    }

    @Test
    func environmentsTabReconcilesTheSelectionWithLoadedAssets() throws {
        // Keeping the shown rooms and explaining a failed reload is behavioural now:
        // EnvironmentsTabReloadFailureTests.aFailedReloadKeepsTheShownRoomsAndExplainsTheFailure.
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        let body = try section(
            from: "private func loadEnvironments(using manager: EnvironmentCatalogManager) async {",
            to: "    private func installedPresetAsset",
            in: source
        )

        #expect(body.contains("guard !Task.isCancelled, !appState.isResettingAllData else {"))
        #expect(body.contains("appState.reconcileEnvironmentSelection(withLoadedAssets: latestEnvironments)"))
    }

    @Test
    func builtInCinemaEnvironmentIsVisibleInSharedPickerEvenWithoutImportedAssets() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Discover/EnvironmentPreviewRow.swift")

        #expect(source.contains("var onSelectCinema: (() -> Void)? = nil"))
        #expect(source.contains("CinemaEnvironmentPreviewCard("))
        #expect(source.contains("EnvironmentPreviewCardTitleText(\"VPStudio Cinema\")"))
        #expect(source.contains("Text(\"No imported environments\")"))
        #expect(source.contains("Text(\"No Environments\")") == false)
    }

    @Test
    func playerEnvironmentPickerPassesCinemaOpenAction() throws {
        let source = try contents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")

        #expect(source.contains("onSelectCinema: {"))
        #expect(source.contains("openCinemaEnvironmentAfterMenuDismissal()"))
    }

    @Test
    func mainEnvironmentSurfacesExposeBuiltInCinemaEnvironment() throws {
        let contentSource = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        let settingsSource = try contents(of: "VPStudio/Views/Windows/Settings/Destinations/EnvironmentSettingsView.swift")

        #expect(contentSource.contains("CinemaEnvironmentPreviewCard("))
        #expect(contentSource.contains("selectCinemaEnvironment(using: manager)"))
        #expect(contentSource.contains("scheduleEnvironmentOperation { manager in"))
        #expect(contentSource.contains("openImmersiveSpace(id: EnvironmentType.cinemaEnvironment.immersiveSpaceId)"))
        #expect(settingsSource.contains("builtInCinemaRow"))
        #expect(settingsSource.contains("Text(\"VPStudio Cinema\")"))
        #expect(settingsSource.contains("Open Environments to preview the room without a movie."))
        #expect(settingsSource.contains("CinemaSeatView(seat: AsterSeat(settings.activeSeatingPreset))"))
        #expect(contentSource.contains("CinemaPreviewControls(settings: cinemaSettings)"))
    }

    @Test
    func contentViewDoesNotOpenImmersiveSpaceAfterEnvironmentActivationFails() throws {
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")

        #expect(source.contains("guard await activateEnvironmentAsset(asset, using: manager) else {"))
        #expect(source.contains("return await appState.activateEnvironmentAsset(asset)"))
        let state = try contents(of: "VPStudio/App/AppState.swift")
        #expect(state.contains("guard (try? await manager.activateAsset(id: asset.id, canCommitSelection: canCommitSelection)) == true"))
        #expect(state.contains("let activeAsset = try? await manager.activeAsset(), activeAsset.id == asset.id"))
        #expect(source.contains("PlayerImmersiveTransitionPolicy.activationFailureMessage(access, assetName: asset.name)"))
        #expect(source.contains("let spaceID = await manager.immersiveSpaceID(for: asset)"))
    }

    @Test
    func nonPlayerEnvironmentSurfacesValidateAssetsBeforeActivation() throws {
        let contentSource = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        let settingsSource = try contents(of: "VPStudio/Views/Windows/Settings/Destinations/EnvironmentSettingsView.swift")
        let environmentsTabSource = try section(
            from: "struct EnvironmentsTabView: View {",
            to: "#else\nstruct EnvironmentsTabView: View {",
            in: contentSource
        )
        let tabValidation = try section(
            from: "private func ensureEnvironmentAssetExists(",
            to: "    private func selectCinemaEnvironment",
            in: environmentsTabSource
        )
        let settingsValidation = try section(
            from: "private func ensureEnvironmentAssetExists(",
            to: "    private func environmentMetadataText",
            in: settingsSource
        )

        for validation in [tabValidation, settingsValidation] {
            #expect(validation.contains("assetAccess(for: asset)"))
            #expect(validation.contains("PlayerImmersiveTransitionPolicy.assetAccessMessage(access, assetName: asset.name)"))
            #expect(validation.contains("if access == .missing"))
            #expect(validation.contains("return false"))
            #expect(!validation.contains("deleteAsset("))
            #expect(!validation.contains("clearEnvironmentSelection"))
        }

        #expect(tabValidation.contains("using manager: EnvironmentCatalogManager"))
        #expect(environmentsTabSource.contains("guard await ensureEnvironmentAssetExists(asset, using: manager) else {"))
        #expect(settingsSource.contains("guard await ensureEnvironmentAssetExists(asset), !Task.isCancelled else {"))
    }

    @Test
    func nonPlayerEnvironmentSurfacesFailClosedForMissingBundledAssets() throws {
        let contentSource = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        let settingsSource = try contents(of: "VPStudio/Views/Windows/Settings/Destinations/EnvironmentSettingsView.swift")
        let environmentsTabSource = try section(
            from: "struct EnvironmentsTabView: View {",
            to: "#else\nstruct EnvironmentsTabView: View {",
            in: contentSource
        )
        let tabValidation = try section(
            from: "private func ensureEnvironmentAssetExists(",
            to: "    private func selectCinemaEnvironment",
            in: environmentsTabSource
        )
        let settingsValidation = try section(
            from: "private func ensureEnvironmentAssetExists(",
            to: "    private func environmentMetadataText",
            in: settingsSource
        )
        let normalizedTabValidation = normalized(tabValidation)
        let normalizedSettingsValidation = normalized(settingsValidation)

        for validation in [normalizedTabValidation, normalizedSettingsValidation] {
            #expect(validation.contains("guardletmessage=PlayerImmersiveTransitionPolicy.assetAccessMessage(access,assetName:asset.name)else{returntrue}"))
            #expect(validation.contains("environmentError=messagereturnfalse}"))
            #expect(!validation.contains("ifasset.sourceType"))
        }
    }

    @Test
    func nonPlayerEnvironmentSurfacesDoNotMutateSelectionWhenTransitionBusy() throws {
        let contentSource = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        let environmentsTabSource = try section(
            from: "struct EnvironmentsTabView: View {",
            to: "#else\nstruct EnvironmentsTabView: View {",
            in: contentSource
        )
        let selectionBody = try section(
            from: "private func selectEnvironment(",
            to: "    private func ensureEnvironmentAssetExists",
            in: environmentsTabSource
        )
        let preActivationTransition = try section(
            from: "if appState.isImmersiveSpaceOpen {",
            to: "        guard await activateEnvironmentAsset",
            in: selectionBody
        )
        let exitBody = try section(
            from: "private func exitEnvironment() async -> Bool",
            to: "    private func clearEnvironmentSelection",
            in: environmentsTabSource
        )
        let normalizedSelection = normalized(selectionBody)

        #expect(environmentsTabSource.contains("@State private var environmentError: String?"))
        #expect(environmentsTabSource.contains("PlayerImmersiveTransitionPolicy.transitionBusyMessage"))
        #expect(exitBody.contains("guard appState.beginImmersiveTransition() else { return false }"))
        #expect(exitBody.contains("appState.stageImmersiveDismiss(reason: .userInitiated)"))
        #expect(normalizedSelection.contains("guardawaitexitEnvironment()else{environmentError=PlayerImmersiveTransitionPolicy.transitionBusyMessagereturn}"))
        #expect(normalized(preActivationTransition).contains("guardappState.beginImmersiveTransition()else{environmentError=PlayerImmersiveTransitionPolicy.transitionBusyMessagereturn}"))
        #expect(!preActivationTransition.contains("clearEnvironmentSelectionIfCurrent"))

        // Admission covers both activation and presentation. A busy scene
        // can't start a write or clear the last chosen environment.
        #expect(normalizedSelection.contains("letoutcome=awaitappState.performImmersiveOpen{guardawaitactivateEnvironmentAsset(asset,using:manager)else{"))
        #expect(normalizedSelection.contains("case.busy:environmentError=PlayerImmersiveTransitionPolicy.transitionBusyMessage"))
        #expect(!selectionBody.contains("clearActiveAsset()"))
    }

    @Test
    func browserOpenFailureAndCancellationDoNotDiscardTheSavedEnvironment() throws {
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        let body = try section(from: "private func selectEnvironment(",
                               to: "    private func ensureEnvironmentAssetExists", in: source)
        #expect(body.contains("let outcome = await appState.performImmersiveOpen"))
        #expect(!body.contains("clearEnvironmentSelection") && !body.contains("clearActiveAsset()"))
        #expect(normalized(body).contains("case.systemFailure:environmentError=PlayerImmersiveTransitionPolicy.openFailedMessage(assetName:asset.name)case.opened,.userCancelled,.abandoned:break"))
    }

    @Test
    func nonPlayerEnvironmentDismissalsCompletePendingTransitionState() throws {
        let environmentSurfacePaths = [
            "VPStudio/Views/Windows/ContentView.swift",
            "VPStudio/Views/Windows/Settings/Destinations/EnvironmentSettingsView.swift",
            "VPStudio/Views/Windows/Discover/EnvironmentPreviewRow.swift",
        ]

        for path in environmentSurfacePaths {
            let source = try contents(of: path)
            #expect(
                dismissImmersiveCallsAreImmediatelyCompleted(in: source),
                "\(path) must complete pending AppState transition state after dismissImmersiveSpace()."
            )
        }
    }

    @Test
    func environmentsTabExposesCuratedPresetInstallRecovery() throws {
        let source = try contents(of: "VPStudio/Views/Windows/ContentView.swift")
        let normalized = source.components(separatedBy: .whitespacesAndNewlines).joined()

        #expect(source.contains("private let onlinePresets = EnvironmentCatalogManager.onlinePresets"))
        let downloads = try contents(of: "VPStudio/Services/Environment/EnvironmentBrowserPresetDownloads.swift")
        #expect(source.contains("@State private var presetDownloads = EnvironmentBrowserPresetDownloads()"))
        #expect(source.contains("@State private var environmentError: String?"))
        #expect(source.contains("onlinePresetsSection"))
        #expect(source.contains("Text(\"More Environments\")"))
        #expect(source.contains("ForEach(onlinePresets) { preset in"))
        #expect(source.contains(".padding(.bottom, EnvironmentPreviewLayoutPolicy.bottomContentPadding)"))
        #expect(source.contains("Use Movie Window"))
        #expect(source.contains("EnvironmentPreviewRowPolicy.appleEnvironmentSelectedTitle"))
        #expect(source.contains("EnvironmentPreviewRowPolicy.appleEnvironmentSelectedBody"))
        #expect(!source.contains("private var environmentStatusBadgeText: String"))
        #expect(source.contains("scheduleEnvironmentOperation { manager in"))
        #expect(source.contains("onAdd: { startPresetDownload(preset) }"))
        #expect(source.contains("try await manager.importCuratedPreset(preset)"))
        #expect(source.contains("Label(\"Adding…\", systemImage: \"arrow.down.circle\")"))
        #expect(source.contains("Label(\"Added to Your Rooms\", systemImage: \"checkmark.circle.fill\")"))
        #expect(source.contains("Label(isPreviewing ? \"Exit\" : \"Preview\""))
        #expect(source.contains("onCancel: { presetDownloads.cancel(presetID: preset.id) }"))
        #expect(source.contains("Button(action: onAdd) { Label(\"Retry\""))
        #expect(source.contains("await selectEnvironment(installedAsset, using: manager)"))
        #expect(source.contains("environmentOperationTask?.cancel()"))
        #expect(source.contains("environmentOperationTask = Task { @MainActor in"))
        #expect(normalized.contains(".safeAreaInset(edge:.top,spacing:0){ifletmessage=environmentError??environmentLoadError{environmentErrorBanner(message)"))
        #expect(normalized.contains("Button(\"Dismiss\"){environmentError=nilenvironmentLoadError=nil}"))
        #expect(source.contains("Label(\"Import Environment\", systemImage: \"plus\")"))
        #expect(source.contains("allowsMultipleSelection: false, onCompletion: startEnvironmentImport"))
        #expect(source.contains("EnvironmentBrowserFileImport.run(result, using: manager, beforeCommit: check)"))
        #expect(!source.contains("or import your own files from Settings."))
        #expect(normalized.contains("guardinstalledPresetAsset(preset)==nilelse{return}"))
        #expect(source.contains("presetDownloads.start(presetID: preset.id, canInstall:"))
        #expect(downloads.contains("guard request == nil, canInstall() else { return nil }"))
        #expect(normalized.contains("environmentError=EnvironmentErrorPresentationPolicy.displayMessage(for:error)"))
        #expect(!normalized.contains("environmentError=error.localizedDescription"))
    }

    private func dismissImmersiveCallsAreImmediatelyCompleted(in source: String) -> Bool {
        let lines = source.components(separatedBy: .newlines)
        for index in lines.indices where lines[index].contains("await dismissImmersiveSpace()") {
            guard let nextCodeLine = lines[(index + 1)...].first(where: { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.isEmpty && !trimmed.hasPrefix("//")
            }) else {
                return false
            }
            if !nextCodeLine.contains("appState.completeImmersiveDismissIfStillPending()") {
                return false
            }
        }
        return true
    }

    private func contents(of relativePath: String) throws -> String {
        let absolutePath = repoRootURL().appendingPathComponent(relativePath).path
        return try String(contentsOfFile: absolutePath, encoding: .utf8)
    }

    private func section(from startToken: String, to endToken: String, in source: String) throws -> String {
        let start = try #require(source.range(of: startToken))
        let end = try #require(source.range(of: endToken, range: start.upperBound..<source.endIndex))
        return String(source[start.lowerBound..<end.lowerBound])
    }

    private func normalized(_ source: String) -> String {
        source.components(separatedBy: .whitespacesAndNewlines).joined()
    }

    private func repoRootURL() -> URL {
        var url = TestSourceTree.url(#filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        return url
    }
}
