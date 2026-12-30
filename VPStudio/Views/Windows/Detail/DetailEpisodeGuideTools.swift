import SwiftUI

struct DetailEpisodeRailInventory: Equatable {
    struct Row: Equatable {
        let id: String
        let mediaID: String
        let season: Int
        let number: Int

        init(_ episode: Episode) {
            id = episode.id
            mediaID = episode.mediaId
            season = episode.seasonNumber
            number = episode.episodeNumber
        }

        var verifiedCoordinate: EpisodePlaybackCoordinate? {
            guard !mediaID.isEmpty, let coordinate = EpisodePlaybackCoordinate(season: season, episode: number),
                  EpisodePlaybackCoordinate(episodeID: id).map({ $0 == coordinate }) ?? true else { return nil }
            return coordinate
        }
    }

    let rows: [Row]
    private let ids: Set<String>
    private let uniqueRows: [String: Row]

    init(_ episodes: [Episode]) {
        rows = episodes.map(Row.init)
        var seen: Set<String> = []
        var unique: [String: Row] = [:]
        for row in rows {
            if seen.insert(row.id).inserted { unique[row.id] = row }
            else { unique[row.id] = nil }
        }
        ids = seen
        uniqueRows = unique
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.rows == rhs.rows }

    func row(for id: String) -> Row? { uniqueRows[id] }

    func row(restoring previous: Row) -> Row? {
        if ids.contains(previous.id) {
            // A recycled or duplicated ID isn't an alias for another row.
            return uniqueRows[previous.id] == previous ? previous : nil
        }
        guard let coordinate = previous.verifiedCoordinate else { return nil }
        var replacement: Row?
        for row in rows where row.mediaID == previous.mediaID && row.season == coordinate.season && row.number == coordinate.episode {
            guard replacement == nil, row.verifiedCoordinate == coordinate, uniqueRows[row.id] != nil else { return nil }
            replacement = row
        }
        return replacement
    }
}

/// Retained by Details, not by the rail, so a temporary switch to the
/// finder or large-text list doesn't revert a user's horizontal scroll.
@MainActor
final class DetailEpisodeRailViewport {
    enum Phase { case still, tracking, moved }
    enum Anchor: Equatable { case leading(String), center(String) }
    struct Layout: Equatable {
        let owner: UUID
        let revision: UUID
        let inventory: DetailEpisodeRailInventory
    }

    private var visit: UUID?
    private var layout: Layout?
    private var phase = Phase.still
    private var manuallyMoved = false
    private var leadingEpisode: DetailEpisodeRailInventory.Row?
    private var restoredOnMount: Anchor?

    func attach(visit: UUID, inventory: DetailEpisodeRailInventory) -> Layout {
        if self.visit != visit {
            self.visit = visit
            manuallyMoved = false
            leadingEpisode = nil
        }
        phase = .still
        restoredOnMount = nil
        return install(inventory, owner: UUID())
    }

    func replaceInventory(_ inventory: DetailEpisodeRailInventory, replacing candidate: Layout) -> Layout? {
        guard accepts(candidate) else { return nil }
        guard candidate.inventory != inventory else { return candidate }
        let restoredID: String?
        switch restoredOnMount {
        case .leading(let id), .center(let id): restoredID = id
        case nil: restoredID = nil
        }
        if let restoredID, inventory.row(for: restoredID) != candidate.inventory.row(for: restoredID) {
            restoredOnMount = nil
        }
        return install(inventory, owner: candidate.owner)
    }

    private func install(_ inventory: DetailEpisodeRailInventory, owner: UUID) -> Layout {
        let next = Layout(owner: owner, revision: UUID(), inventory: inventory)
        layout = next
        return next
    }

    private func accepts(_ candidate: Layout) -> Bool { layout?.revision == candidate.revision }

    @discardableResult func detach(owner: UUID) -> Bool {
        guard layout?.owner == owner else { return false }
        layout = nil
        phase = .still
        return true
    }

    func update(_ phase: Phase, visibleEpisode: String?, layout candidate: Layout) {
        guard accepts(candidate) else { return }
        let wasMoving = self.phase == .moved
        self.phase = phase
        if phase == .moved { manuallyMoved = true }
        if phase == .moved || (phase == .still && wasMoving) {
            remember(visibleEpisode, in: candidate.inventory)
        }
    }

    func visibilityChanged(_ episode: String?, layout candidate: Layout) {
        guard accepts(candidate), phase == .moved else { return }
        remember(episode, in: candidate.inventory)
    }

    private func remember(_ episode: String?, in inventory: DetailEpisodeRailInventory) {
        guard let episode, let row = inventory.row(for: episode) else { return }
        leadingEpisode = row
        // The mounted rail is already there. Never turn a gesture into a
        // programmatic scroll (including when deceleration ends).
        restoredOnMount = .leading(episode)
    }

    func restore(savedEpisode: String?, visit: UUID, layout candidate: Layout) -> Anchor? {
        guard accepts(candidate), self.visit == visit, phase == .still else { return nil }
        let requested: Anchor
        if manuallyMoved {
            guard let leadingEpisode, let row = candidate.inventory.row(restoring: leadingEpisode) else { return nil }
            self.leadingEpisode = row
            requested = .leading(row.id)
        } else {
            guard let savedEpisode, candidate.inventory.row(for: savedEpisode) != nil else { return nil }
            requested = .center(savedEpisode)
        }
        guard restoredOnMount != requested else { return nil }
        restoredOnMount = requested
        return requested
    }
}

struct DetailEpisodeRailTracking: ViewModifier {
    let viewport: DetailEpisodeRailViewport
    let visit: UUID
    let episodes: [Episode]
    let savedEpisode: String?
    let isLoading: Bool
    @State private var layout: DetailEpisodeRailViewport.Layout?
    @State private var position = ScrollPosition(idType: String.self)

    private struct Request: Equatable {
        let layout: DetailEpisodeRailViewport.Layout?
        let visit: UUID
        let savedEpisode: String?
        let isLoading: Bool
    }

    func body(content: Content) -> some View {
        let inventory = DetailEpisodeRailInventory(episodes)
        let previousLayout = layout
        let renderedLayout = previousLayout?.inventory == inventory ? previousLayout : nil
        return content
            .scrollPosition($position, anchor: .leading)
            // Rebind restoration on Last Watched without replacing live buttons.
            .onChange(of: visit, initial: true) { _, visit in
                layout = viewport.attach(visit: visit, inventory: inventory)
            }
            .onChange(of: inventory) { _, inventory in
                guard let previousLayout,
                      let next = viewport.replaceInventory(inventory, replacing: previousLayout) else { return }
                layout = next
            }
            .onDisappear {
                guard let owner = previousLayout?.owner, viewport.detach(owner: owner) else { return }
                layout = nil
            }
            .task(id: Request(layout: renderedLayout, visit: visit, savedEpisode: savedEpisode, isLoading: isLoading)) {
                await Task.yield()
                guard !Task.isCancelled else { return }
                restore(from: renderedLayout)
            }
            .onScrollPhaseChange { _, phase in
                guard let renderedLayout else { return }
                let movement: DetailEpisodeRailViewport.Phase
                switch phase {
                case .tracking: movement = .tracking
                case .interacting, .decelerating: movement = .moved
                default: movement = .still
                }
                viewport.update(movement, visibleEpisode: isLoading ? nil : position.viewID(type: String.self),
                                layout: renderedLayout)
                if phase == .idle { restore(from: renderedLayout) }
            }
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.35) { visible in
                guard !isLoading, let renderedLayout else { return }
                let visible = Set(visible)
                let leading = position.viewID(type: String.self).flatMap { visible.contains($0) ? $0 : nil }
                    ?? inventory.rows.first { visible.contains($0.id) }?.id
                viewport.visibilityChanged(leading, layout: renderedLayout)
            }
    }

    private func restore(from layout: DetailEpisodeRailViewport.Layout?) {
        guard !isLoading, let layout,
              let anchor = viewport.restore(savedEpisode: savedEpisode, visit: visit, layout: layout) else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            switch anchor {
            case .leading(let episode): position.scrollTo(id: episode, anchor: .leading)
            case .center(let episode): position.scrollTo(id: episode, anchor: .center)
            }
        }
    }
}

struct DetailSeasonBookmarkNotice: View {
    let seasonName: String
    let isRetrying: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(isRetrying ? "Checking your saved episode…" : "Couldn’t check your saved episode")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(isRetrying ? "Looking up \(seasonName). You can still choose an episode below."
                  : "Your progress is unchanged. Retry for \(seasonName), or choose an episode below.")
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
            if !isRetrying {
                Button("Retry Saved Episode", systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("detail.season-bookmark.retry")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.season-bookmark")
    }
}

/// Refine the displayed guide without creating a second selection or playback
/// workspace. An episode number only has meaning within this loaded season.
struct DetailEpisodeGuideProjection {
    enum ActionPlacement: Equatable {
        case guideHeader, matchingRow
    }

    let query: PlayerEpisodeFindQuery
    let episodes: [Episode]
    let suggestedSeason: Season?
    let canFindEpisodes: Bool
    let hiddenWatchedCount: Int

    var actionPlacement: ActionPlacement { query.isActive ? .matchingRow : .guideHeader }

    init(text: String?, season: Int, seasons: [Season], episodes: [Episode]) {
        self.init(text: text, season: season, seasons: seasons, episodes: episodes,
            keepingSelected: nil, hidesEpisode: { _ in false })
    }

    init(text: String?, season: Int, seasons: [Season], episodes: [Episode],
         keepingSelected selected: Episode?, hidesEpisode: (Episode) -> Bool) {
        let query = PlayerEpisodeFindQuery(text ?? "")
        self.query = query
        let currentEpisodes = episodes.filter { $0.seasonNumber == season }
        let matches = query.matching(currentEpisodes)
        let visible = matches.filter { episode in
            if let selected, Self.matches(episode, selected) { return true }
            return !hidesEpisode(episode)
        }
        self.episodes = visible
        hiddenWatchedCount = matches.count - visible.count
        canFindEpisodes = !currentEpisodes.isEmpty || seasons.contains {
            $0.seasonNumber != season && EpisodePlaybackCoordinate(season: $0.seasonNumber, episode: 1) != nil
        }
        suggestedSeason = query.suggestedSeason(current: season, known: seasons)
    }

    func displayedEpisode(matching candidate: Episode) -> Episode? {
        episodes.first { Self.matches($0, candidate) }
    }

    private static func matches(_ lhs: Episode, _ rhs: Episode) -> Bool {
        lhs.id == rhs.id && lhs.mediaId == rhs.mediaId
            && lhs.seasonNumber == rhs.seasonNumber && lhs.episodeNumber == rhs.episodeNumber
    }

    func actionEpisode(selected: Episode?, playback: DetailPrimaryPlaybackIdentity?,
                       isLoading: Bool) -> Episode? {
        guard !isLoading, let selected, let playback, playback.type == .series,
              playback.episodeID == selected.id else { return nil }
        return displayedEpisode(matching: selected)
    }

    func showsRowActions(for row: Episode, selected: Episode?, directlySelectedID: String?) -> Bool {
        guard selected == row else { return false }
        return actionPlacement == .matchingRow || directlySelectedID == row.id
    }
}

extension DetailViewModel {
    func episodeGuideProjection(findText: String?, hidingWatched: Bool) -> DetailEpisodeGuideProjection {
        let shouldHide = hidingWatched && canFilterCompletedGuideEpisodes
        return DetailEpisodeGuideProjection(text: findText, season: selectedSeason, seasons: seasons,
            episodes: episodes, keepingSelected: selectedEpisode) { episode in
            shouldHide && SeriesDetailPresentationPolicy.episodePlayback(
                history: playbackHistory(for: episode), isWatched: isEpisodeWatched(episode)).state == .watched
        }
    }
}

struct DetailEpisodeGuideTools: View {
    static let hideWatchedHint = "Hides other completed episodes. Your selected episode and rewatch progress stay visible."

    @Binding var findText: String?
    let seasonName: String
    let guide: DetailEpisodeGuideProjection
    let isLoading: Bool
    let isOpening: Bool
    let onShowSeason: (Int) -> Void
    var seasonUnavailable = false
    var isHidingWatched = false
    var onToggleWatched: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            if findText != nil {
                PlayerEpisodeFinder(text: Binding(get: { findText ?? "" }, set: {
                    if findText != nil { findText = $0 }
                }), seasonLabel: seasonName,
                    matchCount: !isLoading && guide.query.isActive && !guide.episodes.isEmpty ? guide.episodes.count : nil,
                    suggestedSeason: isLoading ? nil : guide.suggestedSeason,
                    onShowSeason: onShowSeason, onClose: { findText = nil },
                    accessibilityNamespace: "detail.episodes.find")
                    .disabled(isLoading || isOpening)

                if !isLoading, !seasonUnavailable, guide.query.isActive, guide.episodes.isEmpty,
                   guide.hiddenWatchedCount == 0, guide.suggestedSeason == nil {
                    Text("No matching episodes in \(seasonName). Try another number or title.")
                        .font(.callout)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("detail.episodes.find.empty")
                }
            } else if !isLoading, guide.canFindEpisodes {
                FlowLayout(spacing: VPSpace.tight) {
                    DetailEpisodeFindButton(searchesOtherSeasons: guide.episodes.isEmpty && guide.hiddenWatchedCount == 0,
                        isOpening: isOpening) { findText = "" }
                    watchFilter
                }
            }
            if findText != nil { watchFilter }
        }
    }

    @ViewBuilder private var watchFilter: some View {
        if let onToggleWatched {
            PlayerEpisodeWatchFilterButton(isHidingWatched: isHidingWatched, onToggle: onToggleWatched,
                accessibilityID: "detail.episodes.watchedFilter",
                hideHint: Self.hideWatchedHint)
                .disabled(isOpening)
        }
    }
}

struct DetailEpisodeWatchFilterStatus: View {
    let hiddenCount: Int
    let visibleCount: Int
    let isFinding: Bool
    let onShowWatched: () -> Void

    var body: some View {
        if visibleCount == 0 {
            VPStateCard(systemImage: "checkmark.circle",
                title: isFinding ? "Matching episodes are watched" : "All episodes watched",
                message: isFinding ? "Show Watched to see matches for this search."
                    : "Show Watched to revisit an episode in this season.",
                actionTitle: "Show Watched", action: onShowWatched)
                .accessibilityIdentifier("detail.episodes.watchedFilter.empty")
        } else {
            Label(hiddenCount == 1 ? "1 watched episode hidden" : "\(hiddenCount) watched episodes hidden",
                systemImage: "eye.slash")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("detail.episodes.watchedFilter.status")
        }
    }
}

struct DetailEpisodeFindButton: View {
    let searchesOtherSeasons: Bool
    let isOpening: Bool
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Button(searchesOtherSeasons ? "Find Episode" : "Find in Season", systemImage: "magnifyingglass", action: onOpen)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isOpening)
                .accessibilityIdentifier("detail.episodes.find.open")
            if searchesOtherSeasons {
                Text("Enter a season and episode, like S02E04, to find it in another season.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct DetailSeasonReadFailureCard: View {
    let seasonName: String
    let isBusy: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("Couldn’t load \(seasonName)", systemImage: "exclamationmark.circle")
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Your progress is unchanged. Retry without leaving this title.")
                .font(.callout)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Retry \(seasonName)", systemImage: "arrow.clockwise", action: onRetry)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isBusy)
                .accessibilityIdentifier("detail.episodes.retrySeason")
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.glassTintRest, in: RoundedRectangle(cornerRadius: VPRadius.card))
    }
}

/// Keep the saved episode accessible above the unfiltered inventory. A
/// directly chosen list row and an exact search result get nearby controls.
struct DetailEpisodeGuideActions: View {
    let episode: Episode
    let resumeTime: TimeInterval?
    let isWatched: Bool
    let isDownloaded: Bool
    let isOpening: Bool
    var showsEpisodeContext = false
    var accessibilityNamespace = "detail.episodes.find"
    var offersSources = true
    /// False for the Episodes panel's selected episode: the heading's Play already plays it
    /// (journey J49: two Play buttons for one episode).
    var showsPlay = true
    let onPlay: () -> Void
    let onSources: () -> Void
    var onCancel: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if showsEpisodeContext && !dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        episodeHeading.fixedSize()
                        Spacer(minLength: 0)
                        HStack(spacing: VPSpace.tight) { buttons }.fixedSize()
                    }
                    stackedActions
                }
            } else {
                stackedActions
            }
        }
        .padding(VPSpace.snug)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .glassStroke(cornerRadius: VPRadius.card)
    }

    private var episodeHeading: some View {
        let season = episode.seasonNumber == 0 ? "Specials" : "Season \(episode.seasonNumber)"
        let number = "Episode \(episode.episodeNumber)"
        let title = SeriesDetailPresentationPolicy.episodeTitle(
            episode.title?.trimmingCharacters(in: .whitespacesAndNewlines), episodeNumber: episode.episodeNumber)
        let hasName = title.caseInsensitiveCompare(number) != .orderedSame
        return VStack(alignment: .leading, spacing: VPSpace.micro) {
            ViewThatFits(in: .horizontal) {
                Text(hasName ? "\(season) · \(number)" : season).fixedSize()
                Text(hasName ? "\(season)\n\(number)" : season)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(VPColor.textSecondary)
            Text(hasName ? title : number)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isSelected)
        .accessibilityIdentifier("detail.episodes.selected.title")
    }

    private var stackedActions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(FlowLayout(spacing: VPSpace.tight))
        return VStack(alignment: .leading, spacing: VPSpace.tight) {
            if showsEpisodeContext { episodeHeading }
            layout { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        if showsPlay {
            Button(action: onPlay) {
                DetailPrimaryPlayLabel(title: resumeTime != nil ? "Resume" : isWatched ? "Replay" : "Play",
                    needsEpisodeSelection: false, resumeTime: resumeTime,
                    hasDownloadedCopy: isDownloaded, isBusy: isOpening)
            }
            .buttonStyle(VPButtonStyle(kind: .primary))
            .disabled(isOpening || (!isDownloaded && !offersSources))
            .accessibilityIdentifier("\(accessibilityNamespace).play")
            .accessibilityHint("Opens \(episode.displayTitle).")
        }

        if offersSources {
            Button(action: onSources) {
                Label("Sources", systemImage: "line.3.horizontal.decrease")
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isOpening)
            .accessibilityIdentifier("\(accessibilityNamespace).sources")
            .accessibilityHint("Finds a source for the selected episode without starting playback.")
        }

        if isOpening, let onCancel {
            Button("Cancel", action: onCancel)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("\(accessibilityNamespace).cancel")
                .accessibilityLabel("Cancel opening this episode")
        }
    }
}
