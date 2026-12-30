import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

enum MediaCardPresentation: Sendable {
    case poster, continueWatching

    var width: CGFloat { self == .poster ? 170 : 320 }
    var height: CGFloat { self == .poster ? 255 : 180 }
    var maximumPixelSize: Int { self == .poster ? 512 : 768 }

    static func clampedProgress(_ progress: Double) -> Double {
        progress.isFinite ? min(max(progress, 0), 1) : 0
    }
}

enum ContinueWatchingCardPolicy {
    static func detail(for preview: MediaPreview) -> String {
        guard preview.type == .series else { return preview.type.displayName }
        if let season = preview.seasonNumber, let episode = preview.episodeNumber,
           season >= 0, episode >= 0 {
            return "S\(season) · E\(episode)"
        }
        if let coordinate = TraktEpisodeIdentifierPolicy.seasonEpisode(from: preview.episodeId) {
            return "S\(coordinate.season) · E\(coordinate.episode)"
        }
        return preview.type.displayName
    }

    static func remainingSeconds(for history: WatchHistory) -> Double? {
        history.remainingSeconds(at: history.progress)
    }

    static func progress(for history: WatchHistory) -> Double? {
        guard remainingSeconds(for: history) != nil else { return nil }
        return history.progressPercent
    }

    static func remainingLabel(seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0,
              seconds < Double(Int.max / 60) else { return nil }
        if seconds == 0 { return "Finished" }
        if seconds < 60 { return "Less than a minute left" }
        let minutes = Int(ceil(seconds / 60))
        if minutes < 60 { return "\(minutes)m left" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h left" : "\(hours)h \(remainder)m left"
    }
}

/// Options is a sibling of the card's Play button, not a nested control.
/// Keep its target in the slot reserved by the card label.
enum ContinueWatchingMenuSlot {
    static let horizontalInset: CGFloat = 14
    static let verticalInset: CGFloat = 10
    static let gap: CGFloat = 10
    static let reservedWidth = VPSpace.minTapTarget + gap
    /// The button is drawn 44 pt inside its 60 pt target. The target reaches this much past the
    /// insets, so that the drawn button ends with the progress bar and the Resume pill.
    static let targetOverhang = (VPSpace.minTapTarget - 44) / 2
}

extension View {
    func placingContinueWatchingOptions<Options: View>(accessibilityText: Bool,
        @ViewBuilder options: () -> Options) -> some View {
        overlay(alignment: accessibilityText ? .topTrailing : .bottomTrailing) {
            options()
                .padding(.trailing, ContinueWatchingMenuSlot.horizontalInset - ContinueWatchingMenuSlot.targetOverhang)
                .padding(.vertical, ContinueWatchingMenuSlot.verticalInset - ContinueWatchingMenuSlot.targetOverhang)
        }
    }
}

/// The path is untrusted until the visible card's loader resolves it against
/// the managed cache. Include the watch revision so a new frame at the same
/// path refreshes a card that stayed mounted.
struct SavedFrameArtworkReference: Hashable, Sendable {
    let path: String
    let watchedAt: Date

    init?(history: WatchHistory) {
        guard let path = history.lastFrameImagePath, !path.isEmpty else { return nil }
        self.path = path
        watchedAt = history.watchedAt
    }
}

struct ContinueWatchingArtworkPlan: Sendable {
    let landscapeURLs: [URL]
    let posterURL: URL?

    init(still: URL?, backdrop: URL?, poster: URL?) {
        func approved(_ url: URL?) -> URL? {
            MediaArtworkURLPolicy.url(for: url?.absoluteString, legacyTMDBSizePath: "w500")
        }
        var seen = Set<URL>()
        landscapeURLs = [approved(still), approved(backdrop)].compactMap { $0 }.filter { seen.insert($0).inserted }
        posterURL = approved(poster).flatMap { seen.contains($0) ? nil : $0 }
    }

    func reservesPictureSlot(savedFrame: SavedFrameArtworkReference?) -> Bool {
        savedFrame != nil || !landscapeURLs.isEmpty || posterURL != nil
    }

    func cachedLandscape(in cache: SecureArtworkMemoryCache) -> CGImage? {
        var fittedFallback: CGImage?
        for url in landscapeURLs {
            if let image = cache.image(for: url, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize,
                                       alternateSizes: ArtworkDecodeReuse.landscapeAlternates) {
                if Self.isLandscape(image) { return image }
                if fittedFallback == nil { fittedFallback = image }
            }
        }
        return fittedFallback
    }

    private static func isLandscape(_ image: CGImage) -> Bool {
        image.width > image.height
    }

    static func preferredArtwork(_ preferred: CGImage?, over alternate: @autoclosure () -> CGImage?) -> CGImage? {
        guard let preferred else { return alternate() }
        if !isLandscape(preferred), let alternate = alternate(), isLandscape(alternate) { return alternate }
        return preferred
    }

    func cachedPoster(in cache: SecureArtworkMemoryCache) -> CGImage? {
        guard let posterURL else { return nil }
        // A portrait already decoded by Library or Search is large enough
        // for the fitted cover on this landscape card.
        let generation = cache.generation
        return cache.image(for: posterURL, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize,
                           alternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates, ifGeneration: generation)
            ?? ArtworkDecodeReuse.detailPoster(for: posterURL, in: cache, generation: generation)
    }

    private enum LandscapeEvent: Sendable {
        case preferred(CGImage?), backdrop(CGImage?), graceElapsed
    }

    static let backdropGrace: Duration = .milliseconds(240)

    func resolveLandscape(using pool: SecureArtworkRequestPool, generation: Int,
                          waitForBackdrop: @escaping @Sendable () async throws -> Void = {
                              try await Task.sleep(for: ContinueWatchingArtworkPlan.backdropGrace)
                          },
                          onProvisionalArtwork: @MainActor (CGImage) -> Void = { _ in }) async throws -> CGImage? {
        @Sendable func load(_ url: URL) async throws -> CGImage? {
            let request = SecureArtworkRequestPool.Request(url: url, maximumPixelSize: MediaCardPresentation.continueWatching.maximumPixelSize)
            do {
                return try await pool.image(for: request, generation: generation,
                                            cachedAlternateSizes: ArtworkDecodeReuse.landscapeAlternates)
            } catch is CancellationError {
                throw CancellationError()
            } catch { return nil }
        }
        guard let preferred = landscapeURLs.first else { return nil }
        guard landscapeURLs.count > 1, let backdrop = landscapeURLs.last else { return try await load(preferred) }
        return try await withThrowingTaskGroup(of: LandscapeEvent.self) { group in
            group.addTask { .preferred(try await load(preferred)) }
            group.addTask {
                try await waitForBackdrop()
                return .graceElapsed
            }
            var hasStartedBackdrop = false
            var preferredFinished = false
            var backdropFinished = false
            var fittedStill: CGImage?
            var provisional: CGImage?
            while let event = try await group.next() {
                try Task.checkCancellation()
                switch event {
                case .preferred(let image):
                    if let image, Self.isLandscape(image) {
                        group.cancelAll()
                        return image
                    }
                    preferredFinished = true
                    fittedStill = image
                    if backdropFinished {
                        group.cancelAll()
                        return Self.preferredArtwork(fittedStill, over: provisional)
                    }
                    // A portrait delivered as a still is worth showing while
                    // the real backdrop loads, but doesn't end the lookup.
                    if let image { await onProvisionalArtwork(image) }
                case .backdrop(let image):
                    backdropFinished = true
                    provisional = image
                    if preferredFinished {
                        group.cancelAll()
                        return Self.preferredArtwork(fittedStill, over: image)
                    }
                    if let image { await onProvisionalArtwork(image) }
                    continue
                case .graceElapsed:
                    break
                }
                if !hasStartedBackdrop {
                    hasStartedBackdrop = true
                    // Give a slow still one warm-up interval. A backdrop can
                    // paint in the same slot while the still keeps its priority.
                    group.addTask { .backdrop(try await load(backdrop)) }
                }
            }
            return Self.preferredArtwork(fittedStill, over: provisional)
        }
    }
}

/// Per-card state. A retained menu carries the exact membership intent it
/// displayed, never a blind toggle against a newly loaded title or list.
@MainActor @Observable final class PosterLibraryActions {
    typealias ListType = UserLibraryEntry.ListType

    struct Action: Equatable {
        let titleID: String
        let generation: UInt64
        let list: ListType
        let add: Bool

        var label: String { (add ? "Add to " : "Remove from ") + list.displayName }
    }

    private var lists: [ListType: FeaturedWatchlistState] = [:]
    private var generation: UInt64?
    private var revision = 0
    /// Posters that load in the same turn share one snapshot read.
    @ObservationIgnored private let reads: PosterMembershipReads

    init(reads: PosterMembershipReads? = nil) { self.reads = reads ?? .shared }
    private(set) var readFailed = false
    private(set) var feedback: String?

    func actions(for item: MediaPreview, app: AppState) -> [Action] {
        guard generation == app.dataMutationGeneration, !app.isResettingAllData else { return [] }
        return [ListType.watchlist, .favorites].compactMap { list in
            guard let state = lists[list], state.membership?.titleID == item.id else { return nil }
            return Action(titleID: item.id, generation: app.dataMutationGeneration, list: list, add: !state.isSaved(item))
        }
    }

    func isSaving(_ list: ListType) -> Bool { lists[list]?.pending != nil }

    func load(_ item: MediaPreview, app: AppState) async {
        guard !app.isResettingAllData else { return }
        let before = revision
        let expected = app.dataMutationGeneration
        let database = app.database
        do {
            let values = try await reads.membership(for: item.id, in: database)
            guard !Task.isCancelled, before == revision, expected == app.dataMutationGeneration else { return }
            for (list, saved) in values where !isSaving(list) {
                lists[list, default: .init()].membership = .init(titleID: item.id, saved: saved)
            }
            generation = expected
            readFailed = false
        } catch {
            guard !Task.isCancelled, before == revision, expected == app.dataMutationGeneration else { return }
            readFailed = true
        }
    }

    @discardableResult
    func start(_ action: Action, item: MediaPreview, app: AppState) -> Task<Void, Never>? {
        guard !readFailed, actions(for: item, app: app).contains(action),
              lists[action.list]?.begin(item) != nil else { return nil }
        revision &+= 1
        let database = app.database
        let cached = DiscoverFeaturedWatchlistMembership.cacheRecord(for: item, details: nil)
        feedback = (action.add ? "Added to " : "Removed from ") + action.list.displayName
        return Task {
            var saved = false
            defer {
                revision &+= 1
                lists[action.list]?.finish(success: saved)
                if saved {
                    NotificationCenter.default.post(name: .libraryDidChange, object: nil)
                } else if action.generation == app.dataMutationGeneration {
                    feedback = "Couldn’t update " + action.list.displayName
                }
            }
            do {
                try await app.dataMutationGate.withPermit(generation: action.generation) {
                    try Task.checkCancellation()
                    if action.add {
                        if try await database.fetchMediaItemResolvingAliases(id: item.id) == nil {
                            try await database.saveMediaItem(cached)
                        }
                        try await database.addToLibraryIfMissing(mediaId: item.id, listType: action.list)
                    } else {
                        try await database.removeFromLibrary(mediaId: item.id, listType: action.list)
                    }
                }
                saved = action.generation == app.dataMutationGeneration
            } catch {
                // Removing the projection restores the last confirmed label.
            }
        }
    }

    func clearFeedback() { feedback = nil }
}

/// One library-change subscription for every poster on screen. Each poster
/// used to subscribe for itself; now they all read this count, and the reloads
/// it sets off share one snapshot read (`PosterMembershipReads`).
@MainActor @Observable final class PosterLibraryChanges {
    static let shared = PosterLibraryChanges()
    private(set) var revision = 0
    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(forName: .libraryDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revision &+= 1 }
        }
    }
}

private struct PosterHoldMenu: ViewModifier {
    let item: MediaPreview
    let allowsLibrary: Bool
    let moreInfo: () -> Void
    @Environment(AppState.self) private var app: AppState?
    @State private var library = PosterLibraryActions()
    /// This poster's own Retry.
    @State private var refresh = 0

    func body(content: Content) -> some View {
        let local = allowsLibrary ? app : nil
        // Only a poster with library actions follows library changes.
        let changes = local == nil ? 0 : PosterLibraryChanges.shared.revision
        let actions = local.map { library.actions(for: item, app: $0) } ?? []
        content
            .accessibilityActions { buttons(local, actions) }
            .contextMenu { buttons(local, actions) }
            .overlay(alignment: .top) {
                if let message = library.feedback, local != nil {
                    Text(message).font(.caption.bold()).foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8).background(.black.opacity(0.86), in: .rect(cornerRadius: VPRadius.card))
                        .allowsHitTesting(false)
                        .task(id: message) {
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            library.clearFeedback()
                        }
                }
            }
            .artworkTask(id: "\(item.id)#\(local?.dataMutationGeneration.description ?? "-")#\(refresh)#\(changes)") {
                if let local { await library.load(item, app: local) }
            }
    }

    @ViewBuilder private func buttons(_ app: AppState?, _ actions: [PosterLibraryActions.Action]) -> some View {
        if let app {
            if library.readFailed {
                Button("Retry Library") { refresh &+= 1 }
            } else if actions.isEmpty {
                Button("Checking…") {}.disabled(true)
            } else {
                ForEach(actions, id: \.list) { action in
                    Button {
                        library.start(action, item: item, app: app)
                    } label: {
                        Text(action.label).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(library.isSaving(action.list))
                }
            }
        }
        Button("More Info", action: moreInfo)
    }
}

extension View {
    func posterHoldMenu(for item: MediaPreview, allowsLibrary: Bool, moreInfo: @escaping () -> Void) -> some View {
        modifier(PosterHoldMenu(item: item, allowsLibrary: allowsLibrary, moreInfo: moreInfo))
    }
}

struct MediaCardView: View {
    enum InteractionMode: Equatable {
        case fullyAnimated
        case systemHoverOnly

        func allowsCustomHoverChrome(onVisionOS: Bool) -> Bool {
            !onVisionOS || self == .fullyAnimated
        }
    }

    let item: MediaPreview
    var userRating: TasteEvent? = nil
    /// visionOS defaults to a stationary system highlight. Callers can still opt into custom chrome for
    /// previews, but that mode uses a non-geometric highlight alongside its custom scale.
    var interactionMode: InteractionMode = .systemHoverOnly
    /// Watch progress (0...1) for Continue Watching tiles; draws a resume bar when > 0.
    var progressPercent: Double? = nil
    var savedFrame: SavedFrameArtworkReference? = nil
    /// True while this tile's stored source is being re-resolved for direct resume.
    var isResuming: Bool = false
    var presentation: MediaCardPresentation = .poster
    var remainingSeconds: Double? = nil
    var offersNextEpisode = false
    var nextEpisodeActionLabel: LocalizedStringKey = "Play Next"
    var isHistoryReadOnly = false
    var posterWidth: CGFloat? = nil
    var ratingSourceLabel: String? = nil
    var libraryWatchStatus: LibraryPosterWatchStatus? = nil
    var libraryScheduledEpisode: LibraryScheduledEpisode? = nil
    var matchedOriginalTitle: String? = nil
    var posterRank: Int? = nil
    /// Rows and grids of one type pass false: "Movie · 2026" on every card of
    /// a Movies row repeats what the row already says.
    var showsTypeInCaption = true
    var reservesContinueWatchingMenu = false
    var appearance: VPAppearanceStore = .shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isHovered = false

    /// IMDb when known, otherwise TMDB's own score under its own name.
    private var displayScore: MediaRatingPolicy.Score? {
        MediaRatingPolicy.score(imdb: item.imdbRating, tmdb: item.tmdbRating)
    }

    /// A TMDB score always names itself; an IMDb score keeps the caller's label.
    private var shownRatingSourceLabel: String? {
        displayScore?.source == "TMDB" ? "TMDB" : ratingSourceLabel
    }

    private var cardWidth: CGFloat { presentation == .poster ? posterWidth ?? appearance.preferences.posterSize.width(accessibilitySize: dynamicTypeSize.isAccessibilitySize) : presentation.width }
    private var cardHeight: CGFloat { presentation == .poster ? cardWidth * 1.5 : presentation.height }
    private var radius: CGFloat { VPRadius.card }
    /// Cold remote artwork keeps the designed poster visible; artwork loading never overlays a
    /// per-card spinner. Kept as a small policy seam for regression tests.
    nonisolated static func shouldShowPosterLoadingIndicator(for _: MediaPreview) -> Bool {
        false
    }

    var body: some View {
        let hoverChromeEnabled = interactionMode.allowsCustomHoverChrome(onVisionOS: Self.isVisionOS)
        let hoverActive = hoverChromeEnabled && isHovered

        return Group {
            if presentation == .continueWatching {
                resumeCard
            } else {
                posterCard(hoverActive: hoverActive, hoverChromeEnabled: hoverChromeEnabled)
            }
        }
        .contentShape(Rectangle())
        .scaleEffect(hoverActive ? 1.06 : 1.0)
        .modifier(MediaCardInteractionModifier(hoverChromeEnabled: hoverChromeEnabled, isHovered: $isHovered))
    }

    private func posterCard(hoverActive: Bool, hoverChromeEnabled: Bool) -> some View {
        let preferences = appearance.preferences
        let placement = preferences.posterRatings.resolved(for: dynamicTypeSize)
        let rating = placement == .hidden ? "" : (displayScore?.value ?? "")
        let progress = progressPercent ?? libraryWatchStatus?.fraction ?? 0
        return VStack(alignment: .leading, spacing: preferences.density == .compact ? 6 : 10) {
            // At accessibility sizes a tall portrait can occupy the entire
            // visible row. Lead with the complete title and metadata instead.
            if dynamicTypeSize.isAccessibilitySize {
                posterCaption(rating: rating)
            }
            posterImageArtwork
                .accessibilityHidden(true)
                .frame(width: cardWidth, height: cardHeight)
                .background(VPColor.void)
                .clipShape(RoundedRectangle(cornerRadius: radius))
            .shadow(color: .black.opacity(hoverActive ? 0.35 : 0.15), radius: hoverActive ? 16 : 6, x: 0, y: hoverActive ? 10 : 4)
            .hoverGlow(hoverChromeEnabled, active: hoverActive)
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(hoverActive ? 0.32 : 0.08),
                                .white.opacity(hoverActive ? 0.08 : 0.01),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .overlay {
                if hoverChromeEnabled {
                    ZStack {
                        RoundedRectangle(cornerRadius: radius)
                            .fill(.black.opacity(0.3))
                        Circle()
                            .fill(.ultraThinMaterial)
                            .frame(width: 48, height: 48)
                            .overlay {
                                Image(systemName: "play.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white)
                                    .offset(x: 1.5)
                            }
                    }
                    .opacity(hoverActive ? 1 : 0)
                    .animation(.easeInOut(duration: 0.15), value: hoverActive)
                    .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .top) {
                posterTopBadges(rating: placement == .artwork ? rating : "").padding(8)
            }
            .overlay(alignment: .bottom) {
                if progress > 0 { resumeProgressBar(progress) }
            }

            if !dynamicTypeSize.isAccessibilitySize {
                // The badge is drawn on the art; it is spoken after the title.
                posterCaption(rating: placement == .caption ? rating : "",
                              spokenRating: placement == .artwork ? rating : "")
            }
        }
    }

    /// The score sits in the top corner: a poster's own title is usually printed near its bottom edge.
    /// Beside the rank or the date when both fit, otherwise under it.
    @ViewBuilder private func posterTopBadges(rating: String) -> some View {
        if rating.isEmpty {
            posterLeadingBadge.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 6) {
                    posterLeadingBadge
                    Spacer(minLength: 0)
                    posterRatingBadge(rating)
                }
                VStack(spacing: 6) {
                    posterLeadingBadge.frame(maxWidth: .infinity, alignment: .leading)
                    posterRatingBadge(rating).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    @ViewBuilder private var posterLeadingBadge: some View {
        if let posterRank {
            Text("\(posterRank)")
                .font(.title2.bold().monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: VPRadius.chip))
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        } else if let libraryScheduledEpisode {
            LibraryScheduledEpisodeBadge(schedule: libraryScheduledEpisode)
        }
    }

    private func posterRatingBadge(_ rating: String) -> some View {
        HStack(spacing: 4) {
            if let ratingSourceLabel = shownRatingSourceLabel {
                Text(ratingSourceLabel).font(VPFont.micro)
            }
            Image(systemName: "star.fill")
                .imageScale(.small)
                .foregroundStyle(.yellow)
            Text(rating).monospacedDigit()
        }
        .font(.caption.weight(.bold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.black.opacity(0.84), in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.2)) }
        .allowsHitTesting(false)
        // Spoken with the caption instead, so the title comes first.
        .accessibilityHidden(true)
    }

    private func posterCaption(rating: String, spokenRating: String = "") -> some View {
        // The type and year line sits directly under the title. Rows stay aligned
        // because the block keeps a fixed total height (two title lines and the
        // facts line) with any gap at the bottom, not between title and facts (journey J22).
        ZStack(alignment: .topLeading) {
            if !dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(MediaCardCaptionPolicy.reservedLines(accessibilitySize: false)).font(VPFont.rowTitle)
                    posterMetadata(rating: rating, spokenRating: spokenRating)
                }
                .hidden()
                .accessibilityHidden(true)
            }
            posterCaptionContent(rating: rating, spokenRating: spokenRating)
        }
        .frame(width: cardWidth, alignment: .topLeading)
        .padding(.horizontal, 2)
    }

    private func posterCaptionContent(rating: String, spokenRating: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // A fixed title box keeps neighbouring cards' captions, and at
            // accessibility sizes their posters, on one line. At those sizes a
            // longer title still grows rather than being cut.
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    // The box is as tall as three lines or the title, whichever is taller.
                    ZStack(alignment: .topLeading) {
                        Text(MediaCardCaptionPolicy.reservedLines(accessibilitySize: true))
                            .hidden().accessibilityHidden(true)
                        Text(item.title)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                } else {
                    Text(item.title)
                        .lineLimit(MediaCardCaptionPolicy.titleLines(accessibilitySize: false))
                }
            }
            .font(VPFont.rowTitle)
            .foregroundStyle(VPColor.textPrimary)
            if let matchedOriginalTitle {
                Text(matchedOriginalTitle)
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Original title: \(matchedOriginalTitle)")
            }
            posterMetadata(rating: rating, spokenRating: spokenRating)
            if let libraryWatchStatus {
                LibraryPosterWatchLabel(status: libraryWatchStatus)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
    }

    private var resumeCard: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        let plan = ContinueWatchingArtworkPlan(still: item.episodeStillURL,
            backdrop: item.backdropURL, poster: item.posterURL)
        let hasPictureSlot = plan.reservesPictureSlot(savedFrame: savedFrame)
        let progress = offersNextEpisode ? 0 : MediaCardPresentation.clampedProgress(progressPercent ?? 0)
        // Keep the title, action and Episodes shortcut aligned across Resume
        // and Next. The progress bar lives inside the footer's picture edge.
        let footerFirst = dynamicTypeSize.isAccessibilitySize
        let progressInset: CGFloat = 18
        let details = resumeFooter
            .padding(.horizontal, ContinueWatchingMenuSlot.horizontalInset)
            .padding(footerFirst ? .top : .bottom, ContinueWatchingMenuSlot.verticalInset)
            .padding(footerFirst ? .bottom : .top, progressInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: footerFirst ? .bottom : .top) {
                if progress > 0 { resumeProgressStrip(progress).frame(height: progressInset) }
            }
        return VStack(alignment: .leading, spacing: 0) {
            if footerFirst {
                // Let the viewer read the title and act before reaching
                // the tall artwork, just as on the large-text poster cards.
                details
                if hasPictureSlot { resumePicture(plan) }
            } else {
                if hasPictureSlot { resumePicture(plan) }
                details
            }
        }
        .frame(width: cardWidth)
        .background(VPColor.contentPlane)
        .clipShape(shape)
        .overlay { shape.strokeBorder(VPColor.specularDim, lineWidth: 1).allowsHitTesting(false) }
    }

    private func resumeProgressStrip(_ progress: Double) -> some View {
        GeometryReader { proxy in
            // A short bookmark still deserves a visible dot, even on a
            // text-only card where the rounded corner used to clip it away.
            let width = min(proxy.size.width, max(proxy.size.height, proxy.size.width * progress))
            Capsule().fill(VPColor.neutral.opacity(0.22))
                .overlay(alignment: .leading) {
                    Capsule().fill(VPColor.accentLight).frame(width: width)
                }
        }
        .frame(height: 4)
        .padding(.horizontal, ContinueWatchingMenuSlot.horizontalInset)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var resumeFooter: some View {
        if dynamicTypeSize.isAccessibilitySize {
            if reservesContinueWatchingMenu {
                VStack(alignment: .leading, spacing: ContinueWatchingMenuSlot.gap) {
                    resumeMetadata
                        .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .topLeading)
                        .padding(.trailing, ContinueWatchingMenuSlot.reservedWidth)
                    resumeAction
                }
            } else {
                stackedResumeFooter
            }
        } else if reservesContinueWatchingMenu {
            // In the shelf every card has one arrangement: the title, what is left, then the
            // action. A film and an episode side by side used to differ (the action beside
            // the words when that fitted, under them when it did not), so cards in one row
            // had different heights. When the row makes a card taller than its words need,
            // the action stays on the card's lower edge, level with its neighbours'.
            VStack(alignment: .leading, spacing: 0) {
                resumeMetadata
                Spacer(minLength: 10)
                resumeAction
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, maxHeight: .infinity, alignment: .topLeading)
            .padding(.trailing, ContinueWatchingMenuSlot.reservedWidth)
        } else {
            ViewThatFits(in: .horizontal) {
                inlineResumeAction { resumeMetadata }
                stackedResumeFooter
            }
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        }
    }

    private func inlineResumeAction(@ViewBuilder label: () -> some View) -> some View {
        HStack(spacing: 12) {
            label().fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 0)
            resumeAction
        }
    }

    private var stackedResumeFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            resumeMetadata
            resumeAction
        }
    }

    private var resumeAction: some View {
        let ready: LocalizedStringKey = offersNextEpisode ? nextEpisodeActionLabel : "Resume"
        let opening: LocalizedStringKey = "Opening…"
        return HStack(spacing: 6) {
            Image(systemName: isHistoryReadOnly ? "clock" : "play.fill")
                .opacity(isResuming ? 0 : 1)
                .accessibilityHidden(true)
                .overlay {
                    if isResuming {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                }
            // Neither the spinner nor the new label should move the pill or
            // change the surrounding footer's horizontal fit.
            ZStack {
                Text(ready).hidden().accessibilityHidden(true)
                Text(opening).hidden().accessibilityHidden(true)
                Text("On hold").hidden().accessibilityHidden(true)
                Text(isHistoryReadOnly ? "On hold" : isResuming ? opening : ready)
            }
        }
        .font(VPFont.captionEmph)
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(isHistoryReadOnly ? VPColor.textSecondary : VPColor.contentPlane)
        .tint(VPColor.contentPlane)
        .padding(.vertical, 7)
        .padding(.horizontal, 11)
        .background(isHistoryReadOnly ? VPColor.glassTintRaised : VPColor.textPrimary, in: VPPillShape())
        // The full card is the button; this cue isn't a second hit target.
        .accessibilityHidden(!isResuming && !isHistoryReadOnly)
    }

    private var resumeMetadata: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            resumeTitles
            resumeStatusText
        }
    }

    private var resumeTitles: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(item.title)
                .font(VPFont.rowTitle)
                .foregroundStyle(VPColor.textPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if item.type == .series, item.episodeId != nil, let episodeTitle = item.episodeTitle {
                Text(episodeTitle)
                    .font(VPFont.captionEmph)
                    .foregroundStyle(VPColor.textPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var resumeStatusText: some View {
        Text(resumeStatus)
            .font(VPFont.caption)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var resumeStatus: String {
        if offersNextEpisode { return resumeDetail }
        if let remaining = ContinueWatchingCardPolicy.remainingLabel(seconds: remainingSeconds) {
            return "\(resumeDetail) · \(remaining)"
        }
        if let progressPercent, progressPercent.isFinite {
            return "\(resumeDetail) · \(Int(MediaCardPresentation.clampedProgress(progressPercent) * 100))% watched"
        }
        return resumeDetail
    }

    private var resumeDetail: String {
        ContinueWatchingCardPolicy.detail(for: item)
    }

    // Keep each fact together. Putting every separator and digit in one
    // compressible stack split years and scores across lines on 140pt cards.
    @ViewBuilder private func posterMetadata(rating: String, spokenRating: String = "") -> some View {
        let typeAndYear = MediaCardCaptionPolicy.typeAndYear(type: item.type, year: item.year,
                                                             showsType: showsTypeInCaption)
        let spoken = spokenRating.isEmpty ? typeAndYear
            : "\(typeAndYear), \(shownRatingSourceLabel ?? "IMDb") rating \(spokenRating) out of 10"
        let details = Text(typeAndYear).font(VPFont.micro).foregroundStyle(VPColor.textSecondary)
            .accessibilityLabel(spoken)
        if rating.isEmpty && userRating?.feedbackValue == nil {
            details.fixedSize(horizontal: false, vertical: true)
        } else {
            posterFacts(details, rating: rating)
        }
    }

    private func posterFacts(_ details: some View, rating: String) -> some View {
        FlowLayout(spacing: 6, wrapsWideItems: true) {
            details
            if !rating.isEmpty {
                let source = shownRatingSourceLabel ?? "IMDb"
                Text("\(source) \(rating)")
                    .fontWeight(.semibold)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityLabel("\(source) rating \(rating) out of 10")
            }
            if let event = userRating, let value = event.feedbackValue, value.isFinite {
                let scale = (event.feedbackScale ?? .oneToTen).canonicalMode
                let label = userRatingLabel(scale: scale, value: value)
                Group {
                    if scale == .likeDislike {
                        HStack(spacing: 4) {
                            Image(systemName: value >= 0.5 ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                            Text(label)
                        }
                    } else {
                        Text("You: \(label)")
                    }
                }
                .foregroundStyle(VPColor.textPrimary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Your rating: \(label)")
            }
        }
        .font(VPFont.micro)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static var isVisionOS: Bool {
        #if os(visionOS)
        true
        #else
        false
        #endif
    }

    private func userRatingLabel(scale: FeedbackScaleMode, value: Double) -> String {
        let clamped = scale.clamp(value)
        switch scale.canonicalMode {
        case .likeDislike:
            return clamped >= 0.5 ? "Liked" : "Disliked"
        default:
            return "\(Int(clamped))/\(Int(scale.maximumValue))"
        }
    }

    /// Inset progress for the standard portrait cards that show a watched status.
    private func resumeProgressBar(_ progress: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.45))
                Capsule()
                    .fill(.white)
                    .frame(width: max(4, geo.size.width * MediaCardPresentation.clampedProgress(progress)))
            }
        }
        .frame(height: 4)
        .background {
            // Keep the watched segment visible on white and pale poster art.
            Capsule().fill(.black.opacity(0.8)).padding(-1.5)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    private func resumePicture(_ plan: ContinueWatchingArtworkPlan) -> some View {
        ContinueWatchingArtwork(plan: plan, frame: savedFrame, placeholder: { resumeArtworkMatte }, portrait: { image in
            let cover = RoundedRectangle(cornerRadius: 7)
            image.resizable().scaledToFit()
                .clipShape(cover)
                .overlay { cover.strokeBorder(.white.opacity(0.16), lineWidth: 1) }
                .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                .padding(.vertical, 8)
        })
        .accessibilityHidden(true)
        .frame(width: cardWidth, height: cardHeight)
        .background(VPColor.void)
        .clipped()
    }

    private var resumeArtworkMatte: some View {
        let palette = ArtworkFallbackStyle.palette(for: item.title, type: item.type)
        return LinearGradient(colors: [palette[0], palette[1].opacity(0.36), .black],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
            .background(.black)
    }

    private var posterImageArtwork: some View {
        let posterURL = item.posterURL
        let backdropURL = item.backdropURL
        return CatalogCoverArtwork(posterURL: posterURL, maximumPixelSize: presentation.maximumPixelSize) { image in
            image.resizable().aspectRatio(2 / 3, contentMode: .fill)
        } fallback: { mayRequest in
            if let backdropURL, backdropURL != posterURL {
                CatalogBackdropArtwork(url: backdropURL, maximumPixelSize: presentation.maximumPixelSize,
                                       requestsEnabled: mayRequest) { image in
                    posterFallback(backdrop: image)
                }
            } else {
                posterFallback(backdrop: nil)
            }
        }
    }

    @ViewBuilder
    private func posterFallback(backdrop: Image?) -> some View {
        if let backdrop {
            ArtworkFallbackPosterView(title: item.title, type: item.type, backdrop: backdrop, showsCoverText: false)
                .frame(width: cardWidth, height: cardHeight)
        } else {
            CatalogEditionArtwork(item: item)
        }
    }
}

/// A text-free print for a shelf title without usable art. The same catalog
/// identity keeps its composition across launches and localized title changes.
private struct CatalogEditionArtwork: View {
    private let seed: UInt64

    init(item: MediaPreview) {
        let key = item.id.isEmpty ? "\(item.title):\(item.year ?? 0)" : item.id
        // Unlike Swift's Hasher, this is stable between processes.
        var hash = "\(item.type.rawValue):\(key)".utf8.reduce(14_695_981_039_346_656_037 as UInt64) {
            ($0 ^ UInt64($1)) &* 1_099_511_628_211
        }
        hash = (hash ^ (hash >> 32)) &* 0xd6e8_feb8_6659_fd93
        seed = hash ^ (hash >> 32)
    }

    private struct Ink {
        let night, sky, light: Color

        init(_ dark: UInt32, _ mid: UInt32, _ highlight: UInt32) {
            func color(_ rgb: UInt32) -> Color {
                Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
            }
            (night, sky, light) = (color(dark), color(mid), color(highlight))
        }
    }

    private static let inks = [
        Ink(0x101738, 0x865cc1, 0xffbfac), Ink(0x14122e, 0xbb4262, 0xffd68b),
        Ink(0x062236, 0x178998, 0xffecb3), Ink(0x20142e, 0xe36649, 0xffdf85),
        Ink(0x061f2a, 0x30977f, 0xe5f7af), Ink(0x101439, 0x3562b4, 0xb4e5ff),
        Ink(0x221431, 0x975279, 0xffb994)
    ]

    var body: some View {
        let ink = Self.inks[Int((seed >> 10) % UInt64(Self.inks.count))]
        Canvas { context, size in
            context.scaleBy(x: size.width / 100, y: size.height / 150)
            let x = 29 + CGFloat(seed >> 24 & 255) / 6
            let y = 46 + CGFloat(seed >> 32 & 255) / 10
            let radius = 14 + CGFloat(seed >> 40 & 15)
            let center = CGPoint(x: x, y: y)
            let scene = seed & 3
            let field = Path(CGRect(x: 0, y: 0, width: 100, height: 150))
            let sky = scene == 0 ? [ink.night, ink.sky, ink.night] : [ink.night, ink.sky, ink.light]
            context.fill(field, with: .linearGradient(Gradient(colors: sky), startPoint: .zero,
                                                      endPoint: CGPoint(x: 20, y: scene == 0 ? 150 : 94)))
            context.fill(field, with: .radialGradient(Gradient(colors: [ink.light, ink.light.opacity(0)]),
                                                      center: center, startRadius: 0, endRadius: radius * 2.4))
            var stars = Path()
            for i in 0..<24 {
                let bits = (seed ^ UInt64(i * 113)) &* 0xd6e8_feb8_6659_fd93
                let d: CGFloat = i.isMultiple(of: 6) ? 1 : 0.45
                let point = CGRect(x: CGFloat(bits & 255) / 2.55, y: CGFloat(bits >> 28 & 255) / (scene == 0 ? 1.7 : 5),
                                   width: d, height: d)
                stars.addEllipse(in: point)
            }
            context.fill(stars, with: .color(.white.opacity(0.78)))
            let sun = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            context.fill(sun, with: .linearGradient(Gradient(colors: [.white, ink.light]),
                                                   startPoint: CGPoint(x: x, y: y - radius), endPoint: center))

            switch scene {
            case 0: // Eclipse
                context.fill(sun.offsetBy(dx: 0.8, dy: 1.3), with: .color(ink.night))
                context.translateBy(x: x, y: y)
                context.rotate(by: .degrees(-16 - Double(seed >> 48 & 15)))
                for i in 0..<6 {
                    let r = radius + CGFloat(i * i + 7)
                    var orbit = Path()
                    orbit.addArc(center: .zero, radius: r, startAngle: .degrees(0), endAngle: .degrees(180),
                                 clockwise: false, transform: CGAffineTransform(scaleX: 2, y: 0.4))
                    context.stroke(orbit, with: .color(.white.opacity(0.85 - Double(i) / 9)), lineWidth: i == 0 ? 1 : 0.35)
                }
            case 1: // Colonnade
                for i in 0..<7 {
                    let inset = CGFloat(i) * 5
                    let width = 33 + inset * 2.3
                    let arch = CGRect(x: x - width / 2, y: 32 - inset * 1.6, width: width, height: 200)
                    var wall = field
                    wall.addRoundedRect(in: arch, cornerSize: CGSize(width: width / 2, height: width / 2))
                    context.fill(wall, with: .color(ink.night.opacity(0.34)), style: FillStyle(eoFill: true))
                }
                for i in 0..<10 {
                    let step = CGFloat(i)
                    let rect = CGRect(x: 0, y: 88 + step * step * 0.7, width: 100, height: 1 + step * 1.4)
                    context.fill(Path(rect), with: .color(ink.night.opacity(0.35 + Double(i) / 15)))
                    context.fill(Path(CGRect(x: 0, y: rect.minY, width: 100, height: 1.2)),
                                 with: .color(ink.night.opacity(0.66)))
                }
            default: // Cut-paper ridges or rolling surf
                if x < 50 {
                    context.translateBy(x: 100, y: 0)
                    context.scaleBy(x: -1, y: 1)
                }
                for i in 0..<7 {
                    let h = 74 + CGFloat(i) * 9
                    let crest = CGFloat((seed >> (i * 8)) & 31)
                    var ridge = Path()
                    ridge.move(to: CGPoint(x: 0, y: h - crest))
                    if scene == 2 {
                        ridge.addLine(to: CGPoint(x: 22 + crest, y: h - 4))
                        ridge.addLine(to: CGPoint(x: 67 + crest / 2, y: h - 23))
                        ridge.addLine(to: CGPoint(x: 100, y: h - 6))
                    } else {
                        ridge.addCurve(to: CGPoint(x: 100, y: h + crest - 24),
                                       control1: CGPoint(x: 30, y: h + 23), control2: CGPoint(x: 75, y: h - 42))
                    }
                    ridge.addLine(to: CGPoint(x: 100, y: 150))
                    ridge.addLine(to: CGPoint(x: 0, y: 150))
                    ridge.closeSubpath()
                    context.fill(ridge, with: .color(ink.night.opacity(0.20 + Double(i) / 14)))
                }
            }
        }
    }
}

/// Color the unused space with the same decoded art. Blur only a small
/// thumbnail, never a stack of full-size covers in the scrolling shelf.
private struct FittedArtworkMatte: View {
    let image: Image
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VPColor.void.overlay {
            if !reduceTransparency {
                GeometryReader { slot in
                    let scale: CGFloat = 8
                    image.resizable().scaledToFill()
                        .frame(width: slot.size.width / scale, height: slot.size.height / scale)
                        .clipped()
                        .blur(radius: 3)
                        .scaleEffect(scale)
                        .opacity(0.65)
                        .position(x: slot.size.width / 2, y: slot.size.height / 2)
                }
                .clipped()
            }
        }
    }
}

/// Keep one fallback branch mounted while the preferred images are being
/// checked. A failed still must not restart the saved-frame task or blank
/// out a previously visible cover while the show backdrop loads.
struct ContinueWatchingArtwork<Placeholder: View, Portrait: View>: View {
    let plan: ContinueWatchingArtworkPlan
    let frame: SavedFrameArtworkReference?
    @ViewBuilder let placeholder: () -> Placeholder
    @ViewBuilder let portrait: (Image) -> Portrait

    private struct LandscapeIdentity: Hashable {
        let urls: [URL]
        let generation: Int
    }

    private struct PosterFallbackIdentity: Hashable {
        let landscape: LandscapeIdentity
        let poster: URL
    }

    @State private var completedLandscape: (identity: LandscapeIdentity, image: CGImage?)?
    @State private var provisionalArtwork: (identity: LandscapeIdentity, image: CGImage)?
    @State private var eligiblePoster: PosterFallbackIdentity?
    private let cache = SecureArtworkMemoryCache.shared

    var body: some View {
        let identity = LandscapeIdentity(urls: plan.landscapeURLs, generation: cache.generation)
        let current = completedLandscape.flatMap { $0.identity == identity ? $0 : nil }
        let provisional = provisionalArtwork.flatMap { $0.identity == identity ? $0.image : nil }
        let picture = ContinueWatchingArtworkPlan.preferredArtwork(current?.image,
            over: ContinueWatchingArtworkPlan.preferredArtwork(plan.cachedLandscape(in: cache), over: provisional))
        let mayFetchPortrait = identity.urls.isEmpty || current != nil
        Group {
            if let image = picture {
                composition(image)
            } else if let frame {
                LocalFrameArtworkImage(frame: frame, softBackdrop: false,
                    loading: { portraitFallback(mayFetch: false) },
                    fallback: { delayedPortraitFallback(landscape: identity, mayFetchImmediately: mayFetchPortrait) })
            } else {
                delayedPortraitFallback(landscape: identity, mayFetchImmediately: mayFetchPortrait)
            }
        }
        .artworkTask(id: identity) {
            guard !identity.urls.isEmpty, current?.image == nil else { return }
            do {
                let image = try await plan.resolveLandscape(using: .shared, generation: identity.generation,
                    onProvisionalArtwork: { image in
                    guard !Task.isCancelled, cache.generation == identity.generation else { return }
                    provisionalArtwork = (identity, image)
                })
                guard !Task.isCancelled, cache.generation == identity.generation else { return }
                completedLandscape = (identity, image)
                provisionalArtwork = nil
            } catch {
                // Cancelled views and retired cache generations can't publish.
            }
        }
    }

    private func delayedPortraitFallback(landscape: LandscapeIdentity, mayFetchImmediately: Bool) -> some View {
        let id = plan.posterURL.map { PosterFallbackIdentity(landscape: landscape, poster: $0) }
        return portraitFallback(mayFetch: mayFetchImmediately || (id != nil && eligiblePoster == id))
            .artworkTask(id: id) {
                guard let id, !mayFetchImmediately, eligiblePoster != id, plan.cachedPoster(in: cache) == nil else { return }
                // Fast stills don't need a second request. If the card still
                // has no artwork, let the wide fallback have a head start
                // before spending another decode slot on the portrait.
                let grace = ContinueWatchingArtworkPlan.backdropGrace
                do { try await Task.sleep(for: plan.landscapeURLs.count > 1 ? grace * 2 : grace) }
                catch { return }
                guard !Task.isCancelled, cache.generation == id.landscape.generation,
                      plan.cachedLandscape(in: cache) == nil else { return }
                eligiblePoster = id
            }
    }

    private func composition(_ image: CGImage) -> some View {
        composition(SecureArtworkImagePolicy.image(from: image), pixels: CGSize(width: image.width, height: image.height))
    }

    // The field name is not an aspect ratio. Apply the same fit on a
    // cache hit and on the first paint of an asynchronously loaded cover.
    @ViewBuilder
    private func composition(_ image: Image, pixels: CGSize?) -> some View {
        switch LandscapeArtworkComposition.layout(for: pixels) {
        case .cover where pixels != nil:
            image.resizable().scaledToFill()
        case .cover, .fitLandscape:
            FittedArtworkMatte(image: image).overlay { image.resizable().scaledToFit() }
        case .fitPortrait:
            FittedArtworkMatte(image: image).overlay { portrait(image) }
        }
    }

    @ViewBuilder
    private func portraitFallback(mayFetch: Bool) -> some View {
        if let image = plan.cachedPoster(in: cache) {
            composition(image)
        } else if mayFetch, let url = plan.posterURL {
            SecureAsyncArtworkImage(url: url, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize,
                                    cachedAlternateSizes: ArtworkDecodeReuse.fittedPortraitAlternates) { phase, pixels in
                if case .success(let image) = phase { composition(image, pixels: pixels) }
                else { placeholder() }
            }
        } else {
            placeholder()
        }
    }
}

/// Boxes a decoded bitmap so it can live in `NSCache` (which stores class instances only).
private final class LocalFrameArtworkBox {
    let image: CGImage?
    init(_ image: CGImage?) { self.image = image }
}

/// `NSCache` synchronizes its own mutations. This holder makes that documented synchronization
/// boundary explicit to Swift's static concurrency checker without claiming the boxed image is
/// independently mutable or Sendable.
private final class LocalFrameArtworkCacheStorage: @unchecked Sendable {
    let cache: NSCache<NSString, LocalFrameArtworkBox> = {
        let cache = NSCache<NSString, LocalFrameArtworkBox>()
        cache.countLimit = 64
        cache.totalCostLimit = 32 * 1_024 * 1_024
        return cache
    }()
}

/// Decoded-bitmap cache for local last-frame artwork, keyed by file path + modification time so a
/// re-captured frame at the same path invalidates cleanly. `NSCache` is thread-safe, so the
/// off-main decode task reads and populates it directly.
enum LocalFrameArtworkCache {
    private static let storage = LocalFrameArtworkCacheStorage()

    /// Resolves, validates and decodes the managed frame off the main actor.
    nonisolated static func resolvedImage(for reference: SavedFrameArtworkReference) -> CGImage? {
        guard !Task.isCancelled,
              let frame = FrameCaptureService.storedFrame(from: reference.path) else { return nil }
        let key = "\(frame.url.path)#\(frame.modificationDate?.timeIntervalSince1970 ?? 0)#\(reference.watchedAt.timeIntervalSince1970)" as NSString
        if let cached = storage.cache.object(forKey: key) {
            return cached.image
        }
        guard let data = frame.jpegData(), !Task.isCancelled else { return nil }
        let image = SecureArtworkImagePolicy.decodedThumbnail(from: data, maximumPixelSize: 768).flatMap { thumbnail in
            FrameCaptureService.isUsableResumeArtwork(thumbnail) ? thumbnail : nil
        }
        guard !Task.isCancelled else { return nil }
        // A legacy blank thumbnail can be encountered on every shelf remount.
        // Cache its rejection until that managed file or watch revision changes.
        storage.cache.setObject(LocalFrameArtworkBox(image), forKey: key, cost: image.map { $0.bytesPerRow * $0.height } ?? 1)
        return image
    }
}

/// Only mounted after the card needs a local fallback. Passivation and
/// identity changes discard late decodes rather than showing another title.
struct LocalFrameArtworkImage<Loading: View, Fallback: View>: View {
    let frame: SavedFrameArtworkReference
    var softBackdrop = true
    @ViewBuilder var loading: () -> Loading
    @ViewBuilder var fallback: () -> Fallback

    @State private var loaded: (frame: SavedFrameArtworkReference, image: CGImage?)?

    var body: some View {
        Group {
            if let loaded, loaded.frame == frame {
                if let image = loaded.image {
                    let picture = SecureArtworkImagePolicy.image(from: image)
                    ZStack {
                        if softBackdrop { picture.resizable().scaledToFill().blur(radius: 18).brightness(-0.35) }
                        picture.resizable().scaledToFit()
                    }
                } else {
                    fallback()
                }
            } else {
                loading()
            }
        }
        .artworkTask(id: frame) {
            await load()
        }
    }

    @MainActor
    private func load() async {
        let request = frame
        let decodeTask = Task.detached(priority: .utility) { () -> CGImage? in
            autoreleasepool {
                LocalFrameArtworkCache.resolvedImage(for: request)
            }
        }
        let decoded = await withTaskCancellationHandler(
            operation: { await decodeTask.value },
            onCancel: { decodeTask.cancel() }
        )
        // If the tile scrolled away or the url changed mid-decode, the `.task` is cancelled —
        // bail before assigning so a stale decode can't resurrect the image.
        guard !Task.isCancelled else { return }
        loaded = (request, decoded)
    }
}

#if os(visionOS)
extension View {
    /// `.hoverEffect(.highlight)`, unless a measurement leaves it out (`QARuntimeOptions.usesSingleHover`).
    /// The switch is fixed for the life of the process, so the branch never changes a view's identity.
    @ViewBuilder func measuredHighlight(leftOut: Bool = QARuntimeOptions.usesSingleHover) -> some View {
        if leftOut { self } else { hoverEffect(.highlight) }
    }
}
#endif

private extension View {
    /// The card's own white glow under hover. A card that leaves hover to the system can
    /// never show it, so it carries no second shadow at all. Whether a card has its own
    /// chrome is fixed when it is made, so the branch never changes a view's identity.
    @ViewBuilder func hoverGlow(_ hasOwnChrome: Bool, active: Bool) -> some View {
        if hasOwnChrome { shadow(color: .white.opacity(active ? 0.06 : 0), radius: 20, y: 0) } else { self }
    }
}

private struct MediaCardInteractionModifier: ViewModifier {
    let hoverChromeEnabled: Bool
    @Binding var isHovered: Bool

    func body(content: Content) -> some View {
        #if os(visionOS)
        if hoverChromeEnabled {
            content
                .onHover { hovering in
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                        isHovered = hovering
                    }
                }
                // Custom hover chrome already scales the card. A second system lift produced
                // swollen cards and clipped focus geometry, so retain only a static highlight.
                .hoverEffect(.highlight)
        } else {
            content
                .measuredHighlight()
        }
        #else
        content
            .onHover { hovering in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                    isHovered = hovering
                }
            }
        #endif
    }
}

enum MediaCardCaptionPolicy {
    static func titleLines(accessibilitySize: Bool) -> Int { accessibilitySize ? 3 : 2 }

    /// Invisible text that holds the title box open to its line count.
    static func reservedLines(accessibilitySize: Bool) -> String {
        Array(repeating: " ", count: titleLines(accessibilitySize: accessibilitySize)).joined(separator: "\n")
    }

    static func isSingleType(_ items: [MediaPreview]) -> Bool {
        guard let first = items.first?.type else { return false }
        return items.allSatisfy { $0.type == first }
    }

    static func typeAndYear(type: MediaType, year: Int?, showsType: Bool) -> String {
        guard showsType else { return year.map(String.init) ?? type.displayName }
        return year.map { "\(type.displayName) · \($0)" } ?? type.displayName
    }
}
