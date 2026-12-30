import Combine
import SwiftUI

struct YAWFResumeRecoveryActions: View {
    let requiresSavedPositionRefresh: Bool
    let isScopedResume: Bool
    let onCheckAgain: () -> Void
    let onRefresh: () -> Void

    var body: some View {
        if requiresSavedPositionRefresh {
            Button("Refresh Saved Position", systemImage: "clock.arrow.circlepath", action: onRefresh)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("library.yawfHistory.refreshPosition")
        } else {
            Button("Check Again", systemImage: "arrow.clockwise", action: onCheckAgain)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("library.yawfHistory.checkSources")
            Button(isScopedResume ? "Refresh Saved Position" : "Refresh History",
                   systemImage: "clock.arrow.circlepath", action: onRefresh)
                .buttonStyle(.bordered)
        }
    }
}

struct YAWFHistoryReadyVersions: View {
    let selection: YAWFHistoryResumeSources
    let start: PlayerResumeChoice
    let isOpening: Bool
    let openingSourceID: TorrentResult.ID?
    let changeStart: (PlayerResumeChoice) -> Void
    let choose: (TorrentResult) -> Void

    var body: some View {
        if !selection.choices.isEmpty {
            Text((start == .resume ? "Choose the same release. " : "") + (selection.canSaveProgress
                 ? "Closing can update this profile’s position unless Guest Mode is on."
                 : "This server does not support saving your new position."))
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            YAWFSavedStartChoice(start: start, isOpening: isOpening,
                identifier: "library.yawfHistory.changeStart", changeStart: changeStart)
        }
        YAWFReadyVersionsView(versions: selection.versions, action: start == .resume ? .resume : .play,
            isOpening: isOpening, openingSourceID: openingSourceID, choose: choose)
    }
}

struct YAWFHistoryCardPresentation {
    let entry: YAWFViewingHistory.Entry

    var artwork: ContinueWatchingArtworkPlan {
        let preview = entry.homePreview
        // This history payload has title art, not episode stills. Do not
        // borrow a downloaded frame or another profile's episode picture.
        return .init(still: nil, backdrop: preview.backdropURL, poster: preview.posterURL)
    }

    var remaining: Double? {
        guard !entry.completed, let duration = entry.duration, duration.isFinite,
              entry.position.isFinite, entry.position > 0, entry.position < duration else { return nil }
        return duration - entry.position
    }

    var progress: Double? {
        guard remaining != nil, let duration = entry.duration else { return nil }
        return entry.position / duration
    }

    var remainingLabel: String? { ContinueWatchingCardPolicy.remainingLabel(seconds: remaining) }
}

struct YAWFHistoryCard: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let entry: YAWFViewingHistory.Entry
    let onFindReadySources: () -> Void

    var body: some View {
        let presentation = YAWFHistoryCardPresentation(entry: entry)
        let plan = presentation.artwork
        return Group {
            if !textSize.isAccessibilitySize, plan.reservesPictureSlot(savedFrame: nil) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: VPSpace.normal) {
                        thumbnail(plan)
                        information(presentation).frame(idealWidth: 260)
                    }
                    .frame(minWidth: 440)
                    information(presentation)
                }
            } else {
                information(presentation)
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.contentPlane, in: .rect(cornerRadius: VPRadius.card))
        .glassStroke(cornerRadius: VPRadius.card)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.yawfHistory.card")
    }

    private func information(_ presentation: YAWFHistoryCardPresentation) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(entry.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                    if let detail = entry.detail { Text(detail) }
                    Text(entry.watchedAt, format: .dateTime.month(.abbreviated).day().year())
                }
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                    Text(entry.status)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(entry.canChooseResumeSource ? VPColor.textPrimary : VPColor.textSecondary)
                    if let remaining = presentation.remainingLabel {
                        Text(remaining).font(.subheadline).foregroundStyle(VPColor.textSecondary)
                    }
                }
                if let progress = presentation.progress {
                    GeometryReader { geometry in
                        Capsule().fill(.primary.opacity(0.14))
                            .overlay(alignment: .leading) {
                                Capsule().fill(VPColor.accent)
                                    .frame(width: geometry.size.width * progress)
                            }
                    }
                    .frame(maxWidth: 300)
                    .frame(height: 4)
                    .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
            if entry.canChooseResumeSource {
                Button("Find Ready Sources", systemImage: "play", action: onFindReadySources)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityHint("Choose a source for \(entry.title). \(entry.status).")
                    .accessibilityIdentifier("library.yawfHistory.findReadySources")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func thumbnail(_ plan: ContinueWatchingArtworkPlan) -> some View {
        ContinueWatchingArtwork(plan: plan, frame: nil, placeholder: {
            Image(systemName: entry.type == .series ? "tv" : "film")
                .foregroundStyle(VPColor.textSecondary)
        }, portrait: { image in
            image.resizable().scaledToFit()
                .clipShape(.rect(cornerRadius: 4))
                .padding(.vertical, 6)
        })
        .frame(width: 156, height: 88)
        .background(VPColor.void)
        .clipShape(.rect(cornerRadius: VPRadius.control))
        .accessibilityHidden(true)
    }
}

struct YAWFViewingHistoryView: View {
    @Environment(AppState.self) private var appState
    /// Set when a resume is ready, to close this page before the player opens.
    @State private var leave: VPLeaveRequest?
    private var presentPlayerWindow = PlayerWindowPresentation()
    @Environment(\.scenePhase) private var scenePhase
    @State private var history: YAWFViewingHistory?
    @State private var filter: YAWFViewingHistory.Filter = .all
    @State private var search = ""
    @State private var failure: String?
    @State private var reload = UUID()
    @State private var resumeEntry: YAWFViewingHistory.Entry?
    @State private var resumeSources: YAWFHistoryResumeSources?
    @State private var resumeStart: PlayerResumeChoice = .resume
    @State private var resumeFailure: String?
    @State private var requiresSavedPositionRefresh = false
    @State private var resumeOperation: Task<Void, Never>?
    @State private var showsViewingProfiles = false
    @State private var resumeTicket: UUID?
    @State private var openingSourceID: TorrentResult.ID?
    private let searchResume: YAWFExactSearchResume?
    private let resumeBackTitle: String
    private let ownsSearchResume: () -> Bool
    private let refreshSearchResume: () -> Void
    private let openSearchEpisodeDetails: (() -> Void)?
    #if DEBUG && targetEnvironment(simulator)
    private static var didExerciseResumeForQA = false
    #endif

    init(searchResume: YAWFExactSearchResume? = nil, ownsSearchResume: @escaping () -> Bool = { true },
         refreshSearchResume: @escaping () -> Void = {}, openSearchEpisodeDetails: (() -> Void)? = nil,
         resumeBackTitle: String = "Back to Search") {
        self.searchResume = searchResume
        self.ownsSearchResume = ownsSearchResume
        self.refreshSearchResume = refreshSearchResume
        self.openSearchEpisodeDetails = openSearchEpisodeDetails
        self.resumeBackTitle = resumeBackTitle
    }

    var body: some View {
        VPPageShell(title: searchResume == nil ? "YAWF Viewing History" : "Ready Sources",
                    suppressesBackgroundMaterial: true) {
            if searchResume == nil, let feedback = appState.yawfHistoryProgressFeedback {
                YAWFHistoryProgressNotice(feedback: feedback) { appState.yawfHistoryProgressFeedback = nil }
            }
            if let resumeEntry {
                readySources(for: resumeEntry)
            } else if searchResume == nil, let history {
                loaded(history)
            } else if let failure {
                ContentUnavailableView {
                    Label("Server history unavailable", systemImage: "clock.badge.exclamationmark")
                } description: {
                    Text(failure)
                } actions: {
                    Button("Retry", systemImage: "arrow.clockwise") { invalidate(preserveFilters: true) }
                        .disabled(appState.isResettingAllData)
                }
            } else {
                ProgressView(searchResume == nil ? "Checking the current server profile…" : "Checking ready sources…")
            }
        }
        .navigationTitle("")
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .navigation) { libraryBackButton }
            #else
            ToolbarItem(placement: .topBarLeading) { libraryBackButton }
            #endif
        }
        #if !os(macOS)
        .navigationBarBackButtonHidden()
        .modifier(VPBackGesture { dismiss in dismiss() })
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .background { VPLeavesPage(request: leave) }
        .navigationDestination(isPresented: $showsViewingProfiles) { YAWFViewingProfilesView() }
        .task(id: reload) { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in invalidate() }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in invalidate() }
        .onChange(of: appState.isResettingAllData) { _, _ in invalidate() }
        .onChange(of: appState.yawfHistoryProgressFeedback) { _, feedback in
            if searchResume == nil, (feedback == .saved || feedback == .conflict), resumeEntry == nil {
                invalidate(preserveFilters: true)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if searchResume != nil {
                if phase == .background { invalidate() }
            } else if phase != .inactive {
                invalidate(preserveFilters: true)
            }
        }
        .onDisappear { clearPresentation(preserveFilters: true) }
    }

    private var libraryBackButton: some View {
        VPDismissButton { dismiss in dismiss() } label: {
            Label(searchResume == nil ? "Back to Library" : resumeBackTitle, systemImage: "chevron.backward")
        }
            .buttonStyle(VPBarButtonStyle())
            .modifier(VPBackShortcut { dismiss in dismiss() })
            .accessibilityIdentifier("library.yawfHistory.back")
    }

    private func loaded(_ history: YAWFViewingHistory) -> some View {
        let revision = reload
        let rows = history.matching(search, filter: filter)
        return VStack(alignment: .leading, spacing: VPSpace.normal) {
            Label(history.identity.displayName, systemImage: "person.crop.circle")
                .font(VPFont.rowTitle)
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Server profile: \(history.identity.displayName)")
            Button {
                showsViewingProfiles = true
            } label: {
                Label("Switch Viewing Profile", systemImage: "person.2")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            searchControls

            if rows.isEmpty {
                ContentUnavailableView {
                    Label(history.entries.isEmpty ? "No server history yet" : "No matching entries", systemImage: "clock")
                } description: {
                    Text(history.entries.isEmpty ? "Watched titles saved to this profile will appear here."
                        : "Try another title or change the filter.")
                } actions: {
                    if !history.entries.isEmpty {
                        Button("Clear Filters") {
                            search = ""
                            filter = .all
                        }
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
                    ForEach(rows) { entry in
                        YAWFHistoryCard(entry: entry) {
                            guard canPublish(revision), self.history?.authority == history.authority else { return }
                            findSources(for: entry, authority: history.authority)
                        }
                        .limitArtworkDemandToScrollViewport()
                    }
                }
            }

            Text("Up to \(YAWFViewingHistory.limit) recent entries. Separate from history on this device.")
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            TextField("Search server history", text: $search, prompt: .fieldPrompt("Search server history"))
                .autocorrectionDisabled()
                .vpSettingsFieldSurface()
            HStack {
                VPPicker("Show", selection: $filter) {
                    ForEach(YAWFViewingHistory.Filter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.menu)
                Spacer(minLength: 8)
                Button {
                    invalidate(preserveFilters: true)
                } label: {
                    Label("Refresh History", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func readySources(for entry: YAWFViewingHistory.Entry) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            if searchResume == nil {
                Button("Back to History", systemImage: "chevron.backward", action: clearResume)
                    .buttonStyle(.bordered)
            }
            Text(entry.title).font(VPFont.title2).accessibilityAddTraits(.isHeader)
            if let detail = requiresSavedPositionRefresh ? entry.detail : entry.detail.map({ "\($0) · \(entry.status)" }) ?? entry.status {
                Text(detail).font(VPFont.body).foregroundStyle(VPColor.textSecondary)
            }
            if let openSearchEpisodeDetails {
                Button("Episode Details", systemImage: "list.bullet.rectangle") {
                    guard canPublish(reload), appState.activePlayerSession == nil else { return }
                    cancelResumeOperation()
                    openSearchEpisodeDetails()
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Open this episode without starting playback.")
            }
            if let resumeFailure {
                Label(resumeFailure, systemImage: "exclamationmark.circle")
                    .font(VPFont.body).fixedSize(horizontal: false, vertical: true)
            }
            if let resumeSources, let listing = resumeTicket {
                let start = resumeStart
                YAWFHistoryReadyVersions(selection: resumeSources, start: start,
                    isOpening: resumeOperation != nil, openingSourceID: openingSourceID, changeStart: { choice in
                        guard ownsReadyListing(listing, start: start) else { return }
                        resumeStart = choice
                        resumeFailure = nil
                    }, choose: { openSource($0, selection: resumeSources, listing: listing, start: start) })
            } else if resumeOperation != nil {
                ProgressView("Checking ready sources…")
            } else if resumeFailure == nil {
                ContentUnavailableView("No Ready Sources", systemImage: "play.slash",
                    description: Text("The server did not confirm an instant source. No download was started."))
            }
            if resumeOperation == nil, let authority = searchResume?.authority ?? history?.authority {
                YAWFResumeRecoveryActions(requiresSavedPositionRefresh: requiresSavedPositionRefresh,
                    isScopedResume: searchResume != nil, onCheckAgain: {
                        guard !requiresSavedPositionRefresh else { return }
                        findSources(for: entry, authority: authority)
                    }, onRefresh: { invalidate() })
            }
        }
    }

    private func findSources(for entry: YAWFViewingHistory.Entry, authority: YAWFHistoryAuthority) {
        guard entry.canChooseResumeSource, canPublish(reload), appState.activePlayerSession == nil else { return }
        clearResume()
        resumeEntry = entry
        beginResumeOperation { ticket in
            try await requireSearchResumePrivacy(ticket)
            let result: YAWFHistoryResumeSources
            if let searchResume {
                guard searchResume.entry == entry, searchResume.authority == authority else { throw CancellationError() }
                result = try await appState.yawfStreamClient.historyResumeSources(scoped: searchResume)
            } else {
                result = try await appState.yawfStreamClient.historyResumeSources(entry: entry, authority: authority)
            }
            try await requireSearchResumePrivacy(ticket)
            guard resumeTicket == ticket, canPublish(reload) else { return }
            resumeSources = result
        }
    }

    private func ownsReadyListing(_ listing: UUID, start: PlayerResumeChoice) -> Bool {
        resumeTicket == listing && resumeSources != nil && resumeStart == start && resumeOperation == nil
            && canPublish(reload) && appState.activePlayerSession == nil
    }

    private func openSource(_ source: TorrentResult, selection: YAWFHistoryResumeSources, listing: UUID,
                            start: PlayerResumeChoice) {
        guard ownsReadyListing(listing, start: start) else { return }
        openingSourceID = source.id
        beginResumeOperation { ticket in
            try await requireSearchResumePrivacy(ticket)
            let request = try await appState.yawfStreamClient.resolveHistoryResume(source, selection: selection, start: start)
            guard request.playbackScope.admits(request.stream), PlayerStreamURLPolicy.isLaunchable(request.stream) else {
                throw YAWFHistoryResumeError.sourceUnavailable
            }
            #if os(visionOS)
            let mode = PlayerPlaybackMode.resolved(try await appState.settingsManager.getString(key: SettingsKeys.playerPlaybackMode))
            guard PlayerEngineSelector().canOpenInWindow(request.stream, playbackMode: mode) else {
                throw PlayerEpisodeContinuationError.noReadySourceForPlaybackMode(mode)
            }
            #endif
            try await requireSearchResumePrivacy(ticket)
            guard resumeTicket == ticket, canPublish(reload), appState.activePlayerSession == nil else { return }
            // The ready grant belongs to the admitted player, not a button
            // that can be used again after Close. Keep the history route and
            // its filters visible when the hosted player releases the window.
            let openPlayer = {
                resetResumeSelection()
                appState.beginEmbeddedPlayerSession(request)
                presentPlayerWindow(request)
            }
            guard searchResume != nil else { openPlayer(); return }
            // This page closes first, then the session begins, then the player's window opens. A profile
            // switch or a reset since then stops it. The check cannot come after closing: that gives up
            // the search's claim on this page, which `canPublish` asks about. Refused, the page keeps its list.
            let revision = reload
            leave = VPLeaveRequest(allowed: { canPublish(revision) && appState.activePlayerSession == nil }, after: openPlayer)
        }
    }

    private func beginResumeOperation(_ perform: @escaping @MainActor (UUID) async throws -> Void) {
        let ticket = UUID()
        let revision = reload
        resumeTicket = ticket
        resumeFailure = nil
        resumeOperation = Task { @MainActor in
            defer {
                if resumeTicket == ticket { resumeOperation = nil; openingSourceID = nil }
            }
            do { try await perform(ticket) }
            catch is CancellationError {}
            catch {
                guard resumeTicket == ticket, canPublish(revision) else { return }
                if let error = error as? YAWFCatalogError {
                    if error == .connectionChanged || error == .sessionExpired || error == .accessDenied {
                        if searchResume == nil {
                            clearPresentation()
                            failure = error.localizedDescription
                        } else {
                            // The Search row itself belongs to this viewer.
                            // Retire it instead of showing the old timestamp
                            // behind a denied or reauthenticated sheet.
                            invalidate()
                        }
                    }
                } else if let error = error as? YAWFHistoryResumeError {
                    // Do not leave a "Ready now" button under a stale or denied result.
                    resumeSources = nil
                    resumeFailure = error.localizedDescription
                    requiresSavedPositionRefresh = error == .checkpointChanged
                } else {
                    resumeFailure = (error as? SourceFilterError)?.localizedDescription
                        ?? (error as? PlayerEpisodeContinuationError)?.localizedDescription
                        ?? "Could not open this title from the server. Try again."
                }
            }
        }
    }

    private func requireSearchResumePrivacy(_ ticket: UUID) async throws {
        guard let searchResume else { return }
        guard resumeTicket == ticket, canPublish(reload),
              try await appState.settingsManager.playbackTrackingAuthority() == searchResume.privacyAuthority,
              resumeTicket == ticket, canPublish(reload) else { throw CancellationError() }
    }

    private func clearResume() {
        cancelResumeOperation()
        resetResumeSelection()
    }

    private func cancelResumeOperation() {
        resumeOperation?.cancel()
        resumeOperation = nil
        resumeTicket = nil
        openingSourceID = nil
    }

    private func resetResumeSelection() {
        resumeEntry = nil
        resumeSources = nil
        resumeStart = .resume
        resumeFailure = nil
        requiresSavedPositionRefresh = false
    }

    @MainActor
    private func load() async {
        guard scenePhase != .background, !appState.isResettingAllData,
              !appState.isSwitchingYAWFViewingProfile else { return }
        let ticket = reload
        if let searchResume {
            guard canPublish(ticket) else { return }
            findSources(for: searchResume.entry, authority: searchResume.authority)
            return
        }
        do {
            let value = try await appState.yawfStreamClient.viewingHistory()
            guard canPublish(ticket) else { return }
            history = value
            #if DEBUG && targetEnvironment(simulator)
            await exerciseResumeForQA(history: value, revision: ticket)
            #endif
        } catch {
            guard canPublish(ticket) else { return }
            if let streamError = error as? YAWFStreamError, streamError == .notEnabled {
                failure = "Connect and enable YAWF Stream in Settings to view your server history."
            } else if let catalogError = error as? YAWFCatalogError {
                failure = catalogError.localizedDescription
            } else {
                failure = "Could not verify the saved server profile or load its history. Check the connection and try again."
            }
        }
    }

    private func canPublish(_ ticket: UUID) -> Bool {
        !Task.isCancelled && reload == ticket && scenePhase != .background && !appState.isResettingAllData
            && !appState.isSwitchingYAWFViewingProfile && (searchResume == nil || ownsSearchResume())
    }

    private func invalidate(preserveFilters: Bool = false) {
        clearPresentation(preserveFilters: preserveFilters)
        if searchResume != nil {
            refreshSearchResume()
            return
        }
        reload = UUID()
    }

    private func clearPresentation(preserveFilters: Bool = false) {
        clearResume()
        leave = nil
        history = nil
        failure = nil
        if !preserveFilters {
            search = ""
            filter = .all
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseResumeForQA(history: YAWFViewingHistory, revision: UUID) async {
        if FunctionalSimulatorQA.isEnabled, !Self.didExerciseResumeForQA,
           Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
           ProcessInfo.processInfo.environment["VPSTUDIO_QA_YAWF_PROFILES_ACTION"] != nil {
            Self.didExerciseResumeForQA = true
            try? await Task.sleep(for: .seconds(3))
            if canPublish(revision) { showsViewingProfiles = true }
            return
        }
        guard FunctionalSimulatorQA.isEnabled, !Self.didExerciseResumeForQA,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_YAWF_HISTORY_RESUME"],
              ["sources", "play"].contains(action),
              let row = history.entries.first(where: { $0.id.episode == "42-s2e3" && $0.canChooseResumeSource }) else { return }
        Self.didExerciseResumeForQA = true
        if ProcessInfo.processInfo.environment["VPSTUDIO_QA_YAWF_HISTORY_RETURN"] == "1" {
            search = row.title
            filter = .inProgress
        }
        try? await Task.sleep(for: .seconds(5))
        guard canPublish(revision) else { return }
        findSources(for: row, authority: history.authority)
        guard action == "play" else { return }
        await resumeOperation?.value
        try? await Task.sleep(for: .seconds(6))
        guard canPublish(revision), let selection = resumeSources, let listing = resumeTicket,
              let source = selection.choices.first else { return }
        openSource(source, selection: selection, listing: listing, start: .resume)
    }
    #endif
}

struct YAWFHistoryProgressNotice: View {
    let feedback: YAWFHistoryProgressFeedback
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: VPSpace.snug) {
            Label(feedback.message, systemImage: feedback.symbol)
                .font(VPFont.body)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if feedback != .saving {
                Button("Dismiss YAWF Progress Notice", systemImage: "xmark", action: onDismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
            }
        }
        .padding(VPSpace.normal)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.card))
    }
}
