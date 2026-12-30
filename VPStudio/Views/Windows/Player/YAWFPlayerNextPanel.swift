import SwiftUI

@MainActor
@Observable
final class YAWFPlayerNextWorkspace {
    enum Read {
        case next(YAWFDetailNextRead)
        case resume(YAWFHistoryResumeSources)

        var choices: [TorrentResult] {
            switch self {
            case .next(.sources(let offer)): offer.choices
            case .resume(let saved): saved.choices
            default: []
            }
        }
    }

    private(set) var read: Read?
    private(set) var offerID: UUID?
    private(set) var isOpening = false
    private(set) var message: String?
    @ObservationIgnored private var activeOperation: UUID?

    func load(ownsPanel: () -> Bool, fetch: () async throws -> Read) async {
        guard !Task.isCancelled, ownsPanel(), activeOperation == nil else { return }
        let operation = UUID()
        activeOperation = operation
        read = nil
        offerID = nil
        message = nil
        defer { if activeOperation == operation { activeOperation = nil } }
        do {
            let result = try await fetch()
            guard !Task.isCancelled, activeOperation == operation, ownsPanel() else { return }
            read = result
            offerID = operation
        } catch {
            guard !Task.isCancelled, activeOperation == operation, ownsPanel() else { return }
            message = Self.message(for: error)
        }
    }

    func accepts(_ source: TorrentResult, offerID: UUID) -> Bool {
        self.offerID == offerID && read?.choices.contains(source) == true
    }

    func open(_ source: TorrentResult, offerID: UUID, ownsPanel: @escaping () -> Bool,
              advance: (Read, TorrentResult, @escaping () -> Bool) async throws -> Void) async {
        guard !Task.isCancelled, ownsPanel(), activeOperation == nil, let read, accepts(source, offerID: offerID) else { return }
        let operation = UUID()
        activeOperation = operation
        isOpening = true
        message = nil
        defer {
            if activeOperation == operation {
                isOpening = false
                activeOperation = nil
            }
        }
        func ownsChoice() -> Bool { !Task.isCancelled && activeOperation == operation && ownsPanel() }
        do {
            try await advance(read, source, ownsChoice)
        } catch {
            guard ownsChoice() else { return }
            if (error as? YAWFHistoryResumeError) == .checkpointChanged {
                self.read = nil
                self.offerID = nil
            }
            message = Self.message(for: error)
        }
    }

    func retire() {
        activeOperation = nil
        isOpening = false
        read = nil
        offerID = nil
        message = nil
    }

    func clearChoiceError() {
        if activeOperation == nil, read != nil { message = nil }
    }

    private static func message(for error: Error) -> String {
        (error as? YAWFHistoryResumeError)?.localizedDescription
            ?? (error as? PlayerEpisodeContinuationError)?.localizedDescription
            ?? (error as? PlayerSourcePositionMismatch)?.sourceSwitchMessage
            ?? (error as? NativeExpandedSourcePreparation.Failure)?.localizedDescription
            ?? (error as? SourceFilterError)?.localizedDescription
            ?? (error as? YAWFCatalogError)?.localizedDescription
            ?? "Couldn’t check the next episode. Your current episode hasn’t changed."
    }
}

struct YAWFPlayerEpisodeGuideFindProjection {
    struct SeasonOffer: Equatable {
        let query: PlayerEpisodeFindQuery
        let fromSeason: Int?
        let destination: Season
    }

    let season: Int?
    let query: PlayerEpisodeFindQuery
    let matches: [Episode]?
    let seasonOffer: SeasonOffer?
    let canFind: Bool
    let isEmptySeason: Bool
    let isHidingWatched: Bool
    let hasOnlyHiddenWatchedMatches: Bool

    init(text: String?, season: Int?, seasons: [Season], episodes: [Episode]?,
         hidden: Set<YAWFPlayerEpisodeGuideWorkspace.PlayingTarget> = []) {
        self.season = season
        let query = PlayerEpisodeFindQuery(text ?? "")
        self.query = query
        let found = episodes.map(query.matching)
        let visible = hidden.isEmpty ? found : found?.filter { !hidden.contains(.init($0)) }
        isHidingWatched = !hidden.isEmpty
        matches = visible
        hasOnlyHiddenWatchedMatches = found?.isEmpty == false && visible?.isEmpty == true
        seasonOffer = query.suggestedSeason(current: season, known: seasons).map {
            .init(query: query, fromSeason: season, destination: $0)
        }
        canFind = episodes?.isEmpty == false || seasons.contains { $0.seasonNumber != season }
        isEmptySeason = episodes?.isEmpty == true
    }

    var unavailableSeason: Int? {
        guard case .coordinate(let target) = query, target.season != season, seasonOffer == nil else { return nil }
        return target.season
    }
}

/// Browsing continuity for the current authorized player, not watch history.
/// Keep only a season number, never the previous profile's rows or progress.
struct YAWFPlayerEpisodeGuideVisit {
    struct Scope: Equatable {
        let playerSessionID: UUID
        let authorizedEpisodeID: UUID
        let dataGeneration: UInt64
    }

    let scope: Scope
    let season: Int

    func season(in current: Scope) -> Int? { scope == current ? season : nil }
}

@MainActor
@Observable
final class YAWFPlayerEpisodeGuideWorkspace {
    struct PlayingTarget: Hashable {
        let episodeID: String
        let mediaID: String
        let season: Int
        let number: Int
        let label: String

        init(_ episode: Episode) {
            episodeID = episode.id
            mediaID = episode.mediaId
            season = episode.seasonNumber
            number = episode.episodeNumber
            label = episode.shortLabel
        }

        func matches(_ episode: Episode) -> Bool {
            episodeID == episode.id && mediaID == episode.mediaId
                && season == episode.seasonNumber && number == episode.episodeNumber
        }
    }

    struct PlayingJump: Equatable {
        let id = UUID()
        let target: PlayingTarget
    }

    struct PlayingJumpCommand: Equatable {
        let request: PlayingJump
        let hasExactRow: Bool
    }

    enum ScrollAnchor: Hashable { case episode(PlayingTarget), missingPlayingEpisode }
    enum PlayingJumpStart: Equatable { case unavailable, queued, retrySeason }

    struct EpisodeRead: Equatable {
        let number: Int
        let revision: UUID
    }

    struct WatchFilter: Equatable {
        fileprivate let read: EpisodeRead
        fileprivate let playing: PlayingTarget
        let isHidingWatched: Bool
    }

    private(set) var seasons: [Season]?
    private(set) var season: Int?
    private(set) var episodes: [Episode]?
    private(set) var seasonsFailed = false
    private(set) var episodesFailed = false
    private(set) var findText: String?
    private(set) var progress: YAWFPlayerGuideProgress?
    private(set) var progressFailed = false
    private var hiddenWatched: Set<PlayingTarget> = []
    private var playingJump: PlayingJump?
    private(set) var missingPlayingEpisode: PlayingTarget?
    private var seasonsRevision = UUID()
    private var episodesRevision = UUID()
    @ObservationIgnored private var listToken = UUID()
    @ObservationIgnored private var rowsToken = UUID()
    @ObservationIgnored private var progressToken = UUID()

    var find: YAWFPlayerEpisodeGuideFindProjection {
        .init(text: findText, season: season, seasons: seasons ?? [], episodes: episodes, hidden: hiddenWatched)
    }

    var pendingSeasonsRead: UUID? { seasons == nil && !seasonsFailed ? seasonsRevision : nil }
    var seasonsRecovery: UUID? { seasonsFailed || seasons?.isEmpty == true ? seasonsRevision : nil }

    private var currentEpisodeRead: EpisodeRead? {
        guard let season, !seasonsFailed, seasons?.contains(where: { $0.seasonNumber == season }) == true else { return nil }
        return .init(number: season, revision: episodesRevision)
    }

    var pendingEpisodesRead: EpisodeRead? { episodes == nil && !episodesFailed ? currentEpisodeRead : nil }
    var episodesRecovery: EpisodeRead? { episodesFailed || episodes?.isEmpty == true ? currentEpisodeRead : nil }

    func retrySeasons(_ expected: UUID) {
        guard seasonsRecovery == expected else { return }
        seasonsRevision = UUID()
        listToken = UUID()
        seasons = nil
        seasonsFailed = false
        cancelPlayingJump()
        resetSeasonRows()
    }

    func retryEpisodes(_ expected: EpisodeRead) {
        guard episodesRecovery == expected else { return }
        resetSeasonRows()
    }

    func openFinder() {
        guard !seasonsFailed, findText == nil, find.canFind else { return }
        cancelPlayingJump()
        findText = ""
    }

    func editFinder(_ text: String) {
        guard findText != nil else { return }
        findText = String(text.prefix(PlayerEpisodeFindQuery.maximumLength))
    }

    func closeFinder() { findText = nil }

    func followFinder(_ offer: YAWFPlayerEpisodeGuideFindProjection.SeasonOffer) {
        guard !seasonsFailed, findText != nil, find.seasonOffer == offer else { return }
        chooseSeason(offer.destination.seasonNumber)
    }

    func ownsDisplayedEpisode(_ episode: Episode) -> Bool {
        season == episode.seasonNumber && !seasonsFailed && !episodesFailed && episodes?.contains(episode) == true
            && !hiddenWatched.contains(.init(episode)) && PlayerEpisodeFindQuery(findText ?? "").includes(episode)
    }

    private func canHide(_ row: Episode, playing: Episode, today: ReleaseCalendarDay) -> Bool {
        row.mediaId == playing.mediaId && progress?.status(for: row) == .watched
            && YAWFPlayerEpisodeGuideNavigation.offersSources(for: row, isCurrent: row.id == playing.id, today: today)
    }

    func watchFilter(for playing: Episode, today: ReleaseCalendarDay) -> WatchFilter? {
        guard let read = currentEpisodeRead, !episodesFailed, let episodes, progress != nil,
              !hiddenWatched.isEmpty || episodes.contains(where: { canHide($0, playing: playing, today: today) })
        else { return nil }
        return .init(read: read, playing: .init(playing), isHidingWatched: !hiddenWatched.isEmpty)
    }

    func toggleWatched(_ offer: WatchFilter, playing: Episode, today: ReleaseCalendarDay) {
        guard watchFilter(for: playing, today: today) == offer, let episodes else { return }
        takeScrollControl()
        // Snapshot the verified rows once per tap. Typing in Find must
        // neither re-read history nor change which watched rows are hidden.
        hiddenWatched = offer.isHidingWatched ? [] : Set(episodes.compactMap {
            canHide($0, playing: playing, today: today) ? PlayingTarget($0) : nil
        })
    }

    func chooseSeason(_ number: Int) {
        guard !seasonsFailed, season != number, seasons?.contains(where: { $0.seasonNumber == number }) == true else { return }
        cancelPlayingJump()
        season = number
        resetSeasonRows()
    }

    func canGoToPlaying(_ episode: Episode) -> Bool {
        !seasonsFailed && seasons?.contains { $0.seasonNumber == episode.seasonNumber } == true
    }

    @discardableResult
    func goToPlaying(_ episode: Episode) -> PlayingJumpStart {
        guard canGoToPlaying(episode) else { return .unavailable }
        let retries = season == episode.seasonNumber && episodesFailed
        cancelPlayingJump()
        closeFinder()
        chooseSeason(episode.seasonNumber)
        if retries { resetSeasonRows() }
        playingJump = .init(target: .init(episode))
        return retries ? .retrySeason : .queued
    }

    func retryMissingPlayingEpisode(_ episode: Episode, expected: PlayingTarget) -> Bool {
        guard missingPlayingEpisode == expected, expected.matches(episode), canGoToPlaying(episode) else { return false }
        goToPlaying(episode)
        resetSeasonRows()
        return true
    }

    func playingJumpCommand(for episode: Episode) -> PlayingJumpCommand? {
        guard let playingJump, playingJump.target.matches(episode), season == playingJump.target.season,
              findText == nil, !seasonsFailed, !episodesFailed, let episodes else { return nil }
        let matches = episodes.lazy.filter(playingJump.target.matches)
        return .init(request: playingJump, hasExactRow: matches.prefix(2).count == 1)
    }

    func consumePlayingJump(_ command: PlayingJumpCommand, for episode: Episode) -> ScrollAnchor? {
        guard playingJumpCommand(for: episode) == command else { return nil }
        playingJump = nil
        if command.hasExactRow { return .episode(command.request.target) }
        missingPlayingEpisode = command.request.target
        return .missingPlayingEpisode
    }

    func cancelPlayingJump() {
        playingJump = nil
        missingPlayingEpisode = nil
    }

    func takeScrollControl() { playingJump = nil }

    private func resetSeasonRows() {
        episodesRevision = UUID()
        rowsToken = UUID()
        hiddenWatched.removeAll()
        episodes = nil
        episodesFailed = false
    }

    func loadSeasonsIfNeeded(_ request: UUID, preferred: Int, visited: Int? = nil,
                             ownsGuide: () -> Bool, read: () async throws -> [Season]) async {
        await loadSeasons(preferred: preferred, visited: visited,
            ownsGuide: { ownsGuide() && pendingSeasonsRead == request }, read: read)
    }

    func loadEpisodesIfNeeded(_ request: EpisodeRead, ownsGuide: () -> Bool, rememberSeason: (Int) -> Void = { _ in },
                              read: () async throws -> [Episode]) async {
        await loadEpisodes(request.number, ownsGuide: { ownsGuide() && pendingEpisodesRead == request },
            rememberSeason: rememberSeason, read: read)
    }

    func loadSeasons(preferred: Int, visited: Int? = nil, ownsGuide: () -> Bool, read: () async throws -> [Season]) async {
        guard ownsGuide(), !Task.isCancelled else { return }
        let token = UUID()
        listToken = token
        seasonsFailed = false
        do {
            let rows = try await read()
            guard !Task.isCancelled, ownsGuide(), listToken == token else { return }
            seasons = rows
            if let season, rows.contains(where: { $0.seasonNumber == season }) { return }
            if let first = rows.first {
                let initial = [visited, preferred].compactMap { $0 }.first { number in
                    rows.contains(where: { $0.seasonNumber == number })
                }
                chooseSeason(initial ?? first.seasonNumber)
            } else {
                cancelPlayingJump()
                season = nil
                resetSeasonRows()
            }
        } catch {
            guard !Task.isCancelled, ownsGuide(), listToken == token else { return }
            seasonsFailed = true
        }
    }

    func loadEpisodes(_ number: Int, ownsGuide: () -> Bool, rememberSeason: (Int) -> Void = { _ in },
                      read: () async throws -> [Episode]) async {
        guard season == number, ownsGuide(), !Task.isCancelled else { return }
        let token = UUID()
        rowsToken = token
        episodesFailed = false
        do {
            let rows = try await read()
            guard !Task.isCancelled, ownsGuide(), rowsToken == token, season == number else { return }
            episodes = rows
            if !rows.isEmpty { rememberSeason(number) }
        } catch {
            guard !Task.isCancelled, ownsGuide(), rowsToken == token, season == number else { return }
            episodesFailed = true
        }
    }

    func retryProgress() -> Bool {
        guard progressFailed else { return false }
        progressFailed = false
        return true
    }

    func loadProgress(ownsGuide: () -> Bool, read: () async throws -> YAWFPlayerGuideProgress) async {
        guard progress == nil, !progressFailed, ownsGuide(), !Task.isCancelled else { return }
        let token = UUID()
        progressToken = token
        do {
            let result = try await read()
            guard !Task.isCancelled, ownsGuide(), token == progressToken else { return }
            progress = result
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, ownsGuide(), token == progressToken else { return }
            progressFailed = true
        }
    }
}

struct YAWFPlayerEpisodeGuideNavigation {
    enum Tab: Hashable, CaseIterable {
        case next, guide

        var title: String { self == .next ? "Up Next" : "Browse Episodes" }
        var symbol: String { self == .next ? "forward.end.fill" : "rectangle.stack" }
        var identifier: String { self == .next ? "player.yawfNext.upNext" : "player.yawfNext.guide" }
    }

    struct SourcesPage: Hashable {
        let id = UUID()
        let episode: Episode

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    enum Versions: Equatable {
        case next
        case episode(SourcesPage)

        var selectedEpisode: Episode? {
            if case .episode(let page) = self { page.episode } else { nil }
        }
    }

    private(set) var tab: Tab
    private(set) var sourcesPage: SourcesPage?

    var path: [SourcesPage] { sourcesPage.map { [$0] } ?? [] }
    var showsGuide: Bool { tab == .guide && sourcesPage == nil }
    var versions: Versions? {
        if let sourcesPage { return .episode(sourcesPage) }
        return tab == .next ? .next : nil
    }

    init(tab: Tab) { self.tab = tab }

    mutating func switchTab(to tab: Tab) -> Bool {
        guard sourcesPage == nil, self.tab != tab else { return false }
        self.tab = tab
        return true
    }

    mutating func select(_ episode: Episode, in rows: [Episode], season: Int?, current: Episode,
                         today: ReleaseCalendarDay) -> Bool {
        guard showsGuide, episode.seasonNumber == season, rows.contains(episode),
              Self.offersSources(for: episode, isCurrent: episode.id == current.id, today: today) else { return false }
        sourcesPage = .init(episode: episode)
        return true
    }

    /// Only the current Up Next result can bypass finding the row again.
    /// This pushes the normal source check; it never grants a replay.
    @MainActor
    mutating func checkReplay(_ episode: Episode, offerID: UUID, in workspace: YAWFPlayerNextWorkspace,
                              current: Episode, today: ReleaseCalendarDay) -> Bool {
        guard versions == .next, workspace.offerID == offerID, !workspace.isOpening,
              case .next(.alreadyWatched(let offered)) = workspace.read, offered == episode,
              episode.mediaId == current.mediaId,
              Self.offersSources(for: episode, isCurrent: episode.id == current.id, today: today) else { return false }
        sourcesPage = .init(episode: episode)
        return true
    }

    mutating func applySystemPath(_ path: [SourcesPage]) -> Bool {
        // SwiftUI can pop a page; only an accepted episode row can push one.
        guard path.isEmpty, sourcesPage != nil else { return false }
        sourcesPage = nil
        return true
    }

    static func offersSources(for episode: Episode, isCurrent: Bool, today: ReleaseCalendarDay) -> Bool {
        !isCurrent && episode.airDate.flatMap(ReleaseCalendarDay.init(rawValue:)).map { $0 <= today } == true
    }
}

struct YAWFPlayerNextPanel: View {
    @Environment(AppState.self) private var appState
    @State private var workspace = YAWFPlayerNextWorkspace()
    @State private var guide = YAWFPlayerEpisodeGuideWorkspace()
    @State private var navigation: YAWFPlayerEpisodeGuideNavigation
    @State private var progressID = UUID()
    @State private var readID = UUID()
    @State private var choice: Choice?
    @State private var start: PlayerResumeChoice = .resume

    let current: YAWFPlayingHistoryEpisode
    let visitedSeason: Int?
    let ownsPanel: () -> Bool
    let rememberSeason: (Int) -> Void
    let onDone: () -> Void
    let onAdvance: (YAWFHistoryEpisodeAdvance, @escaping () -> Bool) async throws -> Void

    init(current: YAWFPlayingHistoryEpisode, showsGuideFirst: Bool = false, visitedSeason: Int?,
         ownsPanel: @escaping () -> Bool, rememberSeason: @escaping (Int) -> Void,
         onDone: @escaping () -> Void,
         onAdvance: @escaping (YAWFHistoryEpisodeAdvance, @escaping () -> Bool) async throws -> Void) {
        self.current = current
        self.visitedSeason = visitedSeason
        self.ownsPanel = ownsPanel
        self.rememberSeason = rememberSeason
        self.onDone = onDone
        self.onAdvance = onAdvance
        _navigation = State(initialValue: .init(tab: showsGuideFirst ? .guide : .next))
    }

    private struct Choice: Identifiable {
        let id = UUID()
        let offerID: UUID
        let source: TorrentResult
        let start: PlayerResumeChoice
        let episode: Episode?
    }

    var body: some View {
        NavigationStack(path: Binding(get: { navigation.path }, set: applyNavigationPath)) {
            episodeRoot
                .navigationDestination(for: YAWFPlayerEpisodeGuideNavigation.SourcesPage.self) { page in
                    selectedEpisodePage(page)
                }
        }
        .task(id: readID) {
            let token = readID
            guard let requested = navigation.versions else { return }
            func ownsRead() -> Bool { ownsPanel() && token == readID && navigation.versions == requested }
            await workspace.load(ownsPanel: ownsRead) {
                let read: YAWFDetailNextRead
                if let episode = requested.selectedEpisode {
                    read = try await appState.yawfStreamClient.serverPlayingSelection(episode, from: current)
                } else {
                    read = try await appState.yawfStreamClient.serverPlayingNext(after: current)
                }
                guard !Task.isCancelled, ownsRead() else { throw CancellationError() }
                if case .resume(let selection) = read {
                    return .resume(try await appState.yawfStreamClient.historyResumeSources(scoped: selection))
                }
                return .next(read)
            }
        }
        .task(id: choice?.id) {
            guard let choice else { return }
            await open(choice)
        }
        .onDisappear {
            workspace.retire()
            guide.cancelPlayingJump()
        }
    }

    private var episodeRoot: some View {
        VStack(spacing: 0) {
            YAWFPlayerEpisodeGuideTabs(tab: navigation.tab, onSelect: showTab)
                .disabled(choice != nil)
                .padding(.horizontal, VPSpace.roomy)
                .padding(.top, VPSpace.snug)
                .padding(.bottom, VPSpace.tight)
            Group {
                if navigation.tab == .guide {
                    guideViewport
                } else {
                    VPPageShell(title: "Up Next", subtitle: "Now playing · \(current.episode.shortLabel)",
                        suppressesBackgroundMaterial: true) { versionContent(for: .next) }
                }
            }
            .id(navigation.tab)
        }
        .navigationTitle("Episodes")
        .toolbar {
            if navigation.tab == .guide, guide.canGoToPlaying(current.episode) {
                ToolbarItem(placement: .primaryAction) {
                    YAWFPlayerGoToPlayingButton {
                        guard ownsGuide else { return }
                        guide.goToPlaying(current.episode)
                    }
                }
            }
            done
        }
    }

    private func selectedEpisodePage(_ page: YAWFPlayerEpisodeGuideNavigation.SourcesPage) -> some View {
        VPPageShell(title: "Choose a Version", subtitle: "Still playing · \(current.episode.shortLabel)",
            suppressesBackgroundMaterial: true) {
            YAWFPlayerEpisodeSourcesHeader(episode: page.episode)
            if navigation.sourcesPage == page { versionContent(for: .episode(page)) }
        }
        .navigationTitle("Episode Sources")
        .id(page.id)
        .toolbar { done }
    }

    private var done: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
                workspace.retire()
                choice = nil
                onDone()
            }.buttonStyle(VPBarButtonStyle(isText: true))
            .accessibilityIdentifier("player.yawfNext.done")
        }
    }

    private func applyNavigationPath(_ path: [YAWFPlayerEpisodeGuideNavigation.SourcesPage]) {
        guard ownsPanel(), navigation.applySystemPath(path) else { return }
        resetVersions()
    }

    private func showTab(_ tab: YAWFPlayerEpisodeGuideNavigation.Tab) {
        guard ownsPanel(), choice == nil, navigation.switchTab(to: tab) else { return }
        guide.cancelPlayingJump()
        resetVersions()
    }

    private func resetVersions() {
        workspace.retire()
        choice = nil
        start = .resume
        readID = UUID()
    }

    private var ownsGuide: Bool { navigation.showsGuide && ownsPanel() }

    private var guideViewport: some View {
        let command = guide.playingJumpCommand(for: current.episode)
        return ScrollViewReader { reader in
            VPPageShell(title: "Episode Guide", subtitle: "Now playing · \(current.episode.shortLabel)",
                suppressesBackgroundMaterial: true) {
                    Color.clear.frame(height: 0).accessibilityHidden(true)
                        .id(YAWFPlayerEpisodeGuideWorkspace.ScrollAnchor.missingPlayingEpisode)
                    guideContent
                }
                .onScrollPhaseChange { _, phase in
                    if ownsGuide, phase == .tracking || phase == .interacting { guide.takeScrollControl() }
                }
                .task(id: command) {
                    guard let command else { return }
                    await Task.yield()
                    guard !Task.isCancelled, ownsGuide,
                          let anchor = guide.consumePlayingJump(command, for: current.episode) else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { reader.scrollTo(anchor, anchor: .top) }
                }
        }
    }

    private var guideContent: some View {
        let seasonsRead = guide.pendingSeasonsRead
        let episodesRead = guide.pendingEpisodesRead
        let seasonsRecovery = guide.seasonsRecovery
        let episodesRecovery = guide.episodesRecovery
        let find = guide.find
        let today = ReleaseCalendarDay.today()
        let watchFilter = guide.watchFilter(for: current.episode, today: today)
        let missingPlayingEpisode = guide.missingPlayingEpisode
        return YAWFPlayerEpisodeGuideContent(seasons: guide.seasons, selectedSeason: guide.season, find: find,
            isFinding: guide.findText != nil,
            searchText: Binding(get: { guide.findText ?? "" }, set: { if ownsGuide { guide.editFinder($0) } }),
            seasonsFailed: guide.seasonsFailed, episodesFailed: guide.episodesFailed,
            missingPlayingEpisode: missingPlayingEpisode, current: current.episode,
            progress: guide.progress,
            retryProgress: guide.progressFailed ? {
                if ownsGuide, guide.retryProgress() { progressID = UUID() }
            } : nil,
            toggleWatched: watchFilter.map { offer in
                { if ownsGuide { guide.toggleWatched(offer, playing: current.episode, today: .today()) } }
            },
            today: today, chooseSeason: { if ownsGuide { guide.chooseSeason($0) } },
            openFinder: { if ownsGuide { guide.openFinder() } },
            closeFinder: { if ownsGuide { guide.closeFinder() } },
            followFinder: { if ownsGuide { guide.followFinder($0) } },
            retrySeasons: { if ownsGuide, let seasonsRecovery { guide.retrySeasons(seasonsRecovery) } },
            retryEpisodes: { if ownsGuide, let episodesRecovery { guide.retryEpisodes(episodesRecovery) } },
            retryPlayingEpisode: {
                guard ownsGuide, let missingPlayingEpisode else { return }
                _ = guide.retryMissingPlayingEpisode(current.episode, expected: missingPlayingEpisode)
            },
            showEpisode: { episode in
                guard ownsGuide, guide.ownsDisplayedEpisode(episode), let episodes = guide.episodes,
                      navigation.select(episode, in: episodes, season: guide.season,
                        current: current.episode, today: .today()) else { return }
                guide.cancelPlayingJump()
                resetVersions()
            })
            .task(id: seasonsRead) {
                guard let seasonsRead else { return }
                await guide.loadSeasonsIfNeeded(seasonsRead, preferred: current.episode.seasonNumber,
                    visited: visitedSeason, ownsGuide: { ownsGuide }) {
                    try await appState.yawfStreamClient.serverPlayingSeasons(current)
                }
            }
            .task(id: episodesRead) {
                guard let episodesRead else { return }
                await guide.loadEpisodesIfNeeded(episodesRead, ownsGuide: { ownsGuide }, rememberSeason: rememberSeason) {
                    try await appState.yawfStreamClient.serverPlayingEpisodes(episodesRead.number, current: current)
                }
            }
            .task(id: progressID) {
                await guide.loadProgress(ownsGuide: { ownsGuide }) {
                    try await appState.yawfStreamClient.serverPlayingGuideProgress(current)
                }
            }
    }

    private func versionContent(for route: YAWFPlayerEpisodeGuideNavigation.Versions) -> some View {
        let read = readID
        let offer = workspace.offerID
        let shownStart = start
        func ownsActions() -> Bool {
            choice == nil && ownsPanel() && read == readID && offer == workspace.offerID && !workspace.isOpening
                && start == shownStart && navigation.versions == route
        }
        return YAWFPlayerNextContent(read: workspace.read, isOpening: workspace.isOpening,
            message: workspace.message, retry: {
                guard ownsActions() else { return }
                resetVersions()
            }, choose: { source in
                guard ownsActions(), let offer, workspace.accepts(source, offerID: offer) else { return }
                choice = .init(offerID: offer, source: source, start: shownStart, episode: route.selectedEpisode)
            }, checkReplay: { episode in
                guard ownsActions(), let offer, navigation.checkReplay(episode, offerID: offer, in: workspace,
                    current: current.episode, today: .today()) else { return }
                resetVersions()
            }, start: shownStart, changeStart: { newStart in
                guard ownsActions() else { return }
                start = newStart
                workspace.clearChoiceError()
            }, selectedEpisode: route.selectedEpisode)
    }

    private func open(_ selected: Choice) async {
        defer { if choice?.id == selected.id { choice = nil } }
        await workspace.open(selected.source, offerID: selected.offerID,
            ownsPanel: { ownsPanel() && choice?.id == selected.id }) {
            read, source, ownsChoice in
            let advance: YAWFHistoryEpisodeAdvance
            switch read {
            case .next(.sources(let offer)):
                advance = try await appState.yawfStreamClient.resolveServerPlayingNext(source, offer: offer,
                    from: current, selectedEpisode: selected.episode)
            case .resume(let selection):
                advance = try await appState.yawfStreamClient.resolveSavedServerPlayingNext(source, selection: selection,
                    from: current, start: selected.start, selectedEpisode: selected.episode)
            default: throw CancellationError()
            }
            guard ownsChoice() else { throw CancellationError() }
            try await onAdvance(advance, ownsChoice)
        }
    }
}

struct YAWFPlayerEpisodeGuideTabs: View {
    typealias Tab = YAWFPlayerEpisodeGuideNavigation.Tab
    let tab: Tab
    let onSelect: (Tab) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) {
                ForEach(Tab.allCases, id: \.self) { button(for: $0) }
            }
            .fixedSize(horizontal: true, vertical: false)
            button(for: tab == .next ? .guide : .next)
                .accessibilityValue("Showing \(tab.title)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func button(for target: Tab) -> some View {
        Button { onSelect(target) } label: {
            Label(target.title, systemImage: target.symbol)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(VPButtonStyle(kind: tab == target ? .selected : .secondary))
        .accessibilityAddTraits(tab == target ? .isSelected : [])
        .accessibilityIdentifier(target.identifier)
    }
}

struct YAWFPlayerEpisodeSourcesHeader: View {
    let episode: Episode
    var context = "Selected episode"
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: VPSpace.normal) {
            if !dynamicTypeSize.isAccessibilitySize, let still = episode.stillURL {
                EpisodeLandscapeArtwork(episodeStillURL: still, seriesBackdropURL: nil, seriesPosterURL: nil) {
                    VPColor.contentPlane
                }
                .frame(width: 144, height: 81)
                .clipShape(.rect(cornerRadius: VPRadius.control))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("\(context) · \(episode.shortLabel)")
                    .font(VPFont.captionEmph).monospacedDigit()
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(PlayerMetadataTextPolicy.text(episode.title, limit: 180) ?? "Episode \(episode.episodeNumber)")
                    .font(VPFont.title2).foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(VPSpace.normal)
        .background(VPColor.neutral.opacity(0.06), in: RoundedRectangle(cornerRadius: VPRadius.card))
        .accessibilityIdentifier("player.yawfGuide.selectedEpisode")
    }
}

struct YAWFPlayerNextContent: View {
    let read: YAWFPlayerNextWorkspace.Read?
    let isOpening: Bool
    let message: String?
    let retry: () -> Void
    let choose: (TorrentResult) -> Void
    let checkReplay: (Episode) -> Void
    var start: PlayerResumeChoice = .resume
    var changeStart: ((PlayerResumeChoice) -> Void)? = nil
    var selectedEpisode: Episode? = nil

    var body: some View {
        if let read {
            if let message {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(VPFont.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.yawfNext.error")
                Button("Check Again", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
            switch read {
            case .resume(let selection):
                let entry = selection.entry
                let coordinate = entry.coordinate.map { "S\($0.season)E\($0.episode)" } ?? "Next Episode"
                let restarts = start == .startOver
                let action = restarts ? "Start Over" : "Resume"
                VPPageHeading(title: selectedEpisode == nil ? "\(action) · \(coordinate)" : action, subtitle: entry.status)
                if !selection.choices.isEmpty, let changeStart {
                    YAWFSavedStartChoice(start: start, isOpening: isOpening,
                        identifier: "player.yawfNext.changeStart", changeStart: changeStart)
                }
                readyVersions(selection.versions, resumes: !restarts)
            case .next(.sources(let offer)):
                let episode = offer.episode
                sources(title: selectedEpisode == nil ? "Up Next · \(episode.shortLabel)" : "Ready Versions",
                        detail: offer.replaysCompletedEpisode ? "Watched" : (selectedEpisode == nil ? episode.title : nil),
                        versions: offer.versions, resumes: false)
            case .next(.alreadyWatched(let episode)):
                YAWFPlayerEpisodeSourcesHeader(episode: episode, context: "Already watched")
                Button {
                    checkReplay(episode)
                } label: {
                    Label("Check Versions", systemImage: "film.stack")
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, VPSpace.tight)
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Check versions of \(episode.shortLabel)")
                .accessibilityHint("Shows replay options without changing the current episode.")
                .accessibilityIdentifier("player.yawfNext.checkReplay")
            case .next(.unverifiedPosition(let episode)):
                VPStateCard(systemImage: "clock.badge.exclamationmark",
                    title: selectedEpisode == nil ? "Couldn’t verify the next position" : "Couldn’t verify this episode’s position",
                    message: "YAWF has conflicting history for S\(episode.seasonNumber)E\(episode.episodeNumber).",
                    actionTitle: "Check Again", action: retry)
            case .next(.noReleasedSuccessor):
                VPStateCard(systemImage: "calendar", title: "No released next episode found",
                    message: "YAWF hasn’t confirmed the next episode in this series.", actionTitle: "Check Again", action: retry)
            case .next(.resume):
                ProgressView("Checking ready sources…")
            }
        } else if let message {
            VPStateCard(systemImage: "exclamationmark.circle", title: selectedEpisode == nil ? "Couldn’t check Up Next" : "Couldn’t check this episode",
                message: message, actionTitle: "Try Again", action: retry)
        } else {
            ProgressView(selectedEpisode.map { "Checking \($0.shortLabel)…" } ?? "Checking the next episode…")
        }
    }

    @ViewBuilder
    private func sources(title: String, detail: String?, versions: YAWFReadyVersions, resumes: Bool) -> some View {
        VPPageHeading(title: title, subtitle: detail)
        if !versions.choices.isEmpty && !resumes {
            Text("Starts from the beginning.")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
        }
        readyVersions(versions, resumes: resumes)
    }

    @ViewBuilder
    private func readyVersions(_ versions: YAWFReadyVersions, resumes: Bool) -> some View {
        if isOpening { ProgressView("Checking the selected source…") }
        YAWFReadyVersionsView(versions: versions, action: resumes ? .resume : .play,
            isOpening: isOpening, retry: retry, choose: choose)
    }
}

struct YAWFPlayerEpisodeGuideContent: View {
    let seasons: [Season]?
    let selectedSeason: Int?
    let find: YAWFPlayerEpisodeGuideFindProjection
    let isFinding: Bool
    @Binding var searchText: String
    let seasonsFailed: Bool
    let episodesFailed: Bool
    var missingPlayingEpisode: YAWFPlayerEpisodeGuideWorkspace.PlayingTarget? = nil
    let current: Episode
    var progress: YAWFPlayerGuideProgress? = nil
    var retryProgress: (() -> Void)? = nil
    var toggleWatched: (() -> Void)? = nil
    let today: ReleaseCalendarDay
    let chooseSeason: (Int) -> Void
    let openFinder: () -> Void
    let closeFinder: () -> Void
    let followFinder: (YAWFPlayerEpisodeGuideFindProjection.SeasonOffer) -> Void
    let retrySeasons: () -> Void
    let retryEpisodes: () -> Void
    var retryPlayingEpisode: () -> Void = {}
    let showEpisode: (Episode) -> Void

    var body: some View {
        if seasonsFailed {
            VPStateCard(systemImage: "exclamationmark.circle", title: "Couldn’t load seasons",
                message: "The current episode hasn’t changed.", actionTitle: "Retry Seasons", action: retrySeasons)
        } else if let seasons, !seasons.isEmpty {
            let name = seasons.first { $0.seasonNumber == selectedSeason }?.name ?? "this season"
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                EpisodeSeasonNavigator(seasons: seasons, selectedNumber: selectedSeason,
                    accessibilityID: "player.yawfGuide.season", onSelect: chooseSeason)
                if !isFinding && find.canFind {
                    Button(action: openFinder) {
                        Label("Find Episode", systemImage: "magnifyingglass")
                            .frame(minHeight: VPSpace.minTapTarget)
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("player.yawfGuide.find.open")
                    watchFilter
                }
            }
            if isFinding {
                let offer = find.seasonOffer
                PlayerEpisodeFinder(text: $searchText, seasonLabel: name,
                    matchCount: !episodesFailed && find.query.isActive && find.matches?.isEmpty == false ? find.matches?.count : nil,
                    suggestedSeason: offer?.destination, onShowSeason: { number in
                        guard let offer, offer.destination.seasonNumber == number else { return }
                        followFinder(offer)
                    }, onClose: closeFinder, accessibilityNamespace: "player.yawfGuide.find")
                watchFilter
            }
            if episodesFailed {
                VPStateCard(systemImage: "exclamationmark.circle", title: "Couldn’t load this season",
                    message: "Try again or choose a different season.", actionTitle: "Retry Season", action: retryEpisodes)
            } else if let episodes = find.matches {
                if let missingPlayingEpisode {
                    YAWFPlayerMissingPlayingEpisode(label: missingPlayingEpisode.label, retry: retryPlayingEpisode)
                }
                if find.hasOnlyHiddenWatchedMatches, let toggleWatched {
                    PlayerEpisodeWatchFilterEmpty(isFinding: find.query.isActive, onShowWatched: toggleWatched)
                } else if !episodes.isEmpty {
                    if let retryProgress {
                        YAWFPlayerGuideProgressNotice(retry: retryProgress)
                    }
                    let playing = YAWFPlayerEpisodeGuideWorkspace.PlayingTarget(current)
                    LazyVStack(spacing: VPSpace.tight) {
                        ForEach(episodes) { episode in
                            let mark = progress?.mark(for: episode)
                            YAWFPlayerEpisodeGuideRow(episode: episode, isCurrent: playing.matches(episode),
                                today: today, progress: mark?.status, fraction: mark?.fraction) {
                                showEpisode(episode)
                            }
                            .id(YAWFPlayerEpisodeGuideWorkspace.ScrollAnchor.episode(.init(episode)))
                        }
                    }
                } else if missingPlayingEpisode == nil, find.isEmptySeason {
                    VPStateCard(systemImage: "rectangle.stack", title: "No episodes in this season",
                        message: "Check again or choose another season.", actionTitle: "Check Season Again", action: retryEpisodes)
                } else if find.query.isActive {
                    if find.seasonOffer == nil {
                        YAWFPlayerEpisodeGuideNoMatches(seasonLabel: name, unavailableSeason: find.unavailableSeason)
                    }
                }
            } else {
                ProgressView("Loading episodes…")
            }
        } else if seasons != nil {
            VPStateCard(systemImage: "rectangle.stack", title: "No seasons available",
                message: "YAWF hasn’t provided an episode guide for this series.", actionTitle: "Check Again", action: retrySeasons)
        } else {
            ProgressView("Loading seasons…")
        }
    }

    @ViewBuilder private var watchFilter: some View {
        if !find.hasOnlyHiddenWatchedMatches, let toggleWatched {
            PlayerEpisodeWatchFilterButton(isHidingWatched: find.isHidingWatched, onToggle: toggleWatched)
        }
    }
}

struct YAWFPlayerGoToPlayingButton: View {
    let go: () -> Void

    var body: some View {
        Button("Go to Playing", systemImage: "location", action: go)
            .buttonStyle(VPBarButtonStyle())
            .accessibilityHint("Shows the current episode without changing playback.")
            .accessibilityIdentifier("player.yawfGuide.goToPlaying")
    }
}

struct YAWFPlayerMissingPlayingEpisode: View {
    let label: String
    let retry: () -> Void

    var body: some View {
        VPStateCard(systemImage: "location.slash", title: "\(label) isn’t listed in this guide",
            message: "Your current episode hasn’t changed. You can still browse the other episodes.",
            actionTitle: "Check Season Again", action: retry)
            .accessibilityIdentifier("player.yawfGuide.playingMissing")
    }
}

struct YAWFPlayerEpisodeGuideNoMatches: View {
    let seasonLabel: String
    let unavailableSeason: Int?

    var body: some View {
        if let unavailableSeason {
            VPStateCard(systemImage: "magnifyingglass", title: "\(EpisodeSeasonGuide.title(for: unavailableSeason)) isn’t listed",
                message: "Try a listed season or find an episode in \(seasonLabel).")
                .accessibilityIdentifier("player.yawfGuide.find.seasonNotListed")
        } else {
            VPStateCard(systemImage: "magnifyingglass", title: "No matching episodes in \(seasonLabel)",
                message: "Try another title, episode number, or a label like S02E04.")
                .accessibilityIdentifier("player.yawfGuide.find.noMatches")
        }
    }
}

struct YAWFPlayerGuideProgressNotice: View {
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("Viewing progress unavailable. You can still check versions.")
                .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Retry Progress", systemImage: "arrow.clockwise", action: retry)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("player.yawfGuide.progress.retry")
        }
    }
}

struct YAWFPlayerEpisodeGuideRow: View {
    let episode: Episode
    let isCurrent: Bool
    let today: ReleaseCalendarDay
    var progress: YAWFPlayerGuideProgress.Status? = nil
    var fraction: Double? = nil
    let showSources: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var canShowSources: Bool {
        YAWFPlayerEpisodeGuideNavigation.offersSources(for: episode, isCurrent: isCurrent, today: today)
    }

    var resumeFraction: Double? {
        guard canShowSources, case .stoppedAt = progress, let fraction, fraction > 0, fraction < 1 else { return nil }
        return fraction
    }

    var body: some View {
        if canShowSources {
            Button(action: showSources) {
                card(status: progress?.label, symbol: "chevron.right")
            }
                .buttonStyle(.plain)
                #if os(visionOS)
                .hoverEffect(.highlight)
                #endif
                .accessibilityHint("Checks available versions without changing the current episode")
                .accessibilityIdentifier("player.yawfGuide.episode.\(episode.id)")
        } else {
            card(status: isCurrent ? "Now Playing"
                : (episode.airDate.flatMap(ReleaseCalendarDay.init(rawValue:)) == nil ? "Release unconfirmed" : "Not yet released"),
                symbol: isCurrent ? "play.fill" : nil)
                .accessibilityElement(children: .combine)
        }
    }

    private func card(status: String?, symbol: String?) -> some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.card)
        return HStack(alignment: .center, spacing: VPSpace.normal) {
            if !dynamicTypeSize.isAccessibilitySize, let still = episode.stillURL {
                EpisodeLandscapeArtwork(episodeStillURL: still, seriesBackdropURL: nil, seriesPosterURL: nil) {
                    VPColor.contentPlane
                }
                .frame(width: 120, height: 68)
                .clipShape(.rect(cornerRadius: VPRadius.control))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                let runtime = PlayerMetadataTextPolicy.runtime(episode.runtime)
                Text([episode.shortLabel, runtime.map(PlayerMetadataTextPolicy.runtimeLabel)]
                    .compactMap { $0 }.joined(separator: "  ·  "))
                    .font(VPFont.captionEmph).monospacedDigit().foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(PlayerMetadataTextPolicy.text(episode.title, limit: 180) ?? "Episode \(episode.episodeNumber)")
                    .font(.title3.weight(.semibold)).foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let status {
                    Text(status).font(isCurrent ? VPFont.captionEmph : VPFont.caption)
                        .foregroundStyle(isCurrent ? VPColor.textPrimary : VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let resumeFraction {
                    VPProgressBar(value: resumeFraction, height: 5, tint: VPColor.accentLight)
                        .frame(maxWidth: 180)
                        .accessibilityLabel("Episode progress")
                        .accessibilityIdentifier("player.yawfGuide.progress.\(episode.id)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let symbol { Image(systemName: symbol).foregroundStyle(VPColor.textSecondary).accessibilityHidden(true) }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
        .background(isCurrent ? VPColor.accent.opacity(0.15) : VPColor.neutral.opacity(0.06), in: shape)
        .overlay { shape.strokeBorder(isCurrent ? VPColor.accent.opacity(0.48) : VPColor.specularDim).allowsHitTesting(false) }
        .contentShape(shape)
    }
}
