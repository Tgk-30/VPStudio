import Foundation

/// In-memory navigation only; never stores a stream URL or credentials.
struct PlayerEpisodeSourceSelection: Identifiable {
    enum Purpose: Equatable {
        case nextEpisode
        case replaceCurrentSource
    }

    let id = UUID()
    let ownerSessionID: UUID
    let preview: MediaPreview
    var purpose: Purpose = .nextEpisode
    var closingCheckpoint: Task<Void, Never>?

    func matchesCurrentVideo(item: MediaItem?, episode: Episode?) -> Bool {
        guard let item, item.type == preview.type,
              matchesMedia(id: item.id, tmdbID: item.tmdbId) else { return false }
        guard preview.type == .series else { return episode == nil }
        guard let episode, let episodeID = preview.episodeId,
              episode.mediaId == item.id || matchesMedia(id: episode.mediaId, tmdbID: nil) else { return false }
        if let encoded = EpisodePlaybackCoordinate(episodeID: episode.id),
           encoded.season != episode.seasonNumber || encoded.episode != episode.episodeNumber { return false }
        if let season = preview.seasonNumber, let number = preview.episodeNumber {
            return episode.seasonNumber == season && episode.episodeNumber == number
        }
        return episode.id == episodeID
    }

    private func matchesMedia(id: String, tmdbID: Int?) -> Bool {
        if let expected = IMDbIdentifierPolicy.appScopedID(in: preview.id),
           let actual = IMDbIdentifierPolicy.appScopedID(in: id) {
            return actual == expected
        }
        if id == preview.id { return true }
        guard let expected = MetadataProviderIdentifierPolicy.tmdbID(from: preview.id) ?? preview.tmdbId,
              let actual = MetadataProviderIdentifierPolicy.tmdbID(from: id) ?? tmdbID else { return false }
        return actual == expected
    }

    static func recoveryPreview(for session: PlayerSessionRequest, episodeID: String?) -> MediaPreview? {
        guard session.episodeId == episodeID, !session.isTransportRedactedRestoration,
              !session.mediaId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let type: MediaType
        let coordinate: EpisodePlaybackCoordinate?
        if let episodeID {
            guard !episodeID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  session.mediaDetails?.type != .movie else { return nil }
            let stored = session.episodeDetails?.matching(episodeID)?.playbackCoordinate ?? session.pendingNextEpisodeLookup
            let encoded = EpisodePlaybackCoordinate(episodeID: episodeID)
            if let stored, let encoded, stored != encoded { return nil }
            coordinate = stored ?? encoded
            type = .series
        } else {
            // Never convert a series missing its episode into a movie search.
            guard session.mediaDetails?.type == .movie || (session.mediaDetails == nil
                && (session.mediaId.hasPrefix("movie-") || session.mediaId.hasPrefix("omdb:movie:"))) else { return nil }
            coordinate = nil
            type = .movie
        }
        let originalTitle = session.mediaDetails?.type == type
            ? session.mediaDetails?.catalogOriginalTitle(for: session.tmdbId) : nil
        return MediaPreview(id: session.imdbId ?? session.mediaId, type: type, title: session.mediaTitle,
            year: session.mediaDetails?.year, posterPath: session.posterPath, backdropPath: session.backdropPath,
            tmdbId: session.tmdbId, episodeId: episodeID, seasonNumber: coordinate?.season,
            episodeNumber: coordinate?.episode, episodeTitle: session.episodeDisplayTitle,
            catalogOriginalTitle: originalTitle)
    }
}

/// Ready-only discovery for the video still attached to the player. This
/// does not reserve a browser recovery or create a new player session.
struct PlayerInSessionSourceTarget: Equatable {
    let sessionID: UUID
    let mediaID: String
    let preview: MediaPreview
    private let episodeAirDate: String?

    init?(session: PlayerSessionRequest, episodeID: String?) {
        guard session.playbackScope.allowsOnlineFeatures,
              let preview = PlayerEpisodeSourceSelection.recoveryPreview(for: session, episodeID: episodeID) else { return nil }
        // An opaque series episode without coordinates must not become a
        // whole-season search or use the previous episode's coordinates.
        if preview.type == .series {
            guard let season = preview.seasonNumber, let number = preview.episodeNumber,
                  EpisodePlaybackCoordinate(season: season, episode: number) != nil else { return nil }
        }
        sessionID = session.id
        mediaID = session.mediaId
        self.preview = preview
        if let episode = session.episodeDetails?.matching(episodeID)?.catalogEpisode(mediaID: session.mediaId),
           episode.seasonNumber == preview.seasonNumber, episode.episodeNumber == preview.episodeNumber {
            episodeAirDate = episode.airDate
        } else {
            episodeAirDate = nil
        }
    }

    @MainActor func configure(_ model: DetailViewModel) {
        model.setPreviewContext(preview)
        var media = MediaItem(id: mediaID, type: preview.type, title: preview.title,
            year: preview.year, tmdbId: preview.tmdbId)
        media.catalogOriginalTitle = preview.catalogOriginalTitle
        model.mediaItem = media
        if let id = preview.episodeId, let season = preview.seasonNumber, let number = preview.episodeNumber {
            let episode = Episode(id: id, mediaId: mediaID, seasonNumber: season, episodeNumber: number,
                title: preview.episodeTitle, airDate: episodeAirDate)
            model.selectedSeason = season
            model.episodes = [episode]
            model.selectedEpisode = episode
        }
        model.torrentSearch.beginPickerPresentation()
    }

    @MainActor func readyRows(in model: DetailViewModel) -> [TorrentResult] {
        guard ownsRows(in: model) else { return [] }
        return model.torrentSearch.detailPickerRows.filter(\.isInstantPlaybackCandidate)
    }

    @MainActor func currentReadySelection(_ presented: TorrentResult, in model: DetailViewModel) -> TorrentResult? {
        guard ownsRows(in: model) else { return nil }
        return model.torrentSearch.currentReadySelection(matching: presented)
    }

    @MainActor func resolve(_ presented: TorrentResult, in model: DetailViewModel,
                            ownsPage: @MainActor () -> Bool) async -> DetailManualPlaybackSource {
        guard !Task.isCancelled, ownsPage(), ownsRows(in: model) else { return .superseded }
        guard let row = currentReadySelection(presented, in: model) else { return .failed }
        let result = await model.resolveManualPlaybackSource(torrent: row, intent: .readyOnly,
            preferringReadyFile: model.torrentSearch.readyFilePreference(checkingCombinedFiles: preview.type == .series))
        guard !Task.isCancelled, ownsPage(), currentReadySelection(presented, in: model) != nil else { return .superseded }
        return result
    }

    /// SwiftUI can update the navigation destination before destroying its
    /// old state. A new episode must not inherit that page's source rows.
    @MainActor private func ownsRows(in model: DetailViewModel) -> Bool {
        guard model.mediaItem?.id == mediaID, model.mediaItem?.type == preview.type,
              model.selectedEpisode?.id == preview.episodeId else { return false }
        guard preview.type == .series else { return true }
        return model.selectedSeason == preview.seasonNumber
            && model.selectedEpisode?.seasonNumber == preview.seasonNumber
            && model.selectedEpisode?.episodeNumber == preview.episodeNumber
    }
}

/// Request-local until the existing session commits the new episode. Never
/// publish alternate releases on the outgoing episode or in scene storage.
struct PlayerEpisodeOpeningChoices {
    let sessionID: UUID
    let generation: UInt64
    let episode: PlayerSessionRequest.NextEpisodeCandidate
    let selection: PlayerEpisodeContinuation.Selection
    let filters: SourceFilterOptions

    #if os(visionOS)
    @MainActor func reserve(for session: PlayerSessionRequest, generation current: UInt64) -> PlayerOpeningReserve? {
        guard sessionID == session.id, generation == current, session.playbackScope == .standard,
              session.episodeId == episode.episodeId, !session.resumeOnOpen, !session.stream.streamURL.isFileURL,
              PlayerSourceChoicePolicy.matchesCheckedDestination(selection.stream, current: session.stream),
              let target = PlayerInSessionSourceTarget(session: session, episodeID: episode.episodeId),
              target.preview.seasonNumber == episode.seasonNumber, target.preview.episodeNumber == episode.episodeNumber
        else { return nil }
        return PlayerOpeningReserve(target: target, generation: generation, primary: session.stream,
            release: selection.release, rows: selection.unissued, filters: filters, limit: selection.remainingAttempts)
    }
    #endif
}

#if os(visionOS)
/// Resume can surface another cut, but only the viewer may choose it.
/// Keep this out of both the automatic retry path and the playback queue.
@MainActor
final class PlayerResumeVersions {
    let id = UUID()
    private let reserve: PlayerOpeningReserve
    var rows: [TorrentResult] { reserve.remaining }

    init(_ reserve: PlayerOpeningReserve) {
        self.reserve = reserve
    }

    func available(for stream: StreamInfo, target: PlayerInSessionSourceTarget?, generation: UInt64,
                   now: ContinuousClock.Instant = .now) -> PlayerResumeVersions? {
        guard !rows.isEmpty, reserve.owns(stream, target: target, generation: generation, now: now) else { return nil }
        return self
    }

    func matchesVideo(_ stream: StreamInfo, target: PlayerInSessionSourceTarget) -> Bool {
        !stream.streamURL.isFileURL && PlayerOpeningReserve.matchesEpisode(stream.fileName, target: target)
    }

    func retire() { reserve.retire() }
}

/// One-tap Play usually resolves just one URL. Keep at most two other
/// already-ready releases, not a second indexer task or a prefetch of links.
@MainActor
final class PlayerOpeningReserve {
    private let target: PlayerInSessionSourceTarget
    private let generation: UInt64
    private let expires = ContinuousClock.now + .seconds(120)
    fileprivate private(set) var remaining: [TorrentResult]
    private var attempted: [StreamInfo]
    private var checking = false
    var remainingCount: Int { remaining.count }

    convenience init?(target: PlayerInSessionSourceTarget, generation: UInt64, primary: StreamInfo, release: TorrentResult,
                      rows: [TorrentResult], search: TorrentSearchState, forResume: Bool = false) {
        self.init(target: target, generation: generation, primary: primary, release: release, rows: rows,
                  filters: search.sourceFilterOptions, limit: AutomaticPlaybackSourceBudget.maximumAttempts - 1,
                  search: search, forResume: forResume)
    }

    fileprivate init?(target: PlayerInSessionSourceTarget, generation: UInt64, primary: StreamInfo, release: TorrentResult,
                      rows: [TorrentResult], filters: SourceFilterOptions, limit: Int, search: TorrentSearchState? = nil,
                      forResume: Bool = false) {
        guard (1..<AutomaticPlaybackSourceBudget.maximumAttempts).contains(limit) else { return nil }
        let policy = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        var seen: Set<PlaybackSourceIdentity> = [.init(release)]
        var choices: [TorrentResult] = []
        var progressiveAlternative: TorrentResult?
        for row in rows where row.isInstantPlaybackCandidate {
            // A new picker should rediscover server and header-bound links.
            if forResume, row.resolutionAuthority != .localDebrid || row.directStreamRequestHeaders != nil { continue }
            // Keep the first choice. An exact direct match still wins, but
            // two unissued links must not crowd out a progressive MP4 just
            // because the rejected release and provider rows use HEVC.
            var changesCodec = false
            if choices.count == limit {
                guard !row.requiresDebridResolution, let first = choices.first else { continue }
                changesCodec = row.codec != first.codec
                if changesCodec {
                    guard progressiveAlternative == nil, Self.isProgressiveAlternative(row, to: first) else { continue }
                } else {
                    guard AutomaticPlaybackSourceBudget.canUseDirectFallback(row, whileWaitingFor: first) else { continue }
                }
            }
            guard !seen.contains(.init(row)), SourceFilterPolicy.shouldKeep(row, options: filters),
                  search?.hasObservedNativeRejection(for: row, route: policy, context: .playerEpisode) != true,
                  policy.unavailableMode(forKnownDirect: row, filters: filters) == nil else { continue }
            if row.requiresDebridResolution || row.resolutionAuthority == .yawfStream {
                guard row.isCached, row.hasResolvableDebridHash else { continue }
            } else {
                guard let direct = row.directStreamInfo, !direct.matchesPlaybackRequest(primary),
                      !TorrentResult.isStremioDebridResolverURL(direct.streamURL, indexerName: row.indexerName),
                      SourceFilterPolicy.shouldKeepResolved(direct, options: filters) else { continue }
            }
            if target.preview.type == .series {
                let combined = search?.isKnownCombinedFile(row) ?? (row.explicitDirectVideoFileName.flatMap {
                    EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: $0)
                } != nil)
                guard !combined,
                      Self.matchesEpisode(row.explicitDirectVideoFileName ?? row.title, target: target) else { continue }
            }
            if changesCodec {
                progressiveAlternative = row
                continue
            }
            seen.insert(.init(row))
            if choices.count == limit { choices.removeLast() }
            choices.append(row)
            if choices.count == limit, limit == 1 || choices.contains(where: { !$0.requiresDebridResolution }) { break }
        }
        if let progressiveAlternative, choices.last?.requiresDebridResolution == true {
            choices[choices.count - 1] = progressiveAlternative
        }
        guard !choices.isEmpty else { return nil }
        self.target = target
        self.generation = generation
        remaining = choices
        attempted = [primary]
    }

    private static func isProgressiveAlternative(_ row: TorrentResult, to preferred: TorrentResult) -> Bool {
        guard row.quality == preferred.quality, row.hdr == preferred.hdr, row.audio == preferred.audio,
              row.codec == .h265 || (row.codec == .h264 && row.hdr == .sdr),
              [.aac, .ac3, .eac3].contains(row.audio),
              AutomaticPlaybackSourceBudget.canUseDirectFallback(row, whileWaitingFor: preferred, scope: .anyKnownFormat),
              let name = row.explicitDirectVideoFileName,
              ["mp4", "mov", "m4v"].contains((name as NSString).pathExtension.lowercased()),
              SpatialVideoTitleDetector.stereoMode(fromTitle: name) == .mono,
              SpatialVideoTitleDetector.stereoMode(fromTitle: row.title) == .mono,
              !NativeISOHigh10ReleaseHint.matches(fileName: name) else { return false }
        return true
    }

    fileprivate static func matchesEpisode(_ name: String, target: PlayerInSessionSourceTarget) -> Bool {
        guard target.preview.type == .series else { return true }
        guard let season = target.preview.seasonNumber, let episode = target.preview.episodeNumber else { return false }
        switch EpisodeTokenMatcher.fileClaim(title: name, season: season, episode: episode) {
        case .bundle, .conflicts: return false
        case .standalone, .episodeOnly, .unlabeled: return true
        }
    }

    func owns(_ source: StreamInfo, target live: PlayerInSessionSourceTarget?, generation: UInt64,
              now: ContinuousClock.Instant = .now) -> Bool {
        guard live == target, self.generation == generation, now < expires,
              let issued = attempted.last, issued.matchesPlaybackRequest(source) else { return false }
        // The queue may have assigned a process-local key on a path
        // collision. That does not permit changes to the file or authority.
        return PlayerSourceChoicePolicy.matchesCheckedDestination(
            issued.identifyingPlaybackVariant(matching: source), current: source)
    }

    func retire() {
        remaining.removeAll()
        attempted.removeAll()
    }

    /// Consume each candidate once, even when its cached claim has expired.
    /// The normal picker commit still checks the live mode and both sets of
    /// source limits. A delayed provider never has authority to start a movie.
    func recover(using model: DetailViewModel, ownsOpening: @escaping @MainActor () -> Bool,
                 accept: (PlayerReadySourceFinderChoice) async throws -> Void) async {
        guard !checking, !Task.isCancelled, ownsOpening() else { return }
        checking = true
        defer { checking = false }
        target.configure(model)
        let deadline = min(expires, ContinuousClock.now + AutomaticPlaybackSourceBudget.readyLink)
        while !remaining.isEmpty, !Task.isCancelled, ownsOpening(), ContinuousClock.now < deadline {
            let row = remaining.removeFirst()
            let (result, usedAlternate) = await model.resolveOpeningChoice(row, alternate: remaining.first,
                deadline: deadline, ownsOpening: ownsOpening, accepts: { [self] stream in
                    !stream.streamURL.isFileURL && Self.matchesEpisode(stream.fileName, target: target)
                        && !attempted.contains(where: { $0.matchesPlaybackRequest(stream) })
                        && !PlayerSourceChoicePolicy.CopyRefusals(files: [.apple: attempted]).contains(stream, in: .apple)
                        && PlayerSourceChoicePolicy.route(for: stream, mode: .apple, scope: .standard) == .avPlayer
                })
            if usedAlternate, !remaining.isEmpty { remaining.removeFirst() }
            guard !Task.isCancelled, ownsOpening(), ContinuousClock.now < deadline else { return }
            switch result {
            case .superseded: return
            case .instant(let stream, let release):
                do {
                    try await accept(.init(release: release, stream: stream))
                    attempted.append(stream)
                    return
                } catch is PlayerSourceChoicePolicy.ReadyFinderRefusal {
                    continue
                } catch {
                    return
                }
            default: continue
            }
        }
    }
}
#endif

extension AppState {
    #if os(visionOS)
    // Episode transitions keep the window's original request and session ID.
    // Only the committed episode owns the current opening attempts.
    func openingReserve(for sessionID: UUID?, episodeID: String?) -> PlayerOpeningReserve? {
        guard let sessionID, let session = activePlayerSession, session.id == sessionID,
              session.episodeId == episodeID, !isPlayerSessionClosing(sessionID), !isResettingAllData else { return nil }
        return session.openingReserve
    }
    #endif

    func inSessionSourceTarget(sessionID: UUID?, episodeID: String?) -> PlayerInSessionSourceTarget? {
        guard let sessionID, let session = activePlayerSession, session.id == sessionID,
              episodeSourceSelection == nil, !isPlayerSessionClosing(sessionID), !isResettingAllData else { return nil }
        return PlayerInSessionSourceTarget(session: session, episodeID: episodeID)
    }

    var presentableEpisodeSourceSelection: PlayerEpisodeSourceSelection? {
        guard let selection = episodeSourceSelection, activePlayerSession == nil,
              !isMainWindowSuppressedForPlayer, !isPlayerSessionClosing(selection.ownerSessionID),
              !isResettingAllData else { return nil }
        return selection
    }

    func requestEpisodeSourceSelection(sessionID: UUID?, next: PlayerSessionRequest.NextEpisodeCandidate) -> Bool {
        guard let sessionID, let session = activePlayerSession, session.id == sessionID,
              session.playbackScope.allowsOnlineFeatures, session.nextEpisode == next, !session.isTransportRedactedRestoration,
              !isPlayerSessionClosing(sessionID), !isResettingAllData,
              !session.mediaId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              next.seasonNumber > 0, next.episodeNumber > 0, !next.episodeId.isEmpty else { return false }
        episodeSourceSelection = PlayerEpisodeSourceSelection(ownerSessionID: sessionID, preview: MediaPreview(
            id: session.imdbId ?? session.mediaId, type: .series, title: session.mediaTitle,
            posterPath: session.posterPath, backdropPath: session.backdropPath, tmdbId: session.tmdbId,
            episodeId: next.episodeId, seasonNumber: next.seasonNumber, episodeNumber: next.episodeNumber
        ))
        return true
    }

    func currentSourceRecoveryPreview(sessionID: UUID?, episodeID: String?) -> MediaPreview? {
        guard let sessionID, let session = activePlayerSession, session.id == sessionID,
              session.playbackScope.allowsOnlineFeatures,
              episodeSourceSelection == nil, !isPlayerSessionClosing(sessionID), !isResettingAllData else { return nil }
        return PlayerEpisodeSourceSelection.recoveryPreview(for: session, episodeID: episodeID)
    }

    func requestCurrentSourceRecovery(sessionID: UUID?, episodeID: String?) -> Bool {
        guard let sessionID, let preview = currentSourceRecoveryPreview(sessionID: sessionID, episodeID: episodeID) else {
            return false
        }
        episodeSourceSelection = PlayerEpisodeSourceSelection(ownerSessionID: sessionID, preview: preview,
            purpose: .replaceCurrentSource)
        return true
    }

    func attachCurrentSourceClosingCheckpoint(sessionID: UUID?, task: Task<Void, Never>?) {
        guard let sessionID, episodeSourceSelection?.ownerSessionID == sessionID,
              episodeSourceSelection?.purpose == .replaceCurrentSource else { return }
        episodeSourceSelection?.closingCheckpoint = task
    }

    /// The browser and picker may mount without waiting for a database write.
    /// A replacement player must not read its resume position before that write.
    func waitForCurrentSourceRecovery(selectionID: UUID) async -> Bool {
        guard !Task.isCancelled, let selection = presentableEpisodeSourceSelection,
              selection.id == selectionID, selection.purpose == .replaceCurrentSource else { return false }
        await selection.closingCheckpoint?.value
        return !Task.isCancelled && presentableEpisodeSourceSelection?.id == selectionID
    }

    func dismissEpisodeSourceSelection(id: UUID?) {
        guard let selection = episodeSourceSelection, selection.id == id else { return }
        episodeSourceSelection = nil
        if QARuntimeOptions.isEnabled { PlaybackTrace.emit("QA episode source selection dismissed") }
    }
}
