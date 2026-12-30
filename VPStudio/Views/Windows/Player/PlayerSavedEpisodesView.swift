import SwiftUI

struct PlayerSavedEpisodesView: View {
    private struct LoadKey: Equatable {
        let scope: PlayerSavedEpisodesModel.Scope
        let refreshID: Int
    }

    let appState: AppState
    let mediaID: String
    let includesProgress: Bool
    let isPlaying: (Episode) -> Bool
    var playingSource = PlayerSavedEpisodeSource.unverified
    var playingCoordinate: EpisodePlaybackCoordinate?
    var playingEpisodeID: String?
    var verifiedNext: PlayerSessionRequest.NextEpisodeCandidate?
    var allowsOnlineCatalog = true
    var episodePresentation: PlayerEpisodeContinuationPresentation = .windowed
    var coordinate: EpisodePlaybackCoordinate?
    var guideContext: PlayerEpisodeGuideContext?
    let onSelect: (Episode, PlayerResumeChoice, PlayerSavedEpisodePlayback) async throws -> Void

    @State private var model = PlayerSavedEpisodesModel()
    @State private var selectionError: String?
    @State private var refreshID = 0
    @State private var openingID: String?
    @State private var selectionTask: Task<Void, Never>?
    @State private var showsFinder = false
    @State private var findText = ""

    private var scope: PlayerSavedEpisodesModel.Scope {
        .init(mediaID: mediaID, coordinate: coordinate, dataGeneration: appState.dataMutationGeneration,
              includesProgress: includesProgress)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let selectionError {
                Text(selectionError)
                    .foregroundStyle(VPColor.textSecondary)
                    .padding(.horizontal, 22).padding(.vertical, 10)
                    .accessibilityIdentifier("player.episodes.saved.playbackError")
            }
            if let content = model.content(for: scope) {
                PlayerSavedEpisodesShelf(mediaID: mediaID, content: content,
                    openingID: openingID, isPlaying: isPlaying,
                    playingSource: playingSource, playingCoordinate: playingCoordinate,
                    playingEpisodeID: playingEpisodeID, verifiedNext: includesProgress ? verifiedNext : nil, refresh: refresh,
                    play: play, choosingVersion: coordinate != nil,
                    showsFinder: $showsFinder, findText: $findText, guideContext: guideContext)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: VPSpace.normal) {
                        if let guideContext { guideContext }
                        if model.didFail(for: scope) {
                            ContentUnavailableView {
                                Label("Couldn’t load downloads", systemImage: "arrow.down.circle")
                            } description: {
                                Text("The saved files couldn’t be checked. Try again.")
                            } actions: {
                                Button("Retry", action: refresh)
                            }
                        } else {
                            ProgressView("Checking downloads…").frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 16)
                }
            }
        }
        .task(id: LoadKey(scope: scope, refreshID: refreshID)) { await load() }
        .onChange(of: scope) { oldScope, newScope in
            if !oldScope.sharesFiles(with: newScope) {
                showsFinder = false
                findText = ""
            }
            model.invalidateIfScopeChanged(to: newScope)
            cancelSelection()
            selectionError = nil
        }
        .onDisappear {
            model.cancel()
            cancelSelection()
        }
    }

    private func refresh() {
        guard openingID == nil else { return }
        selectionError = nil
        refreshID += 1
    }

    private func load() async {
        let checked = await model.load(for: scope) { publishFiles in
            try await appState.playerSavedEpisodes(mediaID: mediaID, includesProgress: includesProgress,
                                                    coordinate: coordinate, onFilesReady: publishFiles)
        }
        #if DEBUG && targetEnvironment(simulator)
        if let checked { await runQASavedChoiceIfRequested(checked.library) }
        #else
        _ = checked
        #endif
    }

    private func cancelSelection() {
        selectionTask?.cancel()
        selectionTask = nil
        openingID = nil
    }

    #if DEBUG && targetEnvironment(simulator)
    private func runQASavedChoiceIfRequested(_ value: PlayerSavedEpisodeLibrary) async {
        guard FunctionalSimulatorQA.isEnabled else { return }
        let env = ProcessInfo.processInfo.environment
        let choosingVersion = coordinate != nil
        guard choosingVersion || QARuntimeOptions.playerAutoOpenMenu == "episodes",
              let id = env[choosingVersion ? "VPSTUDIO_QA_PLAYER_NEXT_VERSION_ID" : "VPSTUDIO_QA_PLAYER_SAVED_RESUME_ID"],
              let file = value.seasons.lazy.flatMap(\.files).first(where: { $0.id == id }) else { return }
        let hasResume = PlayerEpisodeBrowserModel.offersRestart(
            file.playbackHistory(value.history?[file.episode.id], mediaID: mediaID))
        guard choosingVersion || hasResume else { return }
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        guard !Task.isCancelled, edition(for: file).canSelect, openingID == nil else { return }
        PlaybackTrace.emit("QA Downloads picker requested \(hasResume ? "Resume" : "Play") \(file.episode.shortLabel)")
        play(file, hasResume ? .resume : .startOver)
    }
    #endif

    private func play(_ file: PlayerSavedEpisode, _ choice: PlayerResumeChoice) {
        guard openingID == nil, edition(for: file).canSelect, let content = model.content(for: scope),
              content.library.seasons.contains(where: { $0.files.contains(file) }) else { return }
        let checkpoint = content.resumableHistory(for: file, mediaID: mediaID)
        guard choice != .resume || checkpoint != nil else { return }
        let generation = appState.dataMutationGeneration
        selectionError = nil
        openingID = file.id
        selectionTask = Task { @MainActor in
            defer {
                if !Task.isCancelled, openingID == file.id {
                    openingID = nil
                    selectionTask = nil
                }
            }
            do {
                let playback = try await appState.openPlayerSavedEpisode(file, mediaID: mediaID,
                    resuming: choice == .resume ? checkpoint : nil, presentation: episodePresentation)
                try Task.checkCancellation()
                guard generation == appState.dataMutationGeneration, !appState.isResettingAllData else { return }
                try await onSelect(file.episode, choice, playback)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, openingID == file.id else { return }
                let message: String
                if !allowsOnlineCatalog, case .fileUnavailable? = error as? PlayerSavedEpisodeError {
                    message = PlayerSavedEpisodeError.fileUnavailableInDownloadsOnly.localizedDescription
                } else {
                    message = error.localizedDescription
                }
                selectionError = PlayerViewStatePolicy.userVisibleErrorDescription(message)
            }
        }
    }

    private func edition(for file: PlayerSavedEpisode) -> PlayerSavedEpisodeEdition {
        .init(isPlayingEpisode: isPlaying(file.episode), fingerprint: file.downloadedCopyFingerprint, source: playingSource)
    }
}

struct PlayerDownloadsOnlyNotice: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Downloads only", systemImage: "internaldrive").font(.headline)
            Text("This player uses saved videos and subtitles. To search online, close the video and open the title from Search.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("player.downloadsOnly")
    }
}

struct PlayerSavedEpisodesShelf: View {
    let mediaID: String
    let content: PlayerSavedEpisodesModel.Content
    let openingID: String?
    let isPlaying: (Episode) -> Bool
    let playingSource: PlayerSavedEpisodeSource
    var playingCoordinate: EpisodePlaybackCoordinate?
    var playingEpisodeID: String?
    var verifiedNext: PlayerSessionRequest.NextEpisodeCandidate?
    let refresh: () -> Void
    let play: (PlayerSavedEpisode, PlayerResumeChoice) -> Void
    var choosingVersion = false
    @Binding var showsFinder: Bool
    @Binding var findText: String
    var guideContext: PlayerEpisodeGuideContext?
    @State private var navigation = PlayerSavedEpisodeShelfNavigation()
    private var library: PlayerSavedEpisodeLibrary { content.library }

    var body: some View {
        let find = PlayerEpisodeFindQuery(showsFinder && !choosingVersion ? findText : "")
        let seasons = library.matchingSeasons(find)
        let targets = PlayerSavedEpisodeShelfNavigation.Targets(playing: playingEpisodeTarget,
            previous: choosingVersion ? nil : library.previousEpisode(from: playingCoordinate),
            next: choosingVersion ? nil : library.nextEpisode(from: playingCoordinate,
                playingID: playingEpisodeID, verifiedNext: verifiedNext))
        let command = !showsFinder && findText.isEmpty && openingID == nil ? navigation.command(in: targets) : nil
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let guideContext { guideContext }
                    PlayerSavedEpisodeShelfTools(choosingVersion: choosingVersion, hasEpisodes: !library.seasons.isEmpty,
                        matchCount: find.isActive ? PlayerSavedEpisodeLibrary.matchingEpisodeCount(in: seasons) : nil,
                        isOpening: openingID != nil, refresh: refresh,
                        goToPlaying: targets.playing.map { id in { reveal(.playing(id), in: targets) } },
                        goToPrevious: targets.previous.map { group in { reveal(.previous(group), in: targets) } },
                        nextEpisode: targets.next, goToNext: { group in reveal(.next(group), in: targets) },
                        showsFinder: $showsFinder, findText: $findText)
                    if library.seasons.isEmpty {
                        emptyState
                    } else if find.isActive, seasons.isEmpty {
                        PlayerSavedEpisodeNoMatches { findText = "" }
                            .disabled(openingID != nil)
                    }
                    PlayerSavedEpisodeProgressNotice(progress: content.progress)
                    ForEach(seasons) { season in
                        Text(season.title).font(.headline).accessibilityAddTraits(.isHeader)
                        ForEach(season.files) { file in
                            if let group = targets.previous, navigation.revealedPrevious == group,
                               group.fileIDs.first == file.id {
                                PlayerSavedPreviousEpisodeSummary(group: group)
                                    .id(PlayerSavedEpisodeShelfNavigation.Anchor.previous(group.coordinate))
                            }
                            if let group = targets.next, navigation.revealedNext == group,
                               group.fileIDs.first == file.id {
                                PlayerSavedNextEpisodeSummary(group: group)
                                    .id(PlayerSavedEpisodeShelfNavigation.Anchor.next(group.coordinate))
                            }
                            PlayerSavedEpisodeRow(file: file, history: content.displayedHistory(for: file, mediaID: mediaID),
                                progress: content.progress, openingID: openingID, edition: edition(for: file),
                                play: { play(file, $0) })
                                .id(PlayerSavedEpisodeShelfNavigation.Anchor.file(file.id))
                        }
                    }
                    if library.unplacedCount > 0 && !library.seasons.isEmpty {
                        Text("Some saved files don’t have a verified season and episode. You can open those files from Downloads.")
                            .font(.callout).foregroundStyle(VPColor.textSecondary)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting { navigation.cancel() }
            }
            .onChange(of: targets) { _, value in navigation.retireUnavailable(in: value) }
            .onChange(of: showsFinder) { _, showing in if showing { navigation.cancel() } }
            .onChange(of: openingID) { _, id in if id != nil { navigation.cancel() } }
            .task(id: command) {
                guard let command else { return }
                await Task.yield()
                guard !Task.isCancelled, !showsFinder, findText.isEmpty, openingID == nil,
                      navigation.command(in: targets) == command, navigation.consume(command) else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                let anchor = command.target.anchor
                switch anchor {
                case .previous, .next:
                    withTransaction(transaction) { proxy.scrollTo(anchor, anchor: .top) }
                case .file:
                    withTransaction(transaction) { proxy.scrollTo(anchor, anchor: .center) }
                }
            }
        }
    }

    private func reveal(_ target: PlayerSavedEpisodeShelfNavigation.Target, in targets: PlayerSavedEpisodeShelfNavigation.Targets) {
        guard openingID == nil, targets.accepts(target) else { return }
        findText = ""
        showsFinder = false
        navigation.reveal(target, in: targets)
    }

    private func edition(for file: PlayerSavedEpisode) -> PlayerSavedEpisodeEdition {
        .init(isPlayingEpisode: isPlaying(file.episode), fingerprint: file.downloadedCopyFingerprint, source: playingSource)
    }

    private var playingEpisodeTarget: String? {
        guard !choosingVersion else { return nil }
        // Prefer the exact playing file; the first matching coordinate is
        // still a useful jump when that version is a stream, not a download.
        let matches = library.seasons.lazy.flatMap(\.files).filter { isPlaying($0.episode) }
        return matches.first { edition(for: $0) == .playingCut }?.id ?? matches.first(where: { _ in true })?.id
    }

    private var emptyState: some View {
        let unplaced = library.unplacedCount > 0
        return ContentUnavailableView {
            Label(choosingVersion ? "No versions ready" : unplaced ? "Episode details missing" : "No saved episodes ready",
                  systemImage: "arrow.down.circle")
        } description: {
            Text(choosingVersion ? "No downloaded version of this episode is available. Refresh to check again." : unplaced
                ? "These files are saved, but their season and episode aren’t verified. You can open them from Downloads."
                : "Finished episode downloads for this series appear here.")
        }
        .frame(maxWidth: .infinity)
    }

}

struct PlayerSavedEpisodeShelfTools: View {
    let choosingVersion: Bool
    let hasEpisodes: Bool
    let matchCount: Int?
    let isOpening: Bool
    let refresh: () -> Void
    let goToPlaying: (() -> Void)?
    var goToPrevious: (() -> Void)? = nil
    var nextEpisode: PlayerSavedEpisodeLibrary.NextEpisodeGroup?
    var goToNext: ((PlayerSavedEpisodeLibrary.NextEpisodeGroup) -> Void)?
    @Binding var showsFinder: Bool
    @Binding var findText: String

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(choosingVersion ? "Downloaded versions" : "Downloads for this series")
                .font(.title3.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if !choosingVersion, let nextEpisode, let goToNext {
                PlayerSavedNextEpisodeShortcut(group: nextEpisode) { goToNext(nextEpisode) }
            }
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                if !choosingVersion, hasEpisodes && !showsFinder {
                    Button("Find in Downloads", systemImage: "magnifyingglass") { showsFinder = true }
                        .buttonStyle(VPButtonStyle(kind: nextEpisode == nil ? .primary : .secondary))
                        .accessibilityIdentifier("player.episodes.saved.find.open")
                }
                if let goToPlaying {
                    Button("Go to Playing", systemImage: "location", action: goToPlaying)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityHint("Show the current episode in Downloads, clearing any search.")
                        .accessibilityIdentifier("player.episodes.saved.goToPlaying")
                }
                if let goToPrevious, !choosingVersion {
                    PlayerEpisodePreviousButton(isSaved: true, onReveal: goToPrevious)
                }
                Button("Refresh Downloads", systemImage: "arrow.clockwise", action: refresh)
                    .buttonStyle(VPButtonStyle(kind: .tertiary))
                    .accessibilityIdentifier("player.episodes.saved.refresh")
            }
            if !choosingVersion, showsFinder {
                PlayerEpisodeFinder(text: $findText, seasonLabel: "Downloads",
                    matchCount: matchCount.flatMap { $0 > 0 ? $0 : nil }, suggestedSeason: nil,
                    onShowSeason: { _ in }, onClose: { findText = ""; showsFinder = false },
                    accessibilityNamespace: "player.episodes.saved.find")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isOpening)
    }
}

struct PlayerSavedNextEpisodeShortcut: View {
    let group: PlayerSavedEpisodeLibrary.NextEpisodeGroup
    let onReveal: () -> Void

    var body: some View {
        Button(action: onReveal) {
            HStack(spacing: VPSpace.normal) {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 20, weight: .semibold))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Show Next · \(group.shortLabel)")
                        .font(.callout.weight(.semibold))
                    if let title = group.title {
                        Text(title).font(.headline)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: VPSpace.minTapTarget)
            .padding(.vertical, VPSpace.tight)
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .accessibilityHint("Clears search and shows the next saved episode and its versions without starting playback.")
        .accessibilityIdentifier("player.episodes.saved.goToNext")
    }
}

struct PlayerSavedNextEpisodeSummary: View {
    let group: PlayerSavedEpisodeLibrary.NextEpisodeGroup

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("Next saved episode")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(group.shortLabel)
                .font(.callout.weight(.semibold).monospacedDigit())
            if group.fileIDs.count > 1 {
                Text("Choose from \(group.fileIDs.count) saved versions.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("player.episodes.saved.nextGroup")
    }
}

struct PlayerSavedPreviousEpisodeSummary: View {
    let group: PlayerSavedEpisodeLibrary.PreviousEpisodeGroup

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("Previous saved episode · \(group.shortLabel)")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if group.fileIDs.count > 1 {
                Text("Choose from \(group.fileIDs.count) saved versions.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("player.episodes.saved.previousGroup")
    }
}

struct PlayerSavedEpisodeNoMatches: View {
    let clearSearch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("No downloaded episodes match")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Try an episode title, number, or season and episode like S02E03.")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
            Button("Clear Search", systemImage: "xmark", action: clearSearch)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("player.episodes.saved.find.noMatches.clear")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerSavedEpisodeProgressNotice: View {
    let progress: PlayerSavedEpisodesModel.Progress

    var body: some View {
        Group {
            switch progress {
            case .checking:
                Label("Checking saved positions…", systemImage: "clock")
            case .unavailable:
                Label("Couldn’t check saved positions. Refresh Downloads to retry.", systemImage: "exclamationmark.circle")
            case .confirmed:
                EmptyView()
            }
        }
        .font(.callout)
        .foregroundStyle(VPColor.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PlayerSavedEpisodeRow: View {
    let file: PlayerSavedEpisode
    let history: WatchHistory?
    let progress: PlayerSavedEpisodesModel.Progress
    let openingID: String?
    let edition: PlayerSavedEpisodeEdition
    let play: (PlayerResumeChoice) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let resume = PlayerEpisodeBrowserModel.offersRestart(history)
        let action = if edition == .alternateCut {
            resume ? "Resume Version" : "Play This Version"
        } else {
            progress != .confirmed && !resume ? "Start Over" : PlayerEpisodeBrowserModel.primaryAction(history)
        }
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 16))
        return layout {
            VStack(alignment: .leading, spacing: 5) {
                Text(file.episode.displayTitle).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(file.fileName).font(.caption).foregroundStyle(VPColor.textSecondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                if let bytes = file.bytes, bytes > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        .font(.caption).foregroundStyle(VPColor.textSecondary)
                }
                if let status = PlayerEpisodeBrowserModel.status(history), edition.canSelect {
                    Text(status).font(.callout).foregroundStyle(VPColor.textSecondary)
                }
                if edition == .alternateCut && !resume {
                    Text("Different version · starts from the beginning")
                        .font(.callout).foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !edition.canSelect {
                Label(edition == .playingCut ? "Now Playing" : "Current episode", systemImage: "play.fill")
                    .font(.callout.weight(.semibold)).foregroundStyle(VPColor.accent)
            } else {
                let actions = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 8))
                actions {
                    Button { play(resume ? .resume : .startOver) } label: {
                        Label(openingID == file.id ? "Opening…" : action, systemImage: "play.fill")
                            .frame(minHeight: VPSpace.minTapTarget)
                    }
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .disabled(resume && progress != .confirmed)
                    .accessibilityLabel("\(action) \(file.episode.displayTitle), \(file.fileName)")
                    .accessibilityIdentifier("player.episodes.saved.play.\(file.id)")
                    if resume {
                        Button { play(.startOver) } label: {
                            Text("Start Over").frame(minHeight: VPSpace.minTapTarget)
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .accessibilityLabel("Start over \(file.episode.displayTitle), \(file.fileName)")
                    }
                }
                .disabled(openingID != nil)
            }
        }
        .padding(14)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
    }
}
