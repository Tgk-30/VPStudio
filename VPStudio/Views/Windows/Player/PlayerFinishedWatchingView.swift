import SwiftUI

enum PlayerFinishedDownloadCheckPhase: Equatable {
    case ready, checking, noDownload, failed

    var message: String? {
        switch self {
        case .ready: nil
        case .checking: "Checking saved episodes…"
        case .noDownload: "No next episode found in Downloads."
        case .failed: "Couldn’t check your downloads."
        }
    }
}

enum PlayerFinishedWatchingPolicy {
    static func shouldShow(hasPlayedOnce: Bool, hasPlaybackEnded: Bool,
                           playbackState: PlayerPlaybackState, showsWindowedChrome: Bool,
                           isTransitioning: Bool, isClosing: Bool, hasResumePrompt: Bool,
                           hasNextEpisodePrompt: Bool, isResolvingNextEpisode: Bool) -> Bool {
        hasPlayedOnce && hasPlaybackEnded && playbackState == .playing
            && showsWindowedChrome && !isTransitioning && !isClosing && !hasResumePrompt
            && !hasNextEpisodePrompt && !isResolvingNextEpisode
    }

    static func usesDock(visible: Bool, dock: PlayerChromeLayoutPolicy.DockPresentation) -> Bool {
        visible && dock == .belowPicture
    }

    static func bottomInset(deckHeight: CGFloat, dockPadding: CGFloat) -> CGFloat {
        let deck = deckHeight.isFinite && deckHeight > 0 ? deckHeight : 120
        let padding = dockPadding.isFinite ? max(0, dockPadding) : 16
        return deck + padding + 16
    }

    struct Placement: Equatable {
        let topInset: CGFloat
        let bottomInset: CGFloat
        let maximumHeight: CGFloat
        let width: CGFloat
        let isDetached: Bool
    }

    static func placement(container: CGSize, titleChromeHeight: CGFloat,
                          deckHeight: CGFloat, dockPadding: CGFloat, reservesOverlayDock: Bool,
                          accessibility: Bool, canDetach: Bool) -> Placement {
        let height = container.height.isFinite && container.height > 0 ? container.height : 540
        let width = container.width.isFinite && container.width > 0 ? container.width : 640
        let titleReserve = titleChromeHeight.isFinite ? titleChromeHeight + 8 : 0
        let top = max(accessibility ? 124 : 80, titleReserve)
        let bottom = reservesOverlayDock ? bottomInset(deckHeight: deckHeight, dockPadding: dockPadding) : 16
        let available = max(1, height - top - bottom)
        let detached = canDetach && available < (accessibility ? 300 : 208)
        guard !detached else {
            return Placement(topInset: top, bottomInset: bottom, maximumHeight: accessibility ? 400 : 300,
                             width: min(620, max(1, width - 48)), isDetached: true)
        }
        // Inside the window at every size (acceptance Turn X): when the space between the
        // title and the dock is too short for the card, the card takes room from the top.
        let minimum = min(accessibility ? 140 : 120, max(1, height - bottom - 16))
        let resolvedTop = available >= minimum ? top : max(16, height - bottom - minimum)
        return Placement(topInset: resolvedTop, bottomInset: bottom, maximumHeight: max(available, minimum),
                         width: min(620, max(1, width - 48)), isDetached: false)
    }
}

/// Keep the finished state in the existing Picture First transport, without a
/// second Replay button or a card over the last frame.
struct PlayerFinishedWatchingDockHeader: View {
    let title: String
    let episodeTitle: String?
    let onClose: () -> Void
    var onBrowseEpisodes: (() -> Void)? = nil
    var isLookingForNext = false
    var onRetryNextLookup: (() -> Void)? = nil
    var usesNextEpisodeAction = false
    var downloadCheck: PlayerFinishedDownloadCheckPhase? = nil
    var onCheckDownloads: (() -> Void)? = nil
    /// Journey J36: the title page's own More Like This, and the way back to it.
    var moreLikeThis: [MediaPreview] = []
    /// False when the film wasn't started from its title page: closing lands wherever it was
    /// started (Home, Library), so only Close is offered, not "Back to title" (journey J67).
    var returnsToTitle = true
    var onOpenTitle: (MediaPreview) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if dynamicTypeSize.isAccessibilitySize {
                metadata
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                HStack(alignment: .center, spacing: 16) {
                    metadata.frame(maxWidth: .infinity, alignment: .leading)
                    actions
                }
            }
            PlayerFinishedWatchingLookupStatus(isLookingForNext: isLookingForNext, onRetry: onRetryNextLookup,
                downloadCheck: downloadCheck, onCheckDownloads: onCheckDownloads)
            PlayerFinishedMoreLikeThis(titles: moreLikeThis, onOpen: onOpenTitle)
        }
        .foregroundStyle(.white)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Finished watching")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
            Text(title)
                .font(.headline)
                .lineLimit(2)
            if let episodeTitle, episodeTitle != title {
                Text(episodeTitle)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("player.finishedWatching")
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            actionRow.labelStyle(.titleAndIcon).fixedSize(horizontal: true, vertical: false)
            actionRow.labelStyle(.titleOnly).fixedSize(horizontal: true, vertical: false)
            actionRow.labelStyle(.iconOnly)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            if let onBrowseEpisodes {
                Button(action: onBrowseEpisodes) {
                    Label(usesNextEpisodeAction ? "Next Episode" : "Episodes",
                          systemImage: usesNextEpisodeAction ? "forward.end.fill" : "list.bullet.rectangle")
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                }
                .accessibilityIdentifier(usesNextEpisodeAction ? "player.finishedWatching.yawfNext" : "player.finishedWatching.episodes")
            }
            if returnsToTitle { PlayerFinishedBackToTitleButton(action: onClose) }
            Button(action: onClose) {
                Label("Close", systemImage: "xmark")
                    .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close player")
            .accessibilityHint("Returns to browsing")
            .accessibilityIdentifier("player.finishedWatching.close")
        }
        .buttonStyle(.bordered)
    }
}

private struct PlayerFinishedWatchingLookupStatus: View {
    let isLookingForNext: Bool
    let onRetry: (() -> Void)?
    let downloadCheck: PlayerFinishedDownloadCheckPhase?
    let onCheckDownloads: (() -> Void)?

    var body: some View {
        if isLookingForNext {
            Label("Looking for the next episode…", systemImage: "list.bullet.rectangle")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
        } else if let onRetry {
            Button(action: onRetry) {
                Label("Retry next episode", systemImage: "arrow.clockwise")
                    .frame(minHeight: VPSpace.minTapTarget)
            }
            .accessibilityHint("Looks up the next episode again")
            .accessibilityIdentifier("player.finishedWatching.retryNextLookup")
        } else if let downloadCheck, let onCheckDownloads {
            VStack(alignment: .leading, spacing: 4) {
                if let message = downloadCheck.message {
                    Text(message).font(.subheadline).foregroundStyle(.white.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(action: onCheckDownloads) {
                    Label("Check Downloads", systemImage: "arrow.clockwise")
                        .frame(minHeight: VPSpace.minTapTarget)
                }
                .disabled(downloadCheck == .checking)
                .accessibilityHint("Looks for the next episode on this device without starting playback.")
                .accessibilityIdentifier("player.finishedWatching.checkDownloads")
            }
        }
    }
}

/// Keep the next action available even when there isn't room for the full credits card.
/// The transport underneath still lets the viewer scrub back into the picture.
struct PlayerFinishedWatchingView: View {
    let title: String
    let episodeTitle: String?
    let posterURL: URL?
    let maximumHeight: CGFloat
    let onReplay: () -> Void
    let onClose: () -> Void
    var onBrowseEpisodes: (() -> Void)? = nil
    var isLookingForNext = false
    var onRetryNextLookup: (() -> Void)? = nil
    var usesNextEpisodeAction = false
    var downloadCheck: PlayerFinishedDownloadCheckPhase? = nil
    var onCheckDownloads: (() -> Void)? = nil
    var moreLikeThis: [MediaPreview] = []
    /// False when the film wasn't started from its title page: closing lands wherever it was
    /// started (Home, Library), so only Close is offered, not "Back to title" (journey J67).
    var returnsToTitle = true
    var onOpenTitle: (MediaPreview) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ViewThatFits(in: .vertical) {
            card {
                metadata(showsPoster: true, compact: false)
                lookupStatus
                PlayerFinishedMoreLikeThis(titles: moreLikeThis, compact: dynamicTypeSize.isAccessibilitySize, onOpen: onOpenTitle)
                actions
            }
            card(spacing: 8, padding: 14) {
                metadata(showsPoster: false, compact: true)
                lookupStatus
                PlayerFinishedMoreLikeThis(titles: moreLikeThis, compact: true, onOpen: onOpenTitle)
                actions
            }
            AnyView(scrollingCard)
        }
        .frame(maxWidth: 620, maxHeight: maximumHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.finishedWatching")
    }

    /// Under this height the buttons as symbols stand beside what scrolls: beneath it they left a
    /// strip less than one row high (the dock over the picture in a small window).
    static let actionsBesideHeight: CGFloat = 200

    /// A long title, a status or More Like This must not send the buttons offscreen: those scroll.
    private var scrollingCard: some View {
        let beside = maximumHeight < Self.actionsBesideHeight
        let layout = beside ? AnyLayout(HStackLayout(alignment: .center, spacing: 14))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return card(spacing: 8, padding: 14) {
            layout {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        metadata(showsPoster: false, compact: false)
                        lookupStatus
                        PlayerFinishedMoreLikeThis(titles: moreLikeThis, compact: true, onOpen: onOpenTitle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                if beside {
                    actionRow.labelStyle(.iconOnly).fixedSize()
                } else {
                    actions.layoutPriority(1)
                }
            }
        }
    }

    private func metadata(showsPoster: Bool, compact: Bool) -> some View {
        HStack(alignment: .center, spacing: 16) {
            if showsPoster, let posterURL, !dynamicTypeSize.isAccessibilitySize {
                SecureAsyncArtworkImage(url: posterURL, maximumPixelSize: 256) { phase in
                    switch phase {
                    case .empty:
                        ProgressView().controlSize(.small)
                            .frame(width: 64, height: 96)
                            .accessibilityLabel("Loading poster")
                    case .success(let image):
                        image.resizable().scaledToFit()
                            .frame(width: 64, height: 96)
                            .clipShape(RoundedRectangle(cornerRadius: VPRadius.tag, style: .continuous))
                            .accessibilityHidden(true)
                    case .failure:
                        EmptyView()
                    @unknown default:
                        EmptyView()
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Finished watching")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                Text(title)
                    .font((compact ? Font.headline : .title2).weight(.semibold))
                    .lineLimit(compact ? 1 : nil)
                if let episodeTitle {
                    Text(episodeTitle)
                        .font(.subheadline)
                        .lineLimit(compact ? 1 : nil)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var lookupStatus: some View {
        PlayerFinishedWatchingLookupStatus(isLookingForNext: isLookingForNext, onRetry: onRetryNextLookup,
            downloadCheck: downloadCheck, onCheckDownloads: onCheckDownloads)
    }

    private var actions: some View {
        VPDeferredSection { AnyView(self.actionChoices) }
    }

    private var actionChoices: some View {
        ViewThatFits(in: .horizontal) {
            actionRow.labelStyle(.titleAndIcon)
                .fixedSize(horizontal: true, vertical: false)
            actionRow.labelStyle(.titleOnly)
                .fixedSize(horizontal: true, vertical: false)
            actionRow.labelStyle(.iconOnly)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            Button(action: onReplay) {
                actionLabel("Replay", symbol: "arrow.counterclockwise")
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .background(.white, in: VPPillShape())
            }
            .buttonStyle(.plain)
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            .accessibilityIdentifier("player.finishedWatching.replay")

            if let onBrowseEpisodes {
                Button(action: onBrowseEpisodes) {
                    actionLabel(usesNextEpisodeAction ? "Next Episode" : "Episodes",
                                symbol: usesNextEpisodeAction ? "forward.end.fill" : "list.bullet.rectangle")
                }
                .accessibilityIdentifier(usesNextEpisodeAction ? "player.finishedWatching.yawfNext" : "player.finishedWatching.episodes")
            }

            if returnsToTitle { PlayerFinishedBackToTitleButton(action: onClose) }
            Button(action: onClose) {
                actionLabel("Close", symbol: "xmark")
            }
            .accessibilityLabel("Close player")
            .accessibilityHint("Returns to browsing")
            .accessibilityIdentifier("player.finishedWatching.close")
        }
        .buttonStyle(.bordered)
    }

    private func actionLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .fixedSize()
            .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
    }

    private func card<Content: View>(spacing: CGFloat = 14, padding: CGFloat = 20,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing, content: content)
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background {
            RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous)
                        .fill(.black.opacity(0.80))
                }
        }
    }
}

/// "Back to title" is today's Close, said as where it goes (journey J36).
struct PlayerFinishedBackToTitleButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Back to title", systemImage: "chevron.backward")
                .fixedSize()
                .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
        }
        .accessibilityHint("Closes the player and returns to the title page.")
        .accessibilityIdentifier("player.finishedWatching.backToTitle")
    }
}

/// Up to three of the title page's own More Like This, as whole 2:3 posters across the dock's
/// width, titles on up to two whole lines (journey J36, J45). No autoplay, no countdown.
struct PlayerFinishedMoreLikeThis: View {
    static let posterSize = CGSize(width: 96, height: 144)
    static let compactPosterSize = CGSize(width: 40, height: 60)
    let titles: [MediaPreview]
    /// Over the picture there is seldom room for posters above the dock: each title is one 60 pt
    /// row with a small poster, three across, or one under another at the largest text sizes.
    var compact = false
    let onOpen: (MediaPreview) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: compact ? 4 : 8) {
                Text("More Like This")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .accessibilityAddTraits(.isHeader)
                titlesLayout {
                    ForEach(titles.prefix(PlayerMoreLikeThis.limit)) { title in
                        Button { onOpen(title) } label: {
                            titleLayout {
                                SecureAsyncArtworkImage(url: title.posterURL, maximumPixelSize: 384) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFill()
                                    } else {
                                        Color.white.opacity(0.08)
                                            .overlay { Image(systemName: "film").foregroundStyle(.white.opacity(0.5)) }
                                    }
                                }
                                .frame(width: poster.width, height: poster.height)
                                .clipShape(RoundedRectangle(cornerRadius: compact ? VPRadius.tag : VPRadius.chip, style: .continuous))
                                Text(title.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        #if os(visionOS)
                        .hoverEffect(.highlight)
                        #endif
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel(title.title)
                        .accessibilityHint("Closes the player and opens this title.")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var poster: CGSize { compact ? Self.compactPosterSize : Self.posterSize }
    private var titlesLayout: AnyLayout {
        compact && dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
    }
    private var titleLayout: AnyLayout {
        compact ? AnyLayout(HStackLayout(alignment: .center, spacing: 10))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
    }
}
