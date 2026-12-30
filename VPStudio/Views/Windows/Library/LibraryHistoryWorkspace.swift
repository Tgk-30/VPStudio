import SwiftUI

enum LibraryHistoryPolicy {
    enum EpisodeKey: Hashable, Sendable {
        case movie
        case coordinate(season: Int, episode: Int)
        case opaque(String)
    }

    struct Identity: Hashable, Sendable {
        let mediaID: String
        let episode: EpisodeKey
    }

    struct Row: Identifiable, Sendable {
        let id: Identity
        let history: WatchHistory
        let preview: MediaPreview
        let resume: TimeInterval?
        let cachedEpisode: Episode?

        var detail: String {
            let label = ContinueWatchingCardPolicy.detail(for: preview)
            if let episodeTitle = preview.episodeTitle, !episodeTitle.isEmpty { return "\(label) · \(episodeTitle)" }
            return label
        }

        var canStartOver: Bool {
            resume != nil && WatchProgressResumePolicy.savedSource(for: history) != nil
        }

        var artworkPlan: ContinueWatchingArtworkPlan {
            .init(still: preview.episodeStillURL, backdrop: preview.backdropURL, poster: preview.posterURL)
        }

        var status: String {
            if let resume {
                let remaining = history.remainingSeconds(at: resume).flatMap {
                    $0 > 0 ? ContinueWatchingCardPolicy.remainingLabel(seconds: $0) : nil
                }
                return remaining ?? "Resume from \(history.viewedSeconds(at: resume).formattedDuration)"
            }
            if history.isSiblingEpisodeMark != nil { return "Marked as watched" }
            return history.isCompleted ? "Watched" : "Previously played"
        }

        var progress: Double? {
            guard resume != nil, history.progressPercent > 0 else { return nil }
            return history.progressPercent
        }
    }

    /// One latest row per title/episode, not one row per show. Only proven
    /// metadata aliases or parsed coordinates are allowed to collapse identity.
    static func rows(from history: [WatchHistory], metadata: [String: MediaItem],
                     cachedEpisodes: [String: Episode] = [:]) -> [Row] {
        var seen: Set<Identity> = []
        return history.sorted {
            if $0.watchedAt != $1.watchedAt { return $0.watchedAt > $1.watchedAt }
            return $0.id > $1.id
        }.compactMap { record in
            let row = row(for: record, metadata: metadata, cachedEpisodes: cachedEpisodes)
            return seen.insert(row.id).inserted ? row : nil
        }
    }

    static func row(for record: WatchHistory, metadata: [String: MediaItem],
                    cachedEpisodes: [String: Episode]) -> Row {
        let item = metadata[record.mediaId]
        let cachedEpisode = cachedEpisodes[record.id]
        let coordinate = TraktEpisodeIdentifierPolicy.seasonEpisode(from: record.episodeId)
            ?? cachedEpisode.map { (season: $0.seasonNumber, episode: $0.episodeNumber) }
        let episode: EpisodeKey
        if let coordinate {
            episode = .coordinate(season: coordinate.season, episode: coordinate.episode)
        } else if let episodeID = record.episodeId {
            episode = .opaque(episodeID)
        } else {
            episode = .movie
        }
        let identity = Identity(mediaID: item?.id ?? record.mediaId, episode: episode)
        let title = item?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = MediaPreview(
            id: item?.id ?? record.mediaId,
            type: record.episodeId == nil ? item?.type ?? .movie : .series,
            title: (title?.isEmpty == false ? title : nil) ?? record.title,
            year: item?.year,
            posterPath: item?.posterPath,
            backdropPath: item?.backdropPath,
            imdbRating: item?.imdbRating,
            tmdbId: item?.tmdbId,
            episodeId: record.episodeId,
            seasonNumber: coordinate?.season,
            episodeNumber: coordinate?.episode,
            episodeTitle: cachedEpisode?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
            episodeStillPath: cachedEpisode?.stillPath,
            catalogOriginalTitle: item?.catalogOriginalTitle
        )
        return Row(id: identity, history: record, preview: preview,
                   resume: record.isCompleted ? nil : WatchProgressResumePolicy.resumeTime(for: record),
                   cachedEpisode: cachedEpisode)
    }

}

/// A scroll observation is a bookmark, not a command to move the list.
/// Keep it out of SwiftUI observation so crossing a row doesn't rebuild History.
@MainActor
final class LibraryHistoryViewport {
    typealias RowID = LibraryHistoryPolicy.Identity

    struct Request: Equatable {
        let query: LibraryTextFilter.Query
        let anchor: RowID?
        let revision: LibraryHistoryPresentation.ViewportRevision

        init(query: LibraryTextFilter.Query, anchor: RowID?, presentation: LibraryHistoryPresentation) {
            self.init(query: query, anchor: anchor, revision: presentation.viewportRevision)
        }

        private init(query: LibraryTextFilter.Query, anchor: RowID?, revision: LibraryHistoryPresentation.ViewportRevision) {
            self.query = query
            self.anchor = anchor
            self.revision = revision
        }

        func keepingAnchor(_ anchor: RowID?) -> Request {
            .init(query: query, anchor: anchor, revision: revision)
        }
    }

    private enum Restoration {
        case pending, awaitingVisibility, settled
    }

    private struct Mount {
        var owner: UUID
        var request: Request
        var phase: ScrollPhase = .idle
        var restoration: Restoration
        var layoutReady = false
        var targetWasVisible = false
        var keepsVisiblePosition = false

        var isDragging: Bool { phase == .interacting || phase == .decelerating }
    }

    private var mount: Mount?
    private var bookmark: (query: LibraryTextFilter.Query, row: LibraryHistoryPolicy.Identity)?

    func attach(owner: UUID, request: Request, keepsVisiblePosition: Bool = false) {
        mount = Mount(owner: owner, request: request, restoration: request.anchor == nil ? .settled : .pending,
            keepsVisiblePosition: keepsVisiblePosition)
    }

    func update(request: Request, owner: UUID, renewingOwner newOwner: UUID? = nil) {
        guard var current = mount, current.owner == owner, current.request != request || newOwner != nil else { return }
        let changesTarget = current.request.query != request.query || current.request.anchor != request.anchor
        current.owner = newOwner ?? owner
        current.request = request
        if changesTarget {
            current.restoration = request.anchor == nil || current.isDragging ? .settled : .pending
            current.keepsVisiblePosition = false
        }
        // Only layout facts expire on a replacement or append. Do not
        // reissue a scroll command the viewer already received or superseded.
        current.layoutReady = false
        current.targetWasVisible = false
        mount = current
    }

    func detach(owner: UUID) {
        if mount?.owner == owner { mount = nil }
    }

    func owns(owner: UUID) -> Bool { mount?.owner == owner }

    func phaseChanged(to phase: ScrollPhase, request: Request, owner: UUID) {
        guard owns(request, owner: owner) else { return }
        mount?.phase = phase
        if mount?.isDragging == true { mount?.restoration = .settled }
    }

    func markLayoutReady(request: Request, owner: UUID) {
        if owns(request, owner: owner) { mount?.layoutReady = true }
    }

    func takeScrollTarget(request: Request, owner: UUID, targetExists: Bool) -> RowID? {
        guard var current = mount, current.owner == owner, current.request == request,
              current.layoutReady, current.restoration == .pending, current.phase == .idle,
              let anchor = request.anchor else { return nil }
        guard targetExists else {
            current.restoration = .settled
            mount = current
            return nil
        }
        // A hosted return can keep the same actual offset. Avoid pulling a
        // visible row to the top when the current layout already kept it.
        current.restoration = current.targetWasVisible ? .settled : .awaitingVisibility
        mount = current
        if current.targetWasVisible {
            bookmark = (request.query, anchor)
            if current.keepsVisiblePosition { return nil }
        }
        return anchor
    }

    func remember(_ visible: [LibraryHistoryPolicy.Identity], presentation: LibraryHistoryPresentation,
                  request: Request, owner: UUID) {
        guard var current = mount, current.owner == owner, current.request == request,
              request.revision == presentation.viewportRevision else { return }
        if current.restoration != .settled, let anchor = request.anchor, presentation.contains(anchor) {
            // Old top-of-list rows can arrive before the lazy layout honors
            // the restore. They must not become the next playback bookmark.
            let sawAnchor = visible.contains(anchor)
            if current.restoration == .pending {
                current.targetWasVisible = sawAnchor
            } else if sawAnchor {
                current.restoration = .settled
                bookmark = (request.query, anchor)
            }
            mount = current
            return
        }
        mount?.restoration = .settled
        if let first = presentation.firstVisible(visible) { bookmark = (request.query, first) }
    }

    func row(for query: LibraryTextFilter.Query) -> LibraryHistoryPolicy.Identity? {
        bookmark?.query == query ? bookmark?.row : nil
    }

    func reset() { bookmark = nil }

    private func owns(_ request: Request, owner: UUID) -> Bool {
        mount?.owner == owner && mount?.request == request
    }
}

@MainActor
final class LibraryHistoryScrollSession {
    struct Layout: Equatable {
        let request: LibraryHistoryViewport.Request
        let textSize: DynamicTypeSize
    }

    typealias Ownership = BrowserScrollCallbackOwner<Layout>
    private let ownership = Ownership()
    private weak var viewport: LibraryHistoryViewport?
    private var mountedRequest: LibraryHistoryViewport.Request?
    private var playbackReturn: (viewport: ObjectIdentifier, query: LibraryTextFilter.Query, anchor: LibraryHistoryViewport.RowID)?

    func attach(_ input: Ownership.Input, viewport: LibraryHistoryViewport, replacing previous: Ownership.Lease?) -> Ownership.Lease? {
        let sameViewport = self.viewport === viewport
        let wasLive = previous.map(accepts) == true
        guard previous == nil || wasLive else { return nil }
        guard let lease = ownership.renew(input, replacing: previous, live: wasLive) else { return nil }
        let request = input.layout.request
        var effective = request
        if sameViewport, wasLive, let previous {
            let earlier = previous.input.layout.request
            if earlier.query == request.query, earlier.anchor == request.anchor, let mountedRequest {
                effective = request.keepingAnchor(mountedRequest.anchor)
            }
            viewport.update(request: effective, owner: previous.owner, renewingOwner: lease.owner)
        } else {
            if let previous { self.viewport?.detach(owner: previous.owner) }
            let returning = playbackReturn.flatMap {
                $0.viewport == input.viewport && $0.query == request.query ? $0.anchor : nil
            }
            if let returning { effective = request.keepingAnchor(returning) }
            viewport.attach(owner: lease.owner, request: effective, keepsVisiblePosition: returning != nil)
        }
        self.viewport = viewport
        mountedRequest = effective
        playbackReturn = nil
        return lease
    }

    func remember(_ ids: [LibraryHistoryViewport.RowID], in presentation: LibraryHistoryPresentation, lease: Ownership.Lease) {
        guard accepts(lease), let mountedRequest else { return }
        viewport?.remember(ids, presentation: presentation, request: mountedRequest, owner: lease.owner)
    }

    func phaseChanged(_ phase: ScrollPhase, lease: Ownership.Lease) {
        guard accepts(lease), let mountedRequest else { return }
        viewport?.phaseChanged(to: phase, request: mountedRequest, owner: lease.owner)
    }

    func markLayoutReady(lease: Ownership.Lease) {
        guard accepts(lease), let mountedRequest else { return }
        viewport?.markLayoutReady(request: mountedRequest, owner: lease.owner)
    }

    func hasRestoreTarget(lease: Ownership.Lease) -> Bool {
        accepts(lease) && mountedRequest?.anchor != nil
    }

    func takeRestore(in presentation: LibraryHistoryPresentation, lease: Ownership.Lease) -> LibraryHistoryViewport.RowID? {
        guard accepts(lease), let mountedRequest, mountedRequest.revision == presentation.viewportRevision else { return nil }
        return viewport?.takeScrollTarget(request: mountedRequest, owner: lease.owner,
            targetExists: mountedRequest.anchor.map(presentation.contains) == true)
    }

    func detach(_ lease: Ownership.Lease, preservingForPlayback: Bool) -> Bool {
        let wasLive = accepts(lease)
        guard ownership.retire(lease) else { return false }
        if preservingForPlayback, wasLive, let request = mountedRequest,
           let anchor = viewport?.row(for: request.query) ?? request.anchor {
            playbackReturn = (lease.input.viewport, request.query, anchor)
        } else {
            playbackReturn = nil
        }
        viewport?.detach(owner: lease.owner)
        viewport = nil
        mountedRequest = nil
        return true
    }

    private func accepts(_ lease: Ownership.Lease) -> Bool {
        ownership.represents(lease) && viewport?.owns(owner: lease.owner) == true
    }
}

struct LibraryHistoryWorkspace: View {
    // The lazy stack can reuse a Recent activity cell (including its old
    // action closures) when the same episode moves to Continue Watching.
    // Scope only the rendered target; bookmarks still follow the episode.
    private struct RowTarget: Hashable {
        let id: LibraryHistoryPolicy.Identity
        let continuing: Bool
    }

    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.browserCoveredByHostedPlayback) private var covered
    @State private var scrollSession = LibraryHistoryScrollSession()
    @State private var installed: LibraryHistoryScrollSession.Ownership.Lease?
    @VPConfirmation private var pendingRestart: LibraryHistoryPolicy.Row?
    let presentation: LibraryHistoryPresentation
    let resolving: LibraryHistoryPolicy.Identity?
    var resumeSourceNotice: SavedResumeSourceNotice? = nil
    var playbackEngineSettings: SettingsManager? = nil
    let viewport: LibraryHistoryViewport
    let query: LibraryTextFilter.Query
    var restorationAnchor: LibraryHistoryPolicy.Identity?
    var hasOlder = false
    var isLoadingOlder = false
    var olderLoadFailed = false
    var canLoadOlder = true
    var insights: LibraryHistoryInsights?
    var onLoadOlder: () -> Void = {}
    let onResume: (LibraryHistoryPolicy.Row) -> Void
    let onStartOver: (LibraryHistoryPolicy.Row) -> Void
    let onDetails: (LibraryHistoryPolicy.Row) -> Void
    let onRemove: (LibraryHistoryPolicy.Row) -> Void
    var onDismissResumeRecovery: (String) -> Void = { _ in }
    var onOpenSources: () -> Void = {}

    var body: some View {
        let unfinished = presentation.unfinished
        let recent = presentation.recent
        let request = LibraryHistoryViewport.Request(query: query, anchor: restorationAnchor, presentation: presentation)
        let input: LibraryHistoryScrollSession.Ownership.Input? = covered ? nil
            : .init(viewport: ObjectIdentifier(viewport), layout: .init(request: request, textSize: textSize))
        let previous = installed
        let rendered = input != nil && previous?.input == input ? previous : nil
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
                    if let insights { insights }
                    if !unfinished.isEmpty {
                        section("Continue Watching", rows: unfinished, continuing: true)
                    }
                    if !recent.isEmpty {
                        section("Recent activity", rows: recent, continuing: false)
                    }
                    if hasOlder {
                        LibraryHistoryOlderControls(isLoading: isLoadingOlder, failed: olderLoadFailed,
                                                    isEnabled: canLoadOlder, onLoad: onLoadOlder)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, LibraryGridPolicy.horizontalPadding)
                .padding(.top, LibraryGridPolicy.topContentPadding)
                .padding(.bottom, LibraryGridPolicy.bottomContentPadding)
            }
            .onAppear { updateScrollInput(input, replacing: previous) }
            .onChange(of: input) { _, next in updateScrollInput(next, replacing: previous) }
            .onDisappear { updateScrollInput(nil, replacing: previous) }
            .onScrollTargetVisibilityChange(idType: RowTarget.self, threshold: 0.25) { ids in
                if let rendered { scrollSession.remember(ids.map(\.id), in: presentation, lease: rendered) }
            }
            .onScrollPhaseChange { _, phase in
                guard let rendered else { return }
                scrollSession.phaseChanged(phase, lease: rendered)
                if phase == .idle { restoreIfReady(rendered, using: proxy) }
            }
            .task(id: rendered?.owner) {
                guard let rendered, scrollSession.hasRestoreTarget(lease: rendered) else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                scrollSession.markLayoutReady(lease: rendered)
                restoreIfReady(rendered, using: proxy)
            }
        }
        .vpConfirmationReplay($pendingRestart)
        .alert("Start over?", isPresented: $pendingRestart.presentation, presenting: pendingRestart) { row in
            Button("Start Over", role: .destructive) { onStartOver(row) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("Play \(row.preview.title), \(row.detail) from the beginning? Watching again will replace your saved position.")
        }
    }

    private func updateScrollInput(_ input: LibraryHistoryScrollSession.Ownership.Input?,
                                   replacing previous: LibraryHistoryScrollSession.Ownership.Lease?) {
        if let input {
            if let next = scrollSession.attach(input, viewport: viewport, replacing: previous) { installed = next }
        } else if let previous, scrollSession.detach(previous, preservingForPlayback: covered) {
            installed = nil
        }
    }

    private func restoreIfReady(_ lease: LibraryHistoryScrollSession.Ownership.Lease, using proxy: ScrollViewProxy) {
        guard let target = scrollSession.takeRestore(in: presentation, lease: lease) else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        let continuing = presentation.unfinished.contains { $0.id == target }
        withTransaction(transaction) {
            proxy.scrollTo(RowTarget(id: target, continuing: continuing), anchor: .top)
        }
    }

    @ViewBuilder
    private func section(_ title: String, rows: LibraryHistoryPresentation.Section, continuing: Bool) -> some View {
        Text(title)
            .font(.title3.weight(.semibold))
            .padding(.top, VPSpace.tight)
            .accessibilityAddTraits(.isHeader)
        ForEach(rows) { row in
            historyRow(row, continuing: continuing)
                .id(RowTarget(id: row.id, continuing: continuing))
        }
    }

    private func historyRow(_ row: LibraryHistoryPolicy.Row, continuing: Bool) -> some View {
        let recoveryFailure = row.resume != nil && resumeSourceNotice?.rowID == row.history.id
            ? resumeSourceNotice?.failure : nil
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(alignment: .center, spacing: VPSpace.normal))
        return layout {
            if !textSize.isAccessibilitySize {
                artwork(for: row)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                let title = Text(row.preview.title).font(.headline)
                let date = Text(row.history.watchedAt, format: .dateTime.month(.abbreviated).day().year())
                    .font(.caption)
                    .foregroundStyle(VPColor.textSecondary)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        title.fixedSize()
                        Spacer(minLength: VPSpace.normal)
                        date.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: VPSpace.tight) {
                        title.fixedSize(horizontal: false, vertical: true)
                        date.fixedSize(horizontal: false, vertical: true)
                    }
                }
                FlowLayout(spacing: VPSpace.normal, wrapsWideItems: true) {
                    Text(row.detail).fixedSize(horizontal: false, vertical: true)
                    Label(row.status, systemImage: row.history.isCompleted ? "checkmark.circle" : "clock")
                        .foregroundStyle(continuing ? VPColor.accentLight : VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
                if let progress = row.progress {
                    GlassProgressBar(progress: progress, tint: continuing ? VPColor.accentLight : VPColor.textSecondary, height: 4)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Playback progress")
                        .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
                }
                if let recoveryFailure {
                    ResumeReadyLinkRecovery(failure: recoveryFailure, settings: playbackEngineSettings,
                        isStartingOver: resumeSourceNotice?.restartHistory != nil,
                        onRetry: {
                            if resumeSourceNotice?.restartHistory != nil { pendingRestart = row }
                            else { onResume(row) }
                        }, onDetails: { recoveryFailure.opensSources ? onOpenSources() : onDetails(row) },
                        onDismiss: { onDismissResumeRecovery(row.history.id) })
                }
                FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                    if row.resume != nil && recoveryFailure == nil {
                        Button {
                            onResume(row)
                        } label: {
                            if resolving == row.id {
                                ProgressView("Checking saved source…")
                            } else {
                                Label("Resume", systemImage: "play.fill")
                            }
                        }
                        .buttonStyle(VPButtonStyle(kind: continuing ? .primary : .secondary))
                        .disabled(resolving != nil)
                        .accessibilityLabel("Resume \(row.preview.title), \(row.detail)")
                    }
                    if row.canStartOver && recoveryFailure == nil {
                        Button("Start Over") { pendingRestart = row }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .disabled(resolving != nil)
                            .accessibilityLabel("Start over \(row.preview.title), \(row.detail)")
                    }
                    if recoveryFailure == nil {
                        // A film from Sources has no title page.
                        let fromSources = MediaSource.owns(mediaID: row.history.mediaId)
                        Button(fromSources ? "Sources" : "Details") { fromSources ? onOpenSources() : onDetails(row) }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityLabel(fromSources ? "Open Sources, \(row.preview.title)"
                                                : "Open details for \(row.preview.title), \(row.detail)")
                    }
                    Button { onRemove(row) } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(VPButtonStyle(kind: .icon))
                    .accessibilityLabel("Remove \(row.preview.title), \(row.detail) from History")
                    .accessibilityHint("Asks for confirmation.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .overlay {
            // One color, not `glassStroke`: a gradient this wide is painted on
            // the main thread again for every visible card while the list moves.
            RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous)
                .strokeBorder(Self.cardEdge, lineWidth: 1)
        }
    }

    /// Halfway between the two ends of `glassStroke`, so it follows the theme and the contrast setting.
    private static var cardEdge: Color {
        VPColor.neutral.opacity((VPAppearanceStore.shared.preferences.contrast.strokeOpacity + 0.06) / 2)
    }

    private func artwork(for row: LibraryHistoryPolicy.Row) -> some View {
        ContinueWatchingArtwork(plan: row.artworkPlan, frame: SavedFrameArtworkReference(history: row.history),
            placeholder: {
                ArtworkFallbackPosterView(title: row.preview.title, type: row.preview.type, compact: true)
            }, portrait: { image in
                image.resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .padding(.vertical, 6)
            })
        .frame(width: 156, height: 88)
        .background(VPColor.void)
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.control))
    }
}

struct LibraryHistoryOlderControls: View {
    let isLoading: Bool
    let failed: Bool
    let isEnabled: Bool
    let onLoad: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            if isLoading {
                ProgressView("Loading older entries…")
            } else {
                if failed {
                    Text("Couldn’t load older entries. The entries above are still available.")
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(action: onLoad) {
                    Label(failed ? "Retry Older Entries" : "Load Older Entries", systemImage: "clock.arrow.circlepath")
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(!isEnabled)
                .accessibilityIdentifier("library.history.older")
            }
        }
        .padding(.vertical, VPSpace.normal)
    }
}
