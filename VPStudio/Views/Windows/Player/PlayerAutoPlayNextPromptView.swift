import SwiftUI

enum PlayerNextEpisodeRecoveryAction: Equatable, Sendable {
    case sources
    case downloads

    init?(scope: PlaybackSessionScope, hasPlayerSession: Bool, canBrowseEpisodes: Bool) {
        guard canBrowseEpisodes else { return nil }
        if scope.allowsOnlineFeatures {
            guard hasPlayerSession else { return nil }
            self = .sources
        } else {
            self = .downloads
        }
    }

    var title: String { self == .sources ? "Sources" : "Downloads" }
    var nativeTitle: String { self == .sources ? "Choose Sources" : title }
    var returnToWindowTitle: String { self == .sources ? "Choose Sources in Window" : "Downloads in Window" }
    var accessibilityTitle: String {
        self == .sources ? "Choose sources for next episode" : "Browse downloaded episodes"
    }
    var symbol: String { self == .sources ? "list.bullet" : "internaldrive" }
    var identifier: String { self == .sources ? "choose-sources" : "browse-downloads" }
}

enum PlayerNextEpisodeWindowRecovery {
    enum Outcome: Equatable { case opened, failed, superseded }

    @MainActor
    static func perform(ownsRequest: () -> Bool, isNativeExpanded: () -> Bool, canCollapse: () -> Bool,
                        collapse: () async -> Void, finishRoomDismissal: () async -> Bool,
                        isWindowed: () -> Bool, open: () -> Void) async -> Outcome {
        func isCurrent() -> Bool { !Task.isCancelled && ownsRequest() }
        guard isCurrent() else { return .superseded }
        if isNativeExpanded() {
            guard canCollapse() else { return .failed }
            await collapse()
            guard isCurrent() else { return .superseded }
            guard !isNativeExpanded() else { return .failed }
        }
        let leftRoom = await finishRoomDismissal()
        guard isCurrent() else { return .superseded }
        guard leftRoom, isWindowed() else { return .failed }
        open()
        return .opened
    }
}

struct PlayerNextEpisodeActionState: Equatable, Sendable {
    var sourceID: String
    var episode: PlayerSessionRequest.NextEpisodeCandidate
    var countdown: Int?
    var isResolving: Bool
    var failureMessage: String?
    var canRetry: Bool
    var canChooseSources: Bool
    var canBrowseDownloads = false
    var isCountdownHeld = false
    var canChooseDownloadVersion = false

    var downloadVersionChoice: PlayerSessionRequest.NextEpisodeCandidate? {
        guard canChooseDownloadVersion, episode.downloadCoordinate != nil, failureMessage == nil else { return nil }
        return episode
    }

    var recoveryAction: PlayerNextEpisodeRecoveryAction? {
        guard failureMessage != nil else { return nil }
        if canBrowseDownloads { return .downloads }
        return canChooseSources ? .sources : nil
    }

    var episodeTitle: String {
        let title = episode.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? String(format: "S%02dE%02d", episode.seasonNumber, episode.episodeNumber) : title
    }

    var status: String {
        if isResolving { return episode.openingStatus }
        if let failureMessage { return failureMessage }
        if episode.needsDownloadChoice { return "Choose which downloaded version to play." }
        let availability = episode.savedFile == nil ? "" : "Downloaded · "
        if let countdown {
            if isCountdownHeld { return availability + PlayerAutoPlayNextPromptStylePolicy.heldCountdownMessage }
            let seconds = max(0, countdown)
            return availability + "Playing in \(seconds) \(seconds == 1 ? "second" : "seconds")"
        }
        return availability + PlayerAutoplayNextPolicy.manualPromptMessage
    }
}

enum PlayerAutoPlayNextPromptStylePolicy {
    static let promptMaxWidth: CGFloat = 440
    static let accessibilityMaxWidth: CGFloat = 640
    static let actionHeight: CGFloat = VPSpace.minTapTarget
    static let topInset: CGFloat = 16
    static let horizontalInset: CGFloat = 24
    static let ornamentGap: CGFloat = 10
    static let resolvingStateAnimationDuration: TimeInterval = 0.18
    static let artworkWidth: CGFloat = 112
    static let heldCountdownMessage = "Auto-play paused"

    static func usesPictureFirstDock(position: PlayerControlPreferences.Position, hasOffer: Bool,
                                    supportsWindowOrnaments: Bool) -> Bool {
        position == .belowPicture && hasOffer && supportsWindowOrnaments
    }

    static func usesHorizontalDock(width: CGFloat, accessibility: Bool, hasFailure: Bool) -> Bool {
        !accessibility && !hasFailure && width.isFinite && width >= 620
    }

    static func headline(for next: PlayerSessionRequest.NextEpisodeCandidate) -> String {
        let fallback = "Episode \(next.episodeNumber)"
        guard let title = PlayerEpisodeDisplayPolicy.normalized(next.title) else { return fallback }
        guard let number = PlayerEpisodeDisplayPolicy.label(season: next.seasonNumber, episode: next.episodeNumber)
        else { return title }
        if title == number { return fallback }
        let prefix = number + " - "
        return title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
    }

    static func artworkSources(for next: PlayerSessionRequest.NextEpisodeCandidate, scope: PlaybackSessionScope,
                               backdropPath: String?, posterPath: String? = nil) -> EpisodeLandscapeArtworkSources? {
        guard scope.allowsOnlineFeatures else { return nil }
        let coordinate = EpisodePlaybackCoordinate(season: next.seasonNumber, episode: next.episodeNumber)
        let exact = next.details?.matching(next.episodeId)
        let still = coordinate != nil && exact?.playbackCoordinate == coordinate ? exact?.stillURL : nil
        let backdrop = MediaArtworkURLPolicy.url(for: backdropPath, legacyTMDBSizePath: "w500")
        let poster = MediaArtworkURLPolicy.url(for: posterPath, legacyTMDBSizePath: "w500")
        let sources = EpisodeLandscapeArtworkSources(episodeStillURL: still, seriesBackdropURL: backdrop,
                                                    seriesPosterURL: poster)
        guard sources.still != nil || sources.backdrop != nil || sources.poster != nil else { return nil }
        return sources
    }

    static func showsArtwork(width: CGFloat, height: CGFloat, accessibility: Bool) -> Bool {
        !accessibility && width.isFinite && width >= 380 && height >= 192
    }

    struct Placement: Equatable {
        let topInset: CGFloat
        let maximumHeight: CGFloat
        let maximumWidth: CGFloat
        let isDetached: Bool
    }

    static func placement(container: CGSize, titleChromeHeight: CGFloat?, captionBottomInset: CGFloat,
                          subtitleFontSize: CGFloat, accessibility: Bool, canDetach: Bool) -> Placement {
        let width = container.width.isFinite && container.width > 0 ? container.width : 960
        let height = container.height.isFinite && container.height > 0 ? container.height : 720
        let inset = captionBottomInset.isFinite ? max(0, captionBottomInset) : 0
        let font = subtitleFontSize.isFinite ? max(0, subtitleFontSize) : 24
        let chromeFloor: CGFloat = accessibility ? 124 : 74
        let top = titleChromeHeight.map { max(chromeFloor, $0.isFinite ? $0 : 0) + 8 } ?? topInset
        let available = height - top - inset - max(48, font * 2)
        let minimum: CGFloat = accessibility ? 224 : 154
        let detached = canDetach && available < minimum
        return .init(topInset: top,
                     maximumHeight: detached ? max(minimum, min(height * 0.72, 360)) : max(minimum, available),
                     maximumWidth: min(max(1, width - 2 * horizontalInset), accessibility ? accessibilityMaxWidth : promptMaxWidth),
                     isDetached: detached)
    }

    static func resolvingStateAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeInOut(duration: resolvingStateAnimationDuration)
    }
}

/// Constrain the proposal without making the card (or its ornament) fill the allowance.
private struct PlayerUpNextHeightLimit: Layout {
    let maximumHeight: CGFloat

    private func limited(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard maximumHeight.isFinite else { return proposal }
        let limit = max(0, maximumHeight)
        return ProposedViewSize(width: proposal.width, height: min(proposal.height ?? limit, limit))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(limited(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: limited(proposal))
    }
}

struct PlayerAutoPlayNextPromptView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let nextEpisode: PlayerSessionRequest.NextEpisodeCandidate
    let remainingSeconds: Int
    let isResolving: Bool
    var countdownEnabled = true
    var failureMessage: String? = nil
    var canRetry = true
    var maximumHeight: CGFloat = .infinity
    let onPlayNow: () -> Void
    let onCancel: () -> Void
    var recoveryAction: PlayerNextEpisodeRecoveryAction? = nil
    var onRecover: ((PlayerNextEpisodeRecoveryAction) -> Void)? = nil
    var artwork: EpisodeLandscapeArtworkSources? = nil
    var presentedWidth: CGFloat = PlayerAutoPlayNextPromptStylePolicy.promptMaxWidth
    var hasFinishedEpisode = false
    var isCountdownHeld = false
    var isInTransportDock = false
    @State private var showsDetails = false
    @State private var detailsAction: DetailsAction?

    private enum DetailsAction { case retry, recover(PlayerNextEpisodeRecoveryAction) }

    private var showsCountdown: Bool { countdownEnabled && !nextEpisode.needsDownloadChoice && failureMessage == nil }
    private var showsPrimaryAction: Bool { !isResolving && (failureMessage == nil || canRetry) }
    private var showsRecoveryAction: Bool { !isResolving && failureMessage != nil && recoveryAction != nil && onRecover != nil }
    private var primaryTitle: String {
        if failureMessage != nil { return "Retry" }
        return nextEpisode.needsDownloadChoice ? nextEpisode.nextActionTitle : "Play Next"
    }

    private var episodeTitle: String {
        PlayerAutoPlayNextPromptStylePolicy.headline(for: nextEpisode)
    }

    private var cancelTitle: String { isResolving ? "Cancel Loading" : hasFinishedEpisode ? "Not Now" : "Keep Watching" }
    private var positionLabel: String { "S\(nextEpisode.seasonNumber) · E\(nextEpisode.episodeNumber)" }
    private var guidance: String? {
        if isResolving { return nextEpisode.openingStatus }
        if let failureMessage { return failureMessage }
        if nextEpisode.needsDownloadChoice { return "Choose which downloaded version to play." }
        return showsCountdown ? nil : PlayerAutoplayNextPolicy.manualPromptMessage
    }

    private var heading: String {
        if isResolving { return "Loading" }
        if failureMessage != nil { return "Unavailable" }
        if showsCountdown && isCountdownHeld { return PlayerAutoPlayNextPromptStylePolicy.heldCountdownMessage }
        return "Up Next"
    }

    var body: some View {
        Group {
            if isInTransportDock {
                dockContent
            } else {
                PlayerUpNextHeightLimit(maximumHeight: maximumHeight) {
                    card
                }
            }
        }
        .foregroundStyle(.white)
        .animation(PlayerAutoPlayNextPromptStylePolicy.resolvingStateAnimation(reduceMotion: reduceMotion), value: isResolving)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        .sheet(isPresented: $showsDetails, onDismiss: completeDetailsAction) { detailsSheet }
    }

    private var dockContent: some View {
        let across = PlayerAutoPlayNextPromptStylePolicy.usesHorizontalDock(width: presentedWidth,
            accessibility: dynamicTypeSize.isAccessibilitySize, hasFailure: failureMessage != nil)
        let layout = across ? AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                header
                copy(titleLines: dynamicTypeSize.isAccessibilitySize ? 4 : 2, detailLines: 3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if dynamicTypeSize.isAccessibilitySize {
                FlowLayout(spacing: 8) { labeledActions }
            } else {
                actions
            }
        }
        .padding(.vertical, 4)
        // A container of its own: an identifier on plain layout is given to
        // every element inside it and replaced the buttons' own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.nextEpisode.transportDock")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                if let artwork, !isResolving, failureMessage == nil,
                   PlayerAutoPlayNextPromptStylePolicy.showsArtwork(
                    width: presentedWidth, height: maximumHeight, accessibility: dynamicTypeSize.isAccessibilitySize
                   ) {
                    EpisodeLandscapeArtwork(sources: artwork) {
                        Color.white.opacity(0.06)
                    }
                    .frame(width: PlayerAutoPlayNextPromptStylePolicy.artworkWidth,
                           height: PlayerAutoPlayNextPromptStylePolicy.artworkWidth * 9 / 16)
                    .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip, style: .continuous))
                    .allowsHitTesting(false)
                }
                VStack(alignment: .leading, spacing: 6) {
                    header
                    ViewThatFits(in: .vertical) {
                        copy(titleLines: 3, detailLines: 3)
                        copy(titleLines: 2, detailLines: 1)
                        copy(titleLines: 1, detailLines: 0)
                    }
                }
            }
            actions.layoutPriority(1)
        }
        .padding(14)
        .frame(maxWidth: dynamicTypeSize.isAccessibilitySize
               ? PlayerAutoPlayNextPromptStylePolicy.accessibilityMaxWidth : PlayerAutoPlayNextPromptStylePolicy.promptMaxWidth,
               alignment: .topLeading)
        .background(.black.opacity(0.88), in: RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.card, style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            // Keep the same heading slot when holding the timer so Play Next
            // and Keep Watching never move as a tool opens or closes.
            if showsCountdown && isCountdownHeld {
                ViewThatFits(in: .horizontal) {
                    headerLabels(heading).fixedSize(horizontal: true, vertical: false)
                    headerLabels("On Hold")
                }
            } else {
                headerLabels(heading)
            }
            Spacer(minLength: 0)
            if isResolving || showsCountdown {
                PlayerAutoPlayCountdownRing(
                    progress: PlayerAutoplayNextPolicy.countdownProgress(remainingSeconds: remainingSeconds),
                    remainingSeconds: remainingSeconds, isResolving: isResolving, diameter: 32,
                    isHeld: isCountdownHeld)
            }
        }
    }

    private func headerLabels(_ status: String) -> some View {
        HStack(spacing: 8) {
            Text(status)
                .font(.caption.weight(.semibold))
                .foregroundStyle(failureMessage == nil ? Color.white.opacity(0.78) : Color.orange)
                .lineLimit(1)

            Text(positionLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.68))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Season \(nextEpisode.seasonNumber), episode \(nextEpisode.episodeNumber)")
        }
    }

    private func copy(titleLines: Int, detailLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(episodeTitle).font(.headline.weight(.semibold)).lineLimit(titleLines)
                .accessibilityAddTraits(.isHeader)
            if detailLines > 0, let guidance {
                Text(guidance).font(.caption).foregroundStyle(.white.opacity(0.78)).lineLimit(detailLines)
                    .accessibilityIdentifier(failureMessage != nil ? "player.nextEpisode.error" : "player.nextEpisode.status")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                labeledActions
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 8) {
                compactPrimaryAction(iconOnly: false)
                cancelButton(title: cancelTitle)
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 8) {
                compactPrimaryAction(iconOnly: true)
                cancelButton(title: cancelTitle, iconOnly: true)
            }
        }
    }

    @ViewBuilder
    private var labeledActions: some View {
        if showsPrimaryAction {
            Button(action: onPlayNow) {
                actionLabel(primaryTitle, symbol: nextEpisode.needsDownloadChoice ? nextEpisode.nextActionSymbol : "play.fill", primary: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("player.nextEpisode.play")
        }
        if showsRecoveryAction, let recoveryAction, let onRecover {
            Button { onRecover(recoveryAction) } label: {
                actionLabel(recoveryAction.title, symbol: recoveryAction.symbol)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(recoveryAction.accessibilityTitle)
            .accessibilityIdentifier(recoveryAction == .sources ? "player.nextEpisode.sources" : "player.nextEpisode.downloads")
        }
        if failureMessage != nil {
            Button { showsDetails = true } label: {
                actionLabel("Details", symbol: "info.circle", iconOnly: !isInTransportDock || !dynamicTypeSize.isAccessibilitySize)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Why the next episode couldn’t open")
        }
        cancelButton(title: cancelTitle)
    }

    @ViewBuilder
    private func compactPrimaryAction(iconOnly: Bool) -> some View {
        if !isResolving, failureMessage != nil {
            Button { showsDetails = true } label: {
                actionLabel("Options", symbol: "ellipsis", primary: true, iconOnly: iconOnly)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next Episode Options")
            .accessibilityIdentifier("player.nextEpisode.actions")
        } else if showsPrimaryAction {
            Button(action: onPlayNow) {
                actionLabel(nextEpisode.needsDownloadChoice ? "Versions" : "Play",
                            symbol: nextEpisode.needsDownloadChoice ? nextEpisode.nextActionSymbol : "play.fill",
                            primary: true, iconOnly: iconOnly)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(primaryTitle)
            .accessibilityIdentifier("player.nextEpisode.play")
        }
    }

    private func cancelButton(title: String, iconOnly: Bool = false) -> some View {
        Button(action: onCancel) {
            actionLabel(title, symbol: "xmark", iconOnly: iconOnly)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isResolving ? "Cancel loading next episode"
                            : hasFinishedEpisode ? "Dismiss Up Next" : "Keep watching this episode")
        .accessibilityIdentifier("player.nextEpisode.cancel")
    }

    private func actionLabel(_ title: String, symbol: String, primary: Bool = false, iconOnly: Bool = false) -> some View {
        HStack(spacing: 6) {
            if iconOnly {
                Image(systemName: symbol).font(.system(size: 19, weight: .semibold)).accessibilityHidden(true)
            } else {
                Text(title).font(.caption.weight(.semibold)).fixedSize()
            }
        }
        .padding(.horizontal, iconOnly ? 0 : 14)
        .frame(minWidth: PlayerAutoPlayNextPromptStylePolicy.actionHeight,
               minHeight: PlayerAutoPlayNextPromptStylePolicy.actionHeight)
        .foregroundStyle(primary ? .black : .white)
        .background(primary ? Color.white : Color.white.opacity(0.13), in: VPPillShape())
        .contentShape(VPPillShape())
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private var detailsSheet: some View {
        NavigationStack {
            ScrollView {
                PlayerUpNextRecoveryContent(title: episodeTitle, season: nextEpisode.seasonNumber,
                    episode: nextEpisode.episodeNumber, message: failureMessage, canRetry: showsPrimaryAction,
                    recovery: showsRecoveryAction ? recoveryAction : nil,
                    onRetry: { detailsAction = .retry; showsDetails = false },
                    onRecover: { detailsAction = .recover($0); showsDetails = false })
                    .padding(24)
            }
            .navigationTitle("Up Next")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { showsDetails = false }.buttonStyle(VPBarButtonStyle(isText: true))
                }
            }
        }
        .frame(minWidth: 360, idealWidth: 520, minHeight: 300, idealHeight: 420)
    }

    private func completeDetailsAction() {
        let action = detailsAction
        detailsAction = nil
        guard !isResolving, failureMessage != nil, let action else { return }
        switch action {
        case .retry:
            if showsPrimaryAction { onPlayNow() }
        case .recover(let recovery):
            if showsRecoveryAction, recoveryAction == recovery { onRecover?(recovery) }
        }
    }

    private var accessibilityLabel: String {
        if isResolving { return "Loading \(episodeTitle)" }
        if let failureMessage { return "Up next, \(episodeTitle). \(failureMessage)" }
        let title = episodeTitle + (nextEpisode.savedFile == nil ? "" : ", downloaded")
        if nextEpisode.needsDownloadChoice { return "Up next, \(title). Choose a downloaded version." }
        if !showsCountdown { return "Up next, \(title). Play when you’re ready." }
        if isCountdownHeld { return "Up next, \(title). \(PlayerAutoPlayNextPromptStylePolicy.heldCountdownMessage)." }
        return "Up next, \(title), auto-playing in \(remainingSeconds) seconds"
    }
}

struct PlayerUpNextRecoveryContent: View {
    let title: String
    let season: Int
    let episode: Int
    let message: String?
    let canRetry: Bool
    let recovery: PlayerNextEpisodeRecoveryAction?
    let onRetry: () -> Void
    let onRecover: (PlayerNextEpisodeRecoveryAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text("Season \(season), Episode \(episode)").foregroundStyle(.secondary)
            if let message {
                Text(message).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("player.nextEpisode.recoveryExplanation")
            }
            if canRetry {
                Button(action: onRetry) {
                    Text("Retry").frame(minHeight: PlayerAutoPlayNextPromptStylePolicy.actionHeight)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("player.nextEpisode.play")
            }
            if let recovery {
                Button { onRecover(recovery) } label: {
                    Label(recovery.title, systemImage: recovery.symbol)
                        .frame(minHeight: PlayerAutoPlayNextPromptStylePolicy.actionHeight)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(recovery.accessibilityTitle)
                .accessibilityIdentifier(recovery == .sources ? "player.nextEpisode.sources" : "player.nextEpisode.downloads")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PlayerAutoPlayCountdownRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let progress: Double
    let remainingSeconds: Int
    let isResolving: Bool
    var diameter: CGFloat = 64
    var isHeld = false
    private var strokeWidth: CGFloat { diameter < 48 ? 2.5 : 5 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(.white.opacity(0.16), lineWidth: strokeWidth)

            Circle()
                .trim(from: 0, to: CGFloat(progress))
                .stroke(
                    .white,
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            if isResolving || isHeld {
                Image(systemName: isResolving ? "hourglass" : "pause.fill")
                    .font(.system(size: diameter < 48 ? 14 : 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .transition(.opacity)
            } else {
                Text("\(remainingSeconds)")
                    .font(.system(size: diameter < 48 ? 14 : 18, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .transition(.opacity)
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(
            PlayerAutoPlayNextPromptStylePolicy.resolvingStateAnimation(reduceMotion: reduceMotion),
            value: isResolving
        )
        .accessibilityHidden(true)
    }
}
