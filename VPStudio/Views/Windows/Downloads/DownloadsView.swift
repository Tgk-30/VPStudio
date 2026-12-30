import SwiftUI
import os

enum DownloadsLoadingSurfacePolicy {
    static let title = "Loading Downloads"
    static let message = "Checking progress, completed titles, and offline availability."

    static func shouldShowRootLoading(
        hasViewModel: Bool,
        isLoading: Bool,
        groupCount: Int
    ) -> Bool {
        !hasViewModel || (isLoading && groupCount == 0)
    }

    static func showsWorkspace(groupCount: Int, selectedTab: DownloadsWorkspaceTab?, hasReadError: Bool) -> Bool {
        // An explicit Watch entry should keep the Watch surface even before
        // the first download. A failed read isn't an empty collection.
        groupCount > 0 || (selectedTab == .watch && !hasReadError)
    }
}

enum DownloadsErrorSurfaceMode: Equatable {
    case none
    case rootError
    case inlineError
}

enum DownloadsErrorSurfacePolicy {
    static func presentationMode(
        groupCount: Int,
        hasRootError: Bool
    ) -> DownloadsErrorSurfaceMode {
        guard hasRootError else { return .none }
        return groupCount == 0 ? .rootError : .inlineError
    }
}

enum DownloadsLayoutPolicy {
    static let bottomContentPadding: CGFloat = VPSpace.roomy
    static let bottomViewportInset: CGFloat = 168
    static let verticalSectionSpacing: CGFloat = VPSpace.normal
    static let groupSpacing: CGFloat = VPSpace.normal
    static let topContentPadding: CGFloat = VPSpace.roomy
    static let summaryCardPadding: CGFloat = VPSpace.normal
    static let summaryIconHaloSize: CGFloat = 64
    static let summaryIconSize: CGFloat = 50
    static let groupPosterWidth: CGFloat = 84
    static let groupPosterHeight: CGFloat = 126
    static let groupHeaderPadding: CGFloat = VPSpace.tight
    static let taskRowVerticalPadding: CGFloat = VPSpace.micro
    static let completedSectionTopPadding: CGFloat = VPSpace.roomy
    static let compactIconVisualSize: CGFloat = 42
    static let compactIconHitTargetSize: CGFloat = VPSpace.minTapTarget
}

enum DownloadsStoragePresentationPolicy {
    /// Keeps a genuinely non-zero amount visible without allowing that visual minimum to leak
    /// into the percentage copy shown to the user or announced by VoiceOver.
    static let minimumVisibleFraction = 0.02

    static func semanticFraction(downloadedBytes: Int64, totalBytes: Int64) -> Double? {
        guard totalBytes > 0 else { return nil }
        let downloadedBytes = max(0, downloadedBytes)
        return min(1, Double(downloadedBytes) / Double(totalBytes))
    }

    static func visualFraction(downloadedBytes: Int64, totalBytes: Int64) -> Double {
        guard downloadedBytes > 0,
              let semanticFraction = semanticFraction(
                  downloadedBytes: downloadedBytes,
                  totalBytes: totalBytes
              )
        else {
            return 0
        }
        return min(1, max(minimumVisibleFraction, semanticFraction))
    }

    static func percentageLabel(downloadedBytes: Int64, totalBytes: Int64) -> String? {
        guard let semanticFraction = semanticFraction(
            downloadedBytes: downloadedBytes,
            totalBytes: totalBytes
        ) else {
            return nil
        }
        if downloadedBytes > 0, semanticFraction < 0.01 {
            return "<1%"
        }
        return "\(Int((semanticFraction * 100).rounded()))%"
    }
}

struct DownloadPlaybackPendingControls: View {
    let title: String
    let cancel: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                status.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                cancelButton.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                status
                cancelButton
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
        .accessibilityElement(children: .contain)
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label("Checking downloaded file…", systemImage: "externaldrive")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(title)
                .font(.headline)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private var cancelButton: some View {
        Button("Cancel Playback", systemImage: "xmark", action: cancel)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("downloads.playback.cancel")
    }
}

struct DownloadsView: View {
    @Environment(\.vpLanguage) private var navText
    private enum WatchStart {
        case watchFile(DownloadWatchFileAction)
        case next(DownloadWatchPlayNext)

        init(_ suggestion: DownloadWatchSuggestion) {
            switch suggestion {
            case .resume(let item): self = .watchFile(.resume(item))
            case .playNext(let item): self = .next(item)
            }
        }
    }

    @Environment(AppState.self) private var appState
    private var presentPlayerWindow = PlayerWindowPresentation()
    @State private var viewModel: DownloadsViewModel?
    @State private var downloadRefresh = DownloadRefreshCoordinator()
    @VPConfirmation private var confirmDeleteMediaId: String?
    @VPConfirmation private var confirmDeleteTaskID: String?
    @State private var completedClearReview: CompletedDownloadsReview?
    @State private var playbackValidationMessage: String?
    @State private var watchSnapshot = DownloadWatchPlaybackSnapshot()
    @State private var watchPositionStatus = DownloadsWatchPositionStatus.current
    @State private var watchHistoryRevision: UInt64 = 0
    @State private var watchPlaybackFence: ResumeHistoryCommitFence?
    @State private var settledWatchLookup: WatchSuggestionLookup?
    @State private var playbackPreparation = DownloadPlaybackPreparation()
    @State private var didPerformQADownloadAction = false
    @AppStorage(VPDesignFlags.useObsidianGlassKey) private var useObsidianGlass = true
    private let disablesAutomaticTasks: Bool
    private let storageSnapshot: DownloadsStorageSnapshot?
    private var preparingPlayback: Bool { playbackPreparation.active != nil }

    init(
        viewModel: DownloadsViewModel? = nil,
        initialConfirmDeleteMediaId: String? = nil,
        initialConfirmDeleteTaskID: String? = nil,
        initialPlaybackValidationMessage: String? = nil,
        storageSnapshot: DownloadsStorageSnapshot? = nil,
        disablesAutomaticTasks: Bool = false
    ) {
        _viewModel = State(initialValue: viewModel)
        _confirmDeleteMediaId = VPConfirmation(wrappedValue: initialConfirmDeleteMediaId)
        _confirmDeleteTaskID = VPConfirmation(wrappedValue: initialConfirmDeleteTaskID)
        _playbackValidationMessage = State(initialValue: initialPlaybackValidationMessage)
        self.storageSnapshot = storageSnapshot
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    private var shouldShowRootLoadingSurface: Bool {
        DownloadsLoadingSurfacePolicy.shouldShowRootLoading(
            hasViewModel: viewModel != nil,
            isLoading: viewModel?.isLoading ?? true,
            groupCount: viewModel?.groups.count ?? 0
        )
    }

    private func errorSurfaceMode(for vm: DownloadsViewModel) -> DownloadsErrorSurfaceMode {
        DownloadsErrorSurfacePolicy.presentationMode(
            groupCount: vm.groups.count,
            hasRootError: vm.rootError != nil
        )
    }

    private var showsDownloadWorkspace: Bool {
        guard let vm = viewModel else { return false }
        return DownloadsLoadingSurfacePolicy.showsWorkspace(groupCount: vm.groups.count,
            selectedTab: appState.downloadsBrowseWorkspace.selectedTab, hasReadError: vm.rootError != nil)
    }

    private var legacyRoot: some View {
        Group {
            if shouldShowRootLoadingSurface {
                VStack {
                    Spacer()
                    LoadingOverlay(
                        title: DownloadsLoadingSurfacePolicy.title,
                        message: DownloadsLoadingSurfacePolicy.message
                    )
                    Spacer()
                }
            } else if let vm = viewModel {
                if showsDownloadWorkspace {
                    downloadWorkspace(vm)
                } else {
                    content(vm)
                }
            } else {
                EmptyView()
            }
        }
        .background {
            VPMenuBackground()
                .ignoresSafeArea()
        }
    }

    var body: some View {
        #if DEBUG
        let _ = QARuntimeOptions.printsRedrawCauses ? Self._printChanges() : ()
        #endif
        Group {
            if useObsidianGlass {
                obsidianRoot
            } else {
                legacyRoot
            }
        }
        .navigationTitle(useObsidianGlass || showsDownloadWorkspace ? "" : navText.title(.downloads))
        .safeAreaInset(edge: .top, spacing: 0) {
            if let attempt = playbackPreparation.active {
                DownloadPlaybackPendingControls(title: attempt.title) {
                    playbackPreparation.cancel(id: attempt.id)
                }
                .padding(.horizontal, VPSpace.roomy)
                .padding(.vertical, VPSpace.tight)
            }
        }
        .vpConfirmationReplay($confirmDeleteMediaId, dialog: true)
        .vpConfirmationReplay($confirmDeleteTaskID, dialog: true)
        .alert(
            "Can’t Play Download",
            isPresented: Binding(
                get: { playbackValidationMessage != nil },
                set: { if !$0 { playbackValidationMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(playbackValidationMessage ?? "The downloaded file is no longer available.")
        }
        .sheet(item: $completedClearReview) { review in
            CompletedDownloadsReviewSheet(review: review, cancel: {
                completedClearReview = nil
            }) {
                guard completedClearReview?.id == review.id, let viewModel else { return }
                completedClearReview = nil
                Task { await viewModel.clearCompleted(review) }
            }
        }
        .task {
            guard !disablesAutomaticTasks else { return }
            let vm = viewModel ?? DownloadsViewModel(appState: appState)
            if viewModel == nil { viewModel = vm }
            await reloadDownloads(vm).value
            #if os(visionOS) && DEBUG && targetEnvironment(simulator)
            await runQANative3DCollection(vm)
            #endif
        }
        .onDisappear {
            downloadRefresh.cancel()
            playbackPreparation.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .downloadsDidChange)) { _ in
            guard !disablesAutomaticTasks else { return }
            guard let vm = viewModel else { return }
            reloadDownloads(vm)
        }
        .onBrowserWatchHistoryChange {
            watchHistoryRevision &+= 1
            watchPlaybackFence?.recordHistoryChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .guestModeDidChange, object: appState)) { _ in
            playbackPreparation.cancel()
            watchSnapshot = .init()
            watchPositionStatus = .current
            watchHistoryRevision &+= 1
        }
        .onChange(of: appState.dataMutationGeneration) { _, generation in
            playbackPreparation.cancelIfStale(dataGeneration: generation)
            watchSnapshot = .init()
            watchPositionStatus = .current
            watchHistoryRevision &+= 1
        }
        .onChange(of: native3DOnly) { _, _ in
            playbackPreparation.cancel()
        }
    }

    // MARK: - Obsidian Glass

    private var obsidianRoot: some View {
        ZStack {
            VPBackground(suppressesMaterial: true)
            if shouldShowRootLoadingSurface {
                LoadingOverlay(
                    title: DownloadsLoadingSurfacePolicy.title,
                    message: DownloadsLoadingSurfacePolicy.message
                )
            } else if let vm = viewModel {
                if showsDownloadWorkspace {
                    downloadWorkspace(vm)
                } else {
                    // Every tab names itself; the empty and error states did not.
                    VStack(alignment: .leading, spacing: 0) {
                        VPPageHeading(title: navText.title(.downloads))
                            .padding(.horizontal, VPSpace.roomy)
                            .padding(.top, VPSpace.roomy)
                        obsidianContent(vm)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            } else {
                Color.clear
            }
        }
    }

    private func downloadWorkspace(_ vm: DownloadsViewModel) -> some View {
        let catalog = vm.watchCatalog
        let readyCount = catalog.ready.count
        let workspace = appState.downloadsBrowseWorkspace
        let selected = workspace.selectedTab ?? (readyCount > 0 ? .watch : .manage)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: VPSpace.roomy) {
                        VPPageHeading(title: navText.title(.downloads)).fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        downloadTabs(selected, in: workspace).fixedSize(horizontal: true, vertical: false)
                        if selected == .manage { downloadsMenu(vm) }
                    }
                    VStack(alignment: .leading, spacing: VPSpace.normal) {
                        HStack {
                            VPPageHeading(title: navText.title(.downloads))
                            Spacer()
                            if selected == .manage { downloadsMenu(vm) }
                        }
                        downloadTabs(selected, in: workspace)
                    }
                }
                if selected == .watch, let error = vm.rootError {
                    obsidianInlineErrorBanner(error, vm: vm)
                }
            }
            .padding(.horizontal, VPSpace.roomy)
            .padding(.top, DownloadsLayoutPolicy.topContentPadding)
            .padding(.bottom, VPSpace.normal)

            if selected == .watch {
                let ready = catalog.ready
                let lookup = WatchSuggestionLookup(ready: ready, revision: watchHistoryRevision)
                DownloadsWatchShelf(
                    catalog: catalog,
                    workspace: workspace, playbackDisabled: preparingPlayback,
                    suggestion: watchSnapshot.suggestion.flatMap { ready.contains($0.task) ? $0 : nil },
                    headlinePending: !disablesAutomaticTasks && !ready.isEmpty && settledWatchLookup != lookup,
                    resumesByID: watchSnapshot.resumesByID,
                    nextBySeries: watchSnapshot.nextBySeries,
                    positionStatus: watchPositionStatus,
                    retryPositions: retryWatchPositions,
                    manage: { selectTab(.manage, from: selected, in: workspace) },
                    play: { startPlayback($0, vm: vm, start: .watchFile($1), requiresNative3D: native3DOnly) },
                    continueWatching: { startPlayback($0.task, vm: vm, start: WatchStart($0), requiresNative3D: native3DOnly) }
                )
                .refreshable {
                    await reloadDownloads(vm).value
                    #if os(visionOS)
                    if workspace.watchesNative3DOnly { workspace.native3D.invalidate() }
                    #endif
                }
                #if os(visionOS)
                .task(id: native3DLookup(ready)) {
                    guard !disablesAutomaticTasks, let lookup = native3DLookup(ready) else { return }
                    await workspace.native3D.scan(lookup.copies) { await DownloadNative3DProbe.inspect($0) }
                }
                #endif
                .task(id: lookup) {
                    guard !disablesAutomaticTasks else { return }
                    await refreshWatchSuggestion(lookup, vm: vm)
                }
            } else if useObsidianGlass {
                obsidianContent(vm)
            } else {
                content(vm)
            }
        }
        .onAppear {
            workspace.selectInitialTab(readyCount: readyCount)
        }
    }

    private var native3DOnly: Bool {
        #if os(visionOS)
        appState.downloadsBrowseWorkspace.watchesNative3DOnly
        #else
        false
        #endif
    }

    #if os(visionOS)
    private struct Native3DLookup: Equatable {
        let copies: [DownloadNative3DCopy]
        let refresh: UInt64
    }

    private func native3DLookup(_ tasks: [DownloadTask]) -> Native3DLookup? {
        guard native3DOnly, !appState.isResettingAllData else { return nil }
        return .init(copies: tasks.compactMap(DownloadNative3DCopy.init),
                     refresh: appState.downloadsBrowseWorkspace.native3D.refreshRevision)
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runQANative3DCollection(_ vm: DownloadsViewModel) async {
        guard FunctionalSimulatorQA.isEnabled,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietStereoLibraryQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_NATIVE_3D_DOWNLOADS"] == "1" else { return }
        let workspace = appState.downloadsBrowseWorkspace
        let markers = URL.documentsDirectory.appendingPathComponent("QA", isDirectory: true)
        func waitFor(_ name: String) async -> Bool {
            for _ in 0..<600 {
                guard !Task.isCancelled, workspace.selectedTab != .manage else { return false }
                if FileManager.default.fileExists(atPath: markers.appendingPathComponent(name).path) { return true }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
            return false
        }
        func returnToAll() async {
            guard await waitFor("show-all-downloads") else { return }
            workspace.selectNative3D(false)
            PlaybackTrace.emit("QA download collection returned to all")
            guard await waitFor("find-ordinary-download") else { return }
            workspace.updateWatchSearch("River Crossing")
            PlaybackTrace.emit("QA download collection searched all")
        }
        if workspace.watchesNative3DOnly {
            await returnToAll()
            return
        }
        guard await waitFor("show-native-3d-downloads") else { return }
        workspace.selectNative3D(true)
        guard await waitFor("play-native-3d-download") else { return }
        let found = workspace.native3D.snapshot.matches
        guard workspace.watchesNative3DOnly, !workspace.native3D.snapshot.isChecking,
              found.count == 1, let task = vm.tasks.first(where: {
                  DownloadNative3DCopy($0).map(found.contains) == true
              }) else { return }
        PlaybackTrace.emit("QA download collection opening verified copy")
        await startPlayback(task, vm: vm, start: .watchFile(.play), requiresNative3D: true)?.value
        // The originating Downloads view can stay mounted behind the player.
        // Handle its return as well as a recreated browser's task above.
        await returnToAll()
    }
    #endif
    #endif

    private func selectTab(_ tab: DownloadsWorkspaceTab, from current: DownloadsWorkspaceTab,
                           in workspace: DownloadsBrowseWorkspace) {
        guard tab != current else { return }
        playbackPreparation.cancel()
        workspace.selectedTab = tab
    }

    @ViewBuilder
    private func obsidianContent(_ vm: DownloadsViewModel) -> some View {
        switch errorSurfaceMode(for: vm) {
        case .rootError:
            if let error = vm.rootError {
                obsidianStateSurface(
                    icon: "exclamationmark.triangle",
                    title: error.errorDescription ?? "Downloads couldn’t load right now.",
                    message: error.recoverySuggestion,
                    tint: VPColor.warning,
                    actionTitle: "Retry"
                ) { retryRootLoad(vm) }
            }
        case .inlineError, .none:
            if vm.groups.isEmpty {
                obsidianStateSurface(
                    icon: "arrow.down.circle",
                    title: "Your movies, ready to go",
                    message: "Download a movie or episode from its source list to watch it offline.",
                    tint: VPColor.info,
                    actionTitle: "Browse Home"
                ) { appState.selectedTab = .discover }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DownloadsLayoutPolicy.verticalSectionSpacing) {
                        if case .inlineError = errorSurfaceMode(for: vm), let error = vm.rootError {
                            obsidianInlineErrorBanner(error, vm: vm)
                        }

                        if !vm.attentionGroups.isEmpty {
                            VStack(alignment: .leading, spacing: DownloadsLayoutPolicy.verticalSectionSpacing) {
                                downloadsSectionHeader("Needs Attention", systemImage: "exclamationmark.circle.fill", count: vm.attentionGroups.count, tint: VPColor.warning)
                                LazyVStack(spacing: DownloadsLayoutPolicy.groupSpacing) {
                                    ForEach(vm.attentionGroups) { obsidianGroupCard($0, vm: vm) }
                                }
                            }
                        }

                        downloadsSummaryCard(vm)

                        if !vm.activeGroups.isEmpty {
                            downloadsSectionHeader("Active", systemImage: "arrow.down.circle.fill", count: vm.activeTaskCount)
                            LazyVStack(spacing: DownloadsLayoutPolicy.groupSpacing) {
                                ForEach(vm.activeGroups) { obsidianGroupCard($0, vm: vm) }
                            }
                        }

                        if !vm.pausedGroups.isEmpty {
                            downloadsSectionHeader("Paused", systemImage: "pause.circle.fill", count: vm.pausedTaskCount)
                            Text("Resume when you’re ready. Some sources restart the transfer, including refreshed streaming links.")
                                .font(VPFont.caption)
                                .foregroundStyle(VPColor.textSecondary)
                            LazyVStack(spacing: DownloadsLayoutPolicy.groupSpacing) {
                                ForEach(vm.pausedGroups) { obsidianGroupCard($0, vm: vm) }
                            }
                        }

                        if !vm.completedGroups.isEmpty {
                            VStack(alignment: .leading, spacing: DownloadsLayoutPolicy.verticalSectionSpacing) {
                                downloadsSectionHeader("Downloaded", systemImage: "checkmark.circle.fill", count: vm.completedGroups.count)
                                LazyVStack(spacing: DownloadsLayoutPolicy.groupSpacing) {
                                    ForEach(vm.completedGroups) { obsidianGroupCard($0, vm: vm) }
                                }
                            }
                            .padding(.top, DownloadsLayoutPolicy.completedSectionTopPadding)
                        }
                    }
                    .padding(.horizontal, VPSpace.roomy)
                    .padding(.bottom, DownloadsLayoutPolicy.bottomContentPadding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .safeAreaInset(edge: .bottom) {
                    VPBottomViewportScrim(height: DownloadsLayoutPolicy.bottomViewportInset)
                }
                .refreshable { await reloadDownloads(vm).value }
            }
        }
    }

    private func downloadTabs(_ selected: DownloadsWorkspaceTab, in workspace: DownloadsBrowseWorkspace) -> some View {
        HStack(spacing: VPSpace.tight) {
            ForEach(DownloadsWorkspaceTab.allCases, id: \.self) { option in
                Button { selectTab(option, from: selected, in: workspace) } label: {
                    Label(option.rawValue, systemImage: option.icon)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: selected == option ? .selected : .tertiary))
                .accessibilityAddTraits(selected == option ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Downloads sections")
    }

    // MARK: Summary + sections + menu

    private func downloadsSummaryCard(_ vm: DownloadsViewModel) -> some View {
        DownloadsStorageInspector(
            request: DownloadStorageRequest(directory: appState.managedDownloadsDirectory, tasks: vm.tasks),
            preview: storageSnapshot,
            allowsReading: !disablesAutomaticTasks
        )
    }

    private func downloadsSectionHeader(_ title: String, systemImage: String, count: Int,
                                        tint gradient: Color = VPColor.info) -> some View {
        return HStack(spacing: VPSpace.snug) {
            ZStack {
                Circle().fill(gradient).opacity(0.16)
                Circle().strokeBorder(gradient, lineWidth: 1).opacity(0.55)
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(gradient)
            }
            .frame(width: 40, height: 40)
            // Decorative: VoiceOver read the symbol's name ("Selected" for the checkmark).
            .accessibilityHidden(true)
            // The system's Title 3 is the 19 points this heading had, and grows with the viewer's text size.
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(VPColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            VPBadge(text: "\(count)").accessibilityLabel("\(count) \(title)")
            Spacer(minLength: 0)
        }
    }

    private func downloadsMenu(_ vm: DownloadsViewModel) -> some View {
        Menu {
            Picker("Sort by", selection: Binding(get: { vm.sortOption }, set: { vm.sortOption = $0 })) {
                ForEach(DownloadSortOption.allCases) { option in
                    Label(option.label, systemImage: option.systemImage).tag(option)
                }
            }
            Divider()
            if vm.hasFailedTasks {
                Button { Task { await vm.retryAllFailed() } } label: {
                    Label("Retry All Failed", systemImage: "arrow.clockwise")
                }
            }
            if vm.hasActiveTasks {
                Button { Task { await vm.pauseAllActive() } } label: {
                    Label("Pause All Active", systemImage: "pause")
                }
                Button(role: .destructive) { Task { await vm.cancelAllActive() } } label: {
                    Label("Cancel All Active", systemImage: "xmark")
                }
            }
            if vm.pausedTaskCount > 0 {
                Button { Task { await vm.resumeAllPaused() } } label: {
                    Label("Resume All Paused", systemImage: "play")
                }
            }
            if vm.hasCompletedTasks {
                Button {
                    completedClearReview = vm.reviewCompletedDownloads()
                } label: {
                    Label("Review Completed Downloads", systemImage: "trash")
                }
                .disabled(vm.isClearingCompleted)
            }
        } label: {
            downloadsCompactIconLabel("ellipsis", tint: VPColor.textSecondary)
        }
        // The label already supplies the circular glass surface. Keeping the
        // platform Menu button chrome would wrap it in a second wide capsule
        // when focused, producing the visibly bloated double-button artifact.
        .buttonStyle(.plain)
        .accessibilityLabel("Downloads options")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func obsidianStateSurface(
        icon: String,
        title: String,
        message: String?,
        tint: Color,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack {
            Spacer()
            VPStateCard(systemImage: icon, title: title, message: message, tint: tint, actionTitle: actionTitle, action: action)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(VPSpace.roomy)
    }

    private func obsidianInlineErrorBanner(_ error: AppError, vm: DownloadsViewModel) -> some View {
        HStack(spacing: VPSpace.snug) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(VPColor.warning)
                .accessibilityHidden(true)
            Text(error.errorDescription ?? "Couldn’t refresh downloads.")
                .font(VPFont.bodyEmphasis)
                .foregroundStyle(VPColor.textPrimary)
            Spacer(minLength: VPSpace.snug)
            Button { retryRootLoad(vm) } label: {
                Label("Retry", systemImage: "arrow.clockwise")
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
        }
        .padding(VPSpace.normal)
        .glassSurface(.rest, cornerRadius: VPRadius.control)
    }

    private func obsidianGroupCard(_ group: DownloadMediaGroup, vm: DownloadsViewModel) -> some View {
        VPCard(elevation: .raised, padding: VPSpace.tight) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: VPSpace.normal) {
                    SecureAsyncArtworkImage(url: group.posterURL, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(2 / 3, contentMode: .fill)
                        case .empty:
                            posterPlaceholder(for: group)
                        default:
                            posterPlaceholder(for: group)
                        }
                    }
                    .frame(
                        width: DownloadsLayoutPolicy.groupPosterWidth,
                        height: DownloadsLayoutPolicy.groupPosterHeight
                    )
                    .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous)
                            .strokeBorder(.white.opacity(0.10), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.32), radius: 8, y: 4)

                    VStack(alignment: .leading, spacing: VPSpace.tight) {
                        Text(group.mediaTitle.isEmpty ? "Unknown Title" : group.mediaTitle)
                            .font(VPFont.title2)
                            .foregroundStyle(VPColor.textPrimary)
                            .lineLimit(2)
                        HStack(spacing: VPSpace.tight) {
                            VPBadge(
                                text: group.mediaType == "series" ? "Series" : "Movie",
                                tint: VPColor.textSecondary
                            )
                            if let quality = group.tasks.first.flatMap({ downloadQuality(from: $0.fileName) }) {
                                VPBadge(text: quality, tint: VPColor.info)
                            }
                            if group.totalCount > 1 {
                                Text("\(group.completedCount)/\(group.totalCount) downloaded")
                                    .font(VPFont.caption)
                                    .foregroundStyle(VPColor.textSecondary)
                            }
                        }
                        if group.hasActiveDownloads && group.totalCount > 1 {
                            VPProgressBar(
                                value: group.overallProgress,
                                height: 8,
                                label: "\(Int((group.overallProgress * 100).rounded()))%",
                                tint: VPColor.info
                            )
                            .padding(.top, VPSpace.micro)
                        }
                    }

                    Spacer(minLength: VPSpace.tight)

                    if group.totalCount > 1 {
                        obsidianIconButton("trash", label: "Delete all downloads", tint: VPColor.danger) {
                            confirmDeleteMediaId = group.mediaId
                        }
                    }
                }
                .padding(DownloadsLayoutPolicy.groupHeaderPadding)

                Divider().overlay(VPColor.specularDim).padding(.horizontal, VPSpace.snug)

                ForEach(group.tasks, id: \.id) { task in
                    transferRow(task, vm: vm, groupTitle: group.mediaTitle)
                    if task.id != group.tasks.last?.id {
                        Divider().overlay(VPColor.specularDim).padding(.leading, VPSpace.snug)
                    }
                }
            }
        }
        .contextMenu {
            Button(role: .destructive) {
                confirmDeleteMediaId = group.mediaId
            } label: {
                Label("Delete \(group.mediaTitle)", systemImage: "trash")
            }
        }
        .confirmationDialog(
            "Delete Downloads?",
            isPresented: $confirmDeleteMediaId.presentation(for: group.mediaId),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                confirmDeleteMediaId = nil
                Task { await vm.removeAll(mediaId: group.mediaId) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently delete all downloaded files for \"\(group.mediaTitle)\" from storage.")
        }
    }

    private func obsidianIconButton(
        _ systemName: String,
        label: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            downloadsCompactIconLabel(systemName, tint: tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func downloadsCompactIconLabel(_ systemName: String, tint: Color) -> some View {
        VPCompactGlassIconLabel(
            systemName: systemName,
            tint: tint,
            visualDiameter: DownloadsLayoutPolicy.compactIconVisualSize,
            minimumHitTargetDiameter: DownloadsLayoutPolicy.compactIconHitTargetSize
        )
    }

    @ViewBuilder
    private func content(_ vm: DownloadsViewModel) -> some View {
        switch errorSurfaceMode(for: vm) {
        case .rootError:
            if let error = vm.rootError {
                downloadsErrorState(error, vm: vm)
            }
        case .inlineError, .none:
            if vm.groups.isEmpty {
                downloadsEmptyState
            } else {
                VStack(spacing: 12) {
                    if case .inlineError = errorSurfaceMode(for: vm), let error = vm.rootError {
                        downloadsInlineErrorBanner(error, vm: vm)
                            .padding(.horizontal, 24)
                            .padding(.top, 16)
                    }

                    ScrollView {
                        LazyVStack(spacing: 24) {
                            downloadsSummaryCard(vm)
                            ForEach(vm.sortedGroups) { group in
                                mediaGroupCard(group, vm: vm)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 104)
                    }
                    .refreshable { await reloadDownloads(vm).value }
                }
            }
        }
    }

    private func retryRootLoad(_ vm: DownloadsViewModel) {
        reloadDownloads(vm)
    }

    @discardableResult
    private func reloadDownloads(_ vm: DownloadsViewModel) -> Task<Void, Never> {
        downloadRefresh.request {
            await vm.load()
            guard !Task.isCancelled else { return }
            await performQADownloadActionIfNeeded(vm)
        }
    }

    private func downloadsInlineErrorBanner(_ error: AppError, vm: DownloadsViewModel) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AppErrorInlineView(error: error)

            Spacer(minLength: 12)

            Button {
                retryRootLoad(vm)
            } label: {
                GlassTag(text: "Retry", tintColor: .white.opacity(0.16), symbol: "arrow.clockwise")
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
    }

    private func downloadsErrorState(_ error: AppError, vm: DownloadsViewModel) -> some View {
        ScrollView {
            VStack(spacing: 18) {
                CinematicStateCard(
                    accent: .orange,
                    artworkName: "genre-art-deep",
                    minHeight: 250
                ) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 52, height: 52)
                                .background(Color.orange.opacity(0.28), in: Circle())
                                .overlay {
                                    Circle()
                                        .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                                }

                            VStack(alignment: .leading, spacing: 6) {
                                GlassTag(text: "Downloads unavailable", tintColor: .orange.opacity(0.24), symbol: "wifi.exclamationmark")
                                Text(error.errorDescription ?? "Downloads couldn’t load right now.")
                                    .font(.title3.weight(.semibold))
                                if let suggestion = error.recoverySuggestion {
                                    Text(suggestion)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            Spacer(minLength: 0)
                        }

                        FlowLayout(spacing: 10) {
                            SpatialButton(title: "Retry", icon: "arrow.clockwise", tint: .orange) {
                                retryRootLoad(vm)
                            }

                            Button {
                                appState.selectedTab = .discover
                            } label: {
                                GlassTag(text: "Browse Home", tintColor: .white.opacity(0.18), symbol: "sparkles")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 12)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .refreshable {
            await vm.load()
        }
    }

    private func mediaGroupCard(_ group: DownloadMediaGroup, vm: DownloadsViewModel) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Banner header with poster
            HStack(spacing: 16) {
                // Poster thumbnail
                SecureAsyncArtworkImage(url: group.posterURL, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(2 / 3, contentMode: .fill)
                    case .failure:
                        posterPlaceholder(for: group)
                    case .empty:
                        posterPlaceholder(for: group)
                    @unknown default:
                        posterPlaceholder(for: group)
                    }
                }
                .frame(width: 60, height: 90)
                .clipShape(RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(group.mediaTitle.isEmpty ? "Unknown Title" : group.mediaTitle)
                        .font(.headline)
                        .lineLimit(2)

                    HStack(spacing: 8) {
                        GlassTag(
                            text: group.mediaType == "series" ? "Series" : "Movie",
                            tintColor: group.mediaType == "series" ? .blue : .purple
                        )
                        Text("\(group.completedCount)/\(group.totalCount) downloaded")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if group.hasActiveDownloads {
                        GlassProgressBar(
                            progress: group.overallProgress,
                            tint: .blue
                        )
                    }
                }

                Spacer()

                // Delete all button for this media group
                Button(role: .destructive) {
                    confirmDeleteMediaId = group.mediaId
                } label: {
                    downloadsCompactIconLabel("trash", tint: .red)
                }
                .buttonStyle(.plain)
                .help("Delete all downloads for this title")
                .accessibilityLabel("Delete all downloads for this title")
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
                .confirmationDialog(
                    "Delete All Downloads?",
                    isPresented: $confirmDeleteMediaId.presentation(for: group.mediaId),
                    titleVisibility: .visible
                ) {
                    Button("Delete All", role: .destructive) {
                        Task { await vm.removeAll(mediaId: group.mediaId) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This will permanently delete all downloaded files for \"\(group.mediaTitle)\" from storage.")
                }
            }
            .padding(16)

            Divider()
                .padding(.horizontal, 16)

            // Individual download rows
            VStack(spacing: 0) {
                ForEach(group.tasks, id: \.id) { task in
                    transferRow(task, vm: vm, groupTitle: group.mediaTitle)
                    if task.id != group.tasks.last?.id {
                        Divider()
                            .padding(.horizontal, 16)
                    }
                }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
        #if os(visionOS)
        .hoverEffect(.lift)
        #endif
    }

    private func transferRow(_ task: DownloadTask, vm: DownloadsViewModel, groupTitle: String) -> some View {
        let presentation = DownloadTransferPresentation(task: task, groupTitle: groupTitle)
        let sizeLabel: String?
        if presentation.primaryAction == .play, let bytes = task.expectedPlaybackBytes, bytes > 0 {
            sizeLabel = formatBytes(bytes)
        } else {
            sizeLabel = nil
        }

        return DownloadTransferRow(
            presentation: presentation,
            progressLabel: presentation.showsTransferProgress ? progressText(for: task, progress: presentation.progress, vm: vm) : "",
            sizeLabel: sizeLabel,
            statusTint: badgeTint(for: task.status),
            progressTint: statusColor(for: task.status),
            pending: vm.pendingTaskIDs.contains(task.id),
            preparingPlayback: preparingPlayback
        ) { action in
            switch action {
            case .play: startPlayback(task, vm: vm)
            case .checkFile: Task { await vm.checkFile(task) }
            case .pause: Task { await vm.pause(task) }
            case .resume: Task { await vm.resume(task) }
            case .retry: Task { await vm.retry(task) }
            case .cancel: Task { await vm.cancel(task) }
            case .delete: confirmDeleteTaskID = task.id
            }
        }
        .confirmationDialog(
            "Delete Download?",
            isPresented: $confirmDeleteTaskID.presentation(for: task.id),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                confirmDeleteTaskID = nil
                Task { await vm.remove(task) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the download for \(task.fileName).")
        }
    }

    private struct WatchSuggestionLookup: Equatable {
        let ready: [DownloadTask]
        let revision: UInt64
    }

    private func refreshWatchSuggestion(_ lookup: WatchSuggestionLookup, vm: DownloadsViewModel) async {
        #if !os(macOS)
        let generation = appState.dataMutationGeneration
        let ready = lookup.ready
        func ownsRefresh() -> Bool {
            !Task.isCancelled && !appState.isResettingAllData
                && generation == appState.dataMutationGeneration && lookup.revision == watchHistoryRevision
        }
        guard ownsRefresh() else { return }
        let snapshot: DownloadWatchPlaybackSnapshot
        do {
            snapshot = ready.isEmpty ? .init() : try await appState.downloadWatchPlaybackSnapshot(in: ready)
        } catch is CancellationError {
            return
        } catch {
            guard ownsRefresh() else { return }
            // A failed read can't erase the last checked positions. Tapping
            // one still revalidates the selected copy and checkpoint.
            watchPositionStatus = .unavailable
            settledWatchLookup = lookup
            return
        }
        guard ownsRefresh() else { return }
        watchSnapshot = snapshot
        watchPositionStatus = .current
        settledWatchLookup = lookup
        #if DEBUG && targetEnvironment(simulator)
        if QARuntimeOptions.isEnabled, !didPerformQADownloadAction, let candidate = snapshot.suggestion {
            switch (candidate, QARuntimeOptions.downloadAction) {
            case (.resume(let item), .resumeDownload):
                PlaybackTrace.log.log("PBTRACE QA downloadable resume card time=\(item.time, privacy: .public)")
            case (.playNext(let item), .playNextDownload):
                PlaybackTrace.emit("QA downloadable Play Next card episode=\(item.episode.shortLabel)")
            default: return
            }
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard ownsRefresh(), appState.claimQADownloadAction() else { return }
            didPerformQADownloadAction = true
            await startPlayback(candidate.task, vm: vm, start: WatchStart(candidate))?.value
        }
        #endif
        #endif
    }

    private func retryWatchPositions() {
        guard watchPositionStatus == .unavailable, !appState.isResettingAllData else { return }
        watchPositionStatus = .retrying
        watchHistoryRevision &+= 1
    }

    @discardableResult
    private func startPlayback(_ task: DownloadTask, vm: DownloadsViewModel, start: WatchStart = .watchFile(.play),
                               requiresNative3D: Bool = false) -> Task<Void, Never>? {
        guard !Task.isCancelled, !appState.isResettingAllData, !preparingPlayback else { return nil }
        let title: String
        if case .watchFile(.openEpisode(let episode)) = start,
           let label = PlayerEpisodeDisplayPolicy.label(season: episode.season, episode: episode.episode, title: nil) {
            title = task.mediaTitle.isEmpty ? label : "\(task.mediaTitle) · \(label)"
        } else {
            title = task.episodeId != nil && !task.mediaTitle.isEmpty
                ? "\(task.mediaTitle) · \(task.displayTitle)" : task.displayTitle
        }
        return playbackPreparation.start(title: title, dataGeneration: appState.dataMutationGeneration) { attempt in
            await playDownload(task, vm: vm, start: start, attempt: attempt, requiresNative3D: requiresNative3D)
        }
    }

    private func playDownload(_ task: DownloadTask, vm: DownloadsViewModel, start: WatchStart,
                              attempt: DownloadPlaybackPreparation.Attempt, requiresNative3D: Bool) async {
        func ownsLaunch() -> Bool {
            !Task.isCancelled && !appState.isResettingAllData
                && playbackPreparation.owns(attempt, dataGeneration: appState.dataMutationGeneration)
        }
        guard ownsLaunch() else { return }
        #if !os(macOS)
        let fence: ResumeHistoryCommitFence?
        if case .watchFile(.startOver) = start { fence = nil }
        else { fence = ResumeHistoryCommitFence() }
        watchPlaybackFence = fence
        defer {
            if watchPlaybackFence === fence { watchPlaybackFence = nil }
        }
        func requireCurrentWatchPosition() throws {
            if let fence, !fence.isConfirmed { throw DownloadWatchPlaybackError.checkpointUnavailable }
        }
        #endif
        do {
            #if os(visionOS)
            let native3D: DownloadNative3DProof?
            if requiresNative3D {
                let current = try await vm.playableDownload(id: task.id)
                guard ownsLaunch() else { return }
                guard let current, DownloadWatchCatalog.isSameCopy(task, current),
                      let copy = DownloadNative3DCopy(current) else { throw DownloadWatchPlaybackError.copyChanged }
                let inspection = await DownloadNative3DProbe.inspectForPlayback(copy)
                guard ownsLaunch() else { return }
                guard let proof = inspection.proof else {
                    playbackValidationMessage = "This file is no longer verified as native 3D. Check it in All Downloads."
                    appState.downloadsBrowseWorkspace.native3D.invalidate()
                    return
                }
                native3D = proof
            } else {
                native3D = nil
            }
            #endif
            #if !os(macOS)
            if case .watchFile(let action) = start {
                // Manage and Watch both play the tapped local copy. A plain
                // Play cannot borrow a title bookmark from another edition.
                let request = try await appState.prepareDownloadWatchPlayback(task, action: action, ownsSelection: ownsLaunch,
                    historyCommitFence: fence)
                guard ownsLaunch() else { return }
                if QARuntimeOptions.isEnabled, case let .resume(time) = request.initialDownloadedStart {
                    PlaybackTrace.log.log("PBTRACE QA downloaded resume opened time=\(time, privacy: .public)")
                }
                #if DEBUG && targetEnvironment(simulator)
                if FunctionalSimulatorQA.isEnabled {
                    PlaybackTrace.emit("QA download handoff downloadsOnly=\(request.playbackScope == .downloadsOnly) online=\(request.playbackScope.allowsOnlineFeatures)")
                }
                #endif
                try requireCurrentWatchPosition()
                #if os(visionOS)
                try openPreparedDownload(native3D.map { try $0.apply(to: request) } ?? request)
                #else
                try openPreparedDownload(request)
                #endif
                return
            }
            #endif
            #if os(macOS)
            let current = try await vm.playableDownload(id: task.id)
            guard ownsLaunch() else { return }
            guard let current, DownloadWatchCatalog.isSameCopy(task, current) else { throw DownloadWatchPlaybackError.copyChanged }
            let request = try await appState.playerSessionForDownload(current)
            guard ownsLaunch() else { return }
            guard let request, PlayerStreamURLPolicy.isLaunchable(request.stream) else {
                throw DownloadWatchPlaybackError.copyChanged
            }
            vm.playFile(current)
            #else
            guard case .next(let item) = start else { return }
            guard DownloadWatchCatalog.isSameCopy(task, item.task) else { throw DownloadWatchPlaybackError.copyChanged }
            let checked = try await appState.prepareDownloadWatchNext(item, ownsSelection: ownsLaunch, historyCommitFence: fence)
            guard ownsLaunch() else { return }
            guard let checked else {
                playbackValidationMessage = "The next saved episode changed. Check the updated Downloads or choose an episode."
                watchSnapshot.invalidateNext(item)
                watchHistoryRevision &+= 1
                return
            }
            if QARuntimeOptions.isEnabled {
                PlaybackTrace.emit("QA downloaded Play Next opened episode=\(item.episode.shortLabel) scope=\(checked.playbackScope)")
            }
            try requireCurrentWatchPosition()
            #if os(visionOS)
            try openPreparedDownload(native3D.map { try $0.apply(to: checked) } ?? checked)
            #else
            try openPreparedDownload(checked)
            #endif
            #endif
        } catch is CancellationError {
            return
        } catch let error as DownloadWatchPlaybackError {
            guard ownsLaunch() else { return }
            playbackValidationMessage = error.errorDescription
            switch error {
            case .copyChanged, .checkpointChanged:
                if case .next(let item) = start {
                    watchSnapshot.invalidateNext(item)
                } else {
                    watchSnapshot.resumesByID[task.id] = nil
                    if watchSnapshot.suggestion?.task.id == task.id { watchSnapshot.suggestion = nil }
                }
                if case .copyChanged = error,
                   let next = watchSnapshot.nextBySeries[task.mediaId], DownloadWatchCatalog.isSameCopy(next.task, task) {
                    watchSnapshot.invalidateNext(next)
                }
                #if os(visionOS)
                if case .copyChanged = error, requiresNative3D { appState.downloadsBrowseWorkspace.native3D.invalidate() }
                #endif
                watchHistoryRevision &+= 1
                if case .copyChanged = error { await vm.load() }
            case .checkpointUnavailable:
                watchPositionStatus = .unavailable
            default: break
            }
        } catch {
            guard ownsLaunch() else { return }
            playbackValidationMessage = "The download couldn’t be checked. Try again in a moment."
        }
    }

    private func openPreparedDownload(_ request: PlayerSessionRequest) throws {
        guard appState.activePlayerSession == nil, !appState.isPlayerSessionClosing(nil) else {
            throw DownloadWatchPlaybackError.playerBusy
        }
        appState.beginEmbeddedPlayerSession(request)
        presentPlayerWindow(request)
    }

    @MainActor
    private func performQADownloadActionIfNeeded(_ vm: DownloadsViewModel) async {
        guard QARuntimeOptions.isEnabled else { return }
        guard !didPerformQADownloadAction else { return }
        guard let action = QARuntimeOptions.downloadAction else { return }

        switch action {
        case .enqueueControlledSample:
            #if DEBUG && targetEnvironment(simulator)
            guard let stream = DownloadTransferSimulatorQA.stream(), appState.claimQADownloadAction() else { return }
            didPerformQADownloadAction = true
            do {
                _ = try await appState.downloadManager.enqueueDownload(
                    stream: stream,
                    mediaId: stream.recoveryContext == nil ? "qa-download-pause-direct" : "qa-download-pause-refreshed",
                    episodeId: nil, mediaTitle: "Download QA · Sparse HEVC")
                await vm.load()
            } catch {
                vm.rootError = AppError(error)
            }
            #else
            break
            #endif
        case .cancelFirstActive:
            guard let task = vm.tasks.first(where: { !$0.status.isTerminal }) else { return }
            guard appState.claimQADownloadAction() else { return }
            didPerformQADownloadAction = true
            await vm.cancel(task)
        case .retryFirstFailed:
            guard let task = vm.tasks.first(where: { $0.status == .failed || $0.status == .cancelled }) else { return }
            guard appState.claimQADownloadAction() else { return }
            didPerformQADownloadAction = true
            await vm.retry(task)
        case .removeFirst:
            guard let task = vm.tasks.first else { return }
            guard appState.claimQADownloadAction() else { return }
            didPerformQADownloadAction = true
            await vm.remove(task)
        case .removeFirstGroup:
            guard let group = vm.groups.first else { return }
            guard appState.claimQADownloadAction() else { return }
            didPerformQADownloadAction = true
            await vm.removeAll(mediaId: group.mediaId)
        case .playFirstCompleted:
            guard let task = vm.tasks.first(where: { $0.status == .completed }) else { return }
            guard appState.claimQADownloadAction() else { return }
            didPerformQADownloadAction = true
            await startPlayback(task, vm: vm)?.value
        case .resumeDownload, .playNextDownload:
            break // The Watch task waits for a real checkpoint and mounted card.
        }
    }

    private func statusColor(for status: DownloadStatus) -> Color {
        switch status {
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .orange
        case .downloading: return .blue
        case .resolving: return .purple
        case .queued: return .secondary
        case .paused: return .secondary
        }
    }

    /// The brand accent is red, the same as a failure, so a healthy transfer
    /// uses the blue of its own progress bar.
    private func badgeTint(for status: DownloadStatus) -> Color {
        status == .downloading ? VPColor.info : statusColor(for: status)
    }

    private func progressText(for task: DownloadTask, progress: Double, vm: DownloadsViewModel) -> String {
        let pct = Int((progress * 100).rounded())

        if let total = task.totalBytes, total > 0 {
            let written = formatBytes(task.bytesWritten)
            let totalText = formatBytes(total)
            var text = "\(pct)% \u{2022} \(written) / \(totalText)"
            if let eta = downloadETA(for: task, vm: vm) {
                text += " \u{2022} \(eta)"
            }
            return text
        }

        if task.bytesWritten > 0 {
            return "\(pct)% \u{2022} \(formatBytes(task.bytesWritten))"
        }

        return "\(pct)%"
    }

    /// Real quality label parsed from the actual downloaded file name (e.g. "…2160p…" -> "4K").
    private func downloadQuality(from fileName: String) -> String? {
        let lower = fileName.lowercased()
        if lower.contains("2160p") || lower.contains("4k") || lower.contains("uhd") { return "4K" }
        if lower.contains("1080p") { return "1080p" }
        if lower.contains("720p") { return "720p" }
        if lower.contains("480p") { return "480p" }
        return nil
    }

    /// Recent observed progress excludes time spent queued, paused or in a prior app lifetime.
    private func downloadETA(for task: DownloadTask, vm: DownloadsViewModel) -> String? {
        guard let remaining = vm.estimatedTimeRemaining(for: task) else { return nil }
        let secs = Int(remaining.rounded())
        if secs < 60 { return "~\(secs)s left" }
        if secs < 3600 { return "~\(Int((Double(secs) / 60).rounded()))m left" }
        return "~\(String(format: "%.1f", Double(secs) / 3600))h left"
    }

    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB, .useGB]
        formatter.countStyle = .file
        // Emit "0 MB" rather than the spelled-out "Zero KB" (reads like debug text) for
        // zero/just-started downloads, keeping both sides of "x / y" numeric.
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    private func formatBytes(_ bytes: Int64) -> String {
        Self.byteFormatter.string(fromByteCount: bytes)
    }

    private var downloadsEmptyState: some View {
        ScrollView {
            VStack(spacing: 18) {
                CinematicStateCard(
                    accent: .blue,
                    artworkName: "genre-art-classics",
                    minHeight: 250
                ) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .top, spacing: 14) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 52, height: 52)
                                .background(Color.blue.opacity(0.28), in: Circle())
                                .overlay {
                                    Circle()
                                        .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                                }

                            VStack(alignment: .leading, spacing: 6) {
                                GlassTag(text: "Ready when you are", tintColor: .blue.opacity(0.22), symbol: "sparkles")
                                Text("Build your offline shelf")
                                    .font(.title2.weight(.semibold))
                                Text("Downloaded movies and episodes show up here with progress, retry controls, and one-tap playback. Choose a title on Home, then download the version you want to keep.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            Spacer(minLength: 0)
                        }

                        FlowLayout(spacing: 10) {
                            SpatialButton(title: "Browse Home", icon: "sparkles", tint: .vpRed) {
                                appState.selectedTab = .discover
                            }

                            Button {
                                appState.selectedTab = .search
                            } label: {
                                GlassTag(text: "Search / AI picks", tintColor: .white.opacity(0.18), symbol: "magnifyingglass")
                            }
                            .buttonStyle(.plain)

                            Button {
                                appState.selectedTab = .library
                            } label: {
                                GlassTag(text: "Check Library", tintColor: .white.opacity(0.18), symbol: "books.vertical")
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.top, 12)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func posterPlaceholder(for group: DownloadMediaGroup) -> some View {
        ArtworkFallbackPosterView(
            title: group.mediaTitle.isEmpty ? "Download" : group.mediaTitle,
            type: group.mediaType == "series" ? .series : .movie,
            compact: true
        )
    }
}
