import Foundation
import Observation

/// A lease for the exact native presentation and episode that opened a browser.
struct ExpandedEpisodeBrowserContext: Equatable {
    let presentationID: UUID
    let sourceID: String
    let sourceRevision: UUID
    let episodeID: String
    let scope: PlaybackSessionScope
    let isGuest: Bool
}

enum ExpandedEpisodeBrowserRoute: Equatable {
    case episodes
    case nextSources(PlayerSessionRequest.NextEpisodeCandidate)
    case downloads(PlayerSessionRequest.NextEpisodeCandidate)
    case downloadVersions(PlayerSessionRequest.NextEpisodeCandidate)

    init(recovery: PlayerNextEpisodeRecoveryAction, next: PlayerSessionRequest.NextEpisodeCandidate) {
        self = recovery == .sources ? .nextSources(next) : .downloads(next)
    }

    func owns(next: PlayerSessionRequest.NextEpisodeCandidate?, scope: PlaybackSessionScope) -> Bool {
        switch self {
        case .episodes: return scope != .serverHistory
        case .nextSources(let target): return scope.allowsOnlineFeatures && target == next
        case .downloads(let target): return scope == .downloadsOnly && target == next
        case .downloadVersions(let target):
            return scope.tracksLocalViewing && target.downloadCoordinate != nil && target == next
        }
    }

    func workspace(for stream: StreamInfo) -> PlayerEpisodeWorkspace {
        switch self {
        case .downloads, .downloadVersions: return .downloads
        default: return .initial(for: stream)
        }
    }

    var downloadVersionTarget: PlayerSessionRequest.NextEpisodeCandidate? {
        if case .downloadVersions(let target) = self { return target }
        return nil
    }

    func sourceEpisode(mediaID: String) -> Episode? {
        guard case .nextSources(let target) = self,
              !target.episodeId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              EpisodePlaybackCoordinate(season: target.seasonNumber, episode: target.episodeNumber) != nil else { return nil }
        var episode = Episode(id: target.episodeId, mediaId: mediaID,
            seasonNumber: target.seasonNumber, episodeNumber: target.episodeNumber)
        let title = PlayerMetadataTextPolicy.text(target.title, limit: 180)
        let prefix = episode.shortLabel + " - "
        if let title, title != episode.shortLabel {
            episode.title = title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
        }
        if let details = target.details?.matching(target.episodeId),
           details.playbackCoordinate == EpisodePlaybackCoordinate(season: episode.seasonNumber, episode: episode.episodeNumber) {
            episode.overview = details.overview
            episode.runtime = details.runtime
        }
        return episode
    }
}

struct PlayerEpisodeNextSeasonTarget: Equatable {
    let episodeID: String
    let mediaID: String
    let coordinate: EpisodePlaybackCoordinate
    let title: String

    var shortLabel: String { String(format: "S%02dE%02d", coordinate.season, coordinate.episode) }
}

struct PlayerEpisodePreviousTarget: Equatable {
    let playingID: String
    let playing: EpisodePlaybackCoordinate

    var season: Int { playing.episode > 1 ? playing.season : playing.season - 1 }
}

struct PlayerEpisodeCatalogSelection: Equatable {
    let episode: Episode
    let choice: PlayerResumeChoice
    let shownHistory: WatchHistory?

    @MainActor var actionTitle: String {
        if choice == .resume, PlayerEpisodeBrowserModel.offersRestart(shownHistory),
           let position = PlayerEpisodeBrowserModel.status(shownHistory) { return position }
        if choice == .startOver, shownHistory?.isCompleted != true { return "Start from Beginning" }
        return PlayerEpisodeBrowserModel.primaryAction(shownHistory)
    }
}

/// A season the viewer browsed, not the title's watched position. The
/// player retains only this number, never a provider catalog or history.
struct PlayerEpisodeGuideVisit {
    struct Scope: Equatable {
        let mediaID: String
        let episodeID: String?
        let coordinate: EpisodePlaybackCoordinate?
        let playbackScope: PlaybackSessionScope
        let dataGeneration: UInt64
        let isGuest: Bool
    }

    struct Lease: Equatable {
        let id = UUID()
        let scope: Scope
        let initialSeason: Int?
    }

    private var active: Lease?
    private var lastSeason: Int?

    mutating func begin(in scope: Scope) -> Lease {
        if active?.scope != scope { lastSeason = nil }
        let lease = Lease(scope: scope, initialSeason: lastSeason)
        active = lease
        return lease
    }

    mutating func remember(_ season: Int, for lease: Lease, in scope: Scope?) {
        guard active == lease, lease.scope == scope,
              EpisodePlaybackCoordinate(season: season, episode: 1) != nil else { return }
        lastSeason = season
    }
}

/// Only opening and explicit navigation get to position the guide. The
/// viewport belongs to the viewer after that, even if the catalog changes.
struct PlayerEpisodeCatalogScroll {
    enum Anchor: Hashable { case start, finder, positionRecovery, episode(String) }

    struct Command: Equatable {
        let revision: UUID
        let anchor: Anchor?
    }

    private(set) var position = PlayerEpisodeBrowserModel.CatalogPosition.opening
    private(set) var mayOfferOpeningShortcut = true
    private var revision = UUID()
    private var season: Int?
    private var preservesFind = false
    private var isPending = true
    var hasPendingNavigation: Bool { isPending }

    mutating func navigate(to position: PlayerEpisodeBrowserModel.CatalogPosition, season: Int,
                           preservingFind: Bool = false) {
        self.position = position
        self.season = season
        preservesFind = preservingFind
        revision = UUID()
        isPending = true
    }

    mutating func takeControl(keepingOpeningShortcut: Bool = false) {
        if isPending, position == .opening, !keepingOpeningShortcut {
            // In the compact guide a late Next Episode card would shift
            // the list even without an explicit scroll command.
            mayOfferOpeningShortcut = false
        }
        isPending = false
    }

    @MainActor
    func pendingCommand(in model: PlayerEpisodeBrowserModel, controlsScrollWithList: Bool,
                        isFinding: Bool) -> Command? {
        guard isPending, model.phase == .loaded, season == nil || model.selectedSeason == season else { return nil }
        let anchor: Anchor?
        switch position {
        case .opening:
            guard !isFinding, !model.isCheckingPlayingEpisode else { return nil }
            let id = model.catalogScrollEpisodeID(for: position,
                controlsScrollWithList: controlsScrollWithList, isFiltering: false)
            // Inline controls present a Next Episode card at the start.
            // Count that as settled without moving the viewport.
            anchor = id.map(Anchor.episode)
        case .playing:
            guard !isFinding, let id = model.catalogScrollEpisodeID(for: position,
                controlsScrollWithList: controlsScrollWithList, isFiltering: false) else { return nil }
            anchor = .episode(id)
        case .nextSeason(let target):
            guard !isFinding, model.selectedSeason == target.coordinate.season else { return nil }
            anchor = model.episodeID(for: target).map(Anchor.episode) ?? .start
        case .previous(let target):
            guard !isFinding, model.seasonRefresh != .checking, model.previousEpisodeTarget == target else { return nil }
            anchor = model.previousEpisode(for: target).map { .episode($0.id) } ?? .start
        case .foundEpisode(let target):
            guard !isFinding, model.seasonRefresh != .checking, model.selectedSeason == target.coordinate.season else { return nil }
            anchor = model.episodeFoundInOtherSeason(target).map { .episode($0.id) } ?? .start
        case .seasonBeginning:
            guard !isFinding || preservesFind else { return nil }
            anchor = isFinding && controlsScrollWithList ? .finder : .start
        }
        return Command(revision: revision, anchor: anchor)
    }

    mutating func consume(_ command: Command) -> Bool {
        guard isPending, command.revision == revision else { return false }
        isPending = false
        return true
    }
}

/// A guide visit keeps its catalog position when the Downloads list is
/// mounted in its place. This never writes viewing history or a season choice.
/// Scroll observations aren't observable state: only switching the workspace
/// or changing the catalog needs to rebuild the guide.
@MainActor
final class PlayerEpisodeWorkspaceViewport {
    struct Scope: Equatable {
        let mediaID: String
        let season: Int
        let query: PlayerEpisodeFindQuery
        let showsFinder: Bool
        let hidesWatched: Bool
        let includesProgress: Bool
        let dataGeneration: UInt64

        fileprivate func sharesCatalog(with other: Self) -> Bool {
            mediaID == other.mediaID && season == other.season && includesProgress == other.includesProgress
                && dataGeneration == other.dataGeneration
        }
    }

    fileprivate enum Place: Hashable {
        case top
        case episode(id: String, number: Int)
    }

    struct Return: Equatable {
        fileprivate let visit: UUID
        fileprivate let place: Place
        let anchor: PlayerEpisodeCatalogScroll.Anchor
    }

    private struct Visibility {
        let scope: Scope
        let rows: [Episode]
        let anchors: Set<PlayerEpisodeCatalogScroll.Anchor>
    }

    private(set) var visit = UUID()
    private var geometry: (scope: Scope, atTop: Bool)?
    private var visibility: Visibility?
    private var saved: (scope: Scope, place: Place)?
    private var canRestore = false
    private var issuedPlace: Place?

    func observeTop(_ atTop: Bool?, scope: Scope, visit: UUID) {
        guard owns(visit) else { return }
        geometry = atTop.map { (scope, $0) }
    }

    func observeVisible(_ anchors: [PlayerEpisodeCatalogScroll.Anchor], rows: [Episode], scope: Scope, visit: UUID) {
        guard owns(visit) else { return }
        visibility = .init(scope: scope, rows: rows, anchors: Set(anchors))
    }

    func switchWorkspace(toCatalog: Bool, scope: Scope?, rows: [Episode], navigationPending: Bool) {
        if !toCatalog {
            let place = navigationPending ? nil : scope.flatMap { currentPlace(in: $0, rows: rows) }
            saved = scope.flatMap { scope in place.map { (scope, $0) } }
        }
        visit = UUID()
        geometry = nil
        visibility = nil
        issuedPlace = nil
        canRestore = toCatalog && saved != nil
    }

    func pendingReturn(scope: Scope?, rows: [Episode], navigationPending: Bool) -> Return? {
        guard canRestore, !navigationPending, let scope, let saved, saved.scope == scope else { return nil }
        let place: Place
        switch saved.place {
        case let .episode(id, number):
            place = rows.contains { $0.id == id && $0.seasonNumber == scope.season && $0.episodeNumber == number }
                ? saved.place : .top
        case .top:
            place = .top
        }
        let anchor: PlayerEpisodeCatalogScroll.Anchor = switch place {
        case .top: .start
        case let .episode(id, _): .episode(id)
        }
        return .init(visit: visit, place: place, anchor: anchor)
    }

    func takeReturn(_ command: Return, scope: Scope?, rows: [Episode], navigationPending: Bool) -> Bool {
        guard pendingReturn(scope: scope, rows: rows, navigationPending: navigationPending) == command else { return false }
        issuedPlace = command.place
        canRestore = false
        return true
    }

    func cancelReturn() {
        canRestore = false
        issuedPlace = nil
        saved = nil
    }

    func retire() {
        cancelReturn()
        visit = UUID()
        geometry = nil
        visibility = nil
    }

    func owns(_ visit: UUID) -> Bool { self.visit == visit }

    private func currentPlace(in scope: Scope, rows: [Episode]) -> Place? {
        // A rapid second workspace switch must not record the new list's
        // initial top position before its return command has taken effect.
        if saved?.scope == scope, let place = issuedPlace ?? (canRestore ? saved?.place : nil) { return place }
        guard let geometry, geometry.scope.sharesCatalog(with: scope) else { return nil }
        if geometry.atTop { return .top }
        // Filter changes can leave either callback's value unchanged. Resolve
        // the last measured targets against the live rows only on workspace
        // switch, not on every visibility callback while the list scrolls.
        guard let visibility, visibility.scope.sharesCatalog(with: scope) else { return nil }
        let measured = Set(visibility.rows.lazy
            .filter { $0.seasonNumber == scope.season && visibility.anchors.contains(.episode($0.id)) }
            .map { Place.episode(id: $0.id, number: $0.episodeNumber) })
        return rows.lazy.filter { $0.seasonNumber == scope.season }
            .map { Place.episode(id: $0.id, number: $0.episodeNumber) }
            .first(where: measured.contains)
    }
}

@MainActor @Observable
final class PlayerEpisodeBrowserModel {
    enum Phase: Equatable { case loading, loaded, failed(String) }
    enum SeasonRefresh: Equatable { case idle, checking, failed(String) }
    enum HistoryAvailability: Equatable { case checking, confirmed, unavailable }
    enum CatalogPosition: Equatable {
        case opening
        case seasonBeginning
        case playing(season: Int, requestID: UUID)
        case nextSeason(PlayerEpisodeNextSeasonTarget)
        case previous(PlayerEpisodePreviousTarget)
        case foundEpisode(EpisodeOtherSeasonSearch.Target)
    }

    private(set) var phase: Phase = .loading
    private(set) var seasonRefresh: SeasonRefresh = .idle
    private(set) var seasons: [Season] = []
    private(set) var episodes: [Episode] = []
    private(set) var conflictingEpisodeNumbers: [Int] = []
    private(set) var selectedSeason: Int?
    private(set) var watchStates: [String: WatchHistory] = [:]
    private var hasCheckedCatalogHistory = false
    private(set) var includesProgress: Bool
    private(set) var historyAvailability: HistoryAvailability = .checking
    private(set) var confirmedPlayingEpisode: Episode?
    private(set) var isCheckingPlayingEpisode = false
    private let preferredSeason: Int?
    private let initialBrowsedSeason: Int?
    private let onBrowseSeason: (Int) -> Void
    @ObservationIgnored private var lastReportedBrowseSeason: Int?
    private let currentEpisodeID: String?
    private let currentCoordinate: EpisodePlaybackCoordinate?
    private let makeCatalog: () async throws -> PlayerEpisodeCatalog
    private let loadCachedPlayingEpisode: () async throws -> Episode?
    private let loadHistory: ([Episode]) async throws -> [String: WatchHistory]
    private var catalog: PlayerEpisodeCatalog?
    private var otherSeasonSearchRevision = UUID()
    private var conflictingSeasonCounts: Set<Int> = []
    private var requestID: UUID?
    @ObservationIgnored private var historyReadID: UUID?
    @ObservationIgnored private var playingEpisodeLookup: Task<Void, Never>?
    @ObservationIgnored private var didCheckPlayingEpisode = false

    init(preferredSeason: Int?, currentEpisodeID: String? = nil, currentCoordinate: EpisodePlaybackCoordinate? = nil,
         includesProgress: Bool = true, initialBrowsedSeason: Int? = nil, onBrowseSeason: @escaping (Int) -> Void = { _ in },
         makeCatalog: @escaping () async throws -> PlayerEpisodeCatalog,
         loadCachedPlayingEpisode: @escaping () async throws -> Episode? = { nil },
         loadHistory: @escaping ([Episode]) async throws -> [String: WatchHistory]) {
        let episodeID = Self.normalizedEpisodeID(currentEpisodeID)
        self.currentEpisodeID = episodeID
        let coordinate = currentCoordinate ?? episodeID.flatMap(EpisodePlaybackCoordinate.init(episodeID:))
        self.currentCoordinate = coordinate
        self.preferredSeason = coordinate?.season ?? preferredSeason
        self.includesProgress = includesProgress
        self.initialBrowsedSeason = initialBrowsedSeason
        self.onBrowseSeason = onBrowseSeason
        self.lastReportedBrowseSeason = initialBrowsedSeason
        self.makeCatalog = makeCatalog
        self.loadCachedPlayingEpisode = loadCachedPlayingEpisode
        self.loadHistory = loadHistory
    }

    var playingEpisode: Episode? {
        guard !isCheckingPlayingEpisode else { return nil }
        return Self.playingEpisode(in: episodes, episodeID: currentEpisodeID, coordinate: playingCoordinate)
    }

    struct CatalogMatches {
        let episodes: [Episode]
        let hiddenWatchedCount: Int

        var hasOnlyHiddenWatchedMatches: Bool { episodes.isEmpty && hiddenWatchedCount > 0 }
    }

    var canFilterWatchedEpisodes: Bool {
        includesProgress && hasCheckedCatalogHistory && !isCheckingPlayingEpisode
    }

    func catalogMatches(_ query: PlayerEpisodeFindQuery, hidingWatched: Bool) -> CatalogMatches {
        let matches = query.matching(episodes)
        guard hidingWatched, canFilterWatchedEpisodes else {
            return .init(episodes: matches, hiddenWatchedCount: 0)
        }
        let playingID = playingEpisode?.id
        let visible = matches.filter { $0.id == playingID || watchStates[$0.id]?.isCompleted != true }
        return .init(episodes: visible, hiddenWatchedCount: matches.count - visible.count)
    }

    private var playingCoordinate: EpisodePlaybackCoordinate? {
        currentCoordinate ?? confirmedPlayingEpisode.flatMap {
            EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber)
        }
    }

    var playingSeason: Int? { playingCoordinate?.season }
    var playingEpisodeCoordinate: EpisodePlaybackCoordinate? { playingCoordinate }
    var playingEpisodeIdentity: String? { currentEpisodeID }

    func playingLabel(fallbackTitle: String?) -> String? {
        let title = PlayerEpisodeDisplayPolicy.normalized(fallbackTitle)
        guard let coordinate = playingCoordinate,
              let number = PlayerEpisodeDisplayPolicy.label(season: coordinate.season, episode: coordinate.episode) else {
            return title ?? confirmedPlayingEpisode?.displayTitle
        }
        if let title, title == number || title.hasPrefix(number + " ") { return title }
        return PlayerEpisodeDisplayPolicy.label(season: coordinate.season, episode: coordinate.episode,
            title: title ?? confirmedPlayingEpisode?.title)
    }

    var selectedCatalogSeason: Season? {
        seasons.first { $0.seasonNumber == selectedSeason }
    }

    var canFindEpisodes: Bool {
        // A season page can fail independently of the verified season index.
        // A typed coordinate can still navigate to another known season.
        (phase == .loaded && !episodes.isEmpty)
            || (catalog != nil && seasons.contains { $0.seasonNumber != selectedSeason })
    }

    func seasonSuggestedByFinder(_ query: PlayerEpisodeFindQuery) -> Season? {
        guard catalog != nil else { return nil }
        return query.suggestedSeason(current: selectedSeason, known: seasons)
    }

    func otherSeasonSearchScope(dataGeneration: UInt64) -> EpisodeOtherSeasonSearch.Scope? {
        guard catalog != nil, phase != .loading, seasonRefresh != .checking, let selectedSeason,
              seasons.count <= DetailSeriesCatalogBudgetPolicy.maximumSeasons else { return nil }
        let others = seasons.filter {
            $0.seasonNumber != selectedSeason && EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: 1) != nil
        }
        return .init(owner: .player(guideRevision: otherSeasonSearchRevision, dataGeneration: dataGeneration),
            currentSeason: selectedSeason, seasons: others)
    }

    func searchOtherSeasons(_ search: EpisodeOtherSeasonSearch, batch: EpisodeOtherSeasonSearch.Batch,
                            ownsIntent: () -> Bool) async -> EpisodeOtherSeasonSearch.Outcome {
        guard case .player(_, let dataGeneration) = search.scope.owner, search.batch == batch else { return .abandoned }
        func ownsSearch() -> Bool {
            !Task.isCancelled && ownsIntent() && search.scope == otherSeasonSearchScope(dataGeneration: dataGeneration)
        }
        guard ownsSearch(), let catalog else { return .abandoned }
        let knownSeries = catalog.seriesAliases.union(episodes.map(\.mediaId))
        var found: [EpisodeOtherSeasonSearch.Match] = [], failed: [Int] = []
        for number in batch.seasons {
            guard ownsSearch(), let season = search.scope.seasons.first(where: { $0.seasonNumber == number }) else { return .abandoned }
            do {
                let rows = try await EpisodeCatalogReadPolicy.$freshSeason.withValue(batch.isRetry ? number : nil) {
                    try await catalog.episodes(number)
                }
                guard ownsSearch() else { return .abandoned }
                try DetailSeriesCatalogBudgetPolicy.validateEpisodeCount(rows.count)
                guard rows.isEmpty || knownSeries.isEmpty || rows.contains(where: { knownSeries.contains($0.mediaId) }) else {
                    failed.append(number)
                    continue
                }
                let reviewed = reviewedSeason(rows, season: number, seriesAliases: knownSeries)
                if let match = search.match(in: reviewed.episodes, season: season) { found.append(match) }
                if reviewed.episodes.count < season.episodeCount || reviewed.episodes.count < rows.count
                    || !reviewed.conflicts.isEmpty || conflictingSeasonCounts.contains(number) {
                    failed.append(number)
                }
            } catch {
                guard ownsSearch() else { return .abandoned }
                failed.append(number)
            }
        }
        return .found(found, failed: failed)
    }

    var canStartCatalogPlayback: Bool {
        phase == .loaded && !isCheckingPlayingEpisode
            && (currentEpisodeID == nil || playingCoordinate != nil || didCheckPlayingEpisode)
    }

    var canChooseCatalogPlayback: Bool {
        canStartCatalogPlayback && historyAvailability == .confirmed
    }

    func canChooseCatalogEpisode(_ episode: Episode, choice: PlayerResumeChoice = .resume) -> Bool {
        canStartCatalogPlayback && (choice == .startOver || historyAvailability == .confirmed)
            && !isPlaying(episode) && episodes.contains(episode)
    }

    func reviewedSelection(for episode: Episode) -> PlayerEpisodeCatalogSelection? {
        guard includesProgress, canChooseCatalogPlayback,
              let current = episodes.first(where: {
                  $0.id == episode.id && $0.mediaId == episode.mediaId
                      && $0.seasonNumber == episode.seasonNumber && $0.episodeNumber == episode.episodeNumber
              }), canChooseCatalogEpisode(current) else { return nil }
        let history = watchStates[current.id]
        return .init(episode: current, choice: Self.playbackChoice(history), shownHistory: history)
    }

    var jumpToPlayingSeason: Int? {
        guard let playingSeason, seasons.contains(where: { $0.seasonNumber == playingSeason }) else { return nil }
        // If the current season was refreshed without the playing row, scrolling
        // to the top is not a successful "Go to Playing".
        guard playingSeason != selectedSeason || phase == .loading || playingEpisode != nil else { return nil }
        return playingSeason
    }

    func catalogScrollEpisodeID(for position: CatalogPosition, controlsScrollWithList: Bool,
                                isFiltering: Bool) -> String? {
        guard phase == .loaded, !isFiltering else { return nil }
        switch position {
        case .opening:
            // A regular sheet already identifies the playing episode in
            // its pinned header. Lead with the next actionable card.
            guard !controlsScrollWithList, conflictingEpisodeNumbers.isEmpty, let playing = playingEpisode else { return nil }
            return episodeDirectlyAfter(playing)?.id ?? playing.id
        case .seasonBeginning:
            return nil
        case .playing(let season, _):
            guard let playing = playingEpisode else { return nil }
            return selectedSeason == season && playing.seasonNumber == season ? playing.id : nil
        case .nextSeason(let target):
            return episodeID(for: target)
        case .previous(let target):
            return previousEpisode(for: target)?.id
        case .foundEpisode(let target):
            return episodeFoundInOtherSeason(target)?.id
        }
    }

    func episodeFoundInOtherSeason(_ target: EpisodeOtherSeasonSearch.Target) -> Episode? {
        guard phase == .loaded, selectedSeason == target.coordinate.season,
              !conflictingEpisodeNumbers.contains(target.coordinate.episode) else { return nil }
        return target.episode(in: episodes)
    }

    func nextSeasonTarget(for candidate: PlayerSessionRequest.NextEpisodeCandidate?) -> PlayerEpisodeNextSeasonTarget? {
        guard phase == .loaded, conflictingEpisodeNumbers.isEmpty, let candidate, let playing = playingEpisode,
              !conflictingSeasonCounts.contains(playing.seasonNumber), !conflictingSeasonCounts.contains(candidate.seasonNumber),
              selectedSeason == playing.seasonNumber, candidate.episodeNumber == 1,
              let coordinate = EpisodePlaybackCoordinate(season: playing.seasonNumber, episode: playing.episodeNumber),
              let snapshot = EpisodeSuccessorSnapshot(coordinate: coordinate, expectedEpisodeID: playing.id,
                  episodes: episodes),
              snapshot.followingSeason(in: seasons) == candidate.seasonNumber,
              let next = EpisodePlaybackCoordinate(season: candidate.seasonNumber, episode: candidate.episodeNumber),
              let id = Self.normalizedEpisodeID(candidate.episodeId), id != Self.normalizedEpisodeID(playing.id),
              EpisodePlaybackCoordinate(episodeID: id).map({ $0 == next }) ?? true else { return nil }
        let title = PlayerMetadataTextPolicy.text(candidate.title, limit: 180)
            ?? String(format: "S%02dE%02d", next.season, next.episode)
        return .init(episodeID: id, mediaID: playing.mediaId, coordinate: next, title: title)
    }

    func episodeID(for target: PlayerEpisodeNextSeasonTarget) -> String? {
        guard phase == .loaded, selectedSeason == target.coordinate.season else { return nil }
        return episodes.first {
            $0.mediaId == target.mediaID && $0.seasonNumber == target.coordinate.season
                && $0.episodeNumber == target.coordinate.episode && Self.normalizedEpisodeID($0.id) == target.episodeID
        }?.id
    }

    var previousEpisodeTarget: PlayerEpisodePreviousTarget? {
        guard phase == .loaded, !isCheckingPlayingEpisode,
              let playingID = currentEpisodeID, let playing = playingCoordinate,
              playing.episode > 1 || playing.season > 1 else { return nil }
        if selectedSeason == playing.season, playingEpisode == nil { return nil }
        let target = PlayerEpisodePreviousTarget(playingID: playingID, playing: playing)
        return seasons.contains { $0.seasonNumber == target.season } ? target : nil
    }

    func previousEpisode(for target: PlayerEpisodePreviousTarget) -> Episode? {
        guard previousEpisodeTarget == target, selectedSeason == target.season else { return nil }
        if target.playing.episode > 1 {
            return episodes.first { $0.episodeNumber == target.playing.episode - 1 }
        }
        // A prior season's last delivered row is not necessarily its finale.
        // Require the same boundary proof used in forward continuation.
        guard !requiresSeasonIndexReview(for: target), conflictingEpisodeNumbers.isEmpty, let last = episodes.last,
              let coordinate = EpisodePlaybackCoordinate(season: last.seasonNumber, episode: last.episodeNumber),
              let snapshot = EpisodeSuccessorSnapshot(coordinate: coordinate, expectedEpisodeID: last.id, episodes: episodes,
                  mediaIDs: Set(episodes.map(\.mediaId))),
              snapshot.followingSeason(in: seasons) == target.playing.season else { return nil }
        return last
    }

    func requiresSeasonIndexReview(for target: PlayerEpisodePreviousTarget) -> Bool {
        target.playing.episode == 1
            && (conflictingSeasonCounts.contains(target.season) || conflictingSeasonCounts.contains(target.playing.season))
    }

    func openingShortcutEpisode(for position: CatalogPosition, controlsScrollWithList: Bool,
                                isFinding: Bool) -> Episode? {
        guard phase == .loaded, position == .opening, controlsScrollWithList,
              !isFinding, let playing = playingEpisode else { return nil }
        return episodeDirectlyAfter(playing)
    }

    private func episodeDirectlyAfter(_ playing: Episode) -> Episode? {
        episodes.first {
            $0.seasonNumber == playing.seasonNumber
                && $0.episodeNumber > playing.episodeNumber && $0.episodeNumber - playing.episodeNumber == 1
        }
    }

    func isPlaying(_ episode: Episode) -> Bool {
        guard let currentEpisodeID else { return false }
        if Self.normalizedEpisodeID(episode.id) == currentEpisodeID { return true }
        return Self.playingEpisode(in: [episode], episodeID: currentEpisodeID, coordinate: playingCoordinate) != nil
    }

    private static func normalizedEpisodeID(_ id: String?) -> String? {
        guard let trimmed = id?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return IMDbIdentifierPolicy.canonicalEpisodeID(from: trimmed) ?? trimmed
    }

    static func playingEpisode(in episodes: [Episode], episodeID: String?, coordinate: EpisodePlaybackCoordinate?) -> Episode? {
        guard let episodeID = normalizedEpisodeID(episodeID) else { return nil }
        let key = coordinate ?? EpisodePlaybackCoordinate(episodeID: episodeID)
        if let exact = episodes.first(where: {
            guard normalizedEpisodeID($0.id) == episodeID else { return false }
            guard let key else { return true }
            return $0.seasonNumber == key.season && $0.episodeNumber == key.episode
        }) { return exact }
        guard let key else { return nil }
        return episodes.first { $0.seasonNumber == key.season && $0.episodeNumber == key.episode }
    }

    func load() async {
        guard !Task.isCancelled else { return }
        otherSeasonSearchRevision = UUID()
        cancelPlayingEpisodeLookup()
        didCheckPlayingEpisode = false
        let id = UUID(); requestID = id
        historyReadID = nil
        phase = .loading; episodes = []; seasons = []; catalog = nil; watchStates = [:]
        conflictingEpisodeNumbers = []
        conflictingSeasonCounts = []
        hasCheckedCatalogHistory = false
        historyAvailability = .checking
        seasonRefresh = .idle
        do {
            let service = try await makeCatalog()
            guard accepts(id) else { return }
            identifyPlayingEpisodeIfNeeded()
            let loaded = try await service.seasons()
            guard accepts(id) else { return }
            // The picker needs unique rows, but deduping the display cannot
            // turn disagreeing counts into proof of a season boundary.
            var firstCounts: [Int: Int] = [:]
            for season in loaded where season.seasonNumber >= 0 {
                if let count = firstCounts.updateValue(season.episodeCount, forKey: season.seasonNumber),
                   count != season.episodeCount {
                    conflictingSeasonCounts.insert(season.seasonNumber)
                }
            }
            var seen = Set<Int>()
            seasons = loaded.filter { $0.seasonNumber >= 0 && seen.insert($0.seasonNumber).inserted }
                .sorted { $0.seasonNumber < $1.seasonNumber }
            catalog = service
            guard !seasons.isEmpty else {
                cancelPlayingEpisodeLookup()
                selectedSeason = nil; historyAvailability = .confirmed; phase = .loaded; return
            }
            // The guide can accept a season choice while this lookup is held.
            // Wait only when it could change which season opens by default.
            let available = Set(seasons.map(\.seasonNumber))
            let retained = [selectedSeason, initialBrowsedSeason].compactMap { $0 }.first(where: available.contains)
            if retained == nil, seasons.count > 1 {
                await playingEpisodeLookup?.value
                guard accepts(id) else { return }
            }
            let requestedSeason = [retained, playingSeason, preferredSeason].compactMap { $0 }.first(where: available.contains)
            guard let season = seasons.first(where: { $0.seasonNumber == requestedSeason }) ?? seasons.first else { return }
            await loadSeason(season.seasonNumber, id: id) { service }
            if accepts(id) { await playingEpisodeLookup?.value }
        } catch {
            if accepts(id) {
                cancelPlayingEpisodeLookup()
                phase = .failed(Self.catalogErrorMessage(error))
            }
        }
    }

    func selectSeason(_ season: Int) async {
        guard !Task.isCancelled, let catalog, seasons.contains(where: { $0.seasonNumber == season }) else { return }
        let id = UUID(); requestID = id
        await loadSeason(season, id: id) { catalog }
    }

    func retryEpisodes() async {
        guard !Task.isCancelled, phase != .loading, seasonRefresh != .checking else { return }
        guard let season = selectedCatalogSeason else {
            // The season index itself did not load.
            await load()
            return
        }
        let id = UUID(); requestID = id
        // Re-read the configured provider, but do not make a known season
        // depend on a second request for the whole season index.
        await loadSeason(season.seasonNumber, id: id, refreshing: true, using: makeCatalog)
    }

    func cancel() {
        otherSeasonSearchRevision = UUID()
        requestID = nil
        historyReadID = nil
        seasonRefresh = .idle
        cancelPlayingEpisodeLookup()
    }

    /// Returns true when leaving the guide abandons an unverified season
    /// change and its scroll request.
    @discardableResult
    func suspendCatalog() -> Bool {
        cancel()
        if phase != .loaded, let pending = selectedSeason, let lastReportedBrowseSeason,
           pending != lastReportedBrowseSeason {
            // Unlike an explicit Retry, returning from another workspace
            // should reopen the last season the viewer could browse.
            selectedSeason = lastReportedBrowseSeason
            return true
        }
        // Keep this visit's catalog and last known progress. On return the
        // same season needs a new history read, not a new catalog request.
        if includesProgress, phase == .loaded, !episodes.isEmpty {
            historyAvailability = .checking
        }
        return false
    }

    func resumeCatalog() async {
        guard !Task.isCancelled else { return }
        if phase != .loaded {
            await load()
        } else {
            if !seasons.isEmpty { identifyPlayingEpisodeIfNeeded() }
            if historyAvailability == .checking { await retryHistory() }
        }
    }

    func retryHistory() async {
        guard historyAvailability != .confirmed else { return }
        await refreshHistory()
    }

    func setIncludesProgress(_ includesProgress: Bool) {
        guard self.includesProgress != includesProgress else { return }
        self.includesProgress = includesProgress
        watchStates = [:]
        hasCheckedCatalogHistory = false
        // Privacy changes invalidate saved positions, not the catalog. This
        // also applies to a same-season refresh with its old rows mounted.
        historyReadID = nil
        guard phase == .loaded else { return }
        historyAvailability = includesProgress && !episodes.isEmpty ? .checking : .confirmed
    }

    func refreshHistory() async {
        guard !Task.isCancelled, phase == .loaded, includesProgress,
              seasonRefresh != .checking, historyReadID == nil else { return }
        // Keep the last verified card visible; Resume waits for confirmation.
        await readHistory()
    }

    private func accepts(_ id: UUID) -> Bool { requestID == id && !Task.isCancelled }

    func identifyPlayingEpisodeIfNeeded() {
        guard !Task.isCancelled, !didCheckPlayingEpisode, playingEpisodeLookup == nil,
              playingCoordinate == nil, let currentEpisodeID else { return }
        isCheckingPlayingEpisode = true
        let lookup = loadCachedPlayingEpisode
        playingEpisodeLookup = Task { [weak self] in
            let cached = try? await lookup()
            guard !Task.isCancelled, let self else { return }
            if let cached, Self.normalizedEpisodeID(cached.id) == currentEpisodeID,
               let coordinate = EpisodePlaybackCoordinate(season: cached.seasonNumber, episode: cached.episodeNumber) {
                self.confirmedPlayingEpisode = cached
                // An explicitly selected season may already have rows. Keep
                // its position and discard only a conflicting reused ID.
                self.episodes.removeAll {
                    Self.normalizedEpisodeID($0.id) == currentEpisodeID
                        && ($0.seasonNumber != coordinate.season || $0.episodeNumber != coordinate.episode)
                }
                let visibleIDs = Set(self.episodes.map(\.id))
                self.watchStates = self.watchStates.filter { visibleIDs.contains($0.key) }
            }
            self.playingEpisodeLookup = nil
            self.didCheckPlayingEpisode = true
            self.isCheckingPlayingEpisode = false
            if let playing = self.playingEpisode { self.confirmedPlayingEpisode = playing }
        }
    }

    private func cancelPlayingEpisodeLookup() {
        playingEpisodeLookup?.cancel()
        playingEpisodeLookup = nil
        isCheckingPlayingEpisode = false
    }

    private func loadSeason(_ season: Int, id: UUID, refreshing: Bool = false,
                            using catalogForRequest: () async throws -> PlayerEpisodeCatalog) async {
        guard accepts(id) else { return }
        otherSeasonSearchRevision = UUID()
        historyReadID = nil
        let retainsRows = refreshing && phase == .loaded && selectedSeason == season
            && (!episodes.isEmpty || !conflictingEpisodeNumbers.isEmpty)
        seasonRefresh = retainsRows ? .checking : .idle
        selectedSeason = season
        if !retainsRows {
            phase = .loading; episodes = []; watchStates = [:]
            conflictingEpisodeNumbers = []
            hasCheckedCatalogHistory = false
            historyAvailability = .checking
        }
        defer {
            if requestID == id, seasonRefresh == .checking { seasonRefresh = .idle }
        }
        do {
            let catalog = try await catalogForRequest()
            guard accepts(id) else { return }
            if !retainsRows { self.catalog = catalog }
            let loaded = try await EpisodeCatalogReadPolicy.$freshSeason.withValue(refreshing ? season : nil) {
                try await catalog.episodes(season)
            }
            guard accepts(id) else { return }
            self.catalog = catalog
            let reviewed = reviewedSeason(loaded, season: season, seriesAliases: catalog.seriesAliases)
            // A same-season refresh can keep a verified filter over the
            // same rows while progress is checked again. New rows never
            // inherit the previous snapshot's watched decisions.
            if !retainsRows || episodes != reviewed.episodes {
                watchStates = [:]
                hasCheckedCatalogHistory = false
            }
            episodes = reviewed.episodes
            conflictingEpisodeNumbers = reviewed.conflicts
            if let playingEpisode,
               EpisodePlaybackCoordinate(season: playingEpisode.seasonNumber, episode: playingEpisode.episodeNumber) != nil {
                confirmedPlayingEpisode = playingEpisode
            }
            seasonRefresh = .idle
            phase = .loaded
            // Remember only a usable visit. A failed, empty, or superseded
            // selection must not replace the season the viewer can return to.
            if !reviewed.episodes.isEmpty, lastReportedBrowseSeason != season {
                lastReportedBrowseSeason = season
                onBrowseSeason(season)
            }
            await readHistory(catalogRequest: id)
        } catch {
            if accepts(id) {
                let message = Self.catalogErrorMessage(error)
                if retainsRows {
                    seasonRefresh = .failed(message)
                    // Starting the season check retired the prior read's
                    // request. Finish confirming progress for the retained rows.
                    if historyAvailability == .checking { await readHistory(catalogRequest: id) }
                } else {
                    phase = .failed(message)
                }
            }
        }
    }

    private func reviewedSeason(_ loaded: [Episode], season: Int, seriesAliases: Set<String>)
        -> (episodes: [Episode], conflicts: [Int]) {
        let seasonRows = loaded.filter {
            $0.seasonNumber == season && EpisodePlaybackCoordinate(season: season, episode: $0.episodeNumber) != nil
        }
        let returnedSeries = Set(seasonRows.map(\.mediaId))
        let knownSeries = returnedSeries.intersection(seriesAliases)
        // A scoped provider may use a different stable ID. Accept its one
        // coherent series, but never guess which of several series it meant.
        if knownSeries.isEmpty, returnedSeries.count > 1 {
            return ([], Set(seasonRows.map(\.episodeNumber)).sorted())
        }
        let knownPlayingCoordinate = playingCoordinate
        var firstByNumber: [Int: (id: String, episode: Episode)] = [:]
        var numberByID: [String: Int] = [:]
        var conflicts = Set<Int>()
        for row in seasonRows where knownSeries.isEmpty || knownSeries.contains(row.mediaId) {
            let number = row.episodeNumber
            guard let id = Self.normalizedEpisodeID(row.id),
                  !row.mediaId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                conflicts.insert(number)
                continue
            }
            if let otherNumber = numberByID.updateValue(number, forKey: id), otherNumber != number {
                conflicts.insert(otherNumber)
                conflicts.insert(number)
            }
            if let encoded = EpisodePlaybackCoordinate(episodeID: id),
               encoded.season != season || encoded.episode != number {
                conflicts.insert(number)
                continue
            }
            if let knownPlayingCoordinate, id == currentEpisodeID,
               knownPlayingCoordinate.season != season || knownPlayingCoordinate.episode != number {
                conflicts.insert(number)
                continue
            }
            if let first = firstByNumber[number] {
                if first.id != id { conflicts.insert(number) }
            } else {
                firstByNumber[number] = (id, row)
            }
        }
        let verified = firstByNumber.values.map(\.episode).filter { !conflicts.contains($0.episodeNumber) }
        return (verified.sorted { $0.episodeNumber < $1.episodeNumber }, conflicts.sorted())
    }

    private static func catalogErrorMessage(_ error: Error) -> String {
        if error is CancellationError { return "The guide request was interrupted. Try again." }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: return "The guide request was interrupted. Try again."
            case .timedOut: return "The episode guide took too long to respond. Try again."
            case .notConnectedToInternet, .networkConnectionLost:
                return "Check your connection to load the episode guide."
            default: return "Couldn’t reach the episode guide. Try again."
            }
        }
        guard let message = (error as? LocalizedError)?.errorDescription,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "Couldn’t load the episode guide. Try again."
        }
        return PlayerViewStatePolicy.userVisibleErrorDescription(message)
    }

    private func readHistory(catalogRequest: UUID? = nil) async {
        guard !Task.isCancelled, historyReadID == nil, catalogRequest == nil || requestID == catalogRequest else { return }
        guard includesProgress, !episodes.isEmpty else { historyAvailability = .confirmed; return }
        let catalogOwner = requestID
        let id = UUID()
        historyReadID = id
        historyAvailability = .checking
        defer { if historyReadID == id { historyReadID = nil } }
        do {
            let history = try await loadHistory(episodes)
            guard !Task.isCancelled, includesProgress, historyReadID == id, requestID == catalogOwner else { return }
            let visibleIDs = Set(episodes.map(\.id))
            watchStates = history.filter { visibleIDs.contains($0.key) }
            hasCheckedCatalogHistory = true
            historyAvailability = .confirmed
        } catch {
            // A retired request cannot publish an error, but an independently
            // cancelled read on this still-open guide must offer Retry.
            guard !Task.isCancelled, includesProgress, historyReadID == id, requestID == catalogOwner else { return }
            historyAvailability = .unavailable
        }
    }

    static func candidate(_ episode: Episode) -> PlayerSessionRequest.NextEpisodeCandidate {
        .init(episode: episode)
    }

    static func preferredSeason(episodeID: String?, recoverySeason: Int?) -> Int? {
        guard let episodeID, let token = episodeID.range(of: #"(?:^|-)s[0-9]{1,4}e[0-9]{1,6}$"#,
                                                         options: [.regularExpression, .caseInsensitive]) else {
            return recoverySeason.flatMap { (0...9_999).contains($0) ? $0 : nil }
        }
        let value = episodeID[token].lowercased().drop(while: { $0 != "s" }).dropFirst()
        let parts = value.split(separator: "e")
        guard parts.count == 2, let episode = Int(parts[1]), (1...100_000).contains(episode) else { return nil }
        return Int(parts[0])
    }

    static func status(_ history: WatchHistory?, lastChecked: Bool = false) -> String? {
        guard let history else { return nil }
        if history.isCompleted { return lastChecked ? "Last checked: Watched" : "Watched" }
        guard let time = WatchProgressResumePolicy.resumeTime(for: history) else { return nil }
        let seconds = Int(min(history.viewedSeconds(at: time), Double(Int.max / 2)))
        let position = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return lastChecked ? "Last known position: \(position)" : "Resume from \(position)"
    }

    static func primaryAction(_ history: WatchHistory?) -> String {
        if history?.isCompleted == true { return "Play Again" }
        if offersRestart(history) { return "Resume" }
        return "Play"
    }

    static func offersRestart(_ history: WatchHistory?) -> Bool {
        guard let history, !history.isCompleted else { return false }
        return WatchProgressResumePolicy.resumeTime(for: history) != nil
    }

    static func playbackChoice(_ history: WatchHistory?, restarting: Bool = false) -> PlayerResumeChoice {
        restarting || history?.isCompleted == true ? .startOver : .resume
    }
}
