import SwiftUI

enum DiscoverFeaturedStageLayout {
    static let minimumOverlayWidth: CGFloat = 800
    static let overlayCopyWidth: CGFloat = 510
    static let readableCopyWidth: CGFloat = 408
    static let readableArtWidth: CGFloat = 376
    static let readableArtAspectRatio: CGFloat = 16.0 / 9.0
    /// Below this the banner drops the synopsis rather than crowd its actions.
    static let synopsisMinimumHeight: CGFloat = 380
    static let logoWidth: CGFloat = 420
    static let logoPixelSize = 1_000
    /// Puts the 60pt title-control capsule level with the banner's 60pt action row.
    static let overlayControlsBottomInset: CGFloat = VPSpace.tight

    /// A wordmark reads at about a quarter of the banner; never taller than 150pt.
    static func logoHeight(bannerHeight: CGFloat) -> CGFloat {
        guard bannerHeight.isFinite, bannerHeight > 0 else { return 96 }
        return min(150, max(72, bannerHeight * 0.26))
    }

    static func copyEdge(width: CGFloat) -> CGFloat {
        guard width.isFinite, width > 0 else { return 1 }
        return min(1, (overlayCopyWidth + VPSpace.section) / width)
    }

    static func stacksInformation(viewportIsNarrow: Bool, textSize: DynamicTypeSize, heroHeight: CGFloat) -> Bool {
        viewportIsNarrow || textSize >= .xxLarge || (textSize >= .xLarge && heroHeight < 320)
    }

    static func stageHeight(preferred: CGFloat, lineup: [MediaPreview]) -> CGFloat {
        guard !lineup.isEmpty,
              lineup.allSatisfy({ $0.backdropURL == nil && $0.posterURL == nil }) else { return preferred }
        // Preserve one pager height across a mixed lineup and during remote
        // loading. Only a known art-free lineup uses the shorter title stage.
        return min(preferred, 278)
    }

    static func posterWidth(in size: CGSize, stacked: Bool) -> CGFloat {
        let horizontalLimit = size.width * (stacked ? 0.48 : 0.26)
        return max(0, min(188, horizontalLimit, (size.height - 28) / 1.5))
    }
}

/// A hidden shelf is not permission to read the server or borrow device history.
enum DiscoverFeaturedServerHistory {
    case hidden, checking, failed
    case ready(YAWFHomeContinueWatching, next: YAWFHomeNextEpisode? = nil,
               checkingNext: Bool = false, recovery: YAWFHomeNextRecovery? = nil)
}

enum DiscoverFeaturedContinuationPolicy {
    static func presentation(for featured: MediaPreview, in rows: [DiscoverContinueWatchingRow],
                             server: DiscoverFeaturedServerHistory?) -> DiscoverFeaturedPlaybackPresentation {
        guard let server else { return .init(continuation: row(for: featured, in: rows)) }
        switch server {
        case .hidden: return .init(server: .play)
        case .checking: return .init(server: .checking)
        case .failed: return .init(server: .retryHistory)
        case let .ready(history, next, checkingNext, recovery):
            switch history.featuredPosition(for: featured) {
            case .resume(let selection):
                return .init(server: .resume(selection))
            case .queued(let selection):
                return .init(server: .queued(selection))
            case .finished(let selection):
                guard history.nextCandidate?.completion == selection else { return .init(server: .lastWatched(selection)) }
                if checkingNext { return .init(server: .checkingNext) }
                if recovery == .find { return .init(server: .retryNext) }
                guard let successor = history.retainedNextEpisode(next) else { return .init(server: .lastWatched(selection)) }
                return .init(server: .next(successor, retry: recovery == .open))
            case .chooseEpisode: return .init(server: .episodes)
            case nil: return .init(server: .play)
            }
        }
    }

    static func row(for featured: MediaPreview, in rows: [DiscoverContinueWatchingRow]) -> DiscoverContinueWatchingRow? {
        rows.filter { row in
            let item = row.preview
            guard item.type == featured.type else { return false }
            if let a = featured.tmdbId, let b = item.tmdbId, a > 0, b > 0, a != b { return false }
            guard item.id == featured.id || (featured.tmdbId.map { $0 > 0 && $0 == item.tmdbId } ?? false) else { return false }
            if row.history.isCompleted {
                return row.history.episodeId != item.episodeId
                    && DiscoverPlayNextSelection(completion: row.history, preview: item) != nil
            }
            return item.episodeId == row.history.episodeId
                && (item.type == .movie) == (item.episodeId == nil)
                && WatchProgressResumePolicy.resumeTime(for: row.history) != nil
        }.max { $0.history.watchedAt < $1.history.watchedAt }
    }
}

struct DiscoverFeaturedPlaybackPresentation: Equatable {
    enum ServerAction: Equatable {
        case play, checking, checkingNext, retryHistory, retryNext, episodes
        indirect case lastWatched(YAWFExactSearchResume)
        indirect case resume(YAWFExactSearchResume)
        indirect case queued(YAWFExactSearchResume)
        indirect case next(YAWFHomeNextEpisode, retry: Bool)
    }

    struct ContinuationIdentity: Equatable {
        let recordID: String
        let rowID: String
        let isCompleted: Bool
        let watchedAt: Date
        let progress: Double
    }

    let title: String
    let context: String?
    private(set) var serverAction: ServerAction?
    private(set) var progress: Double?
    private(set) var continuationIdentity: ContinuationIdentity?
    var isChecking: Bool { serverAction == .checking || serverAction == .checkingNext }

    var symbol: String {
        switch serverAction {
        case .checking, .checkingNext: "clock"
        case .retryHistory, .retryNext, .next(_, retry: true): "arrow.clockwise"
        case .episodes, .lastWatched: "list.bullet"
        case .next, .queued: "forward.end.fill"
        default: "play.fill"
        }
    }

    static let play = Self(title: "Play", context: nil)

    init(title: String, context: String?) {
        self.title = title
        self.context = context
    }

    init(server action: ServerAction) {
        serverAction = action
        switch action {
        case .play:
            title = "Play"
            context = nil
        case .checking, .checkingNext:
            title = "Checking…"
            context = action == .checking ? "Checking saved positions" : "Looking for the next episode"
        case .retryHistory, .retryNext:
            title = "Retry"
            context = action == .retryHistory ? "History unavailable" : "Couldn’t check the next episode"
        case .episodes:
            title = "Episodes"
            context = "Choose an episode"
        case .lastWatched(let selection):
            title = "Episodes"
            context = selection.entry.detail.map { "Watched \($0)" }
        case .queued(let selection):
            title = "Next Episode"
            context = selection.entry.detail
        case .next(let next, let retry):
            title = retry ? "Retry" : "Next Episode"
            let episode = ContinueWatchingCardPolicy.detail(for: next.preview)
            context = retry ? "Couldn’t open \(episode)" : episode
        case .resume(let selection):
            title = "Resume"
            let entry = selection.entry
            let remaining = ContinueWatchingCardPolicy.remainingLabel(seconds: entry.duration.map { $0 - entry.position })
            context = [entry.coordinate == nil ? nil : entry.detail, remaining ?? entry.status]
                .compactMap { $0 }.joined(separator: "  ·  ")
            progress = entry.progressFraction
        }
    }

    init(continuation: DiscoverContinueWatchingRow?) {
        guard let row = continuation else { self = .play; return }
        continuationIdentity = ContinuationIdentity(recordID: row.history.id,
            rowID: row.preview.continueWatchingRowID, isCompleted: row.history.isCompleted,
            watchedAt: row.history.watchedAt, progress: row.history.progress)
        if !row.history.isCompleted { progress = ContinueWatchingCardPolicy.progress(for: row.history) }
        title = row.history.isCompleted ? "Play Next" : "Resume"
        var context: [String] = []
        if row.preview.type == .series {
            let episode = ContinueWatchingCardPolicy.detail(for: row.preview)
            if episode != row.preview.type.displayName { context.append(episode) }
        }
        if !row.history.isCompleted, let remaining = ContinueWatchingCardPolicy.remainingLabel(
            seconds: ContinueWatchingCardPolicy.remainingSeconds(for: row.history)), remaining != "Finished" {
            context.append(remaining)
        }
        self.context = context.isEmpty ? nil : context.joined(separator: "  ·  ")
    }
}

enum DiscoverFeaturedArtwork {
    static let backdropSize = SecureArtworkImagePolicy.featuredBackdropDimension
    static let posterSize = 512

    static func backdrop(_ item: MediaPreview) -> URL? {
        MediaArtworkURLPolicy.url(for: item.backdropPath, legacyTMDBSizePath: "w1280")
    }

    static func poster(_ item: MediaPreview) -> URL? {
        MediaArtworkURLPolicy.url(for: item.posterPath, legacyTMDBSizePath: "w500")
    }

    static func primary(_ item: MediaPreview) -> SecureArtworkRequestPool.Request? {
        if let url = backdrop(item) { return .init(url: url, maximumPixelSize: backdropSize) }
        return poster(item).map { .init(url: $0, maximumPixelSize: posterSize) }
    }

    static func tint(for item: MediaPreview, appearance: VPAppearancePreferences, increasedContrast: Bool,
                     cache: SecureArtworkMemoryCache = .shared) -> FeaturedBannerTint? {
        guard !increasedContrast, appearance.contrast != .high, appearance.accent == .theme,
              let url = backdrop(item) else { return nil }
        return cache.featuredTint(for: url)
    }
}

struct FeaturedInteraction: Equatable, Sendable {
    let workspace: DiscoverFeaturedWorkspace
    let owner: UUID

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.workspace === rhs.workspace && lhs.owner == rhs.owner
    }

    @MainActor func callAsFunction(_ control: String, _ active: Bool) {
        workspace.setInteraction(control, active: active, owner: owner)
    }
}

extension EnvironmentValues {
    @Entry var featuredInteraction: FeaturedInteraction?
}

/// Keep the existing press appearance. Pointer hover and button-down are
/// separate signals; neither requires a competing drag or tap recognizer.
private struct FeaturedControlStyle: ButtonStyle {
    var kind: VPButtonKind?
    @Environment(\.isEnabled) private var enabled
    let id: String
    @Environment(\.featuredInteraction) private var interaction

    @ViewBuilder private func surface(_ configuration: Configuration) -> some View {
        if let kind {
            VPButtonStyle(kind: kind).makeBody(configuration: configuration)
        } else {
            configuration.label.opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.45)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        surface(configuration)
            .onHover { interaction?(id + ".hover", $0) }
            .onChange(of: configuration.isPressed) { _, pressed in interaction?(id, pressed) }
            .onDisappear {
                interaction?(id, false)
                interaction?(id + ".hover", false)
            }
    }
}

/// The surface behind the controls that sit on the Featured artwork (Home's
/// actions and the lineup capsule). Glass, like the rest of the app's chrome,
/// unless Appearance ▸ Glass is Solid or Reduce Transparency is on: then the
/// same opaque content plane the rest of the chrome uses (one setting, one look).
enum FeaturedBannerChromeStyle: Sendable {
    case glass, solid

    static func resolved(glass: VPInterfaceGlass, reduceTransparency: Bool) -> Self {
        reduceTransparency || glass == .solid ? .solid : .glass
    }

    /// Glyphs and page dots: white over dark glass and art; the palette's
    /// text color on the plane, and under Daybreak (light glass on a light page).
    var glyph: Color { self == .solid || VPColor.usesDaybreak ? VPColor.textPrimary : .white }
}

extension EnvironmentValues {
    /// Nil follows Appearance; a test can pin one style.
    @Entry var featuredBannerChromeStyle: FeaturedBannerChromeStyle? = nil
}

/// One of Home's actions on the banner (Movies, TV Shows, Customize Home): a compact 44 pt chip in
/// the chosen corners, with the full 60 pt target around it.
struct FeaturedBannerChip<Face: View>: View {
    var isSymbol = false
    var corners = VPAppearanceStore.shared.preferences.corners
    @ViewBuilder let face: Face

    var body: some View {
        face
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, isSymbol ? 0 : 20)
            .frame(minWidth: isSymbol ? 44 : nil, minHeight: 44)
            .background(VPColor.neutral.opacity(0.09), in: VPPillShape(corners: corners))
            .frame(minWidth: isSymbol ? VPSpace.minTapTarget : nil, minHeight: VPSpace.minTapTarget)
            .contentShape(VPPillShape(corners: corners))
    }
}

private struct FeaturedBannerChrome: ViewModifier {
    @Environment(\.featuredBannerChromeStyle) private var pinned
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        switch pinned ?? .resolved(glass: VPAppearanceStore.shared.preferences.glass,
                                   reduceTransparency: reduceTransparency) {
        case .glass:
            #if os(visionOS)
            content.glassBackgroundEffect(in: VPPillShape())
            #else
            content.background(.ultraThinMaterial, in: VPPillShape())
            #endif
        case .solid:
            content.background(VPPillShape().fill(VPColor.contentPlane))
        }
    }
}

extension View {
    func featuredBannerChrome() -> some View { modifier(FeaturedBannerChrome()) }

    /// A symbol chip's 60 pt target is wider than its 44 pt face; it reaches into the space beside
    /// the chip instead of pushing the face away from its neighbours and from the bar's end.
    func featuredBannerSymbolTarget() -> some View {
        padding(.horizontal, -(VPSpace.minTapTarget - 44) / 2)
    }

    /// The bar around Home's chips: 14 pt from a chip's face to the bar's edge on every side. Above and
    /// below, 8 of them belong to the chips' 60 pt targets.
    func featuredBannerBar() -> some View {
        padding(.horizontal, 14).padding(.vertical, 14 - (VPSpace.minTapTarget - 44) / 2).featuredBannerChrome()
    }
}

/// Where the banner's own controls take their colours from: what is behind
/// them. The banner is a dark (cinematic) surface, and under Daybreak its
/// controls stay on the dark scheme there: on the artwork and on the stacked
/// card (candidate 53 at the largest text size: navy on the dark card). Only
/// where an edge-to-edge banner fades into the light Daybreak page do they
/// take the light scheme. `current` is the scheme around the banner, which is
/// light under Daybreak, so it is never the answer there.
enum FeaturedBannerControlsPolicy {
    static func colorScheme(daybreak: Bool, sitsOnPage: Bool, current: ColorScheme) -> ColorScheme {
        guard daybreak else { return current }
        return sitsOnPage ? .light : .dark
    }
}

/// Propagate a late backdrop tint to the fixed copy above the paging layer.
struct FeaturedPageTint: PreferenceKey {
    static let defaultValue: [String: FeaturedBannerTint] = [:]
    static func reduce(value: inout [String: FeaturedBannerTint], nextValue: () -> [String: FeaturedBannerTint]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct FeaturedHeroView: View {
    enum Layer { case complete, artwork, copy(FeaturedBannerTint?) }
    var layer: Layer = .complete
    let item: MediaPreview
    var height: CGFloat = DiscoverLayoutPolicy.heroHeight
    var stacksInformation = false
    var primaryAction: DiscoverFeaturedPlaybackPresentation = .play
    var isOpening = false
    let requestsEnabled: Bool
    /// Spans the window instead of sitting inset as a rounded card.
    let edgeToEdge: Bool
    /// Logo, synopsis, genres and runtime, once the catalog supplies them.
    var details: FeaturedTitleDetails?
    var logoLanguage: CatalogLocale.Language = .english
    /// Adds the + (Watchlist) button; it reads the library through AppState.
    var showsWatchlist = false
    /// Room kept clear at the trailing edge for the stage's title controls.
    var trailingReserve: CGFloat = 0
    let onPlay: () -> Void
    let onShowInfo: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.colorSchemeContrast) private var systemContrast
    // The bitmap and title controls refresh from the same load. A first
    // paint from cache doesn't need to wait for an async color update.
    @StateObject private var backdropPresentation = SecureArtworkPresentation()
    @ScaledMetric(relativeTo: .largeTitle) private var overlayTitleSize = 48.0

    /// Legacy preview and construction test convenience. Discover supplies separate routes.
    init(item: MediaPreview, onTap: @escaping () -> Void) {
        self.init(item: item, onPlay: onTap, onShowInfo: onTap)
    }

    init(item: MediaPreview, height: CGFloat = DiscoverLayoutPolicy.heroHeight, stacksInformation: Bool = false,
         primaryAction: DiscoverFeaturedPlaybackPresentation = .play, isOpening: Bool = false,
         requestsEnabled: Bool = true, edgeToEdge: Bool = false,
         details: FeaturedTitleDetails? = nil, logoLanguage: CatalogLocale.Language = .english,
         showsWatchlist: Bool = false, trailingReserve: CGFloat = 0, layer: Layer = .complete,
         onPlay: @escaping () -> Void, onShowInfo: @escaping () -> Void) {
        self.item = item
        self.details = details
        self.logoLanguage = logoLanguage
        self.showsWatchlist = showsWatchlist
        self.layer = layer
        self.trailingReserve = max(0, trailingReserve)
        self.edgeToEdge = edgeToEdge && !stacksInformation
        self.height = height
        self.stacksInformation = stacksInformation
        self.primaryAction = primaryAction
        self.isOpening = isOpening
        self.requestsEnabled = requestsEnabled
        self.onPlay = onPlay
        self.onShowInfo = onShowInfo
    }

    private var reduceMotion: Bool { VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion) }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.vpLanguage) private var language
    private var highContrast: Bool {
        systemContrast == .increased || VPAppearanceStore.shared.preferences.contrast == .high
    }
    private var tint: FeaturedBannerTint? {
        DiscoverFeaturedArtwork.tint(for: item, appearance: VPAppearanceStore.shared.preferences,
                                     increasedContrast: systemContrast == .increased)
    }

    private var highlight: Color {
        if case .copy(let painted) = layer, let painted { return painted.color }
        return tint?.color ?? .white
    }

    var body: some View {
        // A full-width banner runs to the window's edges, so it has no corners
        // or outline of its own; its copy keeps the page's leading margin.
        let shape = RoundedRectangle(cornerRadius: edgeToEdge ? 0 : VPRadius.surface)
        Group {
            if case .artwork = layer {
                GeometryReader { proxy in artwork(size: proxy.size) }
                    .preference(key: FeaturedPageTint.self, value: tint.map { [item.id: $0] } ?? [:])
            } else if stacksInformation {
                readableBanner
            } else {
                // The copy lines up with the shelves' leading edge below.
                let inset = edgeToEdge ? MediaRowScrollCuePolicy.horizontalEffectMargin : VPSpace.section
                information
                    .frame(maxWidth: DiscoverFeaturedStageLayout.overlayCopyWidth, alignment: .leading)
                    .padding(.leading, inset)
                    .padding(.trailing, inset + trailingReserve)
                    .padding(.top, VPSpace.normal)
                    .padding(.bottom, edgeToEdge ? VPSpace.tight : VPSpace.roomy)
                    .frame(maxWidth: .infinity, minHeight: height, alignment: .bottomLeading)
                    .background {
                        if case .complete = layer {
                            GeometryReader { proxy in artwork(size: proxy.size) }
                        }
                    }
            }
        }
        .clipShape(shape)
        .overlay { if !edgeToEdge { shape.strokeBorder(.white.opacity(0.13), lineWidth: 1).allowsHitTesting(false) } }
        .modifier(VPCinematicAppearanceModifier())
    }

    private var hasArtwork: Bool { DiscoverFeaturedArtwork.primary(item) != nil }

    private var readableBanner: some View {
        Group {
            if hasArtwork {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.roomy) {
                        information
                            .frame(minWidth: DiscoverFeaturedStageLayout.readableCopyWidth,
                                   idealWidth: DiscoverFeaturedStageLayout.readableCopyWidth,
                                   maxWidth: .infinity, alignment: .leading)
                        containedArtwork
                            .frame(width: DiscoverFeaturedStageLayout.readableArtWidth)
                    }
                    VStack(alignment: .leading, spacing: VPSpace.roomy) {
                        information
                        containedArtwork
                            .frame(maxWidth: DiscoverFeaturedStageLayout.readableArtWidth)
                    }
                }
            } else {
                information
            }
        }
        .padding(VPSpace.roomy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if hasArtwork { VPColor.contentPlane }
            else { ambientArtwork }
        }
    }

    private var containedArtwork: some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.control)
        return GeometryReader { proxy in artwork(size: proxy.size) }
            .aspectRatio(DiscoverFeaturedStageLayout.readableArtAspectRatio, contentMode: .fit)
            .background(VPColor.abyss)
            .clipShape(shape)
            .overlay { shape.strokeBorder(.white.opacity(0.13), lineWidth: 1) }
            .accessibilityHidden(true)
    }

    private var showsServerContext: Bool { primaryAction.serverAction != nil && primaryAction.context != nil }

    private var badge: some View {
        Text(showsServerContext ? "YAWF" : "Featured")
            .font(VPFont.captionEmph)
            .textCase(.uppercase)
            .tracking(1.5)
            .foregroundStyle(highlight)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private var metadataLabel: some View {
        Text(metadata)
            .font(VPFont.label)
            .foregroundStyle(.white.opacity(0.86))
            .lineLimit(stacksInformation ? nil : 1)
            .fixedSize(horizontal: false, vertical: stacksInformation)
            .accessibilityIdentifier("discover.featured.metadata")
    }

    private var synopsis: String? { FeaturedHeroMetadataPolicy.synopsis(for: item, details: details) }
    /// A short banner keeps its height for the title, facts and actions.
    private var showsSynopsis: Bool { stacksInformation || height >= DiscoverFeaturedStageLayout.synopsisMinimumHeight }

    /// A logo only over the cinematic banner; stacked (large-text) copy keeps
    /// the typeset title, which scales with Dynamic Type.
    private var logoURL: URL? {
        stacksInformation ? nil : FeaturedHeroMetadataPolicy.logoURL(for: item, details: details, language: logoLanguage)
    }

    @ViewBuilder private var titleMark: some View {
        if let logoURL {
            SecureAsyncArtworkImage(url: logoURL, transaction: artworkTransaction,
                                    maximumPixelSize: DiscoverFeaturedStageLayout.logoPixelSize,
                                    requestsEnabled: requestsEnabled) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFit()
                        .frame(maxWidth: DiscoverFeaturedStageLayout.logoWidth,
                               maxHeight: DiscoverFeaturedStageLayout.logoHeight(bannerHeight: height),
                               alignment: .bottomLeading)
                        .shadow(color: .black.opacity(0.5), radius: 14, y: 3)
                        .accessibilityIdentifier("discover.featured.logo")
                } else {
                    // A missing or failed logo falls back to the typeset title.
                    typesetTitle
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityAddTraits(.isHeader)
        } else {
            typesetTitle
        }
    }

    private var typesetTitle: some View {
        Text(item.title)
            .font(stacksInformation ? VPFont.displayHero : .system(
                size: height < 360 && primaryAction.context != nil ? min(overlayTitleSize, 38) : overlayTitleSize,
                weight: .heavy))
            .tracking(stacksInformation ? 0 : -0.5)
            .foregroundStyle(.white)
            .lineLimit(stacksInformation ? nil : 2)
            .minimumScaleFactor(stacksInformation ? 1 : 0.7)
            .fixedSize(horizontal: false, vertical: true)
            .shadow(color: .black.opacity(stacksInformation ? 0 : 0.35), radius: 10, y: 2)
            .accessibilityAddTraits(.isHeader)
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: stacksInformation ? VPSpace.normal : VPSpace.snug) {
            // Noninteractive copy must still let the artwork beneath it page.
            Group {
                // Only a server's history earns a label.
                if showsServerContext { badge }
                titleMark
                metadataLabel
                if showsSynopsis, let synopsis {
                    Text(synopsis)
                        .font(VPFont.body)
                        .foregroundStyle(.white.opacity(0.8))
                        // Two lines cut most synopses mid-sentence ("consequ…").
                        .lineLimit(stacksInformation ? 4 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("discover.featured.synopsis")
                }

                if let context = primaryAction.context {
                    Text(context)
                        .font(VPFont.label)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(showsServerContext ? "YAWF, \(context)" : context)
                        .accessibilityIdentifier("discover.featured.continuation")
                }
                if let progress = primaryAction.progress {
                    Capsule().fill(.white.opacity(0.25))
                        .overlay(alignment: .leading) {
                            GeometryReader { proxy in
                                let width = min(proxy.size.width, max(proxy.size.height, proxy.size.width * progress))
                                Capsule().fill(VPColor.accentLight).frame(width: width)
                            }
                        }
                        .frame(maxWidth: 250, maxHeight: 4)
                        .frame(height: 4)
                        .accessibilityHidden(true)
                }
            }
            .allowsHitTesting(false)

            // One instance of each control; the row wraps instead of
            // swapping between duplicate layouts.
            FlowLayout(spacing: VPSpace.snug, wrapsWideItems: true) {
                playButton
                detailsButton
                if showsWatchlist { DiscoverFeaturedWatchlistButton(item: item, details: details) }
            }
            // Under Daybreak the edge-to-edge banner dissolves into the light
            // page at its foot, where these sit: they take the page's colours.
            .environment(\.colorScheme, FeaturedBannerControlsPolicy.colorScheme(
                daybreak: VPColor.usesDaybreak, sitsOnPage: edgeToEdge && !stacksInformation, current: colorScheme))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, VPSpace.micro)
        }
    }

    private var metadata: String { FeaturedHeroMetadataPolicy.line(for: item, details: details) }

    private var playButton: some View {
        Button(action: onPlay) {
            Label(PlayerDockText.text(isOpening ? "Opening…" : primaryAction.title, language), systemImage: primaryAction.symbol)
        }
            .buttonStyle(FeaturedControlStyle(kind: .primary, id: "play"))
            .colorMultiply(highlight)
            .disabled(isOpening)
            .accessibilityLabel(isOpening
                ? (language == .english || language == .system ? "Opening \(item.title)"
                   : PlayerDockText.action("Opening…", title: item.title, language))
                : PlayerDockText.action(primaryAction.title, title: item.title, language))
            .accessibilityHint(showsServerContext ? "YAWF, \(primaryAction.context ?? "")" : primaryAction.context ?? "")
            .accessibilityIdentifier("discover.featured.play")
    }

    private var detailsButton: some View {
        Button(action: onShowInfo) { Label(PlayerDockText.text("More Info", language), systemImage: "info.circle") }
            .buttonStyle(FeaturedControlStyle(kind: .secondary, id: "details"))
            .accessibilityLabel(language == .english || language == .system ? "More Info about \(item.title)"
                                : PlayerDockText.action("More Info", title: item.title, language))
            .accessibilityInputLabels([PlayerDockText.text("More Info", language), "More Info", "Details"])
            .accessibilityIdentifier("discover.featured.details")
    }

    @ViewBuilder
    private func artwork(size: CGSize) -> some View {
        Group {
            if let backdropURL = DiscoverFeaturedArtwork.backdrop(item) {
                SecureAsyncArtworkImage(url: backdropURL, transaction: artworkTransaction,
                                        maximumPixelSize: DiscoverFeaturedArtwork.backdropSize,
                                        requestsEnabled: requestsEnabled, presentation: backdropPresentation) { phase, pixelSize in
                    if case .success(let image) = phase {
                        if stacksInformation {
                            // Keep the entire composition beside (or below) the larger text.
                            image.resizable().scaledToFit()
                                .frame(width: size.width, height: size.height)
                        } else if let pixelSize, pixelSize.width <= pixelSize.height {
                            posterStage(size: size, decodedPoster: image)
                        } else {
                            image.resizable()
                                .scaledToFill()
                                .frame(width: size.width, height: size.height)
                                .clipped()
                                .overlay { backdropScrim(width: size.width) }
                        }
                    } else {
                        // Keep the same portrait mounted while the backdrop loads
                        // and if it fails, so a failed request never clears it.
                        posterStage(size: size)
                    }
                }
            } else {
                posterStage(size: size)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .mask { if edgeToEdge && !stacksInformation { pageBlend } else { Rectangle() } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var artworkTransaction: Transaction { Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.22)) }

    private func backdropScrim(width: CGFloat) -> some View {
        let edge = DiscoverFeaturedStageLayout.copyEdge(width: width)
        return ZStack {
            LinearGradient(stops: [
                .init(color: .black.opacity(highContrast ? 0.86 : 0.78), location: 0),
                .init(color: .black.opacity(highContrast ? 0.80 : 0.6), location: edge * 0.6),
                .init(color: .black.opacity(highContrast ? 0.66 : 0.32), location: edge),
                .init(color: .clear, location: min(1, edge + 0.28)),
            ], startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
        }
    }

    /// The window-wide banner dissolves into the page instead of ending on a
    /// hard edge; the copy at its foot sits on the page's own dark glass.
    private var pageBlend: some View {
        LinearGradient(stops: [
            .init(color: .black, location: 0),
            .init(color: .black, location: 0.58),
            .init(color: .black.opacity(0.55), location: 0.8),
            .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    private var ambientArtwork: some View {
        let colors = ArtworkFallbackStyle.palette(for: item.title, type: item.type)
        return LinearGradient(colors: [VPColor.abyss, colors[0].opacity(0.74), colors[1].opacity(0.42)],
                              startPoint: .bottomLeading, endPoint: .topTrailing)
            .background(VPColor.abyss)
    }

    private func posterStage(size: CGSize, decodedPoster: Image? = nil) -> some View {
        let width = DiscoverFeaturedStageLayout.posterWidth(in: size, stacked: stacksInformation)
        return ambientArtwork.overlay(alignment: stacksInformation ? .center : .trailing) {
            if width > 0 {
                Group {
                    if let decodedPoster {
                        fittedPoster(decodedPoster)
                    } else if let posterURL = DiscoverFeaturedArtwork.poster(item) {
                        SecureAsyncArtworkImage(url: posterURL, transaction: artworkTransaction,
                                                maximumPixelSize: DiscoverFeaturedArtwork.posterSize,
                                                requestsEnabled: requestsEnabled) { phase in
                            if case .success(let image) = phase {
                                fittedPoster(image)
                            } else {
                                // Keep the loading task mounted until it resolves.
                                Color.clear
                            }
                        }
                    }
                }
                .frame(width: width, height: width * 1.5)
                .padding(.trailing, stacksInformation ? 0 : VPSpace.hero)
            }
        }
    }

    private func fittedPoster(_ image: Image) -> some View {
        image.resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: VPRadius.control))
            .shadow(color: .black.opacity(0.40), radius: 18, y: 8)
    }
}

struct DiscoverFeaturedTitleControls: View {
    let choices: [DiscoverHeroPresentationPolicy.ControlItem]
    let selectedIndex: Int
    let autoplayEnabled: Bool
    let allowsRotationControl: Bool
    let onSelect: (DiscoverHeroPresentationPolicy.ControlItem) -> Void
    let onShowLineup: () -> Void
    let onToggleAutoplay: () -> Void
    var rotationTemporarilyBlocked = false
    /// Over the banner's foot: one compact glass capsule instead of a row.
    var overlaysBanner = false

    /// Page dots for a short lineup; a longer one shows "3 of 14".
    static let maximumDots = 10
    /// Full visionOS gaze targets; the capsule adds no height around them.
    static let compactButtonSize: CGFloat = VPSpace.minTapTarget

    /// The capsule's width, so the banner can keep its copy clear of it.
    static func overlayWidth(count: Int, allowsRotationControl: Bool) -> CGFloat {
        let buttons = CGFloat(allowsRotationControl ? 4 : 3) * compactButtonSize
        let position: CGFloat = count <= maximumDots ? CGFloat(max(0, count - 1)) * 12 + 18 : 64
        return buttons + position + 4 * VPSpace.micro
    }

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.featuredBannerChromeStyle) private var pinnedChrome
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// Over the banner the capsule follows Appearance ▸ Glass; the row form keeps white.
    private var glyph: Color {
        Self.glyphColor(overlaysBanner: overlaysBanner,
                        chrome: pinnedChrome ?? .resolved(glass: VPAppearanceStore.shared.preferences.glass,
                                                          reduceTransparency: reduceTransparency))
    }

    /// Glyphs and page dots. Over the banner they follow its chrome; the row
    /// form sits on the page above a stacked card, which under Daybreak is
    /// light, so its dots take the palette's ink there (candidate 54).
    static func glyphColor(overlaysBanner: Bool, chrome: FeaturedBannerChromeStyle) -> Color {
        guard overlaysBanner else { return VPColor.usesDaybreak ? VPColor.textPrimary : .white }
        return chrome.glyph
    }
    private var reduceMotion: Bool { VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion) }

    /// "3 of 8, Shogun": where a control leaves you, for VoiceOver.
    private func positionValue(_ index: Int) -> String {
        guard choices.indices.contains(index) else { return "" }
        return "\(index + 1) of \(choices.count), \(choices[index].title)"
    }

    private func target(_ delta: Int) -> Int {
        choices.isEmpty ? 0 : (validIndex + delta + choices.count) % choices.count
    }

    var body: some View {
        if overlaysBanner { capsule } else { row }
    }

    private var capsule: some View {
        HStack(spacing: 0) {
            compactButton("Featured lineup", systemImage: "rectangle.stack", id: "discover.hero.lineup", action: onShowLineup)
                .accessibilityValue(positionValue(validIndex))
            compactButton("Previous featured title", systemImage: "chevron.backward", id: "discover.hero.previous") { move(by: -1) }
                .accessibilityValue(positionValue(target(-1)))
            position.padding(.horizontal, VPSpace.micro)
            compactButton("Next featured title", systemImage: "chevron.forward", id: "discover.hero.next") { move(by: 1) }
                .accessibilityValue(positionValue(target(1)))
            if allowsRotationControl {
                compactButton(rotationTitle, systemImage: rotationTemporarilyBlocked || autoplayEnabled ? "pause.fill" : "play.fill",
                              id: "discover.hero.autoplay", action: onToggleAutoplay)
                    .disabled(rotationTemporarilyBlocked)
                    .accessibilityHint(rotationTemporarilyBlocked ? "Close playback recovery before changing rotation." : "")
            }
        }
        .padding(.horizontal, VPSpace.micro)
        .featuredBannerChrome()
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Featured titles")
    }

    private func compactButton(_ title: String, systemImage: String, id: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .frame(width: Self.compactButtonSize, height: Self.compactButtonSize)
                .contentShape(Circle())
        }
        .buttonStyle(FeaturedControlStyle(id: id))
        .foregroundStyle(glyph)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .accessibilityLabel(title)
        .help(title)
        .accessibilityIdentifier(id)
    }

    /// One slim row: where you are in the lineup on the left, and four
    /// same-size icon buttons on the right (lineup, previous, next, rotation).
    private var row: some View {
        HStack(spacing: VPSpace.tight) {
            position
            Spacer(minLength: VPSpace.tight)
            iconButton("Featured lineup", systemImage: "rectangle.stack", id: "discover.hero.lineup", action: onShowLineup)
                .accessibilityValue(positionValue(validIndex))
            iconButton("Previous featured title", systemImage: "chevron.backward", id: "discover.hero.previous") { move(by: -1) }
                .accessibilityValue(positionValue(target(-1)))
            iconButton("Next featured title", systemImage: "chevron.forward", id: "discover.hero.next") { move(by: 1) }
                .accessibilityValue(positionValue(target(1)))
            if allowsRotationControl {
                iconButton(rotationTitle, systemImage: rotationTemporarilyBlocked || autoplayEnabled ? "pause.fill" : "play.fill",
                           id: "discover.hero.autoplay", action: onToggleAutoplay)
                    .disabled(rotationTemporarilyBlocked)
                    .accessibilityHint(rotationTemporarilyBlocked ? "Close playback recovery before changing rotation." : "")
            }
        }
        .padding(.horizontal, VPSpace.tight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Featured titles")
    }

    private var validIndex: Int { choices.indices.contains(selectedIndex) ? selectedIndex : 0 }

    @ViewBuilder private var position: some View {
        if choices.count <= Self.maximumDots {
            HStack(spacing: 6) {
                ForEach(choices.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == validIndex ? glyph : glyph.opacity(0.3))
                        .frame(width: index == validIndex ? 18 : 6, height: 6)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: validIndex)
            .accessibilityHidden(true)
        } else {
            Text("\(validIndex + 1) of \(choices.count)")
                .font(VPFont.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityHidden(true)
        }
    }

    private func iconButton(_ title: String, systemImage: String, id: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
        }
        .buttonStyle(FeaturedControlStyle(kind: .icon, id: id))
        .accessibilityLabel(title)
        .help(title)
        .accessibilityIdentifier(id)
    }

    private var rotationTitle: String {
        if rotationTemporarilyBlocked { return "Rotation Held" }
        return autoplayEnabled ? "Pause Rotation" : "Start Rotation"
    }

    private func move(by delta: Int) {
        guard !choices.isEmpty else { return }
        let index = (validIndex + delta + choices.count) % choices.count
        onSelect(choices[index])
    }
}

enum DiscoverFeaturedLineupLayout {
    static let artworkWidth: CGFloat = 120
    static let galleryCardWidth = artworkWidth + 2 * VPSpace.tight

    static func prefersGallery(textSize: DynamicTypeSize, compactWindow: Bool = false) -> Bool {
        !compactWindow && textSize <= .xLarge
    }

    static func preferredWidth(count: Int, gallery: Bool) -> CGFloat {
        guard gallery else { return 560 }
        let columns = min(5, max(1, count))
        return max(456, CGFloat(columns) * galleryCardWidth + CGFloat(columns - 1) * VPSpace.snug + 2 * VPSpace.roomy)
    }

    static func listAnchor(selectedID: String?, choices: [DiscoverHeroPresentationPolicy.ControlItem]) -> String? {
        guard let selectedID, choices.contains(where: { $0.id == selectedID }) else { return nil }
        return selectedID
    }
}

struct DiscoverFeaturedLineupSheet: View {
    let choices: [DiscoverHeroPresentationPolicy.ControlItem]
    let selectedID: String?
    let compactWindow: Bool
    let onSelect: (DiscoverHeroPresentationPolicy.ControlItem) -> Void
    let onDone: () -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    private var prefersGallery: Bool {
        (2...5).contains(choices.count)
            && DiscoverFeaturedLineupLayout.prefersGallery(textSize: textSize, compactWindow: compactWindow)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text("Featured lineup")
                    .font(VPFont.title1)
                    .accessibilityAddTraits(.isHeader)
                Text("Choose what to feature on Home.")
                    .font(VPFont.body)
                    .foregroundStyle(Color.primary.opacity(0.78))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(VPSpace.roomy)

            if prefersGallery {
                ScrollView {
                    DiscoverFeaturedLineupGallery(choices: choices, selectedID: selectedID, onSelect: onSelect)
                        .padding(.horizontal, VPSpace.roomy)
                        .padding(.bottom, VPSpace.tight)
                }
            } else {
                list
            }
            Divider()
            Button("Done", action: onDone)
                .buttonStyle(DiscoverFeaturedLineupButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("discover.hero.lineup.done")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(VPSpace.roomy)
        }
        // visionOS can propose its default sheet size even when the content
        // supplies an ideal width. Give each layout an actual panel size.
        .frame(width: DiscoverFeaturedLineupLayout.preferredWidth(count: choices.count, gallery: prefersGallery),
               height: prefersGallery ? 528 : 620)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                DiscoverFeaturedLineupRows(choices: choices, selectedID: selectedID, onSelect: onSelect)
                    .padding(.horizontal, VPSpace.roomy)
                    .padding(.bottom, VPSpace.tight)
            }
            .onChange(of: DiscoverFeaturedLineupLayout.listAnchor(selectedID: selectedID, choices: choices), initial: true) { _, anchor in
                if let anchor { proxy.scrollTo(anchor, anchor: .center) }
            }
        }
    }
}

struct DiscoverFeaturedLineupGallery: View {
    let choices: [DiscoverHeroPresentationPolicy.ControlItem]
    let selectedID: String?
    let onSelect: (DiscoverHeroPresentationPolicy.ControlItem) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: VPSpace.snug) {
            ForEach(choices) { control in
                let selected = control.id == selectedID
                Button { onSelect(control) } label: {
                    let shape = RoundedRectangle(cornerRadius: VPRadius.control)
                    VStack(alignment: .leading, spacing: VPSpace.tight) {
                        DiscoverFeaturedLineupArtwork(control: control, width: DiscoverFeaturedLineupLayout.artworkWidth,
                                                     maximumPixelSize: 360)
                        VStack(alignment: .leading, spacing: VPSpace.micro) {
                            Text(control.title)
                                .font(VPFont.label)
                                .foregroundStyle(.primary)
                            Text(control.metadata)
                                .font(VPFont.caption)
                                .foregroundStyle(Color.primary.opacity(0.78))
                            if selected {
                                Label("On screen", systemImage: "checkmark")
                                    .font(VPFont.captionEmph)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: DiscoverFeaturedLineupLayout.artworkWidth, alignment: .leading)
                    .padding(VPSpace.tight)
                    .background(Color.primary.opacity(selected ? 0.16 : 0.06), in: shape)
                    .overlay { shape.strokeBorder(Color.primary.opacity(selected ? 0.48 : 0.10)) }
                    .contentShape(shape)
                    .vpInteractive()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(control.accessibilityLabel)
                .accessibilityValue(control.metadata)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("discover.hero.page.\(control.index)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityIdentifier("discover.hero.lineup.gallery")
    }
}

struct DiscoverFeaturedLineupRows: View {
    let choices: [DiscoverHeroPresentationPolicy.ControlItem]
    let selectedID: String?
    let onSelect: (DiscoverHeroPresentationPolicy.ControlItem) -> Void

    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: VPSpace.tight) {
            ForEach(choices) { control in
                let selected = control.id == selectedID
                Button {
                    onSelect(control)
                } label: {
                    let shape = RoundedRectangle(cornerRadius: VPRadius.control)
                    HStack(spacing: VPSpace.normal) {
                        if !textSize.isAccessibilitySize {
                            DiscoverFeaturedLineupArtwork(control: control, width: 54, maximumPixelSize: 168)
                        }
                        VStack(alignment: .leading, spacing: VPSpace.micro) {
                            Text(control.title)
                                .font(VPFont.sectionHeader)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(control.metadata)
                                .font(VPFont.caption)
                                .foregroundStyle(Color.primary.opacity(0.78))
                                .fixedSize(horizontal: false, vertical: true)
                            if selected {
                                Label("On screen", systemImage: "checkmark")
                                    .font(VPFont.captionEmph)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if !textSize.isAccessibilitySize && !selected {
                            Image(systemName: "chevron.forward").font(VPFont.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(VPSpace.snug)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .background(Color.primary.opacity(selected ? 0.14 : 0.06), in: shape)
                    .overlay { shape.strokeBorder(Color.primary.opacity(selected ? 0.35 : 0.10)) }
                    .contentShape(shape)
                    .vpInteractive()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(control.accessibilityLabel)
                .accessibilityValue(control.metadata)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityIdentifier("discover.hero.page.\(control.index)")
                .id(control.id)
            }
        }
    }

}

private struct DiscoverFeaturedLineupArtwork: View {
    let control: DiscoverHeroPresentationPolicy.ControlItem
    let width: CGFloat
    let maximumPixelSize: Int

    var body: some View {
        CatalogCoverArtwork(posterURL: control.posterURL, maximumPixelSize: maximumPixelSize) { image in
            image.resizable().scaledToFit()
        } fallback: { mayRequest in
            if let backdrop = control.backdropURL, backdrop != control.posterURL {
                CatalogBackdropArtwork(url: backdrop, maximumPixelSize: maximumPixelSize,
                                       requestsEnabled: mayRequest) { image in
                    fallback(backdrop: image)
                }
            } else {
                fallback(backdrop: nil)
            }
        }
        .frame(width: width, height: width * 1.5)
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip))
        .accessibilityHidden(true)
    }

    private func fallback(backdrop: Image?) -> some View {
        ArtworkFallbackPosterView(title: control.title, type: control.type, backdrop: backdrop, showsCoverText: false)
    }
}

private struct DiscoverFeaturedLineupButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: VPRadius.control)
        configuration.label
            .font(VPFont.label)
            .foregroundStyle(.primary)
            .padding(.horizontal, VPSpace.roomy)
            .padding(.vertical, VPSpace.tight)
            .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
            .background(Color.primary.opacity(configuration.isPressed ? 0.18 : 0.09), in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.16)) }
            .contentShape(shape)
            .vpInteractive()
    }
}

/// A press does what the symbol on screen says, also before this button's own read has
/// finished. A button built anew starts from what is remembered of its title
/// (`FeaturedWatchlistMemory`).
struct DiscoverFeaturedWatchlistButton: View {
    let item: MediaPreview
    let details: FeaturedTitleDetails?
    /// The button's own read. A test can hold it back.
    var isInWatchlist: @Sendable (DatabaseManager, String) async throws -> Bool = {
        try await $0.isInLibrary(mediaId: $1, listType: .watchlist)
    }

    @Environment(AppState.self) private var appState
    @State private var state = FeaturedWatchlistState()
    @State private var readRevision = 0
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool { VPAppearanceStore.shared.preferences.motion.reducesMotion(system: systemReduceMotion) }

    /// Reduce Motion swaps the symbol without its replace animation.
    static func symbolTransition(reduceMotion: Bool) -> ContentTransition {
        reduceMotion ? .identity : .symbolEffect(.replace)
    }

    @Environment(\.vpLanguage) private var language

    var body: some View {
        let saved = state.isSaved(item, remembered: appState.featuredWatchlist.saved[item.id])
        Button(action: toggle) {
            Image(systemName: saved ? "checkmark" : "plus")
                .contentTransition(Self.symbolTransition(reduceMotion: reduceMotion))
        }
        .buttonStyle(FeaturedControlStyle(kind: .icon, id: "watchlist"))
        .disabled(state.pending != nil || appState.isResettingAllData)
        .accessibilityLabel(language == .english || language == .system
            ? (saved ? "Remove \(item.title) from Watchlist" : "Add \(item.title) to Watchlist")
            : PlayerDockText.action(saved ? "Remove from Watchlist" : "Add to Watchlist", title: item.title, language))
        .help(PlayerDockText.text(saved ? "In Watchlist" : "Add to Watchlist", language))
        .accessibilityIdentifier("discover.featured.watchlist")
        .task(id: "\(item.id)#\(readRevision)") {
            let id = item.id
            let database = appState.database
            let revision = readRevision
            guard state.pending == nil else { return }
            let read = await DiscoverFeaturedWatchlistMembership.read(titleID: id) {
                try await isInWatchlist(database, id)
            }
            guard !Task.isCancelled, revision == readRevision, state.pending == nil else { return }
            if let read {
                state.membership = read
                appState.featuredWatchlist.note(read)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { _ in readRevision &+= 1 }
    }

    private func toggle() {
        guard !appState.isResettingAllData, let add = state.begin(item, remembered: appState.featuredWatchlist.saved[item.id]) else { return }
        readRevision &+= 1
        let preview = item
        let cached = DiscoverFeaturedWatchlistMembership.cacheRecord(for: preview, details: details)
        let generation = appState.dataMutationGeneration
        let database = appState.database
        Task {
            var committed = false
            defer {
                state.finish(success: committed)
                readRevision &+= 1
            }
            do {
                try await appState.dataMutationGate.withPermit(generation: generation) {
                    if add {
                        // The Library lists saved titles from the media cache.
                        if try await database.fetchMediaItemResolvingAliases(id: preview.id) == nil {
                            try await database.saveMediaItem(cached)
                        }
                        try await database.addToLibraryIfMissing(mediaId: preview.id, listType: .watchlist)
                    } else {
                        try await database.removeFromLibrary(mediaId: preview.id, listType: .watchlist)
                    }
                }
                guard generation == appState.dataMutationGeneration else { return }
                committed = true
                appState.featuredWatchlist.note(.init(titleID: preview.id, saved: add))
                NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            } catch {
                // Removing the pending projection restores the last confirmed glyph.
                return
            }
        }
    }
}

struct FeaturedWatchlistState {
    var membership: DiscoverFeaturedWatchlistMembership?
    private(set) var pending: DiscoverFeaturedWatchlistMembership?

    /// `remembered` answers only until this button has read or written its title itself.
    func isSaved(_ item: MediaPreview, remembered: Bool? = nil) -> Bool {
        if let pending, pending.titleID == item.id { return pending.saved }
        if let membership, membership.titleID == item.id { return membership.saved }
        return remembered == true
    }

    mutating func begin(_ item: MediaPreview, remembered: Bool? = nil) -> Bool? {
        // The press does what the symbol says. With nothing known yet that is a
        // plus, and it means Add even if the title turns out to be saved:
        // addToLibraryIfMissing preserves an existing saved folder. With a
        // remembered tick it means Remove, before this button's own read has
        // answered. If that memory is out of date the title is already gone,
        // removing it again changes nothing, and the symbol ends as a plus.
        guard pending == nil else { return nil }
        let add = !isSaved(item, remembered: remembered)
        pending = .init(titleID: item.id, saved: add)
        return add
    }

    mutating func finish(success: Bool) {
        if success { membership = pending }
        pending = nil
    }
}

struct DiscoverFeaturedWatchlistMembership: Equatable {
    let titleID: String
    let saved: Bool

    func isSaved(_ item: MediaPreview) -> Bool { titleID == item.id && saved }

    static let readAttempts = 3
    static let readRetryDelay: Duration = .seconds(2)

    /// Reads membership, trying again after a failure; nil if every attempt
    /// failed or the banner moved on.
    @MainActor
    static func read(titleID: String, attempts: Int = readAttempts, retryDelay: Duration = readRetryDelay,
                     isInWatchlist: () async throws -> Bool) async -> Self? {
        for attempt in 0..<max(1, attempts) {
            if Task.isCancelled { return nil }
            if let saved = try? await isInWatchlist() { return Self(titleID: titleID, saved: saved) }
            guard attempt + 1 < attempts else { break }
            do { try await Task.sleep(for: retryDelay) } catch { return nil }
        }
        return nil
    }

    /// A cache row from the banner's own facts. It carries no fetch date, so a
    /// later detail visit still refreshes it.
    static func cacheRecord(for item: MediaPreview, details: FeaturedTitleDetails?) -> MediaItem {
        let facts = details?.titleID == item.id && details?.type == item.type ? details : nil
        return MediaItem(id: item.id, type: item.type, title: item.title, year: item.year,
                         posterPath: item.posterPath, backdropPath: item.backdropPath,
                         overview: facts?.overview, genres: facts?.genres ?? [], imdbRating: item.imdbRating,
                         runtime: facts?.runtimeMinutes, status: nil, tmdbId: item.tmdbId, lastFetched: nil)
    }
}
