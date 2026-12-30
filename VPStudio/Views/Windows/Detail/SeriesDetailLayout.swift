import SwiftUI
import os

private enum SeriesDetailQAScrollDebug {
    private static let logger = Logger(subsystem: "com.vpstudio", category: "series-detail-scroll")

    static func log(_ message: @autoclosure () -> String) {
        guard QARuntimeOptions.scrollDebug else { return }
        let renderedMessage = message()
        logger.debug("\(renderedMessage, privacy: .public)")
    }
}

enum DetailHeroArtworkPresentationPolicy {
    enum HeroArtworkKind: Equatable {
        case backdrop
        case posterOnly
        case none
    }

    enum Layout: Equatable {
        case cinematic
        case stacked
        case posterLed
        case titleOnly
    }

    static let cinematicMinimumWidth: CGFloat = 680
    static let compactBackdropHeight: CGFloat = 152
    static let compactPortraitHeight: CGFloat = 176

    /// Keep portrait artwork separate from the fill-cropped banner.
    static let posterCardAspectRatio: CGFloat = 2.0 / 3.0
    static let posterCardHeight: CGFloat = 144
    static let posterCardWidth: CGFloat = posterCardHeight * posterCardAspectRatio
    static var posterCardCornerRadius: CGFloat { VPAppearanceStore.shared.preferences.corners.radius(14) }
    static let posterCardTrailingInset: CGFloat = VPSpace.roomy
    static let posterCardBottomInset: CGFloat = 18
    static let posterCardContentGap: CGFloat = 20

    static func posterTopEdge(heroHeight: CGFloat) -> CGFloat {
        max(0, heroHeight - posterCardBottomInset - posterCardHeight)
    }

    static func heroArtworkKind(hasDecodedBackdrop: Bool, hasDecodedPoster: Bool) -> HeroArtworkKind {
        if hasDecodedBackdrop { return .backdrop }
        if hasDecodedPoster { return .posterOnly }
        return .none
    }

    static func isPortraitOrSquare(_ pixels: CGSize?) -> Bool {
        guard let pixels, pixels.width.isFinite, pixels.height.isFinite,
              pixels.width > 0, pixels.height > 0 else { return false }
        return pixels.width <= pixels.height
    }

    static func layout(for kind: HeroArtworkKind, isNarrow: Bool, usesAccessibilityText: Bool) -> Layout {
        let compact = isNarrow || usesAccessibilityText
        switch kind {
        case .backdrop: return compact ? .stacked : .cinematic
        case .posterOnly: return compact ? .stacked : .posterLed
        case .none: return .titleOnly
        }
    }
}

extension DetailHeroArtworkPresentationPolicy {
    /// Where the banner art starts fading into the page background, as a fraction of its height.
    static let fadeStart = 0.55
}

struct DetailHeroArtworkSources {
    struct Role {
        let preferred: URL?
        let preview: URL?
        var fullSizeURL: URL? { preferred ?? preview }
        var alternate: URL? { preferred == preview ? nil : preview }

        init(detail: URL?, preview: URL?) {
            preferred = detail
            self.preview = preview
        }

        func mayRequestAlternate(after phase: AsyncImagePhase) -> Bool {
            guard alternate != nil else { return false }
            if preferred == nil { return true }
            if case .failure = phase { return true }
            return false
        }

        func previewPaint(after phase: AsyncImagePhase, needsLandscape: Bool) -> (url: URL?, mayLoad: Bool) {
            guard let preview, phase.image == nil || needsLandscape else { return (nil, false) }
            return (preview, preview != fullSizeURL && (needsLandscape || mayRequestAlternate(after: phase)))
        }
    }

    let backdrop: Role
    let poster: Role

    init(detail: MediaItem?, preview: MediaPreview) {
        let sameTitle = detail.map { DetailMediaIdentityPolicy.isSameCatalogTitle($0, as: preview) } ?? true
        let matchingPreview = sameTitle ? preview : nil
        backdrop = Role(detail: detail?.backdropURL, preview: matchingPreview?.backdropURL)
        poster = Role(detail: detail?.posterURL, preview: matchingPreview?.posterURL)
    }

    func episodeArtwork(for episode: Episode) -> EpisodeLandscapeArtworkSources {
        .init(episodeStillURL: episode.stillURL, seriesBackdropURL: backdrop.preferred ?? backdrop.alternate,
              seriesPosterURL: poster.preferred ?? poster.alternate)
    }
}

private struct DetailDecodedArtwork {
    let image: Image
    let pixels: CGSize?

    init?(_ phase: AsyncImagePhase, pixels: CGSize?) {
        guard let image = phase.image else { return nil }
        self.image = image
        self.pixels = pixels
    }

    var isPortraitOrSquare: Bool { DetailHeroArtworkPresentationPolicy.isPortraitOrSquare(pixels) }

    var isLandscape: Bool {
        pixels.map { $0.width.isFinite && $0.height.isFinite && $0.height > 0 && $0.width > $0.height } ?? false
    }
}

private struct DetailHeroArtworkImage<Content: View>: View {
    let role: DetailHeroArtworkSources.Role
    var maximumPixelSize = SecureArtworkImagePolicy.thumbnailDimension
    var prefersLandscape = false
    @ViewBuilder let content: (DetailDecodedArtwork?) -> Content

    var body: some View {
        SecureAsyncArtworkImage(url: role.fullSizeURL, maximumPixelSize: maximumPixelSize,
                                requestsEnabled: role.fullSizeURL != nil) { preferred, preferredPixels in
            let art = DetailDecodedArtwork(preferred, pixels: preferredPixels)
            let needsLandscapeAlternate = prefersLandscape && art?.isPortraitOrSquare == true
            // The card may have decoded the same URL at a smaller size. Paint
            // it separately: retaining it in the full-size loader would prevent
            // the upgrade. Only a distinct fallback may issue a second request.
            let paint = role.previewPaint(after: preferred, needsLandscape: needsLandscapeAlternate)
            SecureAsyncArtworkImage(url: paint.url, maximumPixelSize: maximumPixelSize,
                                    cachedAlternateSizes: [1_536, 1_024, 768, 512],
                                    requestsEnabled: paint.mayLoad) { alternate, alternatePixels in
                let fallback = DetailDecodedArtwork(alternate, pixels: alternatePixels)
                if needsLandscapeAlternate, let fallback, fallback.isLandscape {
                    content(fallback)
                } else {
                    content(art ?? fallback)
                }
            }
        }
    }
}

/// What the heading at the top of a title is covering. The bar keeps its
/// solid surface and the title once the heading scrolls away, or when there
/// is no wide artwork to put behind the buttons.
struct DetailHeroPresence: Equatable {
    var showsTitle = false
    var coversBar = false

    struct Key: PreferenceKey {
        static let defaultValue = DetailHeroPresence()
        static func reduce(value: inout DetailHeroPresence, nextValue: () -> DetailHeroPresence) {
            let next = nextValue()
            value = .init(showsTitle: value.showsTitle || next.showsTitle, coversBar: value.coversBar || next.coversBar)
        }
    }
}

extension EnvironmentValues {
    /// Height of the navigation bar above the scroll view. Only the artwork
    /// extends under it; the heading and every scroll target stay put.
    @Entry var detailHeroBarHeight: CGFloat = 0
}

struct DetailHeroHeader: View {
    @Environment(\.vpLanguage) private var language
    let artwork: DetailHeroArtworkSources
    let title: String
    let mediaType: MediaType
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.detailHeroBarHeight) private var barHeight
    @ScaledMetric(relativeTo: .largeTitle) private var detailTitleSize = 48.0
    @State private var headingIsVisible = true
    @State private var usesNarrowDetailHeader = false

    var body: some View { detailHeader }

    private var detailHeader: some View {
        // Keep both requests mounted across layout changes. A decoded portrait
        // can paint while the banner is loading, and neither an approved URL
        // nor a failed request reserves room for a blank banner.
        return DetailHeroArtworkImage(role: artwork.backdrop, prefersLandscape: true) { backdrop in
            DetailHeroArtworkImage(role: artwork.poster,
                                   maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize) { poster in
                detailHeader(backdrop: backdrop, poster: poster?.image)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Observe the breakpoint, not every size change in the ScrollView.
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.size.width < DetailHeroArtworkPresentationPolicy.cinematicMinimumWidth
        } action: { isNarrow in
            usesNarrowDetailHeader = isNarrow
        }
        .onScrollVisibilityChange(threshold: 0.3) { headingIsVisible = $0 }
    }

    private func detailHeader(backdrop candidate: DetailDecodedArtwork?, poster preferredPoster: Image?) -> some View {
        let backdrop = candidate?.isPortraitOrSquare == true ? nil : candidate?.image
        let poster = preferredPoster ?? (candidate?.isPortraitOrSquare == true ? candidate?.image : nil)
        let artwork = DetailHeroArtworkPresentationPolicy.heroArtworkKind(
            hasDecodedBackdrop: backdrop != nil, hasDecodedPoster: poster != nil
        )
        let layout = DetailHeroArtworkPresentationPolicy.layout(
            for: artwork,
            isNarrow: usesNarrowDetailHeader,
            usesAccessibilityText: dynamicTypeSize.isAccessibilitySize
        )
        return Group {
            switch layout {
            case .cinematic:
                detailHeading(cinematic: true)
                    .padding(.leading, VPSpace.roomy)
                    .padding(.trailing, poster == nil ? VPSpace.roomy : cinematicTitleTrailingInset)
                    .padding(.vertical, VPSpace.roomy)
                    .frame(maxWidth: .infinity, minHeight: SeriesDetailPresentationPolicy.heroHeight, alignment: .bottomLeading)
                    .background {
                        if let backdrop { detailHeroBanner(backdrop, poster: poster, cinematic: true).padding(.top, -barHeight) }
                    }
                    .modifier(VPCinematicAppearanceModifier())
            case .stacked:
                VStack(alignment: .leading, spacing: 0) {
                    if let backdrop {
                        // The art runs under the bar here as well; the title
                        // keeps its own row because large text needs the width.
                        Color.clear
                            .frame(height: poster == nil
                                ? DetailHeroArtworkPresentationPolicy.compactBackdropHeight
                                : DetailHeroArtworkPresentationPolicy.compactPortraitHeight)
                            .background {
                                detailHeroBanner(backdrop, poster: poster, cinematic: false).padding(.top, -barHeight)
                            }
                    }
                    detailHeading(cinematic: false)
                        .padding([.horizontal, .top], VPSpace.roomy)
                    if backdrop == nil, let poster {
                        detailHeroPosterCard(poster)
                            .padding([.horizontal, .top], VPSpace.roomy)
                    }
                }
            case .posterLed:
                HStack(alignment: .center, spacing: VPSpace.roomy) {
                    if let poster { detailHeroPosterCard(poster) }
                    detailHeading(cinematic: false)
                }
                .padding([.horizontal, .top], VPSpace.roomy)
            case .titleOnly:
                detailHeading(cinematic: false)
                    .padding([.horizontal, .top], VPSpace.roomy)
            }
        }
        .preference(key: DetailHeroPresence.Key.self, value: .init(
            showsTitle: headingIsVisible,
            coversBar: headingIsVisible && backdrop != nil && (layout == .cinematic || layout == .stacked) && barHeight > 0))
    }

    private func detailHeading(cinematic: Bool) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(PlayerDockText.text(mediaType.displayName, language).uppercased())
                .font(VPFont.captionEmph)
                .tracking(2)
                .foregroundStyle(cinematic ? .white.opacity(0.75) : VPColor.textSecondary)
            Text(title)
                .font(.system(size: detailTitleSize, weight: .bold))
                .foregroundStyle(cinematic ? .white : VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func detailHeroBanner(_ backdrop: Image, poster: Image?, cinematic: Bool) -> some View {
        // Bias the fill crop toward the artwork's top, without giving the
        // underlying image a say in the ScrollView's content size.
        Color.clear
            .overlay(alignment: .top) { backdrop.resizable().aspectRatio(contentMode: .fill) }
            .clipped()
            .overlay {
                if cinematic {
                    // Darkens for the title; the banner's mask (below) then
                    // fades the whole art into the page background.
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.38), location: 0.0),
                            .init(color: .black.opacity(0.12), location: 0.28),
                            .init(color: .black.opacity(0.55), location: 0.60),
                            .init(color: .black.opacity(0.70), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                } else if barHeight > 0 {
                    LinearGradient(colors: [.black.opacity(0.38), .clear], startPoint: .top, endPoint: .center)
                }
            }
            // The art's lower edge fades to transparent into the page's own
            // background, so there is no line where the artwork ends (B7).
            // Daybreak keeps the dark end: its light page would sit behind the
            // white cinematic title.
            .mask {
                if VPColor.usesDaybreak {
                    Color.black
                } else {
                    LinearGradient(stops: [.init(color: .black, location: 0),
                                           .init(color: .black, location: DetailHeroArtworkPresentationPolicy.fadeStart),
                                           .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let poster {
                    detailHeroPosterCard(poster)
                        .padding(.trailing, DetailHeroArtworkPresentationPolicy.posterCardTrailingInset)
                        .padding(.bottom, DetailHeroArtworkPresentationPolicy.posterCardBottomInset)
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private var cinematicTitleTrailingInset: CGFloat {
        DetailHeroArtworkPresentationPolicy.posterCardWidth
            + DetailHeroArtworkPresentationPolicy.posterCardTrailingInset
            + DetailHeroArtworkPresentationPolicy.posterCardContentGap
    }

    private func detailHeroPosterCard(_ image: Image) -> some View {
        let shape = RoundedRectangle(
            cornerRadius: DetailHeroArtworkPresentationPolicy.posterCardCornerRadius,
            style: .continuous
        )
        return image.resizable()
            .aspectRatio(contentMode: .fit)
            .frame(
                width: DetailHeroArtworkPresentationPolicy.posterCardWidth,
                height: DetailHeroArtworkPresentationPolicy.posterCardHeight
            )
            .clipShape(shape)
            .shadow(color: .black.opacity(0.38), radius: 18, y: 10)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

}

enum SeriesPrimaryPlayPolicy {
    static let noStreamsMessage = "Nothing is ready to play. Check Versions for other options."
    static let selectEpisodeLabel = "Select Episode"

    static func isBusy(
        isLocalPlayLoading: Bool,
        isPlayerOpening: Bool,
        isLoadingSeasonEpisodes: Bool
    ) -> Bool {
        isLocalPlayLoading || isPlayerOpening || isLoadingSeasonEpisodes
    }

    static func isEnabled(
        mediaType: MediaType,
        hasSelectedEpisode: Bool,
        isBusy: Bool
    ) -> Bool {
        guard !isBusy else { return false }
        return mediaType != .series || hasSelectedEpisode
    }

    /// A saved position resumes; a watched title with none plays again from
    /// the start (batch 50, after Close on a finished film); otherwise Play.
    static func title(
        mediaType: MediaType,
        hasSelectedEpisode: Bool,
        hasResumePoint: Bool = false,
        isWatched: Bool = false
    ) -> String {
        if mediaType == .series && !hasSelectedEpisode { return selectEpisodeLabel }
        if hasResumePoint { return "Resume" }
        return isWatched ? "Play Again" : "Play"
    }

    static func accessibilityHint(
        mediaType: MediaType,
        hasSelectedEpisode: Bool,
        hasResumePoint: Bool = false,
        hasDownloadedCopy: Bool = false,
        isWatched: Bool = false
    ) -> String {
        if mediaType == .series && !hasSelectedEpisode {
            return "Moves to episode choices before loading streams."
        }
        if hasResumePoint {
            return hasDownloadedCopy ? "Resumes the downloaded file from your saved position."
                : "Resumes from your saved position using an instant stream."
        }
        if isWatched {
            return hasDownloadedCopy ? "Plays the downloaded file again from the beginning."
                : "Plays it again from the beginning using an instant stream."
        }
        return hasDownloadedCopy ? "Plays the downloaded file without streaming."
            : "Opens an instant stream if one is available."
    }
}

struct DetailPrimaryPlayLabel: View {
    let title: String
    let needsEpisodeSelection: Bool
    let resumeTime: TimeInterval?
    let hasDownloadedCopy: Bool
    let isBusy: Bool
    var nextEpisodeLabel: String?
    @Environment(\.vpLanguage) private var language

    var body: some View {
        ZStack {
            readyLabel
                .opacity(isBusy ? 0 : 1)
                .accessibilityHidden(isBusy)
            if isBusy {
                HStack(spacing: VPSpace.snug) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: VPColor.textOnPrimaryAction))
                        .accessibilityHidden(true)
                    Text(PlayerDockText.text("Opening…", language)).font(.headline)
                }
            }
        }
        .frame(minWidth: 146)
    }

    private var readyLabel: some View {
        HStack(spacing: VPSpace.snug) {
            Image(systemName: nextEpisodeLabel != nil ? "forward.end.fill" :
                needsEpisodeSelection ? "rectangle.stack" : "play.fill")
                .font(.system(size: 22))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(PlayerDockText.text(title, language)).font(.headline)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(VPColor.textOnPrimaryAction.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var detail: String? {
        if let nextEpisodeLabel { return nextEpisodeLabel }
        let parts = [resumeTime.map { PlayerDockText.from($0.formattedDuration, language) },
                     hasDownloadedCopy ? PlayerDockText.text("On this device", language) : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

enum SeriesDetailScrollPolicy {
    static func shouldShowTorrentsSection(
        mediaType: MediaType,
        hasSelectedEpisode: Bool,
        isLoadingTorrentSearch: Bool,
        didSearch: Bool,
        hasTorrentResults: Bool
    ) -> Bool {
        if mediaType == .series {
            return hasSelectedEpisode || isLoadingTorrentSearch || didSearch || hasTorrentResults
        }

        return isLoadingTorrentSearch || didSearch || hasTorrentResults
    }

    static func shouldScrollToResults(
        tappedEpisodeID: String,
        currentSelectedEpisodeID: String?,
        isTaskCancelled: Bool
    ) -> Bool {
        // Auto-scrolling to the bottom streams block on episode selection
        // proved visually unstable in the live series detail route.
        let _ = tappedEpisodeID
        let _ = currentSelectedEpisodeID
        let _ = isTaskCancelled
        return false
    }
}

enum SeriesSeasonLoadingPresentationPolicy {
    static func shouldShowEpisodesSection(
        hasSeasons: Bool,
        episodeCount: Int,
        isLoadingSeasonEpisodes: Bool
    ) -> Bool {
        hasSeasons && (episodeCount > 0 || isLoadingSeasonEpisodes)
    }

    static func loadingTitle(for seasonNumber: Int) -> String {
        "Loading Season \(seasonNumber)…"
    }

    static func loadingMessage(for seasonNumber: Int) -> String {
        "Updating episode choices for Season \(seasonNumber) while keeping your place on the page."
    }
}

enum SeriesDetailPresentationPolicy {
    static let heroHeight: CGFloat = 244
    static let overviewMaxWidth: CGFloat = 760
    static let overviewLineLimit = 3

    /// The banner's genre field: at most its two genres, comma separated.
    static func genreFact(_ genres: [String]) -> String? {
        let shown = genres.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            .prefix(FeaturedHeroMetadataPolicy.maximumGenres)
        return shown.isEmpty ? nil : shown.joined(separator: ", ")
    }
    static let bottomContentPadding: CGFloat = VPSpace.roomy
    static let bottomViewportInset: CGFloat = 128
    // Snapped to the 8pt grid: the former non-grid 18/14/12 rhythm now reads through the shared
    // spacing scale (normal ≥ snug ≥ tight) instead of one-off values.
    static let contentSpacing: CGFloat = VPSpace.normal
    static let contentTopPadding: CGFloat = VPSpace.normal
    static let episodesSectionSpacing: CGFloat = VPSpace.snug
    static let episodesSectionTopPadding: CGFloat = VPSpace.tight
    static let episodeCardWidth: CGFloat = 220
    static let episodeCardHeight: CGFloat = 124
    static func episodeRailHeight(infoHeight: CGFloat) -> CGFloat {
        // Keep every card the same height at a given text size. A missing
        // runtime or checkpoint must not resize the enclosing scroll view.
        episodeCardHeight + infoHeight + VPSpace.tight
    }
    static let postEpisodeExtrasTopPadding: CGFloat = VPSpace.roomy

    static func seasonCountText(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return "\(count) Season\(count == 1 ? "" : "s")"
    }

    /// One runtime format everywhere ("2h 31m", "42m"), as on the Home banner.
    static func runtimeText(minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    /// Specials are not a season. The episode total appears only when every
    /// numbered season states its count, so a partial guide can't claim
    /// "3 Episodes" for a show with ten in its first season.
    static func seriesCounts(_ seasons: [Season]) -> (seasons: String?, episodes: String?) {
        let numbered = seasons.filter { $0.seasonNumber > 0 }
        let total = numbered.reduce(0) { $0 + $1.episodeCount }
        let complete = !numbered.isEmpty && numbered.allSatisfy { $0.episodeCount > 0 }
        return (seasonCountText(numbered.count), complete ? "\(total) Episode\(total == 1 ? "" : "s")" : nil)
    }

    /// A TMDB title without an IMDb ID can't be matched by ID; say so, and say
    /// what source search does instead, rather than guessing an ID.
    static func missingIMDbNote(item: MediaItem?, configuration: MetadataProviderConfiguration) -> String? {
        guard let item, configuration.yawfCatalog == nil,
              item.id.lowercased().hasPrefix("\(item.type.rawValue)-tmdb-"),
              IMDbIdentifierPolicy.appScopedID(in: item.id) == nil else { return nil }
        let when = item.year.map { " and year (\($0))" } ?? ""
        return "TMDB lists no IMDb ID for this title, so sources are searched by its name\(when)."
    }

    static func imdbRatingText(_ rating: Double?) -> String? {
        let text = MediaRatingPolicy.displayText(rating)
        return text.isEmpty ? nil : "\(text) IMDb"
    }

    static func episodeContextText(season: Int, episodeNumber: Int) -> String {
        "S\(season):E\(episodeNumber)"
    }

    static func episodeRuntimeText(minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        return "• \(minutes)m"
    }

    static func seasonPickerLabel(_ season: Int) -> String {
        EpisodeSeasonGuide.title(for: season)
    }

    static func remainingEpisodeTime(history: WatchHistory, resume: TimeInterval?) -> String? {
        guard let resume, resume.isFinite, resume > 0,
              !history.isCompleted, let remaining = history.remainingSeconds(at: resume),
              remaining > 0 else { return nil }
        return ContinueWatchingCardPolicy.remainingLabel(seconds: remaining)
    }

    static func episodeTitle(_ title: String?, episodeNumber: Int) -> String {
        guard let title, !title.isEmpty else { return "Episode \(episodeNumber)" }
        return title
    }

    static func episodeAccessibilityLabel(episodeNumber: Int, title: String?) -> String {
        let episode = "Episode \(episodeNumber)"
        // OMDb's stand-in ("Episode #1.2") adds nothing but the number again.
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              title.caseInsensitiveCompare(episode) != .orderedSame,
              !MetadataEpisodeDetailPolicy.isPlaceholderTitle(title) else { return episode }
        return "\(episode), \(title)"
    }

    struct EpisodePlayback: Equatable {
        let state: DetailWatchStatusState
        let progress: Double?
        let resume: TimeInterval?
        let remaining: String?
        var displayTime: TimeInterval? = nil

        func timingText(catalogRuntime: Int?) -> String? {
            // An in-progress episode describes the copy that was actually
            // watched. A catalog runtime may be for a different cut.
            if let resume { return remaining ?? "Resume from \((displayTime ?? resume).formattedDuration)" }
            return SeriesDetailPresentationPolicy.runtimeText(minutes: catalogRuntime)
        }
    }

    static func episodePlayback(history: WatchHistory?, isWatched: Bool) -> EpisodePlayback {
        if let history, !history.isCompleted, let resume = WatchProgressResumePolicy.resumeTime(for: history) {
            let progress = history.progressPercent
            return EpisodePlayback(state: .inProgress, progress: progress > 0 && progress < 1 ? progress : nil,
                resume: resume, remaining: remainingEpisodeTime(history: history, resume: resume),
                displayTime: history.episodeInterval.map { _ in history.viewedSeconds(at: resume) })
        }
        return EpisodePlayback(
            state: selectedEpisodeWatchState(hasSelectedEpisode: true, isSelectedEpisodeCompleted: isWatched || history?.isCompleted == true),
            progress: nil, resume: nil, remaining: nil
        )
    }

    static func episodeAccessibilityValue(state: DetailWatchStatusState, isSelected: Bool, remaining: String? = nil) -> String {
        [state.label, remaining, isSelected ? "selected" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    static func episodeWatchActionTitle(isWatched: Bool) -> String {
        isWatched ? "Mark Episode as Unwatched" : "Mark Episode as Watched"
    }

    /// The mark beside Play reads this device's history and nothing else. With a YAWF server on, the title can be further
    /// there, even when it was played here: a place resumed from the server is saved on the server only.
    static func watchStatusTitle(for state: DetailWatchStatusState, usesYAWF: Bool) -> String {
        usesYAWF && state == .notWatched ? "Not in this device’s history" : state.label
    }

    static func watchStatusIcon(for state: DetailWatchStatusState) -> String {
        switch state {
        case .watched:
            return "checkmark.circle.fill"
        case .inProgress:
            return "play.circle.fill"
        case .notWatched:
            return "circle"
        case .selectionRequired:
            return "rectangle.and.hand.point.up.left.fill"
        }
    }

    static func selectedEpisodeWatchState(hasSelectedEpisode: Bool, isSelectedEpisodeCompleted: Bool) -> DetailWatchStatusState {
        guard hasSelectedEpisode else { return .selectionRequired }
        return isSelectedEpisodeCompleted ? .watched : .notWatched
    }

    static func episodeCardShowsWatchState(_ state: DetailWatchStatusState) -> Bool {
        state == .watched || state == .inProgress
    }

    /// A checkmark on "Mark Watched" read as already watched beside "Not watched".
    static func watchMarkActionSymbol(hasMark: Bool) -> String { hasMark ? "eye.slash" : "eye" }

    /// "Go to Last Watched" only once something has been watched or started;
    /// before the watch states are known the count reads 0, so it stays hidden.
    static func offersLastWatched(watchedCount: Int, hasProgressInSeason: Bool) -> Bool {
        watchedCount > 0 || hasProgressInSeason
    }

    static func seriesWatchProgressLabel(watchedCount: Int, seasonEpisodeCounts: [Int]) -> String {
        let totalCount = max(seasonEpisodeCounts.reduce(0, +), watchedCount)
        guard totalCount > 0 else { return "Series Actions" }
        return "\(watchedCount)/\(totalCount) watched"
    }
}

/// Copy + glyph for the user-facing RATE action (the control that opens the rating sheet).
///
/// This is the *interactive* rating affordance — distinct from the read-only IMDb display mark
/// rendered elsewhere in the metadata row. It carries a visible "Rate" / current-score text label
/// so it no longer reads as one of N identical monochrome chrome glyphs.
enum SeriesRateControlPolicy {
    /// Visible label beside the star glyph. When the user has not rated yet, prompt with "Rate".
    /// Once a rating exists, surface the formatted summary as-is (e.g. "8/10", "Liked") so the
    /// control reads as both the current value and the way to edit it — across every scale mode
    /// (like/dislike, 1-10, 1-100), where a hard-coded "Rated N" prefix would read awkwardly.
    static func visibleLabel(currentFeedbackSummary: String?) -> String {
        guard let summary = currentFeedbackSummary, !summary.isEmpty else { return "Rate" }
        return summary
    }

    /// SF Symbol for the rate control: a filled star once a rating exists, an outline otherwise.
    static func glyphName(hasRating: Bool) -> String {
        hasRating ? "star.fill" : "star"
    }

    /// The thumbs menu's button shows the choice it holds (journey J20).
    static func thumbGlyph(value: Double?) -> String {
        switch value {
        case .some(let value) where value >= 1: "hand.thumbsup.fill"
        case .some: "hand.thumbsdown.fill"
        case nil: "hand.thumbsup"
        }
    }
}

struct SeriesEpisodeRailArtwork: View {
    let episodeLabel: String
    let sources: EpisodeLandscapeArtworkSources
    let progress: Double?
    let isSelected: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            EpisodeLandscapeArtwork(sources: sources) {
                episodeArtworkFallback
            }

            LinearGradient(colors: [.black.opacity(0.46), .clear, .black.opacity(0.31)],
                           startPoint: .top, endPoint: .bottom)
            HStack(alignment: .center) {
                Text(episodeLabel)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.75), in: VPPillShape())
                Spacer(minLength: VPSpace.micro)
                if isSelected {
                    Label("Selected", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.75), in: VPPillShape())
                }
            }
            .foregroundStyle(.white)
            .padding(VPSpace.tight)
            .frame(maxHeight: .infinity, alignment: .top)

            if let progress {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.black.opacity(0.56))
                    Rectangle().fill(VPColor.accentLight)
                        .scaleEffect(x: progress, y: 1, anchor: .leading)
                }
                .frame(height: 3)
            }
        }
        .frame(width: SeriesDetailPresentationPolicy.episodeCardWidth,
               height: SeriesDetailPresentationPolicy.episodeCardHeight)
        .clipped()
        .modifier(VPCinematicAppearanceModifier())
        .accessibilityHidden(true)
    }

    private var episodeArtworkFallback: some View {
        ZStack {
            LinearGradient(
                colors: [VPColor.orbBlue.opacity(0.34), VPColor.orbPurple.opacity(0.24), VPColor.contentPlane],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            Image(systemName: "play.rectangle.fill")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(.white.opacity(0.28))
        }
    }
}

/// A series‑detail layout matching the reference screenshot exactly:
/// – Back arrow top-left and title actions top-right
/// – Hero image with gradient overlay
/// – Title "SHRINKING" large and bold
/// – Metadata row: year, season count, IMDb rating, favorite heart
/// – Large white play button
/// – Current episode info: "S3:E4 The Final Chapter • 35m"
/// – Synopsis paragraph
/// – Season tabs as circular numbers (1, 2, 3) with selected state
/// – Horizontal episode grid with thumbnails, progress bars, checkmarks
struct DetailEpisodeGuideHeading: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text("Episode Guide")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VPColor.textSecondary)
            Text(title)
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(VPColor.textPrimary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("detail.episodes.heading")
    }
}

struct DetailLastWatchedGuideAction: View {
    let isChecking: Bool
    let isDisabled: Bool
    let outcome: DetailViewModel.LastWatchedGuideOutcome?
    /// The guide heading owns the idle button. Progress, Cancel and any
    /// explanation still need a full-width line under the seasons.
    var showsIdleButton = true
    let open: () -> Void
    let cancel: () -> Void

    var message: String? {
        switch outcome {
        case .noHistory: "No saved episode yet."
        case .guest: "Watch history stays private in Guest Mode."
        case .restricted: "Watch history isn’t available for this YAWF profile."
        case .unavailable: "Couldn’t match the last watched episode to this guide. Your current selection hasn’t changed."
        case .changed: "Your saved position changed. Try Go to Last Watched again."
        case .selected, .superseded, nil: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if isChecking {
                InlineLoadingStatusView(title: "Finding your last watched episode…")
                Button("Cancel", systemImage: "xmark", action: cancel)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("detail.episodes.cancelLastWatched")
            } else {
                if showsIdleButton { DetailLastWatchedButton(isDisabled: isDisabled, open: open) }
                if let message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct DetailLastWatchedButton: View {
    let isDisabled: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Label("Go to Last Watched", systemImage: "arrow.uturn.backward")
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .disabled(isDisabled)
        .accessibilityHint("Finds the last watched episode and opens it without playing.")
        .accessibilityIdentifier("detail.episodes.lastWatched")
    }
}

/// Keep the guide's tools beside its heading so the season picker and the
/// episodes themselves fit in the first view of a series.
struct DetailEpisodeGuideHeader<Tools: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let tools: () -> Tools

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stacked
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.tight) {
                    heading.fixedSize()
                    Spacer(minLength: VPSpace.normal)
                    tools().fixedSize()
                }
                stacked
            }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            heading
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) { tools() }
        }
    }

    private var heading: some View {
        Text("Episodes")
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

/// The title page's synopsis: cut to `lineLimit` lines with a "More" control
/// only when the text is actually longer, and "Less" to fold it again.
struct DetailSynopsis: View {
    let text: String
    let lineLimit: Int?
    @State private var isExpanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0

    private var isCut: Bool { lineLimit != nil && fullHeight > shownHeight + 1 }
    /// How far the More target reaches above and below its laid-out row.
    static let targetOverhang: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text)
                .font(.body)
                .foregroundStyle(VPColor.textPrimary)
                .lineLimit(isExpanded ? nil : lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background(alignment: .topLeading) {
                    // The uncut text at the same width, measured but not drawn or read.
                    Text(text).font(.body).fixedSize(horizontal: false, vertical: true)
                        .hidden().accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if isExpanded || isCut {
                Button { isExpanded.toggle() } label: {
                    // A full 60 pt gaze target that overlaps the space around it instead of adding
                    // a tall empty band under the synopsis. Inside the label: around the button
                    // it only reserves space, and the word itself is 36 pt wide.
                    Text(isExpanded ? "Less" : "More")
                        .font(VPFont.label)
                        .foregroundStyle(VPColor.textSecondary)
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget, alignment: .leading)
                        .contentShape(.rect)
                }
                    .buttonStyle(.plain)
                    .padding(.vertical, -DetailSynopsis.targetOverhang)
                    #if os(visionOS)
                    .hoverEffect(.highlight)
                    #endif
                    .accessibilityHint(isExpanded ? "Shows the shorter synopsis." : "Shows the whole synopsis.")
            }
        }
    }
}

struct DetailFactsRow<Actions: View>: View {
    let mediaType: MediaType
    let item: MediaItem?
    let seasons: [Season]
    let contentRating: RegionalTitleRating?
    /// Where Rotten Tomatoes and Metacritic come from; nil shows IMDb only.
    var ratingsSource: TitleExternalRatingsLookup.Source? = nil
    /// Scores supplied directly (renders and previews) instead of loaded.
    var externalRatings: TitleExternalRatings? = nil
    @ViewBuilder let actions: () -> Actions
    @Environment(\.metadataSession) private var metadataSession
    @State private var loadedRatings: (request: DetailExternalScoresRequest, ratings: TitleExternalRatings)? = nil

    private var scoresRequest: DetailExternalScoresRequest? {
        DetailExternalScoresRequest(item: item, source: ratingsSource)
    }

    private var currentRatings: TitleExternalRatings? {
        if let externalRatings { return externalRatings }
        guard let loadedRatings, loadedRatings.request == scoresRequest else { return nil }
        return loadedRatings.ratings
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                facts.fixedSize()
                Spacer(minLength: VPSpace.normal)
                actions().fixedSize()
            }
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                facts
                FlowLayout(spacing: VPSpace.normal, wrapsWideItems: true) { actions() }
            }
        }
        .task(id: externalRatings == nil ? scoresRequest : nil) {
            guard externalRatings == nil, let request = scoresRequest else { return }
            let ratings = await TitleExternalRatingsLookup.load(imdbID: request.imdbID, source: request.source,
                                                                session: metadataSession)
            guard !Task.isCancelled, request == scoresRequest, let ratings else { return }
            loadedRatings = (request, ratings)
        }
    }

    private var facts: some View {
        FlowLayout(spacing: VPSpace.snug, wrapsWideItems: true) {
            // Year/season/runtime are secondary context — de-emphasize so the rating reads
            // as the primary signal in this cluster.
            if let year = item?.year {
                Text(String(year))
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
            }

            // Genres follow the year, as on the Home banner (year · genres · runtime · rating).
            if let genreText = SeriesDetailPresentationPolicy.genreFact(item?.genres ?? []) {
                Text(genreText)
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
            }

            if mediaType == .series, !seasons.isEmpty {
                // Series: show seasons + episode count, not a single (misleading) runtime.
                let counts = SeriesDetailPresentationPolicy.seriesCounts(seasons)
                if let seasonText = counts.seasons {
                    Text(seasonText)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                }
                if let episodeText = counts.episodes {
                    Text(episodeText)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                }
            } else if let runtimeText = SeriesDetailPresentationPolicy.runtimeText(minutes: item?.runtime) {
                Text(runtimeText)
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
            }

            if let contentRating {
                Text(verbatim: "\(contentRating.region.rawValue) · \(contentRating.display)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VPColor.textPrimary)
                    .padding(.horizontal, VPSpace.tight)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(VPColor.textSecondary.opacity(0.65), lineWidth: 1)
                    }
                    .accessibilityLabel(Text(verbatim: contentRating.accessibilityLabel))
                    .accessibilityIdentifier("detail.contentRating")
            }

            let rating = item?.imdbRating ?? currentRatings?.imdb
            if let score = MediaRatingPolicy.score(imdb: rating, tmdb: item?.tmdbRating) {
                // Read-only IMDb score DISPLAY (not the rate control). Combined into a single
                // static accessibility element labeled as a rating so VoiceOver users don't
                // mistake the gold star for the interactive "Rate" action (see rateControl).
                HStack(spacing: 4) {
                    // Small gold accent, not a loud badge — shrink to caption2 so it reads
                    // as a subtle mark beside the weighted rating value.
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(VPColor.usesDaybreak ? VPColor.warning : .yellow)
                    Text("\(score.value) \(score.source)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VPColor.neutral)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(score.source) rating \(score.value)")
            }

            ForEach(DetailExternalScoresRequest.additionalScores(currentRatings)) { score in
                DetailExternalScoreBadge(score: score)
            }
        }
    }
}

struct SeriesDetailLayout: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.vpLanguage) private var language
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var episodeInfoHeight = 104.0
    let viewModel: DetailViewModel
    let artworkPreview: MediaPreview
    let title: String
    let metadataConfiguration: MetadataProviderConfiguration
    let mediaType: MediaType
    let streamResultsAnchor: String
    @Binding var isPlayerOpening: Bool
    @Binding var playerOpeningError: String?
    /// Which torrent row triggered the in-progress play, so its inline feedback is scoped to that
    /// row. `nil` (the default / non-row plays) falls back to the shared broadcast behaviour.
    var openingTorrentID: TorrentResult.ID?
    var openingTorrentAction: SourceRowPolicy.PlayAction?
    let onPlayPrimary: () -> Void
    var onPlayNext: ((DetailNextPlaybackAction) -> Void)?
    var onCancelOpening: (() -> Void)?
    /// Ordinary title screens present a focused panel; the existing player sheet
    /// keeps its inline list rather than putting another sheet on top of it.
    var onShowSources: (() -> Void)?
    let onPlayTorrent: (TorrentResult, SourceRowPolicy.PlayAction) -> Void
    let onShowRatingSheet: () -> Void
    /// Navigating to a related title. Optional so existing call sites keep compiling and
    /// simply get a rail that is present but inert until they opt in.
    var onSelectRelatedTitle: (MediaPreview) -> Void = { _ in }
    var showsRelatedTitles = true
    var sourceScrollRequest = 0
    var opensEpisodeGuide = false
    var onPlayFromEpisodeGuide: (() -> Void)?
    var onShowSourcesFromEpisodeGuide: (() -> Void)?
    var episodeGuideReturnID: UUID?
    var consumeEpisodeGuideReturn: ((UUID) -> Bool)?
    var onRefreshSavedEpisodeGuide: (() -> Void)?
    var usesYAWF = false

    @State private var networkMode = NetworkModeState.shared.mode
    @State private var manualSourceScrollRequest = 0
    @State private var episodeScrollRequest = 0
    @State private var loadedTrailer: (request: TitleTrailerLookup.Request, trailer: TitleTrailer)? = nil
    @State private var episodeFindText: String?
    @State private var otherSeasonEpisodeSearch: EpisodeOtherSeasonSearch?
    @State private var hidingWatchedVisit: UUID?
    @State private var episodeRailViewport = DetailEpisodeRailViewport()
    @State private var directlySelectedGuideRowID: String?
    @State private var lastWatchedRequest: UUID?
    @State private var lastWatchedTask: Task<Void, Never>?
    @State private var lastWatchedOutcome: DetailViewModel.LastWatchedGuideOutcome?
    @State private var manualEpisodeTask: Task<Void, Never>?
    @State private var showsWatchProgress = false
    @State private var hasTakenScrollControl = false

    private let episodesSectionID = "episodes-section"

    private var isPrimaryPlayBusy: Bool {
        SeriesPrimaryPlayPolicy.isBusy(
            isLocalPlayLoading: false,
            isPlayerOpening: isPlayerOpening,
            isLoadingSeasonEpisodes: viewModel.isLoading(.seasonEpisodes)
        )
    }

    private var isPrimaryPlayEnabled: Bool {
        SeriesPrimaryPlayPolicy.isEnabled(
            mediaType: mediaType,
            hasSelectedEpisode: viewModel.selectedEpisode != nil,
            isBusy: isPrimaryPlayBusy || viewModel.seriesReturnRecovery != nil || viewModel.movieSavedPositionRecovery != nil
        )
    }

    private var canBrowseEpisodeSeasons: Bool {
        viewModel.canBrowseEpisodeSeasons && !isPlayerOpening && manualEpisodeTask == nil
    }

    private var shouldShowTorrentsSection: Bool {
        guard viewModel.offersPlaybackSources, onShowSources == nil else { return false }
        return sourceScrollRequest + manualSourceScrollRequest > 0 || SeriesDetailScrollPolicy.shouldShowTorrentsSection(
            mediaType: mediaType,
            hasSelectedEpisode: viewModel.selectedEpisode != nil,
            isLoadingTorrentSearch: viewModel.isLoading(.torrentSearch),
            didSearch: viewModel.torrentSearch.didSearch,
            hasTorrentResults: !viewModel.torrentSearch.results.isEmpty
        )
    }

    private var shouldShowEpisodesSection: Bool {
        SeriesSeasonLoadingPresentationPolicy.shouldShowEpisodesSection(
            hasSeasons: !viewModel.seasons.isEmpty,
            episodeCount: viewModel.episodes.count,
            isLoadingSeasonEpisodes: viewModel.isLoading(.seasonEpisodes)
        )
    }

    private var readyEpisodeGuideReturn: UUID? {
        guard mediaType == .series, !viewModel.seriesOpeningReadFailed, viewModel.savedEpisodeGuideIssue == nil,
              !viewModel.isLoading(.detail), !viewModel.isLoading(.seasonEpisodes),
              !viewModel.seasons.isEmpty || viewModel.offersManualEpisodeSearch else { return nil }
        return episodeGuideReturnID
    }

    /// The scrolling page, split out of `body` so the type checker can finish it.
    @ViewBuilder private var pageScrollContent: some View {
        if opensEpisodeGuide {
            episodeGuideWorkspace
        } else {
            VStack(alignment: .leading, spacing: 0) {
                DetailHeroHeader(artwork: .init(detail: viewModel.mediaItem, preview: artworkPreview),
                                 title: title, mediaType: mediaType)

                // MARK: - Main Content
                VStack(alignment: .leading, spacing: SeriesDetailPresentationPolicy.contentSpacing) {
                    metadataRow

                    if !viewModel.seriesOpeningReadFailed {
                        if mediaType == .series, let episode = viewModel.selectedEpisode {
                            selectedEpisodePane(episode)
                        } else {
                            if mediaType == .series, let missing = viewModel.unavailableEpisodeTarget {
                                DetailEpisodeUnavailableNotice(coordinate: missing.coordinate,
                                    requestedSeason: missing.requestsExactSeason ? missing.preferredSeason : nil)
                            }
                            playButtonRow
                        }
                    }

                    // Synopsis: above the episode rail on a series, as on a movie page.
                    if let overview = viewModel.mediaItem?.overview, !overview.isEmpty {
                        DetailSynopsis(text: overview,
                                       lineLimit: dynamicTypeSize.isAccessibilitySize ? nil : SeriesDetailPresentationPolicy.overviewLineLimit)
                            .frame(maxWidth: SeriesDetailPresentationPolicy.overviewMaxWidth, alignment: .leading)
                            .padding(.top, 4)
                    }

                    if !viewModel.seriesOpeningReadFailed {
                        if let issue = viewModel.savedEpisodeGuideIssue, let onRefreshSavedEpisodeGuide {
                            DetailSavedEpisodeGuideNotice(issue: issue, onRefresh: onRefreshSavedEpisodeGuide)
                        }

                        if !viewModel.seasons.isEmpty {
                            episodeBrowser
                                .id(episodesSectionID)
                        } else if mediaType == .series, viewModel.offersManualEpisodeSearch {
                            manualEpisodeEntry
                                .id(episodesSectionID)
                        }
                    }

                    if mediaType != .series {
                        if viewModel.movieSavedPositionRecovery == nil { watchStateRow }
                        DetailAIAnalysis(viewModel: viewModel)
                            .padding(.top, 16)
                    }

                    if let status = viewModel.libraryStatusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(VPColor.textSecondary)
                    }

                    if let note = SeriesDetailPresentationPolicy.missingIMDbNote(
                        item: viewModel.mediaItem, configuration: metadataConfiguration) {
                        Label(note, systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            // One element carrying both the sentence and the id.
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("detail.missingIMDb")
                    }

                    if mediaType == .series {
                        DetailAIAnalysis(viewModel: viewModel)
                            .padding(.top, SeriesDetailPresentationPolicy.postEpisodeExtrasTopPadding)
                    }

                    // Torrents
                    if shouldShowTorrentsSection && !viewModel.seriesOpeningReadFailed
                        && viewModel.movieSavedPositionRecovery == nil {
                        torrentsSection
                    }

                    if let item = viewModel.mediaItem,
                       item.type == mediaType, let tmdbId = item.tmdbId, tmdbId > 0 {
                        if let access = metadataConfiguration.yawfCatalog {
                            if !viewModel.includedCast.isEmpty {
                                TitleCastRail(members: viewModel.includedCast)
                                    .id("\(item.id)-\(access.generation)")
                            }
                        } else if listsPeople,
                                  ratingVisit != nil || !viewModel.isLoading(.detail) {
                            TitlePeopleSection(tmdbId: tmdbId, type: item.type, configuration: metadataConfiguration,
                                               ratingVisit: ratingVisit,
                                               catalog: viewModel.peopleCatalog(for: metadataConfiguration))
                                .id("\(item.type.rawValue)-\(tmdbId)-\(MetadataCacheKey.fingerprint(for: metadataConfiguration))")
                        }
                    }

                    // More Like This is hidden entirely when empty.
                    // Hidden entirely when empty rather than showing a bare header.
                    if showsRelatedTitles, !viewModel.relatedTitles.isEmpty {
                        MediaRow(
                            title: "More Like This",
                            symbol: "square.stack.3d.up",
                            items: viewModel.relatedTitles,
                            onSelect: { onSelectRelatedTitle($0) }
                        )
                        // Scroll to the window's edge, but line the
                        // first poster up with the rest of the page.
                        .padding(.horizontal, -VPSpace.roomy)
                        .padding(.top, VPSpace.roomy)
                    }

                    Spacer(minLength: SeriesDetailPresentationPolicy.bottomContentPadding)
                }
                .padding(.horizontal, VPSpace.roomy)
                .padding(.top, SeriesDetailPresentationPolicy.contentTopPadding)
            }
        }
    }

    /// Cast and credits come from TMDB (or from the simulator's fixture catalog).
    private var listsPeople: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.showsFixtureCast { return true }
        #endif
        return metadataConfiguration.hasTMDb
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                pageScrollContent
            }
            .vpTopScrollEdgeFade(coversBar: false)
            .task(id: sourceScrollRequest + manualSourceScrollRequest) {
                guard sourceScrollRequest + manualSourceScrollRequest > 0, shouldShowTorrentsSection else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                hasTakenScrollControl = true
                scrollProxy.scrollTo(streamResultsAnchor, anchor: .top)
            }
            .task(id: readyEpisodeGuideReturn) {
                guard let id = readyEpisodeGuideReturn else { return }
                await Task.yield()
                guard !Task.isCancelled, readyEpisodeGuideReturn == id,
                      consumeEpisodeGuideReturn?(id) == true,
                      !opensEpisodeGuide, !hasTakenScrollControl, !QARuntimeOptions.scrollAnchorBottom else { return }
                // The guide may have rehydrated a different episode or season
                // after Play Next. Land on the current guide, not an old row ID.
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { scrollProxy.scrollTo(episodesSectionID, anchor: .top) }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting || phase == .decelerating {
                    hasTakenScrollControl = true
                }
            }
            .onChange(of: episodeScrollRequest) { _, _ in
                guard !viewModel.seasons.isEmpty || viewModel.offersManualEpisodeSearch else { return }
                hasTakenScrollControl = true
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                    scrollProxy.scrollTo(episodesSectionID, anchor: .top)
                }
            }
            .defaultScrollAnchor(QARuntimeOptions.scrollAnchorBottom ? .bottom : .top)
        }
        .modifier(DetailPageSurface())
        .foregroundStyle(VPColor.neutral)
        .onAppear {
            SeriesDetailQAScrollDebug.log(
                "appear title=\(title) mediaType=\(mediaType.rawValue) selectedEpisode=\(viewModel.selectedEpisode?.id ?? "nil") didSearch=\(viewModel.torrentSearch.didSearch) results=\(viewModel.torrentSearch.results.count)"
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .networkModeDidChange)) { _ in
            networkMode = NetworkModeState.shared.mode
            viewModel.invalidateSourceChoices()
            Task { await viewModel.refreshOfflineServer() }
        }
        .onChange(of: viewModel.selectedEpisode?.id) { _, newValue in
            SeriesDetailQAScrollDebug.log("selectedEpisode=\(newValue ?? "nil")")
        }
        .sheet(isPresented: $showsWatchProgress) {
            SeriesWatchProgressPanel(viewModel: viewModel)
        }
        .onDisappear {
            manualEpisodeTask?.cancel()
            otherSeasonEpisodeSearch = nil
            cancelLastWatchedGuide()
        }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: viewModel.selectedEpisode?.id) {
            guard FunctionalSimulatorQA.isEnabled,
                  let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_DETAIL_EPISODE_ACTION"],
                  let episodeID = viewModel.selectedEpisode?.id else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard !Task.isCancelled, viewModel.selectedEpisode?.id == episodeID,
                  FunctionalSimulatorQA.claimSeriesDetailAction(action) else { return }
            switch action {
            case "episodes": episodeScrollRequest += 1
            case "sources": showEpisodeSources()
            case "play": activatePrimaryPlayback()
            case "guide-sources":
                guard Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
                      let identity = viewModel.primaryPlaybackIdentity,
                      let episode = episodeGuide.actionEpisode(selected: viewModel.selectedEpisode,
                        playback: identity, isLoading: viewModel.isLoading(.seasonEpisodes)) else { return }
                openSourcesFromEpisodeGuide(episode, identity: identity)
            case "guide-resume":
                guard Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
                      let identity = viewModel.primaryPlaybackIdentity,
                      let episode = episodeGuide.actionEpisode(selected: viewModel.selectedEpisode,
                        playback: identity, isLoading: viewModel.isLoading(.seasonEpisodes)),
                      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                else { return }
                episodeScrollRequest += 1
                let marker = documents.appending(path: "QA/resume-selected-guide-episode")
                PlaybackTrace.emit("QA detail episode guide awaiting resume marker")
                var requestedResume = false
                for _ in 0..<200 {
                    guard !Task.isCancelled, ownsEpisodeGuideAction(episode, identity: identity) else { return }
                    if FileManager.default.fileExists(atPath: marker.path), viewModel.hasDownloadedPrimaryCopy,
                       viewModel.primaryPlaybackResumeTime != nil {
                        requestedResume = true
                        break
                    }
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                }
                guard requestedResume else { return }
                playFromEpisodeGuide(episode, identity: identity)
            default: return
            }
            PlaybackTrace.emit("QA detail episode action=\(action)")
        }
        #endif
        .onChange(of: viewModel.episodes.count) { _, newValue in
            SeriesDetailQAScrollDebug.log(
                "episodesCount=\(newValue) seasons=\(viewModel.seasons.count) showEpisodesSection=\(shouldShowEpisodesSection)"
            )
        }
        .onChange(of: viewModel.torrentSearch.results.count) { _, newValue in
            SeriesDetailQAScrollDebug.log("torrentResults=\(newValue)")
        }
        .onChange(of: viewModel.torrentSearch.didSearch) { _, newValue in
            SeriesDetailQAScrollDebug.log("didSearch=\(newValue)")
        }
        .onChange(of: viewModel.loadingPhase?.rawValue ?? "none") { _, newValue in
            SeriesDetailQAScrollDebug.log("loadingPhase=\(newValue)")
        }
    }

    // MARK: - Subviews

    private var ratingVisit: TitleRatingVisit? {
        viewModel.titleRatingVisit(for: metadataConfiguration)
    }

    private var metadataRow: some View {
        DetailFactsRow(mediaType: mediaType, item: viewModel.mediaItem, seasons: viewModel.seasons,
                       contentRating: ratingVisit?.rating,
                       ratingsSource: TitleExternalRatingsLookup.source(for: metadataConfiguration)) {
            // These normally sit with Play. Keep them reachable when a
            // failed episode read takes the action row away.
            if viewModel.seriesOpeningReadFailed {
                rateControl
                favoriteControl
            }
        }
    }

    /// The interactive RATE affordance: a labeled secondary control (star glyph + "Rate" /
    /// current-score text) that opens the rating sheet. It uses the same VPButtonStyle glass
    /// family — and the shared 60pt target — as the play row's Watchlist button, so it reads as a
    /// deliberate action rather than a bespoke 32pt chip, while its visible copy keeps it from
    /// being mistaken for the read-only IMDb display mark.
    @ViewBuilder
    private var rateControl: some View {
        if viewModel.feedbackScaleMode == .likeDislike {
            thumbRateMenu
        } else {
            rateSheetButton
        }
    }

    /// Like / Dislike / Clear rating, saved on choice: no sheet and no Save step (journey J20).
    private var thumbRateMenu: some View {
        let value = viewModel.currentFeedbackValue
        return Menu {
            Button(PlayerDockText.text("Like", language), systemImage: "hand.thumbsup") { viewModel.startQuickRating(1) }
            Button(PlayerDockText.text("Dislike", language), systemImage: "hand.thumbsdown") { viewModel.startQuickRating(0) }
            if value != nil {
                Button(PlayerDockText.text("Clear rating", language), systemImage: "xmark.circle", role: .destructive) {
                    viewModel.startQuickRating(nil)
                }
            }
        } label: {
            HStack(spacing: VPSpace.tight) {
                Image(systemName: SeriesRateControlPolicy.thumbGlyph(value: value))
                    .foregroundStyle(value != nil ? VPColor.accent : VPColor.textPrimary)
                Text(PlayerDockText.text(SeriesRateControlPolicy.visibleLabel(currentFeedbackSummary: viewModel.currentFeedbackSummary), language))
            }
        }
        .menuStyle(.button)
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityLabel(PlayerDockText.text(value != nil ? "Edit rating" : "Rate title", language))
        .accessibilityHint("Choose Like, Dislike or Clear rating. It saves at once.")
        .accessibilityIdentifier("detail.rate")
    }

    private var rateSheetButton: some View {
        let hasRating = viewModel.currentFeedbackValue != nil
        return Button(action: onShowRatingSheet) {
            HStack(spacing: VPSpace.tight) {
                // The glyph carries the accent when a rating exists; the surrounding label inherits
                // the button style's on-glass foreground.
                Image(systemName: SeriesRateControlPolicy.glyphName(hasRating: hasRating))
                    .foregroundStyle(hasRating ? VPColor.accent : VPColor.textPrimary)
                Text(PlayerDockText.text(SeriesRateControlPolicy.visibleLabel(currentFeedbackSummary: viewModel.currentFeedbackSummary), language))
            }
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityLabel(PlayerDockText.text(viewModel.currentFeedbackValue != nil ? "Edit rating" : "Rate title", language))
        .accessibilityHint("Opens rating controls for this title.")
    }

    /// Favorite toggle — a round glass icon button in the same VPButtonStyle family as the Rate
    /// control, so the two trailing actions read as one consistent secondary cluster (60pt target)
    /// instead of a 32pt one-off circle.
    private var favoriteControl: some View {
        let isFavorite = viewModel.isInFavorites
        let intent = viewModel.libraryMembershipIntent(for: .favorites, included: !isFavorite)
        return Button {
            viewModel.startLibraryMembership(intent)
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .foregroundStyle(isFavorite ? VPColor.accent : VPColor.textPrimary)
        }
        .buttonStyle(VPButtonStyle(kind: .icon))
        .disabled(viewModel.pendingLibraryMembership.contains(.favorites))
        .accessibilityLabel(PlayerDockText.text(isFavorite ? "Remove from Favorites" : "Add to Favorites", language))
        .accessibilityIdentifier("detail.favorites")
    }

    private var playButtonRow: some View {
        let suggestion = onPlayNext == nil || !viewModel.offersPlaybackSources ? nil : viewModel.nextEpisodeSuggestion
        let next = suggestion?.playbackAction
        let isWatched = viewModel.currentWatchStatusState == .watched
        let isInWatchlist = viewModel.isInWatchlist
        let watchlistIntent = viewModel.libraryMembershipIntent(for: .watchlist, included: !isInWatchlist)
        let returnRecovery = viewModel.seriesReturnRecovery
        let movieRecovery = viewModel.movieSavedPositionRecovery
        let returnLabel = movieRecovery.map { $0 == .retryAvailable ? "Saved position unavailable" : "Checking saved position…" }
            ?? returnRecovery.map { $0 == .retryAvailable ? "Choose an episode" : "Checking episode…" }
        let actions = FlowLayout(spacing: 12) {
            Button { activatePrimaryPlayback(next: next) } label: {
                DetailPrimaryPlayLabel(
                    title: returnLabel ?? (next != nil ? "Next Episode" :
                        SeriesPrimaryPlayPolicy.title(mediaType: mediaType,
                        hasSelectedEpisode: viewModel.selectedEpisode != nil,
                        hasResumePoint: viewModel.primaryPlaybackResumeTime != nil,
                        isWatched: isWatched)),
                    needsEpisodeSelection: mediaType == .series && viewModel.selectedEpisode == nil,
                    resumeTime: next == nil ? viewModel.primaryPlaybackResumeTime : nil,
                    hasDownloadedCopy: next == nil && viewModel.hasDownloadedPrimaryCopy,
                    isBusy: isPlayerOpening,
                    nextEpisodeLabel: next?.episode.shortLabel
                )
            }
            .buttonStyle(VPButtonStyle(kind: .primary))
            .accessibilityIdentifier("detail.primaryPlayback")
            .disabled(movieRecovery != nil || returnRecovery != nil || isPrimaryPlayBusy
                || (!viewModel.offersPlaybackSources && !viewModel.hasDownloadedPrimaryCopy && viewModel.primaryPlaybackIdentity != nil)
                || (mediaType == .series && viewModel.selectedEpisode == nil
                && viewModel.seasons.isEmpty && !viewModel.offersManualEpisodeSearch))
            .accessibilityHint(
                next.map { "Opens \($0.episode.displayTitle), using its saved position if available." } ??
                SeriesPrimaryPlayPolicy.accessibilityHint(
                    mediaType: mediaType,
                    hasSelectedEpisode: viewModel.selectedEpisode != nil,
                    hasResumePoint: viewModel.primaryPlaybackResumeTime != nil,
                    hasDownloadedCopy: viewModel.hasDownloadedPrimaryCopy,
                    isWatched: isWatched
                )
            )

            if isPlayerOpening, let onCancelOpening {
                Button(PlayerDockText.text("Cancel", language), action: onCancelOpening)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("detail.cancelOpening")
                    .accessibilityLabel(PlayerDockText.text("Cancel opening video", language))
                    .accessibilityHint("Stays on this title without starting playback.")
            } else if let next {
                Button(PlayerDockText.text("Replay", language), systemImage: "arrow.counterclockwise") {
                    guard viewModel.nextPlaybackAction == next else { return }
                    onPlayPrimary()
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isPrimaryPlayBusy)
                .accessibilityIdentifier("detail.replayEpisode")
                .accessibilityHint("Replays the selected episode instead of moving to the next one.")
            }

            // Secondary watchlist action in glass to balance the primary CTA.
            Button {
                viewModel.startLibraryMembership(watchlistIntent)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isInWatchlist ? "checkmark" : "plus")
                        .font(.system(size: 18, weight: .semibold))
                    Text(PlayerDockText.text("Watchlist", language))
                        .font(.headline)
                }
            }
            // Canonical glass secondary beside the WHITE primary CTA.
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(viewModel.pendingLibraryMembership.contains(.watchlist))
            .accessibilityLabel(PlayerDockText.text(isInWatchlist ? "Remove from Watchlist" : "Add to Watchlist", language))
            .accessibilityIdentifier("detail.watchlist")

            if viewModel.offersPlaybackSources, mediaType != .series || viewModel.selectedEpisode != nil {
                Button(action: showEpisodeSources) {
                    Label(PlayerDockText.text("Sources", language), systemImage: "line.3.horizontal.decrease")
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isPrimaryPlayBusy || returnRecovery != nil || movieRecovery != nil)
                .accessibilityIdentifier("detail.browseSources")
                .accessibilityHint("Searches for sources without starting playback.")
            }

            if mediaType == .series, viewModel.selectedEpisode != nil,
               !viewModel.seasons.isEmpty || viewModel.offersManualEpisodeSearch {
                Button {
                    episodeScrollRequest += 1
                } label: {
                    Label(PlayerDockText.text("Episodes", language), systemImage: "rectangle.stack")
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityLabel(PlayerDockText.text("Browse Episodes", language))
                .accessibilityHint("Moves to the season and episode choices.")
                .accessibilityIdentifier("detail.browseEpisodes")
            }

            if let trailer = currentTrailer {
                DetailTrailerButton(trailer: trailer, title: viewModel.mediaItem?.title ?? title)
            }

            rateControl
            favoriteControl
        }
        return VStack(alignment: .leading, spacing: VPSpace.tight) {
            actions
            if mediaType == .movie, viewModel.offersPlaybackSources {
                DetailVersionSearchLine(line: versionSearchLine)
            }
            if networkMode == .offline {
                Text("Offline mode · Internet sources are unavailable. Play saved files from Downloads.")
                    .font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            if let check = suggestion?.catalogCheck {
                DetailNextEpisodeCatalogRow(check: check, isBusy: isPrimaryPlayBusy) {
                    guard !isPrimaryPlayBusy else { return }
                    viewModel.checkNextEpisodeCatalog(check)
                }
            }
        }
        .task(id: trailerRequest) {
            guard let request = trailerRequest else { return }
            let trailer = await TitleTrailerLookup.load(request, using: viewModel.catalogProvider)
            guard !Task.isCancelled, request == trailerRequest, let trailer else { return }
            loadedTrailer = (request, trailer)
        }
    }

    /// What the title page's own version search found (journey J37), movies only.
    private var versionSearchLine: String? {
        DetailVersionSearchPolicy.line(search: viewModel.torrentSearch,
            isSearching: viewModel.isDiscoveringSources || viewModel.isLoadingTorrents,
            didSearch: viewModel.didSearch, filteredReadiness: viewModel.sourcePickerAvailability.readiness)
    }

    private var trailerRequest: TitleTrailerLookup.Request? {
        guard networkMode != .offline else { return nil }
        return TitleTrailerLookup.Request(item: viewModel.mediaItem, configuration: metadataConfiguration)
    }

    /// Only the open title's own trailer; never a previous title's.
    private var currentTrailer: TitleTrailer? {
        guard let loadedTrailer, loadedTrailer.request == trailerRequest else { return nil }
        return loadedTrailer.trailer
    }

    private func activatePrimaryPlayback() {
        activatePrimaryPlayback(next: onPlayNext == nil ? nil : viewModel.nextPlaybackAction)
    }

    private func activatePrimaryPlayback(next: DetailNextPlaybackAction?) {
        if mediaType == .series, viewModel.selectedEpisode == nil {
            episodeScrollRequest += 1
            return
        }
        guard isPrimaryPlayEnabled else { return }
        if let next, let onPlayNext {
            onPlayNext(next)
        } else {
            onPlayPrimary()
        }
    }

    private func showEpisodeSources() {
        guard viewModel.offersPlaybackSources, !isPrimaryPlayBusy, viewModel.primaryPlaybackIdentity != nil else { return }
        if let onShowSources {
            onShowSources()
            return
        }
        playerOpeningError = nil
        viewModel.showSourceChoices()
        manualSourceScrollRequest += 1
    }

    private var watchStateRow: some View {
        let persisted = viewModel.currentWatchStatusState
        let pending = viewModel.pendingWatchMark(for: mediaType == .series ? viewModel.selectedEpisode : nil)
        let state: DetailWatchStatusState = pending.map { $0 ? .watched : .notWatched } ?? persisted
        let hasMark = viewModel.currentWatchMarkIsSet
        let actionTitle = hasMark ? "Mark Unwatched" : "Mark Watched"
        let statusTitle = hasMark && state == .inProgress ? "Rewatch in Progress"
            // A start of a few seconds counts as not watched, but Library lists it: then the old words are the true ones.
            : SeriesDetailPresentationPolicy.watchStatusTitle(for: state, usesYAWF: usesYAWF && viewModel.watchHistory == nil)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))

        // Only the right-side capsule is the action; the left status (icon + label) is plain
        // content so the indicator isn't conflated with the tap target.
        return layout {
            HStack(spacing: 8) {
                Image(systemName: watchStatusIcon(for: state))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(watchStatusColor(for: state))

                Text(PlayerDockText.text(statusTitle, language))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VPColor.textPrimary)
            }
            .accessibilityElement(children: .combine)

            Button {
                viewModel.startWatchMark()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: SeriesDetailPresentationPolicy.watchMarkActionSymbol(hasMark: hasMark))
                        .font(.caption.weight(.semibold))
                    Text(PlayerDockText.text(actionTitle, language))
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(VPColor.textPrimary)
                .padding(.horizontal, 14)
                .frame(minHeight: VPSpace.minTapTarget)
                .background(VPPillShape().fill(VPColor.neutral.opacity(0.12)))
                .contentShape(VPPillShape())
            }
            .buttonStyle(.plain)
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            .disabled(viewModel.isUpdatingWatchProgress)
            .accessibilityLabel(PlayerDockText.text(actionTitle, language))
            .accessibilityHint(hasMark
                ? "Clears the watched mark without changing your resume point."
                : "Updates the watched state for this title.")
        }
        // One compact row beside the facts, not a full-width panel for one toggle.
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    private func selectedEpisodePane(_ episode: Episode) -> some View {
        let playback = episodePlayback(for: episode)
        return VStack(alignment: .leading, spacing: VPSpace.snug) {
            Text(SeriesDetailPresentationPolicy.episodeContextText(season: episode.seasonNumber,
                                                                  episodeNumber: episode.episodeNumber))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(VPColor.textSecondary)
            Text(SeriesDetailPresentationPolicy.episodeTitle(episode.title, episodeNumber: episode.episodeNumber))
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)

            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                watchStatusBadge(for: playback.state)
                if let timing = playback.timingText(catalogRuntime: episode.runtime) {
                    Text(timing)
                        .font(.subheadline)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }

            if let progress = playback.progress {
                ProgressView(value: progress)
                    .tint(VPColor.accentLight)
                    .accessibilityLabel("Episode progress")
            }

            playButtonRow
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPColor.contentPlane, in: RoundedRectangle(cornerRadius: VPRadius.card))
        .glassStroke(cornerRadius: VPRadius.card)
    }

    private var watchProgressButton: some View {
        Button {
            showsWatchProgress = true
        } label: {
            Label("Watch Progress", systemImage: "checkmark.circle")
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
        .accessibilityValue(seriesWatchProgressLabel)
        .accessibilityHint("Review watched status for this episode, season, or series.")
        .accessibilityIdentifier("detail.episodes.watchProgress")
    }

    private var episodeGuideWorkspace: some View {
        VStack(alignment: .leading, spacing: SeriesDetailPresentationPolicy.contentSpacing) {
            DetailEpisodeGuideHeading(title: title)
            if !viewModel.seriesOpeningReadFailed {
                if let missing = viewModel.unavailableEpisodeTarget {
                    DetailEpisodeUnavailableNotice(coordinate: missing.coordinate,
                        requestedSeason: missing.requestsExactSeason ? missing.preferredSeason : nil)
                }
                if let issue = viewModel.savedEpisodeGuideIssue, let onRefreshSavedEpisodeGuide {
                    DetailSavedEpisodeGuideNotice(issue: issue, onRefresh: onRefreshSavedEpisodeGuide)
                }
                if !viewModel.seasons.isEmpty {
                    episodeBrowser.id(episodesSectionID)
                } else {
                    // A saved exact episode can still be usable while the
                    // catalog guide is unavailable. Never invent season rows.
                    if let episode = viewModel.selectedEpisode { selectedEpisodePane(episode) }
                    if viewModel.offersManualEpisodeSearch {
                        manualEpisodeEntry.id(episodesSectionID)
                    } else if viewModel.selectedEpisode == nil, !viewModel.isLoading(.detail),
                              viewModel.savedEpisodeGuideIssue == nil {
                        Text("No episodes are available for this title.")
                            .font(.subheadline)
                            .foregroundStyle(VPColor.textSecondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, VPSpace.roomy)
        .padding(.top, VPSpace.normal)
        .padding(.bottom, SeriesDetailPresentationPolicy.bottomContentPadding)
    }

    private var episodeBrowser: some View {
        let guide = episodeGuide
        let failure = viewModel.seasonGuideFailure
        // An empty season's finder carries instructions, so it stays below.
        let findsFromHeading = episodeFindText == nil && guide.canFindEpisodes
            && (!guide.episodes.isEmpty || guide.hiddenWatchedCount > 0) && !viewModel.isLoading(.seasonEpisodes)
        let lastWatched = DetailLastWatchedGuideAction(isChecking: lastWatchedRequest != nil,
            isDisabled: !canBrowseEpisodeSeasons || viewModel.isLoading(.seasonEpisodes), outcome: lastWatchedOutcome,
            showsIdleButton: false, open: openLastWatchedGuide, cancel: cancelLastWatchedGuide)
        return VStack(alignment: .leading, spacing: VPSpace.snug) {
            DetailEpisodeGuideHeader {
                if findsFromHeading {
                    DetailEpisodeFindButton(searchesOtherSeasons: false, isOpening: isPrimaryPlayBusy) {
                        episodeFindText = ""
                        // The field opens below the season picker, which can
                        // already be at the bottom of a large-text viewport.
                        if dynamicTypeSize.isAccessibilitySize { episodeScrollRequest += 1 }
                    }
                    if let onToggleWatched = guideWatchedToggle(seasonUnavailable: failure != nil) {
                        PlayerEpisodeWatchFilterButton(isHidingWatched: isHidingGuideWatched, onToggle: onToggleWatched,
                            accessibilityID: "detail.episodes.watchedFilter", hideHint: DetailEpisodeGuideTools.hideWatchedHint)
                            .disabled(isPrimaryPlayBusy)
                    }
                }
                if lastWatchedRequest == nil, SeriesDetailPresentationPolicy.offersLastWatched(
                    watchedCount: viewModel.seriesWatchTally.watched,
                    hasProgressInSeason: guide.episodes.contains { episodePlayback(for: $0).state == .inProgress }) {
                    DetailLastWatchedButton(isDisabled: !canBrowseEpisodeSeasons || viewModel.isLoading(.seasonEpisodes),
                                            open: openLastWatchedGuide)
                }
                watchProgressButton
            }

            EpisodeSeasonNavigator(seasons: viewModel.seasons, selectedNumber: viewModel.selectedSeason,
                isDisabled: !canBrowseEpisodeSeasons, accessibilityID: "detail.episodes.season",
                onSelect: { openSeason($0) })

            if lastWatched.isChecking || lastWatched.message != nil { lastWatched }

            if let recovery = viewModel.seasonBookmarkRecovery {
                DetailSeasonBookmarkNotice(seasonName: viewModel.watchProgressSeasonName, isRetrying: recovery == .retrying) {
                    Task { await viewModel.retrySeasonBookmark() }
                }
            }

            if let failure {
                DetailSeasonReadFailureCard(seasonName: episodeGuideSeasonName, isBusy: !canBrowseEpisodeSeasons) {
                    Task { await viewModel.retrySeasonGuide(failure, configuration: metadataConfiguration) }
                }
            }

            if !findsFromHeading, guide.canFindEpisodes || episodeFindText != nil {
                episodeGuideTools(guide, seasonUnavailable: failure != nil)
            }

            otherSeasonFinder(guide.query)

            if shouldShowEpisodesSection {
                episodesSection(guide)
            } else if viewModel.offersManualEpisodeSearch {
                manualEpisodeEntry
            } else if failure == nil, viewModel.savedEpisodeGuideIssue == nil {
                Text("No episodes are available for this season. Try another season.")
                    .font(.subheadline)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .padding(.top, VPSpace.tight)
    }

    private var episodeGuide: DetailEpisodeGuideProjection {
        viewModel.episodeGuideProjection(findText: episodeFindText, hidingWatched: isHidingGuideWatched)
    }

    private func openLastWatchedGuide() {
        guard lastWatchedRequest == nil, canBrowseEpisodeSeasons, !isPrimaryPlayBusy,
              !viewModel.isLoading(.seasonEpisodes) else { return }
        let request = UUID()
        lastWatchedRequest = request
        lastWatchedOutcome = nil
        lastWatchedTask = Task {
            let outcome = await viewModel.goToLastWatchedEpisode(configuration: metadataConfiguration) {
                lastWatchedRequest == request && !isPrimaryPlayBusy && !showsWatchProgress
            }
            guard !Task.isCancelled, lastWatchedRequest == request else { return }
            lastWatchedRequest = nil
            lastWatchedTask = nil
            lastWatchedOutcome = outcome
            if case .selected = outcome {
                episodeFindText = nil
                hidingWatchedVisit = nil
                otherSeasonEpisodeSearch = nil
                directlySelectedGuideRowID = nil
                episodeScrollRequest += 1
            }
        }
    }

    private func cancelLastWatchedGuide() {
        lastWatchedRequest = nil
        lastWatchedTask?.cancel()
        lastWatchedTask = nil
        lastWatchedOutcome = nil
    }

    @ViewBuilder private func otherSeasonFinder(_ query: PlayerEpisodeFindQuery) -> some View {
        let scope = viewModel.otherSeasonEpisodeSearchScope(configuration: metadataConfiguration)
        if let available = EpisodeOtherSeasonSearch(scope: scope, query: query) {
            let search = otherSeasonEpisodeSearch.flatMap {
                $0.scope == available.scope && $0.query == available.query ? $0 : nil
            }
            EpisodeOtherSeasonFinder(search: search, onSearch: { beginOtherSeasonSearch(available) },
                onRetry: { beginOtherSeasonSearch(available, retrying: true) },
                onCancel: {
                    guard let search, let batch = search.batch, var current = matchingOtherSeasonSearch(search),
                          current.batch == batch else { return }
                    current.finish(batch, with: .abandoned)
                    otherSeasonEpisodeSearch = current
                },
                onOpen: { selection in
                    guard !isPrimaryPlayBusy, otherSeasonEpisodeSearch == search,
                          let search = matchingOtherSeasonSearch(available) else { return }
                    switch selection {
                    case .episode(let target):
                        guard canBrowseEpisodeSeasons,
                              viewModel.chooseOtherSeasonEpisode(target, from: search, configuration: metadataConfiguration)
                        else { return }
                        cancelLastWatchedGuide()
                        otherSeasonEpisodeSearch = nil
                        episodeFindText = nil
                        directlySelectedGuideRowID = nil
                        episodeScrollRequest += 1
                    case .season(let season):
                        guard search.matches.contains(where: { $0.id == season }) else { return }
                        openSeason(season, preservingFind: true)
                    }
                })
                .disabled(isPrimaryPlayBusy)
                .task(id: search?.batch?.id) {
                    guard let search, let batch = search.batch else { return }
                    let result = await viewModel.searchOtherEpisodeSeasons(search, batch: batch, configuration: metadataConfiguration)
                    guard !Task.isCancelled, var current = matchingOtherSeasonSearch(search), current.batch == batch else { return }
                    current.finish(batch, with: result)
                    otherSeasonEpisodeSearch = current
                }
        }
    }

    private func matchingOtherSeasonSearch(_ candidate: EpisodeOtherSeasonSearch) -> EpisodeOtherSeasonSearch? {
        guard let current = otherSeasonEpisodeSearch, current.scope == candidate.scope,
              current.query == candidate.query, current.query == PlayerEpisodeFindQuery(episodeFindText ?? ""),
              current.scope == viewModel.otherSeasonEpisodeSearchScope(configuration: metadataConfiguration) else { return nil }
        return current
    }

    private func beginOtherSeasonSearch(_ candidate: EpisodeOtherSeasonSearch, retrying: Bool = false) {
        guard !isPrimaryPlayBusy, candidate.query == PlayerEpisodeFindQuery(episodeFindText ?? ""),
              candidate.scope == viewModel.otherSeasonEpisodeSearchScope(configuration: metadataConfiguration) else { return }
        var search = matchingOtherSeasonSearch(candidate) ?? candidate
        search.beginBatch(retrying: retrying)
        otherSeasonEpisodeSearch = search
    }

    private var isHidingGuideWatched: Bool {
        viewModel.canFilterCompletedGuideEpisodes && hidingWatchedVisit == viewModel.episodeGuideVisitID
    }

    private func toggleGuideWatchedFilter() {
        guard !isPrimaryPlayBusy, viewModel.canFilterCompletedGuideEpisodes else { return }
        hidingWatchedVisit = isHidingGuideWatched ? nil : viewModel.episodeGuideVisitID
    }

    private var episodeGuideSeasonName: String {
        viewModel.seasons.first { $0.seasonNumber == viewModel.selectedSeason }?.name
            ?? "Season \(viewModel.selectedSeason)"
    }

    private func episodeGuideTools(_ guide: DetailEpisodeGuideProjection, seasonUnavailable: Bool) -> some View {
        let isLoading = viewModel.isLoading(.seasonEpisodes)
        let text = Binding(get: { episodeFindText }, set: { next in
            if PlayerEpisodeFindQuery(next ?? "") != PlayerEpisodeFindQuery(episodeFindText ?? "") {
                otherSeasonEpisodeSearch = nil
            }
            episodeFindText = next
        })
        return DetailEpisodeGuideTools(findText: text,
            seasonName: episodeGuideSeasonName, guide: guide,
            isLoading: isLoading, isOpening: isPrimaryPlayBusy,
            onShowSeason: { season in
                guard !isPrimaryPlayBusy, episodeGuide.suggestedSeason?.seasonNumber == season else { return }
                openSeason(season, preservingFind: true)
            }, seasonUnavailable: seasonUnavailable, isHidingWatched: isHidingGuideWatched,
            onToggleWatched: guideWatchedToggle(seasonUnavailable: seasonUnavailable))
    }

    private func guideWatchedToggle(seasonUnavailable: Bool) -> (() -> Void)? {
        guard viewModel.canFilterCompletedGuideEpisodes, !viewModel.episodes.isEmpty,
              !viewModel.isLoading(.seasonEpisodes), !seasonUnavailable else { return nil }
        return { toggleGuideWatchedFilter() }
    }

    private func ownsEpisodeGuideAction(_ episode: Episode, identity: DetailPrimaryPlaybackIdentity) -> Bool {
        guard !isPrimaryPlayBusy, viewModel.primaryPlaybackIdentity == identity else { return false }
        let guide = episodeGuide
        guard let selected = guide.actionEpisode(selected: viewModel.selectedEpisode, playback: identity,
                                                 isLoading: viewModel.isLoading(.seasonEpisodes))
        else { return false }
        return guide.displayedEpisode(matching: episode) == selected
    }

    private func openSourcesFromEpisodeGuide(_ episode: Episode, identity: DetailPrimaryPlaybackIdentity) {
        guard ownsEpisodeGuideAction(episode, identity: identity) else { return }
        (onShowSourcesFromEpisodeGuide ?? showEpisodeSources)()
    }

    private func playFromEpisodeGuide(_ episode: Episode, identity: DetailPrimaryPlaybackIdentity) {
        guard ownsEpisodeGuideAction(episode, identity: identity) else { return }
        // The guide promises this episode, not the hero's optional Next Episode.
        (onPlayFromEpisodeGuide ?? onPlayPrimary)()
    }

    private func episodeGuideActions(_ episode: Episode, identity: DetailPrimaryPlaybackIdentity,
                                     accessibilityNamespace: String, showsEpisodeContext: Bool = false,
                                     showsPlay: Bool = true) -> some View {
        DetailEpisodeGuideActions(episode: episode, resumeTime: viewModel.primaryPlaybackResumeTime,
            isWatched: viewModel.isEpisodeWatched(episode), isDownloaded: viewModel.hasDownloadedPrimaryCopy,
            isOpening: isPlayerOpening, showsEpisodeContext: showsEpisodeContext,
            accessibilityNamespace: accessibilityNamespace, offersSources: viewModel.offersPlaybackSources,
            showsPlay: showsPlay, onPlay: {
                playFromEpisodeGuide(episode, identity: identity)
            }, onSources: {
                openSourcesFromEpisodeGuide(episode, identity: identity)
            }, onCancel: onCancelOpening)
    }

    private var manualEpisodeEntry: some View {
        ManualEpisodeEntry(initial: viewModel.manualEpisodeDefault, isChoosing: manualEpisodeTask != nil) { coordinate in
            guard manualEpisodeTask == nil, !isPrimaryPlayBusy else { return }
            manualEpisodeTask = Task {
                defer { manualEpisodeTask = nil }
                guard await viewModel.selectManualEpisode(coordinate), !Task.isCancelled, !isPrimaryPlayBusy else { return }
                (onShowSourcesFromEpisodeGuide ?? showEpisodeSources)()
            }
        }
        .id(viewModel.selectedSeason)
    }

    private func openSeason(_ season: Int, preservingFind: Bool = false) {
        guard canBrowseEpisodeSeasons, viewModel.chooseSeasonFromGuide(season, configuration: metadataConfiguration,
            restoresPreviousEpisode: !preservingFind) else { return }
        cancelLastWatchedGuide()
        directlySelectedGuideRowID = nil
        otherSeasonEpisodeSearch = nil
        if !preservingFind { episodeFindText = nil }
    }

    private func episodesSection(_ guide: DetailEpisodeGuideProjection) -> some View {
        let identity = viewModel.primaryPlaybackIdentity
        let selected = guide.actionEpisode(selected: viewModel.selectedEpisode, playback: identity,
                                           isLoading: viewModel.isLoading(.seasonEpisodes))
        return VStack(alignment: .leading, spacing: 16) {
            if guide.actionPlacement == .guideHeader, let selected, let identity {
                // The heading's Play already plays this episode (J49): title and facts, no second Play.
                episodeGuideActions(selected, identity: identity, accessibilityNamespace: "detail.episodes.selected",
                    showsEpisodeContext: true, showsPlay: false)
            }
            if viewModel.isLoading(.seasonEpisodes) {
                InlineLoadingStatusView(title: SeriesSeasonLoadingPresentationPolicy.loadingTitle(for: viewModel.selectedSeason))
            }
            if !viewModel.isLoading(.seasonEpisodes), guide.hiddenWatchedCount > 0 {
                DetailEpisodeWatchFilterStatus(hiddenCount: guide.hiddenWatchedCount, visibleCount: guide.episodes.count,
                    isFinding: guide.query.isActive, onShowWatched: toggleGuideWatchedFilter)
                    .disabled(isPrimaryPlayBusy)
            }
            if viewModel.isLoading(.seasonEpisodes) && viewModel.episodes.isEmpty {
                if !dynamicTypeSize.isAccessibilitySize { seasonLoadingEpisodePlaceholders }

                Text(SeriesSeasonLoadingPresentationPolicy.loadingMessage(for: viewModel.selectedSeason))
                    .font(.caption)
                    .foregroundStyle(VPColor.textSecondary)
            } else if dynamicTypeSize.isAccessibilitySize || guide.query.isActive || isHidingGuideWatched {
                LazyVStack(alignment: .leading, spacing: VPSpace.tight) {
                    ForEach(guide.episodes) { episode in
                        VStack(alignment: .leading, spacing: VPSpace.tight) {
                            episodeCard(episode: episode, asListRow: true)
                            if let identity, guide.showsRowActions(for: episode, selected: selected,
                                directlySelectedID: directlySelectedGuideRowID) {
                                episodeGuideActions(episode, identity: identity,
                                    accessibilityNamespace: guide.query.isActive ? "detail.episodes.find" : "detail.episodes.row")
                            }
                        }
                    }
                }
                .allowsHitTesting(!viewModel.isLoading(.seasonEpisodes))
            } else {
                let artwork = DetailHeroArtworkSources(detail: viewModel.mediaItem, preview: artworkPreview)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: SeriesDetailPresentationPolicy.episodesSectionSpacing) {
                        ForEach(guide.episodes) { episode in
                            episodeCard(episode: episode, railArtwork: artwork)
                                .limitArtworkDemandToScrollViewport()
                                .id(episode.id)
                        }
                    }
                    .scrollTargetLayout()
                }
                // Cards slide out at the window's edge, not at the margin.
                .contentMargins(.horizontal, VPSpace.roomy, for: .scrollContent)
                .padding(.horizontal, -VPSpace.roomy)
                .modifier(DetailEpisodeRailTracking(viewport: episodeRailViewport, visit: viewModel.episodeGuideVisitID,
                    episodes: guide.episodes, savedEpisode: viewModel.episodeRailRestorationID,
                    isLoading: viewModel.isLoading(.seasonEpisodes)))
                .frame(height: SeriesDetailPresentationPolicy.episodeRailHeight(infoHeight: episodeInfoHeight))
                .allowsHitTesting(!viewModel.isLoading(.seasonEpisodes))
            }
        }
        .padding(.top, SeriesDetailPresentationPolicy.episodesSectionTopPadding)
    }

    private func episodeCard(episode: Episode, asListRow: Bool = false, railArtwork: DetailHeroArtworkSources? = nil) -> some View {
        let isSelected = viewModel.selectedEpisode?.id == episode.id
        let pending = viewModel.pendingWatchMark(for: episode)
        let isWatched = pending ?? viewModel.isEpisodeWatched(episode)
        let playback = pending.map { SeriesDetailPresentationPolicy.episodePlayback(history: nil, isWatched: $0) }
            ?? episodePlayback(for: episode, isWatched: isWatched)
        let timing = playback.timingText(catalogRuntime: episode.runtime)
        let title = SeriesDetailPresentationPolicy.episodeTitle(episode.title, episodeNumber: episode.episodeNumber)
        let shape = RoundedRectangle(cornerRadius: VPRadius.card)

        return Button {
            guard episodeGuide.displayedEpisode(matching: episode) != nil else { return }
            cancelLastWatchedGuide()
            if viewModel.selectEpisodeFromVisibleGuide(episode), asListRow {
                directlySelectedGuideRowID = episode.id
            }
        } label: {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                if asListRow {
                    HStack(alignment: .firstTextBaseline) {
                        Text(episode.shortLabel)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(VPColor.textSecondary)
                        Spacer(minLength: VPSpace.tight)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(VPColor.accentLight)
                        }
                    }
                } else if let railArtwork {
                    SeriesEpisodeRailArtwork(episodeLabel: episode.shortLabel, sources: railArtwork.episodeArtwork(for: episode),
                                             progress: playback.progress, isSelected: isSelected)
                }

                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    if asListRow {
                        Text(title)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2, reservesSpace: true)
                    }
                    FlowLayout(spacing: VPSpace.tight) {
                        // Only watched or in progress; "Not watched" on every card said nothing (journey J23).
                        if SeriesDetailPresentationPolicy.episodeCardShowsWatchState(playback.state) {
                            Label(playback.state.label, systemImage: watchStatusIcon(for: playback.state))
                                .foregroundStyle(watchStatusColor(for: playback.state))
                        }
                        if let timing {
                            Text(timing)
                                .foregroundStyle(VPColor.textSecondary)
                        }
                    }
                    .font(.caption)
                    if asListRow, let progress = playback.progress {
                        ProgressView(value: progress)
                            .tint(VPColor.accentLight)
                    }
                }
                .foregroundStyle(VPColor.textPrimary)
                .frame(height: asListRow ? nil : episodeInfoHeight, alignment: .topLeading)
                .padding(.horizontal, asListRow ? 0 : VPSpace.tight)
            }
            .padding(asListRow ? VPSpace.normal : 0)
            .frame(width: asListRow ? nil : SeriesDetailPresentationPolicy.episodeCardWidth)
            .frame(maxWidth: asListRow ? .infinity : nil, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .background(VPColor.contentPlane, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(isSelected ? VPColor.accentLight : .white.opacity(0.12),
                                   lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contentShape(.interaction, Rectangle())
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
        .contextMenu {
            Button {
                viewModel.startWatchMark(episode: episode)
            } label: {
                Label(
                    SeriesDetailPresentationPolicy.episodeWatchActionTitle(isWatched: isWatched),
                    systemImage: isWatched ? "xmark.circle" : "checkmark.circle"
                )
            }
            .disabled(viewModel.isUpdatingWatchProgress)
        }
        .accessibilityLabel(SeriesDetailPresentationPolicy.episodeAccessibilityLabel(
            episodeNumber: episode.episodeNumber,
            title: episode.title
        ))
        .accessibilityValue(SeriesDetailPresentationPolicy.episodeAccessibilityValue(
            state: playback.state,
            isSelected: isSelected,
            remaining: timing
        ))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint(viewModel.offersPlaybackSources
            ? "Selects this episode. Play and Sources are in the episode guide. Press and hold for watched options."
            : "Selects this episode. Press and hold for watched options.")
    }

    private func episodePlayback(for episode: Episode, isWatched: Bool? = nil) -> SeriesDetailPresentationPolicy.EpisodePlayback {
        SeriesDetailPresentationPolicy.episodePlayback(history: viewModel.playbackHistory(for: episode),
            isWatched: isWatched ?? viewModel.isEpisodeWatched(episode))
    }

    private var seasonLoadingEpisodePlaceholders: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: SeriesDetailPresentationPolicy.episodesSectionSpacing) {
                ForEach(0..<3, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 8) {
                        SkeletonBlock(
                            width: SeriesDetailPresentationPolicy.episodeCardWidth,
                            height: SeriesDetailPresentationPolicy.episodeCardHeight,
                            cornerRadius: 8
                        )
                        SkeletonBlock(width: 180, height: 16, cornerRadius: VPRadius.tag)
                        SkeletonBlock(width: 72, height: 12, cornerRadius: VPRadius.tag)
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func watchStatusIcon(for state: DetailWatchStatusState) -> String {
        SeriesDetailPresentationPolicy.watchStatusIcon(for: state)
    }

    private func watchStatusColor(for state: DetailWatchStatusState) -> Color {
        switch state {
        case .watched:
            return VPColor.status(.green, light: VPColor.success)
        case .inProgress:
            return VPColor.status(.yellow, light: VPColor.warning)
        case .notWatched:
            return VPColor.status(.white.opacity(0.65), light: VPColor.textSecondary)
        case .selectionRequired:
            return VPColor.status(.white.opacity(0.75), light: VPColor.textSecondary)
        }
    }

    private var seriesWatchProgressLabel: String {
        let tally = viewModel.seriesWatchTally
        return SeriesDetailPresentationPolicy.seriesWatchProgressLabel(
            watchedCount: tally.watched,
            seasonEpisodeCounts: [tally.total]
        )
    }

    private func watchStatusBadge(for state: DetailWatchStatusState) -> some View {
        HStack(spacing: 6) {
            Image(systemName: watchStatusIcon(for: state))
                .font(.caption.weight(.semibold))
            Text(PlayerDockText.text(
                SeriesDetailPresentationPolicy.watchStatusTitle(for: state, usesYAWF: usesYAWF), language))
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(watchStatusColor(for: state))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.10), in: VPPillShape())
    }

    @ViewBuilder
    private var torrentsSection: some View {
        DetailTorrentsSection(
            viewModel: viewModel,
            mediaType: mediaType,
            streamResultsAnchor: streamResultsAnchor,
            isPlayerOpening: $isPlayerOpening,
            playerOpeningError: $playerOpeningError,
            openingTorrentID: openingTorrentID,
            openingTorrentAction: openingTorrentAction,
            sourceScrollRequest: sourceScrollRequest + manualSourceScrollRequest,
            onPlayTorrent: onPlayTorrent
        )
        .padding(.top, 32)
    }
}

struct DetailNextEpisodeCatalogRow: View {
    let check: DetailNextEpisodeCatalogCheck
    var isBusy = false
    let onCheck: () -> Void

    private var title: String {
        switch check.state {
        case .available: "Check what’s next in Season \(check.nextSeason)"
        case .checking: "Checking Season \(check.nextSeason)…"
        case .retry: "Couldn’t confirm Season \(check.nextSeason)’s first episode"
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                status.fixedSize(horizontal: true, vertical: false)
                action.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                status
                action
            }
        }
        .padding(.vertical, VPSpace.micro)
        .accessibilityIdentifier("detail.nextSeasonCatalog")
    }

    private var status: some View {
        Label(title, systemImage: check.state == .checking ? "clock" : "rectangle.stack")
            .font(.callout)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var action: some View {
        if check.state != .checking {
            Button(check.state == .retry ? "Retry Next Episode" : "Check Next Episode",
                   systemImage: check.state == .retry ? "arrow.clockwise" : "magnifyingglass",
                   action: onCheck)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isBusy)
                .accessibilityHint("Checks the episode guide without starting a video or changing your saved position.")
                .accessibilityIdentifier("detail.nextSeasonCatalog.check")
        }
    }
}

struct MovieSavedPositionNotice: View {
    let state: DetailViewModel.MovieSavedPositionRecovery
    let onRetry: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.normal) {
                message.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: VPSpace.tight)
                retry
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                message
                retry
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.movie-saved-position")
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Label(state == .checking ? "Checking saved position…" : "Couldn’t read your saved position",
                  systemImage: state == .checking ? "clock" : "clock.badge.exclamationmark")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if state == .retryAvailable {
                Text("Retry before playing so you don’t lose your place.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var retry: some View {
        if state == .retryAvailable {
            Button("Retry Saved Position", systemImage: "arrow.clockwise", action: onRetry)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Checks your saved position without starting playback.")
                .accessibilityIdentifier("detail.movie-saved-position.retry")
        }
    }
}

struct SeriesReturnRecoveryNotice: View {
    let isRetrying: Bool
    var showsRetry = true
    var canChooseEpisode = false
    let onRetry: () -> Void

    var body: some View {
        Group {
            if showsRetry {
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
            } else {
                message
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.series-return")
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            Text(isRetrying ? "Checking your last watched episode…" : "Couldn’t check your last watched episode")
                .font(.headline)
            if canChooseEpisode {
                Text(isRetrying ? "You can still select an episode below." : "Retry or select an episode below.")
                    .font(.callout)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var retryButton: some View {
        Button(action: onRetry) {
            Text("Retry")
                .frame(minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.bordered)
        .disabled(isRetrying)
        .accessibilityHint("Searches your saved watch progress without starting playback.")
        .accessibilityIdentifier("detail.series-return.retry")
    }
}

struct DetailEpisodeUnavailableNotice: View {
    let coordinate: EpisodePlaybackCoordinate?
    var requestedSeason: Int? = nil

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text(heading)
                    .font(VPFont.bodyEmphasis)
                    .foregroundStyle(VPColor.textPrimary)
                Text(requestedSeason == nil ? "Your watch progress is unchanged. Choose another episode below."
                     : "Your watch progress is unchanged. You can choose a listed season.")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(VPColor.warning)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(VPSpace.normal)
        .glassSurface(.rest)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("detail.saved-episode-unavailable")
    }

    private var heading: String {
        if let requestedSeason { return "Season \(requestedSeason) not listed" }
        guard let coordinate else { return "Couldn’t confirm this episode" }
        return "Couldn’t confirm Season \(coordinate.season), Episode \(coordinate.episode)"
    }
}

struct DetailSavedEpisodeGuideNotice: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let issue: DetailViewModel.SavedEpisodeGuideIssue
    let onRefresh: () -> Void

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(spacing: VPSpace.normal))
        layout {
            Label {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Text("Saved episode").font(.headline)
                    Text(issue == .unavailable ? "The guide couldn’t load." : "Not listed in the guide.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundStyle(VPColor.info)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Button(action: onRefresh) {
                Text("Refresh Guide").fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityHint("Reloads the guide without starting playback.")
            .accessibilityIdentifier("detail.saved-episode.refresh-guide")
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.saved-episode.offline-guide")
    }
}

/// One quiet line under a movie's actions saying what its own version search
/// found (journey J37). Its height is always reserved, so nothing jumps.
enum DetailVersionSearchPolicy {
    static let searching = "Looking for versions…"
    static let noneFound = "No versions found"

    static func line(isSearching: Bool, didSearch: Bool, readiness: SourcePickerReadiness,
                     versionCount: Int, bestReadyQuality: String?) -> String? {
        if isSearching || readiness == .checking { return searching }
        guard didSearch else { return nil }
        if case .ready = readiness { return bestReadyQuality.map { "Ready to play · \($0)" } ?? "Ready to play" }
        if versionCount > 0 {
            return versionCount == 1 ? "1 version found, none ready yet" : "\(versionCount) versions found, none ready yet"
        }
        return noneFound
    }

    /// The title page reports its own search: every version it found, not the Sources sheet's
    /// filters or Find Version text (batch 7: a non-matching Find Version term made the title
    /// page say "No versions found").
    @MainActor static func line(search: TorrentSearchState, isSearching: Bool, didSearch: Bool,
                     filteredReadiness: SourcePickerReadiness) -> String? {
        let all = search.allResultsSnapshot
        let ready = all.filter(\.isInstantPlaybackCandidate)
        let filtering = !search.releaseSearchText.trimmingCharacters(in: .whitespaces).isEmpty || search.pickerFilters.isActive
        let readiness: SourcePickerReadiness
        if !filtering || filteredReadiness == .checking {
            // Nothing narrows the list: the picker's own readiness (it knows blocked rows).
            readiness = filteredReadiness
        } else if filteredReadiness == .checking {
            readiness = .checking
        } else if !ready.isEmpty {
            readiness = .ready(ready.count, checking: false)
        } else if case .ready = filteredReadiness {
            readiness = .none
        } else {
            readiness = filteredReadiness
        }
        let best = ready.map(\.quality).filter { $0 != .unknown }.max { $0.sortOrder < $1.sortOrder }
        return line(isSearching: isSearching, didSearch: didSearch, readiness: readiness,
                    versionCount: all.count, bestReadyQuality: best?.rawValue)
    }
}

struct DetailVersionSearchLine: View {
    let line: String?

    var body: some View {
        // The longest wording reserves the line's height.
        Text(DetailVersionSearchPolicy.searching)
            .font(VPFont.caption)
            .opacity(0)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if let line {
                    Label {
                        Text(line)
                    } icon: {
                        Image(systemName: line.hasPrefix("Ready") ? "bolt.fill" : "magnifyingglass")
                            .foregroundStyle(line.hasPrefix("Ready") ? VPColor.success : VPColor.textSecondary)
                    }
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("detail.versionSearch")
                }
            }
    }
}
