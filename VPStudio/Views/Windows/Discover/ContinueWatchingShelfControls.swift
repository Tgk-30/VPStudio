import SwiftUI

enum YAWFHomeNextCheck<Value> {
    case checked(Value)
    case unavailable
    case retired

    @MainActor static func run(_ operation: () async throws -> Value) async -> Self {
        do {
            try Task.checkCancellation()
            let value = try await operation()
            try Task.checkCancellation()
            return .checked(value)
        } catch is CancellationError {
            return .retired
        } catch is YAWFCatalogError {
            // The saved profile or session no longer owns this shelf.
            return .retired
        } catch {
            return .unavailable
        }
    }
}

enum YAWFHomeNextRecovery: Equatable {
    case find, open
}

struct YAWFHomeNextRecoveryNotice: View {
    let recovery: YAWFHomeNextRecovery
    let isRetrying: Bool
    let retry: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                retryButton.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                message
                retryButton
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label(recovery == .find ? "Couldn’t check the next episode" : "Couldn’t open the next episode",
                  systemImage: "exclamationmark.circle")
                .font(.headline)
            Text("Nothing started. Your saved positions are unchanged.")
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var retryButton: some View {
        Group {
            if isRetrying {
                Label("Checking…", systemImage: "clock")
            } else {
                Button("Retry Next Episode", systemImage: "arrow.clockwise", action: retry)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("discover.yawf.next.retry")
            }
        }
    }
}

/// Keep the exact checkpoint or verified successor behind each Episodes button.
/// A Mac queue points at the next episode itself, not a completed checkpoint.
indirect enum YAWFHomeEpisodeGuide: Equatable {
    case saved(YAWFExactSearchResume)
    case next(YAWFHomeNextEpisode)
    case featured(YAWFExactSearchResume)
    case queuedVersions(YAWFExactSearchResume, featured: Bool)

    var isFeatured: Bool {
        if case .queuedVersions(_, let featured) = self { return featured }
        if case .featured = self { return true }
        return false
    }

    func route(for destination: MediaPreview, otherwise guide: DiscoverDetailRoute) -> DiscoverDetailRoute {
        guard case .queuedVersions = self else { return guide }
        return DiscoverDetailRoute(preview: destination, initialAction: .chooseSources)
    }

    static func shortcuts(for cards: [YAWFHomeContinueWatching.Card], successor: YAWFHomeNextEpisode?) -> [String: Self] {
        var guides = [String: Self]()
        if let successor { guides[successor.preview.continueWatchingRowID] = .next(successor) }
        for card in cards where card.episodeGuidePreview != nil {
            guides[card.preview.continueWatchingRowID] = .saved(card.selection)
        }
        return guides
    }

    func destination(in history: YAWFHomeContinueWatching, next: YAWFHomeNextEpisode?,
                     nextIsOnHold: Bool, featured: MediaPreview? = nil) -> MediaPreview? {
        switch self {
        case .queuedVersions(let selection, let fromFeatured):
            guard selection.entry.queuedNext else { return nil }
            let origin: Self = fromFeatured ? .featured(selection) : .saved(selection)
            return origin.destination(in: history, next: next, nextIsOnHold: nextIsOnHold, featured: featured)
        case .saved(let selection):
            return history.episodeGuidePreview(for: selection, next: next)
        case .next(let successor):
            guard !nextIsOnHold, history.retainedNextEpisode(next) == successor else { return nil }
            return successor.preview
        case .featured(let selection):
            guard var featured, featured.type == .series, let coordinate = selection.entry.coordinate,
                  let position = history.featuredPosition(for: featured) else { return nil }
            if position == .finished(selection) {
                if history.nextCandidate?.completion == selection,
                   nextIsOnHold || history.retainedNextEpisode(next) != nil { return nil }
            } else if position != .resume(selection) && position != .queued(selection) {
                return nil
            }
            guard let tmdb = featured.tmdbId, let episodeID = selection.entry.guideEpisodeID(tmdbID: tmdb) else { return nil }
            featured.episodeId = episodeID
            featured.seasonNumber = coordinate.season
            featured.episodeNumber = coordinate.episode
            return featured
        }
    }

    func canOpen(using access: YAWFCatalogAccess) async throws -> Bool {
        switch self {
        case .saved(let selection), .featured(let selection), .queuedVersions(let selection, _):
            if selection.entry.queuedNext {
                return try await access.client.canOpenQueuedHomeEpisode(selection)
            }
            return try await access.client.canOpenSavedSearchEpisode(selection, requiresFullCatalog: true)
        case .next(let successor):
            return try await access.client.canOpenHomeNextEpisode(successor, catalogAccess: access, audience: .full)
        }
    }
}

struct YAWFHomeContinueWatchingShelf: View {
    let history: YAWFHomeContinueWatching
    var viewport: DiscoverHomeViewport? = nil
    var next: YAWFHomeNextEpisode? = nil
    var isOpeningNext = false
    var isReadOnly = false
    var isNextOnHold = false
    var onNext: ((YAWFHomeNextEpisode) -> Void)? = nil
    var onBrowseEpisodes: ((YAWFHomeEpisodeGuide) -> Void)? = nil
    var isCheckingEpisodeGuide = false
    let onSelect: (YAWFExactSearchResume) -> Void

    var body: some View {
        let successor = onNext == nil ? nil : history.retainedNextEpisode(next)
        let cards = history.presentedCards(with: successor)
        let items = history.presentedPreviews(with: successor)
        let nextID = successor?.preview.continueWatchingRowID
        let queuedIDs = cards.filter { $0.selection.entry.queuedNext }.map(\.preview.continueWatchingRowID)
        let guides = onBrowseEpisodes == nil ? [:] : YAWFHomeEpisodeGuide.shortcuts(for: cards, successor: successor)
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            MediaRow(title: "Continue Watching on YAWF", symbol: "play.circle",
                items: items,
                progressByItemID: values(\.progressFraction),
                remainingSecondsByItemID: values { entry in entry.duration.map { $0 - entry.position } },
                nextEpisodeItemIDs: Set(queuedIDs + (nextID.map { [$0] } ?? [])), nextEpisodeActionLabel: "Next Episode",
                isHistoryReadOnly: isReadOnly, historyOnHoldItemID: isNextOnHold ? nextID : nil,
                resumingItemID: isOpeningNext && !isReadOnly && !isNextOnHold ? nextID : nil,
                cardPresentation: .continueWatching, allowsEntranceAnimation: false,
                discoverViewport: viewport, discoverShelf: .continueWatching,
                onBrowseEpisodes: { preview in
                    guard !isReadOnly, !isCheckingEpisodeGuide,
                          let guide = guides[preview.continueWatchingRowID],
                          guide.destination(in: history, next: successor, nextIsOnHold: isNextOnHold) != nil else { return }
                    onBrowseEpisodes?(guide)
                }, browseEpisodeItemIDs: Set(guides.keys), shelfActionInProgress: isCheckingEpisodeGuide) { preview in
                    guard !isReadOnly, !isCheckingEpisodeGuide else { return }
                    if let successor, preview == successor.preview {
                        if !isNextOnHold { onNext?(successor) }
                        return
                    }
                    guard let card = cards.first(where: { $0.preview == preview }) else { return }
                    onSelect(card.selection)
                }
            Label(history.profileName, systemImage: "person.crop.circle")
                .font(.caption)
                .foregroundStyle(VPColor.textSecondary)
                .padding(.horizontal, MediaRowScrollCuePolicy.horizontalEffectMargin)
                .accessibilityLabel("Server profile: \(history.profileName)")
        }
        .accessibilityIdentifier("discover.yawf.continue-watching")
    }

    private func values(_ value: (YAWFViewingHistory.Entry) -> Double?) -> [String: Double] {
        var result: [String: Double] = [:]
        for card in history.cards {
            if let value = value(card.selection.entry) { result[card.preview.continueWatchingRowID] = value }
        }
        return result
    }
}

struct YAWFHomeHistoryReadNotice: View {
    let isChecking: Bool
    let retry: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                action.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                message
                action
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label(isChecking ? "Checking server history" : "Couldn’t refresh server history",
                  systemImage: isChecking ? "clock" : "exclamationmark.circle")
                .font(.headline)
            Text("These are your last verified positions. Playback is on hold until history refreshes.")
                .font(.subheadline)
                .foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var action: some View {
        if !isChecking {
            Button("Retry Server History", systemImage: "arrow.clockwise", action: retry)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("discover.yawf.history.retry")
        }
    }
}

struct ContinueWatchingCardActions: View {
    /// The film's own page: its title page, or Sources for a film without one.
    var onDetails: (() -> Void)? = nil
    var opensSources = false
    var onStartOver: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil

    var isEmpty: Bool { onDetails == nil && onStartOver == nil && onRemove == nil }

    var body: some View {
        if let onDetails {
            Button(opensSources ? "Open Sources" : "View Details",
                   systemImage: opensSources ? "externaldrive" : "info.circle", action: onDetails)
        }
        if let onStartOver {
            Button("Start Over", systemImage: "arrow.counterclockwise", action: onStartOver)
                .accessibilityHint("Plays the saved copy from the beginning.")
        }
        if let onRemove {
            Button("Remove from Continue Watching", systemImage: "minus.circle", action: onRemove)
        }
    }
}

struct ContinueWatchingEpisodeShortcut: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Episodes", systemImage: "list.bullet.rectangle")
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, VPSpace.tight)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(VPButtonStyle(kind: .tertiary))
        .accessibilityLabel("Browse episodes for \(title)")
        .accessibilityHint("Opens the season guide without starting playback.")
        .accessibilityIdentifier("discover.continueWatching.episodes")
    }
}

/// Keep playback, episode browsing and overflow as sibling controls. The
/// episode button stays visible without taking room from the title or art.
///
/// One card for a film and for an episode: the same picture, words, action and More, in the
/// same places. An episode's Episodes shortcut hangs under its card. Where any tile in the row
/// has one, the others keep its place empty (`reservesEpisodeRow`), so every card in the row
/// has the same height and the same lower edge.
struct ContinueWatchingCardTile<Primary: View>: View {
    let item: MediaPreview
    let actions: ContinueWatchingCardActions
    var onEpisodes: (() -> Void)? = nil
    var reservesEpisodeRow = false
    let actionsDisabled: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let primary: (Bool) -> Primary

    var body: some View {
        if item.type == .series, let onEpisodes {
            VStack(spacing: VPSpace.tight) {
                card
                ContinueWatchingEpisodeShortcut(title: item.title, action: onEpisodes)
                    .accessibilityValue(ContinueWatchingCardPolicy.detail(for: item))
                    .disabled(actionsDisabled)
            }
            .frame(width: MediaCardPresentation.continueWatching.width)
        } else if reservesEpisodeRow {
            VStack(spacing: VPSpace.tight) {
                card
                // The shortcut's place, empty: the same height at every text size.
                ContinueWatchingEpisodeShortcut(title: "", action: {})
                    .hidden().accessibilityHidden(true).disabled(true)
            }
            .frame(width: MediaCardPresentation.continueWatching.width)
        } else {
            card
        }
    }

    @ViewBuilder private var card: some View {
        if actions.isEmpty {
            primary(false)
        } else {
            primary(true)
                .placingContinueWatchingOptions(accessibilityText: dynamicTypeSize.isAccessibilitySize) {
                    options.disabled(actionsDisabled)
                }
        }
    }

    private var options: some View {
        let detail = ContinueWatchingCardPolicy.detail(for: item)
        return ContinueWatchingCardMenu(accessibilityTitle: "\(item.title), \(detail)", actions: actions)
    }
}

struct ContinueWatchingCardMenu: View {
    let accessibilityTitle: String
    let actions: ContinueWatchingCardActions

    var body: some View {
        Menu {
            actions
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.78), in: VPPillShape())
                .overlay(VPPillShape().strokeBorder(.white.opacity(0.2)))
                .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                .contentShape(.interaction, VPPillShape())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("More options for \(accessibilityTitle)")
    }
}

struct YAWFHomeEpisodeGuideNotice: View {
    let isChecking: Bool
    let retry: () -> Void

    var body: some View {
        if isChecking {
            InlineLoadingStatusView(title: "Checking episode guide…")
                .accessibilityIdentifier("discover.yawf.episodeGuide.checking")
        } else {
            VPStateCard(systemImage: "list.bullet.rectangle", title: "Couldn’t open the episode guide",
                message: "Nothing started. Your saved position is unchanged.",
                actionTitle: "Retry Episode Guide", action: retry)
                .accessibilityIdentifier("discover.yawf.episodeGuide.retry")
        }
    }
}

struct ContinueWatchingShelfFeedback {
    let title: String
    let detail: String
    var removal: ContinueWatchingRemoval?

    static func removed(_ removal: ContinueWatchingRemoval) -> Self {
        .init(title: "Removed from Continue Watching",
              detail: "Your saved position is still in Library → History.", removal: removal)
    }

    static let playNextChanged = Self(title: "Continue Watching changed",
        detail: "Nothing started. Return to Home to see what’s next.")
    static let playNextUnavailable = Self(title: "Couldn’t check Continue Watching",
        detail: "Nothing started. You can choose an episode here or try again from Home.")

    static func anotherVideo(isStartingOver: Bool) -> Self {
        .init(title: "Another video is open", detail: isStartingOver
            ? "Close it before starting this one over." : "Close it before resuming this one.")
    }
}

/// A retry belongs to one completed Home attempt, not merely to a row ID
/// that could be reused after a later attempt or data reset.
struct DiscoverSavedResumeNotice {
    let attemptID: UUID
    let generation: UInt64
    let rowID: String
    let failure: SavedResumeSourceFailure
    let restartHistory: WatchHistory?

    func owns(currentAttempt: UUID?, generation: UInt64, displayed: WatchHistory, current: WatchHistory?) -> Bool {
        attemptID == currentAttempt && self.generation == generation && current == displayed
    }
}

struct ContinueWatchingShelfStatus: View {
    let feedback: ContinueWatchingShelfFeedback
    let isUpdating: Bool
    let onUndo: (ContinueWatchingRemoval) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                controls.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                message
                controls
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(feedback.title)
                .font(.headline)
            Text(feedback.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var controls: some View {
        HStack(spacing: VPSpace.tight) {
            if let removal = feedback.removal {
                Button("Undo", systemImage: "arrow.uturn.backward") { onUndo(removal) }
                    .accessibilityIdentifier("continue-watching.undo")
            }
            Button("Dismiss", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.bordered)
        .disabled(isUpdating)
    }
}

struct ContinueWatchingReadNotice: View {
    let hasRetainedCards: Bool
    var issue: DiscoverContinueWatchingReadIssue = .history
    let retry: @MainActor () async -> Void
    @State private var retryID: UUID?

    var body: some View {
        let attempt = retryID
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                retryButton.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                message
                retryButton
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
        .task(id: attempt) {
            guard let attempt else { return }
            defer { if retryID == attempt { retryID = nil } }
            await retry()
        }
        .onDisappear { retryID = nil }
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label(title, systemImage: "exclamationmark.circle")
                .font(.headline)
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var title: LocalizedStringKey {
        switch issue {
        case .history: hasRetainedCards ? "Couldn’t refresh Continue Watching" : "Continue Watching couldn’t load"
        case .nextEpisodes: "Couldn’t check next episodes"
        }
    }

    private var detail: LocalizedStringKey {
        switch issue {
        case .history: hasRetainedCards ? "Your last loaded cards are still here." : "Your saved positions couldn’t be read."
        case .nextEpisodes: "Play Next is on hold. Retry to check your next episodes."
        }
    }

    private var retryButton: some View {
        Button(retryID == nil ? "Retry" : "Checking…", systemImage: "arrow.clockwise") {
            guard retryID == nil else { return }
            retryID = UUID()
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .disabled(retryID != nil)
        .accessibilityLabel(retryID == nil ? "Retry Continue Watching"
                            : issue == .nextEpisodes ? "Checking next episodes" : "Checking saved positions")
        .accessibilityIdentifier("continue-watching.retry-read")
    }
}

/// Kept in the shelf/header, not in a disabled or virtualized Resume row.
struct SavedResumePendingControls: View {
    var isStartingOver = false
    let onCancel: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) {
                status.fixedSize(horizontal: true, vertical: false)
                cancelButton.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                status
                cancelButton
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var status: some View {
        Label("Checking saved source…", systemImage: "link")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var cancelButton: some View {
        Button(isStartingOver ? "Cancel Start Over" : "Cancel Resume", systemImage: "xmark", action: onCancel)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityIdentifier("saved-resume.cancel")
    }
}

/// Recovery stays in the browser; opening Details is always explicit.
struct ResumeReadyLinkRecovery: View {
    var subject: String?
    var failure: SavedResumeSourceFailure = .timedOut
    var settings: SettingsManager?
    var isStartingOver = false
    let onRetry: () -> Void
    let onDetails: () -> Void
    let onDismiss: () -> Void
    #if os(visionOS)
    @State private var showsEngineSettings = false
    #endif

    private var offersEngineAction: Bool {
        #if os(visionOS)
        failure.offersEngineSettings && settings != nil
        #else
        false
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(failure.title)
                    .font(.headline)
                if let subject {
                    Text(subject)
                        .font(.subheadline.weight(.medium))
                }
                Text(failure.positionStatus)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let guidance = isStartingOver && failure == .missingDownload
                    ? "Restore the original download to start that copy over, or open Details to choose another copy."
                    : failure.guidance {
                    Text(guidance)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)

            FlowLayout(spacing: VPSpace.tight) {
                #if os(visionOS)
                if offersEngineAction {
                    Button("Playback Engine", systemImage: "gearshape") { showsEngineSettings = true }
                        .buttonStyle(VPButtonStyle(kind: .primary))
                        .accessibilityIdentifier("saved-resume.playback-engine")
                }
                #endif
                Button(failure.retryTitle(isStartingOver: isStartingOver), systemImage: "arrow.clockwise", action: onRetry)
                    .buttonStyle(VPButtonStyle(kind: offersEngineAction ? .secondary : .primary))
                    .accessibilityIdentifier("saved-resume.retry")
                Button(failure.opensSources ? "Open Sources" : "Open Details", action: onDetails)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier(failure.opensSources ? "saved-resume.sources" : "saved-resume.details")
                Button("Dismiss", action: onDismiss)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("saved-resume.dismiss")
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
        #if os(visionOS)
        .sheet(isPresented: $showsEngineSettings) {
            if let settings {
                NavigationStack {
                    PlayerPlaybackEngineInlineSettings(settings: settings, context: .savedResume)
                }
                .frame(minWidth: 420, idealWidth: 580, minHeight: 420, idealHeight: 620)
                .presentationSizing(.fitted)
            }
        }
        #endif
    }
}
