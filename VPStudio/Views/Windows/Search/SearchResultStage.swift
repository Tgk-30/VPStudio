import SwiftUI

extension SearchViewModel {
    var displayedTitleSpotlight: MediaPreview? {
        // Provisional rows don't have a committed catalog or route yet.
        // A same-scope refresh, however, retains the delivered title and
        // cursor. Keep its banner and grid omission in the same layout.
        guard isShowingTitleSearch, matchedTitleQuery != nil, !hasProvisionalTitleResults else { return nil }
        if SearchResultsPresentationPolicy.showsSpotlight(
            isTitleSearch: true, resultCount: results.count, hasMore: hasMore
        ) {
            return results.first
        }
        // A requested episode is a navigation shortcut, not another sort
        // mode. Leave the rest of the catalog in the selected order.
        guard sortOption == .popularityDesc || TitleSearchQueryPolicy.intent(for: submittedQuery).episode != nil else { return nil }
        return exactTitleSpotlight
    }
}

/// The first pair is directly actionable. Appending another hidden release
/// must not discard the grid measurement while the viewer is scrolling.
enum SearchTitleComparisonLayout: Equatable, Sendable {
    static let previewCount = 2
    case hidden
    case visible([MediaPreview.ID], hasOverflow: Bool, lastOpenedID: MediaPreview.ID?)

    var visibleIDs: Set<MediaPreview.ID> {
        guard case .visible(let ids, _, _) = self else { return [] }
        return Set(ids)
    }

    init(titles: [MediaPreview], isExpanded: Bool, lastOpenedID: MediaPreview.ID? = nil) {
        guard !titles.isEmpty else { self = .hidden; return }
        let ids = titles.prefix(isExpanded ? titles.count : Self.previewCount).map(\.id)
        self = .visible(ids, hasOverflow: titles.count > Self.previewCount,
                        lastOpenedID: lastOpenedID.flatMap { ids.contains($0) ? $0 : nil })
    }
}

struct SearchTitleComparison: View {
    let titles: [MediaPreview]
    let query: String
    @Binding var isExpanded: Bool
    var artworkRequestsEnabled = true
    var lastOpenedID: MediaPreview.ID?
    let onSelect: (MediaPreview) -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .headline) private var pairWidth: CGFloat = 552

    private var requestedGuide: String? {
        let intent = TitleSearchQueryPolicy.intent(for: query)
        if let episode = intent.episode { return "Season \(episode.season), Episode \(episode.episode)" }
        if let season = intent.requestedSeason { return "Season \(season)" }
        return nil
    }

    var body: some View {
        let guide = requestedGuide
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            if let guide {
                Label(guide, systemImage: "tv")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize {
                    releases(columns: 2, guide: guide).frame(minWidth: pairWidth)
                }
                releases(columns: 1, guide: guide)
            }
            if titles.count > SearchTitleComparisonLayout.previewCount {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: VPSpace.tight) {
                        Text(isExpanded ? "Show fewer matches" : "Compare all matches")
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .accessibilityHidden(true)
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, VPSpace.normal)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .contentShape(.hoverEffect, VPPillShape())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("search.compare.matches")
            }
        }
    }

    private func releases(columns: Int, guide: String?) -> some View {
        let column = GridItem(.flexible(), spacing: VPSpace.snug, alignment: .top)
        let count = isExpanded ? titles.count : SearchTitleComparisonLayout.previewCount
        return LazyVGrid(columns: Array(repeating: column, count: columns), spacing: VPSpace.snug) {
            ForEach(titles.prefix(count)) { title in
                release(title, guide: guide)
            }
        }
    }

    private func release(_ title: MediaPreview, guide: String?) -> some View {
        let original = TitleSearchQueryPolicy.matchingOriginalTitle(for: title, query: query)
        let year = title.year.map { String($0) } ?? "Year unknown"
        let metadata = "\(title.type.displayName) · \(year)"
        let lastOpened = lastOpenedID == title.id
        let shape = RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous)
        let rating = title.ratingString
        let description = [title.title, original, metadata, rating.isEmpty ? nil : "Rating \(rating) out of 10",
                           lastOpened ? "Last opened" : nil].compactMap { $0 }.joined(separator: ", ")
        return Button {
            onSelect(title)
        } label: {
            HStack(spacing: VPSpace.snug) {
                cover(for: title)
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text(title.title).font(.headline)
                    if let original { Text(original).font(.subheadline) }
                    ViewThatFits(in: .horizontal) {
                        if !rating.isEmpty {
                            HStack(spacing: VPSpace.tight) {
                                Text(metadata)
                                Label(rating, systemImage: "star.fill").labelStyle(.titleAndIcon)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        Text(metadata)
                    }
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
                    if lastOpened {
                        Text("Last opened").font(.caption.weight(.semibold))
                            .foregroundStyle(VPColor.accentLight)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(VPSpace.snug)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(.primary.opacity(0.07), in: shape)
            .overlay { if lastOpened { shape.strokeBorder(VPColor.accentLight, lineWidth: 2) } }
            .contentShape(.hoverEffect, shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(description)
        .accessibilityHint(guide.map { "Open \($0)" } ?? "Open Details")
        .accessibilityIdentifier("search.compare.\(title.id)")
        .limitArtworkDemandToScrollViewport()
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func cover(for title: MediaPreview) -> some View {
        SecureAsyncArtworkImage(url: title.posterURL, maximumPixelSize: 144,
            cachedAlternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates,
            requestsEnabled: artworkRequestsEnabled) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    ZStack {
                        Rectangle().fill(.primary.opacity(0.08))
                        Image(systemName: title.type == .movie ? "film" : "tv")
                            .font(.system(size: 17))
                            .foregroundStyle(VPColor.textSecondary)
                    }
                }
        }
        .frame(width: 52, height: 78)
        .clipShape(.rect(cornerRadius: VPRadius.chip))
        .accessibilityHidden(true)
    }
}

struct SearchSpotlightResume: Equatable, Sendable {
    let history: WatchHistory
    let destination: MediaPreview
    let position: TimeInterval

    private var savedClock: String {
        let seconds = Int64(history.viewedSeconds(at: position))
        return seconds >= 3600
            ? String(format: "%lld:%02lld:%02lld", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%lld:%02lld", seconds / 60, seconds % 60)
    }

    var episodeLabel: String? {
        guard let season = destination.seasonNumber, let episode = destination.episodeNumber else { return nil }
        return "Season \(season) · Episode \(episode)"
    }

    var positionLabel: String { "Resume from \(savedClock)" }

    var progressFraction: Double? {
        // A Resume card is a checkpoint, not a completion indicator.
        // Don't turn an out-of-range source clock into a full progress bar.
        if let episode = history.episodeInterval {
            guard episode.contains(position) else { return nil }
        } else {
            guard position >= 0, position <= history.duration else { return nil }
        }
        return history.viewingFraction(at: position)
    }

    var resumeLayoutSummary: String {
        // A duration can arrive without changing the saved time. Its new
        // progress indicator still changes the exact-result layout.
        progressFraction == nil ? description : description + " (progress)"
    }

    var description: String {
        if let season = destination.seasonNumber, let episode = destination.episodeNumber {
            return "S\(season) · E\(episode) · \(savedClock)"
        }
        return "From \(savedClock)"
    }

    static func load(spotlight: MediaPreview, query: String, database: DatabaseManager) async throws -> Self? {
        guard TitleSearchQueryPolicy.exactPresentationMatcher(for: query)(spotlight) else { return nil }
        let requested = TitleSearchQueryPolicy.intent(for: query).episode
        let history: WatchHistory?
        if let requested {
            let id = "s\(requested.season)e\(requested.episode)"
            history = try await database.fetchEpisodePlaybackStates(mediaId: spotlight.id, episodeIDs: [id])[id]
        } else if spotlight.type == .series {
            history = try await database.fetchSearchSeriesPlaybackCheckpoint(mediaID: spotlight.id)
        } else {
            history = try await database.fetchTitlePlaybackCheckpoint(mediaID: spotlight.id, type: spotlight.type)
        }
        try Task.checkCancellation()
        guard let history, let position = WatchProgressResumePolicy.resumeTime(for: history),
              position < Double(Int.max) else { return nil }
        var destination = spotlight
        if spotlight.type == .series {
            guard let episodeID = history.episodeId else { return nil }
            let cached = try await database.fetchCachedEpisode(mediaId: history.mediaId, episodeId: episodeID)
            let cachedCoordinate = cached.flatMap { EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) }
            let encoded = EpisodePlaybackCoordinate(episodeID: episodeID)
            if let encoded, let cachedCoordinate, encoded != cachedCoordinate { return nil }
            guard let coordinate = cachedCoordinate ?? encoded, requested == nil || requested == coordinate else { return nil }
            destination.episodeId = episodeID
            destination.seasonNumber = coordinate.season
            destination.episodeNumber = coordinate.episode
            destination.episodeTitle = cached?.title
            destination.episodeStillPath = cached?.stillPath
        } else if history.episodeId != nil {
            return nil
        }
        try Task.checkCancellation()
        return .init(history: history, destination: destination, position: position)
    }
}

struct SearchSpotlightWatchedEpisode: Equatable, Sendable {
    let history: WatchHistory
    let destination: MediaPreview
    let coordinate: EpisodePlaybackCoordinate
    let authority: PlaybackTrackingAuthority
    let savedSuccessor: Episode?

    var label: String { Self.label(coordinate, title: destination.episodeTitle) }

    static func label(_ coordinate: EpisodePlaybackCoordinate, title: String?) -> String {
        let number = "S\(coordinate.season) · E\(coordinate.episode)"
        return title.flatMap { $0.isEmpty ? nil : "\(number) · \($0)" } ?? number
    }

    static func load(spotlight: MediaPreview, query: String, database: DatabaseManager) async throws -> Self? {
        guard spotlight.type == .series, TitleSearchQueryPolicy.intent(for: query).episode == nil,
              TitleSearchQueryPolicy.exactPresentationMatcher(for: query)(spotlight),
              let authority = try await database.playbackTrackingAuthority(),
              let continuation = try await database.fetchSearchEpisodeContinuation(mediaID: spotlight.id),
              let episodeID = continuation.history.episodeId else { return nil }
        let history = continuation.history
        let cached = try await database.fetchCachedEpisode(mediaId: history.mediaId, episodeId: episodeID)
        let cachedCoordinate = cached.flatMap { EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: $0.episodeNumber) }
        let encoded = EpisodePlaybackCoordinate(episodeID: episodeID)
        if let encoded, let cachedCoordinate, encoded != cachedCoordinate { return nil }
        guard let coordinate = cachedCoordinate ?? encoded,
              try await database.playbackTrackingAuthority() == authority else { return nil }
        try Task.checkCancellation()
        var destination = spotlight
        destination.episodeId = episodeID
        destination.seasonNumber = coordinate.season
        destination.episodeNumber = coordinate.episode
        destination.episodeTitle = cached?.title
        destination.episodeStillPath = cached?.stillPath
        return .init(history: history, destination: destination, coordinate: coordinate, authority: authority,
                     savedSuccessor: continuation.savedSuccessor)
    }

    func isCurrent(query: String, database: DatabaseManager) async throws -> Bool {
        try await Self.load(spotlight: destination, query: query, database: database) == self
    }

    func airedSavedSuccessor(on today: ReleaseCalendarDay = .today()) -> Episode? {
        guard let savedSuccessor, let aired = savedSuccessor.airDate.flatMap(ReleaseCalendarDay.init(rawValue:)),
              aired <= today else { return nil }
        return savedSuccessor
    }

    func canOfferNext(_ episode: Episode, query: String, database: DatabaseManager) async throws -> Bool {
        guard try await isCurrent(query: query, database: database) else { return false }
        if airedSavedSuccessor() == episode { return true }
        // A new guide must not resurrect a successor the shared persisted
        // continuation already rejected because it has been played.
        let states = try await database.fetchEpisodePlaybackStates(mediaId: destination.id,
            episodeIDs: [episode.id], catalogEpisodes: [episode])
        return states[episode.id] == nil && !Task.isCancelled
    }

    func next(using service: (any MetadataProvider)?, today: ReleaseCalendarDay = .today(),
              stillOwnsRead: () async throws -> Bool) async throws -> Episode? {
        guard coordinate.season > 0, try await stillOwnsRead() else { return nil }
        if let saved = airedSavedSuccessor(on: today) { return saved }
        guard let service else { return nil }
        func requireOwnership() async throws {
            try Task.checkCancellation()
            guard try await stillOwnsRead() else { throw CancellationError() }
        }
        let id = destination.id
        let tmdb = MetadataProviderIdentifierPolicy.tmdbID(from: id) ?? destination.tmdbId
        var ids: Set<String> = [id, history.mediaId]
        if let tmdb, tmdb > 0 { ids.insert("series-tmdb-\(tmdb)") }
        if let imdb = IMDbIdentifierPolicy.appScopedID(in: id) ?? IMDbIdentifierPolicy.appScopedID(in: history.mediaId) {
            ids.formUnion([imdb, "imdb-\(imdb)", "omdb-\(imdb)", "series-imdb-\(imdb)", "series-omdb-\(imdb)"])
        }
        func episodes(_ season: Int) async throws -> [Episode] {
            try await requireOwnership()
            let rows = try await service.getEpisodes(id: id, type: .series, season: season)
            try await requireOwnership()
            return rows
        }
        // A provider may use a different scoped form of S/E. An opaque
        // episode, on the other hand, must agree with the catalog's ID.
        let expectedID = history.episodeId.flatMap { EpisodePlaybackCoordinate(episodeID: $0) == nil ? $0 : nil }
        guard let snapshot = EpisodeSuccessorSnapshot(coordinate: coordinate, expectedEpisodeID: expectedID,
            episodes: try await episodes(coordinate.season), mediaIDs: ids) else { return nil }
        let next: Episode?
        switch snapshot.withinSeason {
        case .next(let episode): next = episode
        case .unverified: return nil
        case .checkBoundary:
            let seasons = try await service.getSeasons(id: id, type: .series)
            try await requireOwnership()
            guard let following = snapshot.followingSeason(in: seasons) else { return nil }
            next = snapshot.opener(of: following, in: try await episodes(following))
        }
        guard let next, let aired = next.airDate.flatMap(ReleaseCalendarDay.init(rawValue:)),
              aired <= today else { return nil }
        return next
    }

    func nextDestination(_ episode: Episode) -> MediaPreview {
        var preview = destination
        preview.episodeId = episode.id
        preview.seasonNumber = episode.seasonNumber
        preview.episodeNumber = episode.episodeNumber
        preview.episodeTitle = episode.title
        preview.episodeStillPath = episode.stillPath
        return preview
    }
}

enum SearchSpotlightResumeReadStatus: Equatable {
    case ready, checking, unavailable
}

/// Keep the measured local-history card while the exact result is rechecked.
/// Retained geometry does not authorize showing or opening a saved episode.
struct SearchSpotlightResumeWorkspace {
    struct Target: Equatable {
        let resultID: MediaPreview.ID
        let query: String
        let searchGeneration: Int
        let dataGeneration: UInt64
    }

    struct Request: Equatable {
        let target: Target
        let revision: UInt64
    }

    struct Presentation: Equatable {
        let selection: SearchSpotlightResume
        let status: SearchSpotlightResumeReadStatus

        var verifiedSelection: SearchSpotlightResume? { status == .ready ? selection : nil }
    }

    struct WatchedSelection: Equatable {
        let scope: Request
        let watched: SearchSpotlightWatchedEpisode
        let next: Episode?
    }

    struct WatchedPresentation: Equatable {
        let selection: WatchedSelection
        let status: SearchSpotlightResumeReadStatus

        var verifiedSelection: WatchedSelection? { status == .ready ? selection : nil }
    }

    private enum Card {
        case resume(SearchSpotlightResume)
        case watched(WatchedSelection)
    }

    private var revision: UInt64 = 0
    private var verified: Request?
    private var failure: Request?
    private var retained: (target: Target, card: Card)?

    func request(for target: Target) -> Request { .init(target: target, revision: revision) }

    mutating func invalidate(keepingCard: Bool) {
        revision &+= 1
        verified = nil
        failure = nil
        if !keepingCard { retained = nil }
    }

    mutating func discardIfRetired(by target: Target?) {
        guard let retained, retained.target != target else { return }
        invalidate(keepingCard: false)
    }

    mutating func complete(_ selection: SearchSpotlightResume?, request: Request, current: Request?) {
        complete(card: selection.map(Card.resume), request: request, current: current)
    }

    mutating func completeWatched(_ selection: WatchedSelection?, request: Request, current: Request?) {
        guard selection == nil || selection?.scope == request else { return }
        complete(card: selection.map(Card.watched), request: request, current: current)
    }

    private mutating func complete(card: Card?, request: Request, current: Request?) {
        guard owns(request, current: current) else { return }
        retained = card.map { (request.target, $0) }
        verified = request
        failure = nil
    }

    mutating func fail(_ request: Request, current: Request?) {
        guard owns(request, current: current) else { return }
        verified = nil
        failure = request
    }

    /// No card while checking (or after a failed read) isn't a fresh start.
    func confirmsNoContinuation(_ request: Request?) -> Bool {
        guard let request, request.revision == revision else { return false }
        return verified == request && retained == nil
    }

    func presentation(for target: Target?, request: Request?) -> Presentation? {
        guard let retained, retained.target == target, case .resume(let selection) = retained.card else { return nil }
        return .init(selection: selection, status: status(for: retained.target, request: request))
    }

    func watchedPresentation(for target: Target?, request: Request?) -> WatchedPresentation? {
        guard let retained, retained.target == target, case .watched(let selection) = retained.card else { return nil }
        return .init(selection: selection, status: status(for: retained.target, request: request))
    }

    private func status(for target: Target, request: Request?) -> SearchSpotlightResumeReadStatus {
        guard let request, request.revision == revision, request.target == target else { return .checking }
        if request == verified { return .ready }
        if request == failure { return .unavailable }
        return .checking
    }

    private func owns(_ request: Request, current: Request?) -> Bool {
        request == current && request.revision == revision
    }
}

/// A failed saved copy can offer discovery, not permission to play a replacement.
struct SearchSpotlightResumeSourceRecovery: Equatable {
    let selection: SearchSpotlightResume
    let scope: SearchSpotlightResumeWorkspace.Request

    init?(error: ContinueWatchingResumeError, selection: SearchSpotlightResume,
          scope: SearchSpotlightResumeWorkspace.Request) {
        switch error {
        case .savedSourceUnavailable, .savedDownloadUnavailable, .readyLinkTimedOut, .playbackModeUnavailable:
            break
        case .checkpointChanged, .checkpointUnconfirmed, .historyUnavailable, .downloadLibraryUnavailable,
             .playbackSettingsUnavailable, .offline, .source:
            return nil
        }
        self.selection = selection
        self.scope = scope
    }

    func matches(selection: SearchSpotlightResume?, scope: SearchSpotlightResumeWorkspace.Request?) -> Bool {
        self.selection == selection && self.scope == scope
    }

    @MainActor
    func confirmedDestination(spotlight: MediaPreview, in database: DatabaseManager, afterWrites queue: PlaybackCheckpointQueue,
                              ownsRequest: () -> Bool) async throws -> MediaPreview {
        func requireOwnership() throws {
            try Task.checkCancellation()
            guard ownsRequest(), spotlight.id == scope.target.resultID else { throw CancellationError() }
        }
        try requireOwnership()
        if selection.destination.type == .series {
            if let requested = TitleSearchQueryPolicy.intent(for: scope.target.query).episode {
                try await queue.settleSubmittedEpisodeWrites(mediaID: spotlight.id,
                    episodeIDs: ["s\(requested.season)e\(requested.episode)"], catalogEpisodes: [], in: database)
            } else {
                try await queue.settleSubmittedSeriesWrites(mediaID: spotlight.id, in: database)
            }
        } else {
            try await queue.settleSubmittedWrites(for: .init(mediaID: selection.history.mediaId, episodeID: nil),
                                                  catalogEpisode: nil, in: database)
        }
        try requireOwnership()
        let latest = try await SearchSpotlightResume.load(spotlight: spotlight, query: scope.target.query, database: database)
        try requireOwnership()
        guard latest == selection else { throw ContinueWatchingResumeError.checkpointChanged }
        return selection.destination
    }
}

struct SearchSpotlightResumeRow: View {
    let selection: SearchSpotlightResume
    let isOpening: Bool
    let error: String?
    let onResume: () -> Void
    let onCancel: () -> Void
    var readStatus: SearchSpotlightResumeReadStatus = .ready
    var onRetry: () -> Void = {}
    var onChooseSources: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var typeSize

    private var showsPosition: Bool { !isOpening && readStatus == .ready }

    private var statusLabel: (text: String, accessibility: String)? {
        if isOpening {
            return onChooseSources == nil
                ? ("Opening…", "Opening saved position")
                : ("Checking…", "Checking saved position before opening sources")
        }
        switch readStatus {
        case .ready: return nil
        case .checking: return ("Checking…", "Checking saved position")
        case .unavailable: return ("Unavailable", "Saved position unavailable")
        }
    }

    private var verifiedInformation: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("Continue watching")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VPColor.textSecondary)
            if let episode = selection.episodeLabel {
                Text(episode)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(VPColor.textPrimary)
            }
            Text(selection.positionLabel)
                .font(selection.episodeLabel == nil ? .title3.weight(.semibold) : .subheadline)
                .monospacedDigit()
                .foregroundStyle(VPColor.textPrimary)
            if let fraction = selection.progressFraction {
                GeometryReader { geometry in
                    Capsule()
                        .fill(VPColor.textPrimary.opacity(0.19))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(VPColor.textPrimary)
                                .frame(width: geometry.size.width * fraction)
                        }
                }
                    .frame(minWidth: 0, idealWidth: 184, maxWidth: 208)
                    .frame(height: 4)
                    .padding(.top, VPSpace.micro)
                    .accessibilityHidden(true)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var information: some View {
        // Keep the verified row's space while checking. Neither the old
        // episode nor its progress is available to sight or VoiceOver.
        verifiedInformation
            .opacity(showsPosition ? 1 : 0)
            .accessibilityHidden(!showsPosition)
            .overlay(alignment: .leading) {
                if let statusLabel {
                    VStack(alignment: .leading, spacing: VPSpace.micro) {
                        Text("Saved position")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(VPColor.textSecondary)
                        Text(statusLabel.text)
                            .font(.headline)
                            .foregroundStyle(VPColor.textPrimary)
                            .accessibilityLabel(statusLabel.accessibility)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                }
            }
    }

    private var action: some View {
        let replacesResume = isOpening || readStatus == .unavailable
        return Button(action: onResume) {
            Label("Resume", systemImage: "play.fill")
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .disabled(!showsPosition)
        .opacity(replacesResume ? 0 : 1)
        .allowsHitTesting(showsPosition)
        .accessibilityHidden(replacesResume)
        .accessibilityHint(showsPosition
            ? [selection.episodeLabel, selection.positionLabel].compactMap { $0 }.joined(separator: ". ")
            : "Waiting for the saved position.")
        .accessibilityIdentifier("search.spotlight.resume")
        .overlay(alignment: .leading) {
            if isOpening {
                Button("Cancel", action: onCancel)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("search.spotlight.cancelResume")
            } else if readStatus == .unavailable {
                Button("Retry", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityLabel("Retry saved position check")
                    .accessibilityIdentifier("search.spotlight.retryResume")
            }
        }
    }

    var body: some View {
        VPCard(padding: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                if typeSize.isAccessibilitySize {
                    stackedContent
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: VPSpace.normal) {
                            information.fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: VPSpace.tight)
                            action.fixedSize(horizontal: true, vertical: false)
                        }
                        stackedContent
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(VPColor.textSecondary) }
                if let onChooseSources, readStatus == .ready {
                    Button(action: onChooseSources) {
                        Label("Choose Sources", systemImage: "film.stack")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .disabled(isOpening)
                    .accessibilityHidden(isOpening)
                    .accessibilityHint("Find another version without starting playback or a download.")
                    .accessibilityIdentifier("search.spotlight.chooseResumeSources")
                }
            }
        }
    }

    private var stackedContent: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            information
            action
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum SearchServerEpisodeNavigationOrigin {
    case searchRow
    case readySources(presentation: UUID)

    func owns(_ selectionID: UUID, resultID: UUID?, sheetID: UUID?) -> Bool {
        guard resultID == selectionID else { return false }
        switch self {
        case .searchRow: return sheetID == nil
        case .readySources(let presentation): return sheetID == presentation
        }
    }
}

/// A successful empty history read is not the same as a failed request.
/// Scope both the actionable result and its recovery to the exact search.
@MainActor
@Observable
final class SearchServerHistoryRead<Scope: Equatable, Value> {
    private enum Phase {
        case checking, unavailable, retrying, settled(Value?)
    }

    private var receipt: (scope: Scope, phase: Phase)?
    @ObservationIgnored private var operation: UUID?

    private func phase(for scope: Scope?) -> Phase? {
        guard let scope, let receipt, receipt.scope == scope else { return nil }
        return receipt.phase
    }

    func value(for scope: Scope?) -> Value? {
        if case .settled(let value)? = phase(for: scope) { return value }
        return nil
    }

    func recovery(for scope: Scope?) -> SearchServerHistoryRecovery.Status? {
        switch phase(for: scope) {
        case .unavailable?: .unavailable
        case .retrying?: .retrying
        default: nil
        }
    }

    func retire(unless scope: Scope? = nil) {
        guard scope == nil || receipt?.scope != scope else { return }
        operation = nil
        receipt = nil
    }

    func load(_ scope: Scope, retry: Bool = false, ownsRead: () -> Bool,
              read: () async throws -> Value?) async {
        guard !Task.isCancelled, ownsRead() else { return }
        if retry {
            guard case .unavailable? = phase(for: scope) else { return }
        } else {
            switch phase(for: scope) {
            case nil, .checking?: break
            default: return
            }
        }
        let id = UUID()
        operation = id
        receipt = (scope, retry ? .retrying : .checking)
        func publish(_ phase: Phase?) {
            guard operation == id, ownsRead() else { return }
            receipt = phase.map { (scope, $0) }
            operation = nil
        }
        do {
            let value = try await read()
            try Task.checkCancellation()
            publish(.settled(value))
        } catch is CancellationError {
            publish(retry ? .unavailable : nil)
        } catch {
            publish(Task.isCancelled && !retry ? nil : .unavailable)
        }
    }
}

struct SearchServerHistoryRecovery: View {
    enum Check { case savedPosition, nextEpisode }
    enum Status: Equatable, Sendable { case unavailable, retrying }

    let check: Check
    let status: Status
    let retry: () -> Void

    var body: some View {
        let isPosition = check == .savedPosition
        VPCard(padding: VPSpace.normal) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    message(isPosition).fixedSize()
                    Spacer(minLength: VPSpace.tight)
                    action(isPosition).fixedSize()
                }
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    message(isPosition)
                    action(isPosition)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier(isPosition ? "search.server.history.recovery" : "search.server.next.recovery")
    }

    private func message(_ isPosition: Bool) -> some View {
        Label(isPosition ? "Couldn’t check your saved position on YAWF" : "Couldn’t check the next episode on YAWF",
              systemImage: "exclamationmark.circle")
            .font(.callout)
            .foregroundStyle(VPColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func action(_ isPosition: Bool) -> some View {
        Button(status == .retrying ? "Checking…" : (isPosition ? "Retry Saved Position" : "Retry Next Episode"),
               systemImage: "arrow.clockwise", action: retry)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(status == .retrying)
    }
}

struct SearchServerResumeRow: View {
    let entry: YAWFViewingHistory.Entry
    let findSources: () -> Void
    var openEpisodeDetails: (() -> Void)? = nil
    var nextEpisode: Episode? = nil
    var openNextEpisode: (() -> Void)? = nil
    var isCheckingQueue = false

    private var showsNextEpisode: Bool {
        (entry.completed || entry.queuedNext) && nextEpisode != nil && openNextEpisode != nil
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            if showsNextEpisode, let nextEpisode {
                Text(isCheckingQueue ? "Checking episode…" : "Up next on YAWF Stream").font(.headline)
                let coordinate = "S\(nextEpisode.seasonNumber) · E\(nextEpisode.episodeNumber)"
                Text(nextEpisode.title.flatMap { $0.isEmpty ? nil : "\(coordinate) · \($0)" } ?? coordinate)
                    .font(.subheadline)
                if entry.completed, let previousEpisode = entry.detail {
                    Text("Last watched: \(previousEpisode)")
                        .font(.caption)
                        .foregroundStyle(VPColor.textSecondary)
                }
            } else {
                Text(entry.canChooseResumeSource ? "Continue on YAWF Stream" : "Last episode on YAWF Stream")
                    .font(.headline)
                Text(entry.detail.map { "\($0) · \(entry.status)" } ?? entry.status)
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var action: some View {
        if entry.canChooseResumeSource {
            Button("Find Ready Sources", systemImage: "play.fill", action: findSources)
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityHint("Choose a release to resume at the position saved on the server.")
                .accessibilityIdentifier("search.spotlight.serverResume")
        } else if showsNextEpisode, let openNextEpisode {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.tight) { nextEpisodeActions(openNextEpisode) }
                    .fixedSize()
                VStack(alignment: .leading, spacing: VPSpace.tight) { nextEpisodeActions(openNextEpisode) }
            }
        } else if let openEpisodeDetails {
            Button("Episode Details", systemImage: "list.bullet.rectangle", action: openEpisodeDetails)
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityHint("Open the last played episode without starting playback.")
                .accessibilityIdentifier("search.spotlight.lastServerEpisode")
        }
    }

    @ViewBuilder
    private func nextEpisodeActions(_ openNextEpisode: @escaping () -> Void) -> some View {
        Button("Next Episode", systemImage: "forward.end.fill", action: openNextEpisode)
            .buttonStyle(VPButtonStyle(kind: .primary))
            .accessibilityHint("See sources for this episode without starting a download.")
            .accessibilityIdentifier("search.spotlight.nextServerEpisode")
        if entry.queuedNext, let openEpisodeDetails {
            Button("Episodes", systemImage: "list.bullet.rectangle", action: openEpisodeDetails)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Browse this season starting at the next episode.")
                .accessibilityIdentifier("search.spotlight.queuedEpisodeGuide")
        } else if let openEpisodeDetails {
            Button("Last Episode", systemImage: "arrow.uturn.backward", action: openEpisodeDetails)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Open the last watched episode without starting playback.")
                .accessibilityIdentifier("search.spotlight.lastServerEpisode")
        }
    }

    var body: some View {
        VPCard(padding: VPSpace.normal) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    identity.fixedSize()
                    Spacer(minLength: VPSpace.tight)
                    action.fixedSize()
                }
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    identity
                    action
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .disabled(isCheckingQueue)
    }
}

struct SearchResultStage<Grid: View>: View {
    let spotlight: MediaPreview?
    let hasOtherResults: Bool
    let onSpotlightSelect: (MediaPreview) -> Void
    var originalTitleMatch: String? = nil
    var requestedSeason: Int? = nil
    var resume: SearchSpotlightResume? = nil
    var isResuming = false
    var resumeError: String? = nil
    var resumeReadStatus: SearchSpotlightResumeReadStatus = .ready
    var onResume: () -> Void = {}
    var onCancelResume: () -> Void = {}
    var onRetryResume: () -> Void = {}
    var onChooseResumeSources: (() -> Void)? = nil
    var serverResume: SearchServerResumeRow? = nil
    var serverHistoryRecovery: SearchServerHistoryRecovery? = nil
    var localWatched: SearchLocalWatchedEpisodeRow? = nil
    var highlightsConfirmedTitle = false
    var onQuickAction: (() -> Void)? = nil
    @ViewBuilder let grid: () -> Grid

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            if let spotlight {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    card(spotlight, isExactMatch: highlightsConfirmedTitle || hasOtherResults)
                    resumeRow
                }
                .scrollTargetLayout(isEnabled: !hasOtherResults)
                if hasOtherResults {
                    Text("More results")
                        .font(.headline)
                        .foregroundStyle(VPColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                }
            }
            if hasOtherResults { grid() }
        }
    }

    @ViewBuilder
    private var resumeRow: some View {
        if let resume {
            SearchSpotlightResumeRow(selection: resume, isOpening: isResuming, error: resumeError,
                onResume: onResume, onCancel: onCancelResume, readStatus: resumeReadStatus, onRetry: onRetryResume,
                onChooseSources: onChooseResumeSources)
        } else if let serverResume {
            serverResume
        } else if let localWatched {
            localWatched
        }
        if let serverHistoryRecovery {
            serverHistoryRecovery
        }
    }

    private func card(_ item: MediaPreview, isExactMatch: Bool) -> some View {
        SearchSpotlightCard(item: item, isExactMatch: isExactMatch, originalTitleMatch: originalTitleMatch,
            requestedSeason: requestedSeason, onQuickAction: onQuickAction) {
            onSpotlightSelect(item)
        }
            .id(item.id)
    }
}

struct SearchLocalWatchedEpisodeRow: View {
    let watched: SearchSpotlightWatchedEpisode
    let next: Episode?
    let isOpening: Bool
    let openLastEpisode: () -> Void
    let openNextEpisode: () -> Void
    var readStatus: SearchSpotlightResumeReadStatus = .ready
    var retryRead: () -> Void = {}

    private var nextLabel: String? {
        guard let next, let coordinate = EpisodePlaybackCoordinate(season: next.seasonNumber, episode: next.episodeNumber)
        else { return nil }
        return SearchSpotlightWatchedEpisode.label(coordinate, title: next.title)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(nextLabel == nil ? "Last watched" : "Up next").font(.headline)
            Text(nextLabel ?? watched.label).font(.subheadline)
            if nextLabel != nil {
                Text("Last watched: \(watched.label)")
                    .font(.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var actions: some View {
        if nextLabel != nil {
            Button("Next Episode", systemImage: "forward.end.fill", action: openNextEpisode)
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityHint("See available sources without starting playback.")
                .accessibilityIdentifier("search.spotlight.nextLocalEpisode")
        }
        Button(nextLabel == nil ? "Episode Details" : "Last Episode",
               systemImage: "list.bullet.rectangle", action: openLastEpisode)
            .buttonStyle(VPButtonStyle(kind: nextLabel == nil ? .primary : .secondary))
            .accessibilityHint("Open the last watched episode without starting playback.")
            .accessibilityIdentifier("search.spotlight.lastLocalEpisode")
    }

    private var actionGroup: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) { actions }.fixedSize()
            VStack(alignment: .leading, spacing: VPSpace.tight) { actions }
        }
        .disabled(isOpening)
    }

    var body: some View {
        VPCard(padding: VPSpace.normal) {
            if readStatus == .ready {
                readyContent
            } else {
                // Keep the old layout for measurement only; never expose
                // episode text or actions until the current read owns them.
                readyContent
                    .hidden()
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                    .overlay(alignment: .leading) {
                        if readStatus == .checking {
                            Text("Checking watch history…")
                                .font(.headline)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: VPSpace.tight) { unavailableActions }
                                    .fixedSize(horizontal: true, vertical: false)
                                VStack(alignment: .leading, spacing: VPSpace.tight) { unavailableActions }
                            }
                        }
                    }
            }
        }
    }

    @ViewBuilder private var unavailableActions: some View {
        Text("History unavailable")
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
        Button("Retry", systemImage: "arrow.clockwise", action: retryRead)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityHint("Check this title’s watch history again.")
            .accessibilityIdentifier("search.spotlight.retryLocalHistory")
    }

    private var readyContent: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                information.fixedSize()
                Spacer(minLength: VPSpace.tight)
                actionGroup.fixedSize()
            }
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                information
                actionGroup
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct SearchMatchedOriginalTitle: View {
    let title: String

    static func description(for title: String) -> String { "Original title: \(title)" }

    var body: some View {
        Text(Self.description(for: title))
            .font(.subheadline)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            // The parent button exposes this once, with the display title.
            .accessibilityHidden(true)
    }
}

enum SearchSpotlightArtworkPolicy {
    static func hasArtwork(_ item: MediaPreview) -> Bool {
        item.posterURL != nil || item.backdropURL != nil
    }
}

private struct SearchSpotlightCard: View {
    let item: MediaPreview
    let isExactMatch: Bool
    var originalTitleMatch: String? = nil
    var requestedSeason: Int? = nil
    let onQuickAction: (() -> Void)?
    let onSelect: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let backdropPixelSize = 1_024
    private let featureWidth: CGFloat = 248
    private let featureHeight: CGFloat = 140

    private var alternateURL: URL? {
        let backdrop = item.backdropURL
        return backdrop == item.posterURL ? nil : backdrop
    }

    private var metadata: String {
        [item.type.displayName, item.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        // Load each artwork identity once, outside the responsive layouts.
        // Later artwork never changes which layout fits the current width.
        let bannerURL = dynamicTypeSize.isAccessibilitySize ? nil : alternateURL
        SecureAsyncArtworkImage(url: bannerURL, maximumPixelSize: backdropPixelSize,
                                requestsEnabled: bannerURL != nil) { banner in
            SecureAsyncArtworkImage(url: item.posterURL, maximumPixelSize: 360, requestsEnabled: item.posterURL != nil) { poster in
                card(banner: banner.image, poster: poster)
            }
        }
    }

    private func card(banner: Image?, poster: AsyncImagePhase) -> some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.surface)

        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.snug))
            : AnyLayout(HStackLayout(spacing: VPSpace.normal))
        return layout {
            Button(action: onSelect) {
                rowContent(banner: banner, poster: poster)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExactMatch ? "Exact title match: \(item.title)" : item.title)
            .accessibilityValue([metadata, originalTitleMatch.map { SearchMatchedOriginalTitle.description(for: $0) }].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint(requestedSeason.map { "Opens Season \($0) in the episode guide without starting playback." }
                ?? "Opens title details.")
            .accessibilityIdentifier("search.spotlight")
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif

            if let onQuickAction {
                let movie = item.type == .movie
                Button(movie ? "Play" : "Episodes", systemImage: movie ? "play.fill" : "rectangle.stack", action: onQuickAction)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
                    .accessibilityValue(item.title)
                    .accessibilityHint(movie ? "Looks for an instant version." : "Choose an episode without starting playback.")
                    .accessibilityIdentifier("search.spotlight.quickAction")
            }
        }
        .padding(.horizontal, VPSpace.roomy)
        .padding(.vertical, VPSpace.normal)
        .frame(maxWidth: .infinity, minHeight: 156, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background { shape.fill(VPColor.contentPlane) }
        .overlay { shape.strokeBorder(VPColor.specularBright, lineWidth: 1).allowsHitTesting(false) }
    }

    @ViewBuilder
    private func rowContent(banner: Image?, poster: AsyncImagePhase) -> some View {
        if dynamicTypeSize.isAccessibilitySize, !SearchSpotlightArtworkPolicy.hasArtwork(item) {
            // The monogram is decorative. Don't spend a large-text viewport
            // on it when there is no cover or backdrop to show.
            information
        } else if dynamicTypeSize.isAccessibilitySize {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.roomy) {
                    information.frame(minWidth: 300, idealWidth: 360, alignment: .leading)
                    artwork(banner: banner, poster: poster)
                }
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    information
                    artwork(banner: banner, poster: poster)
                }
            }
        } else if !SearchSpotlightArtworkPolicy.hasArtwork(item) || onQuickAction != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    artwork(banner: banner, poster: poster)
                    information.frame(minWidth: 220, idealWidth: 240, maxWidth: .infinity, alignment: .leading)
                }
                information
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.roomy) {
                    information.frame(minWidth: 340, idealWidth: 340, maxWidth: .infinity, alignment: .leading)
                    featureArtwork(banner: banner, poster: poster.image)
                }
                HStack(spacing: VPSpace.roomy) {
                    artwork(banner: banner, poster: poster)
                    information
                }
            }
        }
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if isExactMatch {
                Text("Exact title match")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
            }
            Text(item.title)
                .font(.title2.weight(.bold))
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Text(metadata)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(VPColor.textSecondary)
            if let originalTitleMatch { SearchMatchedOriginalTitle(title: originalTitleMatch) }
            if !item.ratingString.isEmpty {
                Label(item.ratingString, systemImage: "star.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(VPColor.textSecondary)
            }
            Label(requestedSeason.map { "Browse Season \($0)" } ?? "View details",
                  systemImage: requestedSeason == nil ? "arrow.forward" : "rectangle.stack")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
                .padding(.top, VPSpace.tight)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func featureArtwork(banner: Image?, poster: Image?) -> some View {
        ZStack(alignment: banner == nil ? .center : .leading) {
            if let banner {
                banner.resizable().scaledToFill()
                    .frame(width: featureWidth, height: featureHeight)
                    .clipped()
            }
            if let poster {
                poster.resizable().scaledToFit()
                    .frame(width: 84, height: 126)
                    .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip))
                    .padding(.leading, banner == nil ? 0 : VPSpace.tight)
            }
        }
        .frame(width: featureWidth, height: featureHeight, alignment: banner == nil ? .center : .leading)
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.card))
        .accessibilityHidden(true)
    }

    private func artwork(banner: Image?, poster: AsyncImagePhase) -> some View {
        let alternate = alternateURL
        let width: CGFloat = dynamicTypeSize.isAccessibilitySize ? 144 : 88
        let waitingForPoster: Bool
        if case .empty = poster { waitingForPoster = item.posterURL != nil } else { waitingForPoster = false }
        return Group {
            if let image = poster.image {
                image.resizable().scaledToFit()
            } else if let banner {
                banner.resizable().scaledToFit()
            } else if let alternate {
                // Standard size already has an artwork request for its banner.
                landscapeThumbnail(alternate, mayRequest: dynamicTypeSize.isAccessibilitySize && !waitingForPoster)
            } else {
                artworkPlaceholder
            }
        }
        .frame(width: width, height: 132)
        .background(VPColor.abyss)
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip))
        .accessibilityHidden(true)
    }

    private func landscapeThumbnail(_ url: URL, mayRequest: Bool) -> some View {
        CatalogBackdropArtwork(url: url, maximumPixelSize: backdropPixelSize, requestsEnabled: mayRequest) { image in
            if let image {
                image.resizable().scaledToFit()
            } else {
                artworkPlaceholder
            }
        }
        .background(VPColor.abyss)
    }

    private var artworkPlaceholder: some View {
        ArtworkFallbackPosterView(title: item.title, type: item.type, compact: true)
    }
}

struct SearchExactEpisodeMetadata: Equatable, Sendable {
    let title: String?
    let still: URL?

    init(episode: Episode) {
        let name = PlayerEpisodeDisplayPolicy.normalized(episode.title.map { String($0.prefix(240)) })
        let unnamedLabels = [episode.shortLabel.lowercased(), "episode \(episode.episodeNumber)"]
        title = name.flatMap { unnamedLabels.contains($0.lowercased()) ? nil : $0 }
        still = episode.stillURL
    }

    var hasDisplayFields: Bool { title != nil || still != nil }

    private init(title: String?, still: URL?) {
        self.title = title
        self.still = still
    }

    func fillingMissingFields(from cached: Self?) -> Self {
        .init(title: title ?? cached?.title, still: still ?? cached?.still)
    }
}

enum SearchExactEpisodeStatus: Equatable, Sendable {
    case requested
    case found
    case unconfirmed
    case unavailable

    var label: String {
        switch self {
        case .requested: "Requested episode"
        case .found: "Episode found"
        case .unconfirmed: "Episode not confirmed"
        case .unavailable: "Couldn’t check episode"
        }
    }
}

enum SearchExactEpisodeRead: Equatable, Sendable {
    case found(SearchExactEpisodeMetadata)
    case unconfirmed
    case unavailable

    var metadata: SearchExactEpisodeMetadata? {
        if case .found(let metadata) = self { metadata } else { nil }
    }

    var status: SearchExactEpisodeStatus {
        switch self {
        case .found: .found
        case .unconfirmed: .unconfirmed
        case .unavailable: .unavailable
        }
    }
}

enum SearchEpisodeCheckRetryStatus: Equatable, Sendable {
    case unavailable, checking
}

/// A supplemental episode lookup belongs to a delivered Search result,
/// independently of pagination, the episode guide and watch history.
@MainActor @Observable
final class SearchEpisodeCheck<Scope: Equatable> {
    struct Request: Equatable {
        let scope: Scope
        var retryID: UUID?
    }

    private var receipt: (scope: Scope, value: SearchExactEpisodeRead)?
    private var retry: Request?
    @ObservationIgnored private var loadID: UUID?

    func value(for scope: Scope?) -> SearchExactEpisodeRead? {
        guard let scope, receipt?.scope == scope else { return nil }
        return receipt?.value
    }

    func recovery(for scope: Scope?) -> SearchEpisodeCheckRetryStatus? {
        guard let scope, value(for: scope) == .unavailable else { return nil }
        return retry?.scope == scope ? .checking : .unavailable
    }

    func request(for scope: Scope?) -> Request? {
        guard let scope else { return nil }
        if let retry, retry.scope == scope { return retry }
        return Request(scope: scope)
    }

    func retryCheck(in scope: Scope) {
        guard recovery(for: scope) == .unavailable else { return }
        retry = Request(scope: scope, retryID: UUID())
    }

    func retireRetry(for scope: Scope?) {
        guard let scope, retry?.scope == scope else { return }
        retry = nil
    }

    func load(_ request: Request, season: Int? = nil, ownsRequest: @escaping @MainActor () -> Bool,
              read: (@MainActor () -> Bool) async -> SearchExactEpisodeRead?) async {
        guard !Task.isCancelled, ownsRequest(), request == self.request(for: request.scope),
              request.retryID != nil || value(for: request.scope) == nil else { return }
        let id = UUID()
        loadID = id
        @MainActor func isCurrent() -> Bool {
            !Task.isCancelled && loadID == id && ownsRequest() && request == self.request(for: request.scope)
        }
        defer { if loadID == id { loadID = nil } }
        let freshSeason = request.retryID == nil ? nil : season
        let result = await EpisodeCatalogReadPolicy.$freshSeason.withValue(freshSeason) {
            await read(isCurrent)
        }
        guard isCurrent() else { return }
        if let result { receipt = (request.scope, result) }
        if request.retryID != nil { retireRetry(for: request.scope) }
    }
}

struct SearchEpisodeCheckRetry: View {
    let status: SearchEpisodeCheckRetryStatus
    let retry: () -> Void

    var body: some View {
        Button(action: retry) {
            Label(status == .checking ? "Checking Episode…" : "Retry Episode Check",
                  systemImage: status == .checking ? "clock" : "arrow.clockwise")
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .disabled(status == .checking)
        .accessibilityHint("Checks only this episode without rerunning your search.")
        .accessibilityIdentifier("search.episode.retryCheck")
    }
}

struct SearchExactEpisodeTarget: Equatable, Sendable {
    let seriesID: String
    let tmdbID: Int?
    let coordinate: EpisodePlaybackCoordinate

    var catalogIDIsNumeric: Bool {
        MetadataProviderIdentifierPolicy.tmdbID(from: seriesID) != nil
    }

    init?(item: MediaPreview, committedQuery: String) {
        guard let destination = TitleSearchQueryPolicy.episodeDestination(for: item, query: committedQuery),
              let season = destination.seasonNumber, let episode = destination.episodeNumber,
              let coordinate = EpisodePlaybackCoordinate(season: season, episode: episode) else { return nil }
        seriesID = item.id
        // The selected catalog identity wins over a stale cross-reference.
        tmdbID = [MetadataProviderIdentifierPolicy.tmdbID(from: item.id), item.tmdbId]
            .compactMap { $0 }.first { $0 > 0 }
        self.coordinate = coordinate
    }

    func metadata(inCatalog episodes: [Episode]) -> SearchExactEpisodeMetadata? {
        var allowedTitles: Set<String> = [seriesID]
        if let tmdbID {
            allowedTitles.formUnion(["series-tmdb-\(tmdbID)", "tmdb-\(tmdbID)"])
        }
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: seriesID) {
            allowedTitles.formUnion([imdbID, "series-omdb-\(imdbID)", "series-imdb-\(imdbID)"])
        }
        var exact: Episode?
        for episode in episodes where allowedTitles.contains(episode.mediaId) {
            guard episode.seasonNumber == coordinate.season, episode.episodeNumber == coordinate.episode,
                  EpisodePlaybackCoordinate(episodeID: episode.id).map({ $0 == coordinate }) ?? true else { continue }
            guard exact == nil else { return nil }
            exact = episode
        }
        return exact.map(SearchExactEpisodeMetadata.init(episode:))
    }
}

struct SearchEpisodeMatchArtwork: Equatable {
    let still: URL?
    let backdrop: URL?
    let poster: URL?

    init(item: MediaPreview, episodeLabel: String, savedEpisode: MediaPreview?, catalogStill: URL? = nil) {
        let coordinate = EpisodePlaybackCoordinate(episodeID: episodeLabel)
        let exactStill = [savedEpisode, item].compactMap { $0 }.first { episode in
            guard let coordinate, episode.id == item.id, episode.type == .series,
                  episode.seasonNumber == coordinate.season, episode.episodeNumber == coordinate.episode else { return false }
            return episode.episodeStillURL != nil
        }?.episodeStillURL
        let posterURL = item.posterURL
        let backdropURL = item.backdropURL == posterURL ? nil : item.backdropURL
        let stillURL = [catalogStill, exactStill].compactMap { $0 }.first { $0 != posterURL && $0 != backdropURL }
        let sources = EpisodeLandscapeArtworkSources(episodeStillURL: stillURL, seriesBackdropURL: backdropURL)
        still = sources.still
        backdrop = sources.backdrop
        poster = posterURL
    }
}

/// Keep one artwork view mounted as the card narrows. Give up image width
/// before clipping the exact title or pushing the guide action out of reach.
private struct SearchEpisodeBannerLayout: Layout {
    private func sizes(width: CGFloat, subviews: Subviews) -> (art: CGSize, text: CGSize, action: CGSize) {
        let gap = VPSpace.normal
        let action = subviews[2].sizeThatFits(.init(width: width >= 480 ? 112 : 38, height: nil))
        let artWidth = min(144, max(0, (width - 248) * 0.8))
        let textWidth = max(0, width - artWidth - gap * 2 - action.width)
        let text = subviews[1].sizeThatFits(.init(width: textWidth, height: nil))
        return (.init(width: artWidth, height: artWidth * 9 / 16), .init(width: textWidth, height: text.height), action)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 628
        let layout = sizes(width: width, subviews: subviews)
        return .init(width: width, height: max(layout.art.height, layout.text.height, layout.action.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let layout = sizes(width: bounds.width, subviews: subviews)
        func place(_ index: Int, at x: CGFloat, size: CGSize) {
            subviews[index].place(at: .init(x: x, y: bounds.midY - size.height / 2),
                                  anchor: .topLeading, proposal: .init(size))
        }
        place(0, at: bounds.minX, size: layout.art)
        place(1, at: bounds.minX + layout.art.width + VPSpace.normal, size: layout.text)
        place(2, at: bounds.maxX - layout.action.width, size: layout.action)
    }
}

struct SearchEpisodeMatchRow: View {
    let item: MediaPreview
    let episodeLabel: String
    var savedEpisode: MediaPreview? = nil
    var catalogStill: URL? = nil
    var originalTitleMatch: String? = nil
    var episodeName: String? = nil
    var status: SearchExactEpisodeStatus = .requested
    let onOpen: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var episodeDescription: String {
        guard let coordinate = EpisodePlaybackCoordinate(episodeID: episodeLabel) else { return episodeLabel }
        if coordinate.season == 0 { return "Specials · Episode \(coordinate.episode)" }
        return "Season \(coordinate.season) · Episode \(coordinate.episode)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.card)
        Button(action: onOpen) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: VPSpace.normal) {
                        identity
                        episodeGuideLabel
                    }
                } else {
                    SearchEpisodeBannerLayout {
                        artwork
                        identity
                        ViewThatFits(in: .horizontal) {
                            Label("Episodes", systemImage: "list.bullet.rectangle")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, VPSpace.tight)
                                .frame(minHeight: 38)
                                .background(VPColor.textPrimary.opacity(0.10), in: VPPillShape())
                                .fixedSize()
                            Image(systemName: "list.bullet.rectangle")
                                .font(.body.weight(.semibold))
                                .frame(width: 38, height: 38)
                                .background(VPColor.textPrimary.opacity(0.10), in: VPPillShape())
                        }
                        .foregroundStyle(VPColor.textPrimary)
                        .accessibilityHidden(true)
                    }
                }
            }
            .padding(VPSpace.normal)
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .background {
                shape.fill(VPColor.contentPlane)
                    .overlay {
                        LinearGradient(colors: [.clear, .clear, VPColor.accent.opacity(0.16)],
                                       startPoint: .leading, endPoint: .trailing).clipShape(shape)
                    }
            }
            .glassStroke(cornerRadius: VPRadius.card)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .vpInteractive()
        .accessibilityLabel("Browse \(item.title), \(episodeDescription)")
        .accessibilityValue([status.label, episodeName, originalTitleMatch.map { SearchMatchedOriginalTitle.description(for: $0) }]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens the episode guide without starting playback.")
        .accessibilityIdentifier("search.episode.exactMatch")
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(item.year.map { "\(status.label) · \(String($0))" } ?? status.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(VPColor.textSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            Text(item.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
            Text(episodeDescription)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
            if dynamicTypeSize.isAccessibilitySize {
                if let episodeName { episodeNameLabel(episodeName) }
            } else {
                // Arrival of an episode name should not move the results.
                episodeNameLabel(episodeName ?? " ")
                    .lineLimit(1, reservesSpace: true)
            }
            if let originalTitleMatch { SearchMatchedOriginalTitle(title: originalTitleMatch) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func episodeNameLabel(_ name: String) -> some View {
        Text(name)
            .font(.subheadline)
            .foregroundStyle(VPColor.textSecondary)
    }

    private var episodeGuideLabel: some View {
        Label("Browse Episodes", systemImage: "list.bullet.rectangle")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(VPColor.textPrimary)
    }

    private var artwork: some View {
        let sources = SearchEpisodeMatchArtwork(item: item, episodeLabel: episodeLabel, savedEpisode: savedEpisode,
                                                catalogStill: catalogStill)
        return VPColor.abyss.overlay {
            if let still = sources.still {
                landscape(still) { mayRequest in
                    backdrop(sources, allowsRequest: mayRequest)
                }
            } else {
                backdrop(sources, allowsRequest: true)
            }
        }
        // Art may be filled by a later catalog page or a saved episode.
        // Keep title and tap geometry identical while that happens.
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func backdrop(_ sources: SearchEpisodeMatchArtwork, allowsRequest: Bool) -> some View {
        if let url = sources.backdrop {
            landscape(url, allowsRequest: allowsRequest) { mayRequest in
                fittedPoster(sources.poster, allowsRequest: mayRequest)
            }
        } else {
            fittedPoster(sources.poster, allowsRequest: allowsRequest)
        }
    }

    private func landscape<Fallback: View>(_ url: URL, allowsRequest: Bool = true,
                                           @ViewBuilder fallback: @escaping (Bool) -> Fallback) -> some View {
        SecureAsyncArtworkImage(url: url, maximumPixelSize: 512, cachedAlternateSizes: ArtworkDecodeReuse.landscapeAlternates,
                                requestsEnabled: allowsRequest) { phase in
            switch phase {
            case .success(let image): image.resizable().scaledToFill()
            case .failure: fallback(allowsRequest)
            default: fallback(false)
            }
        }
    }

    private func fittedPoster(_ url: URL?, allowsRequest: Bool) -> some View {
        SecureAsyncArtworkImage(url: url, maximumPixelSize: 240, cachedAlternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates,
                                requestsEnabled: url != nil && allowsRequest) { phase in
            if let image = phase.image {
                image.resizable().scaledToFit()
            } else {
                ZStack {
                    LinearGradient(colors: [VPColor.accent.opacity(0.28), VPColor.abyss], startPoint: .topLeading,
                                   endPoint: .bottomTrailing)
                    Image(systemName: "rectangle.stack")
                        .font(.title3)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }
        }
    }
}

struct SearchEpisodeEntryHeading: View {
    var body: some View {
        VPPageHeading(title: "Search", subtitle: "Search by title or paste an IMDb or TMDb link. Add an episode label such as “S2 · E4” to go straight to that episode.")
    }
}

struct SearchSavedTitlesRecovery<Content: View>: View {
    let onSearchSavedTitles: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: VPSpace.normal) {
            content()
            if let onSearchSavedTitles {
                Button(action: onSearchSavedTitles) {
                    Label("Search Saved Titles", systemImage: "internaldrive")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Searches for this title on your device.")
                .accessibilityIdentifier("search.empty.savedTitles")
            }
        }
    }
}

struct SearchEmptyFilteredTitleNotice: View {
    let scope: SearchEmptyTitleScope
    let suggestion: String?
    let onWiden: () -> Void
    let onSearchSuggestion: (String) -> Void

    private var restrictions: String {
        let type = scope.type.map { $0 == .series ? "TV Shows" : "Movies" }
        let year = scope.range?.displayName ?? scope.year.map { String($0) }
        return [type, year].compactMap { $0 }.joined(separator: " · ")
    }

    private var actionTitle: String {
        if scope.type == nil { return "Remove Year Filter" }
        if scope.year == nil, scope.range == nil { return "Remove Type Filter" }
        return "Remove Type and Year Filters"
    }

    var body: some View {
        VStack(spacing: VPSpace.normal) {
            VPStateCard(systemImage: "line.3.horizontal.decrease.circle",
                title: "No matches with these filters",
                message: "“\(scope.query)” · \(restrictions)",
                tint: .teal, actionTitle: actionTitle, action: onWiden)
                .accessibilityIdentifier("search.empty.filtered")
            if let suggestion {
                Button { onSearchSuggestion(suggestion) } label: {
                    Label("Search “\(suggestion)”", systemImage: "magnifyingglass")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Uses the suggested title and keeps your filters.")
                .accessibilityIdentifier("search.empty.filtered.suggestion")
            }
        }
        .frame(maxWidth: 520)
    }
}

struct SearchTitleFilterConflictNotice: View {
    let conflict: SearchTitleFilterConflict
    let onResolve: () -> Void

    private var actionLabel: String {
        if conflict.requestedYear != nil, conflict.requestedType != nil { return "Use Title’s Type and Year" }
        if conflict.requestedYear != nil { return "Remove Year Filter" }
        return conflict.requestedType == .series ? "Search TV Shows" : "Search Movies"
    }

    var body: some View {
        ScrollView {
            ContentUnavailableView {
                Label("Search filters don’t match", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                VStack(spacing: VPSpace.tight) {
                    if conflict.requestedType == .series {
                        if let episode = conflict.episodeLabel {
                            Text("\(episode) is a TV episode, but Movies is selected.")
                        } else if let season = conflict.requestedSeason {
                            Text("Season \(season) needs TV Shows, but Movies is selected.")
                        } else {
                            Text("This title is a TV show, but Movies is selected.")
                        }
                    } else if conflict.requestedType == .movie {
                        Text("This title is a movie, but TV Shows is selected.")
                    }
                    if let year = conflict.requestedYear {
                        if let filtered = conflict.conflictingYear {
                            Text("This search is for \(String(year)), but the year filter is \(String(filtered)).")
                        }
                        if let range = conflict.conflictingRange {
                            Text("\(String(year)) is outside the \(range.displayName) filter.")
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } actions: {
                Button(actionLabel, systemImage: "magnifyingglass", action: onResolve)
                    .buttonStyle(VPButtonStyle(kind: .primary))
                    .accessibilityHint("Searches again without changing your other filters.")
                    .accessibilityIdentifier("search.titleFilterConflict.resolve")
            }
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, VPSpace.normal)
        }
    }
}
