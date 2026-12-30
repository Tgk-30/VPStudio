import SwiftUI

enum PlayerStartupFailureOverlayPolicy {
    static let maxWidth: CGFloat = 420
    static let roomyMaxWidth: CGFloat = 608
    static let windowMargin: CGFloat = 10
    static let recoveryVerticalPadding: CGFloat = 12
    static var cornerRadius: CGFloat { VPRadius.card }
    static let horizontalPadding: CGFloat = 24
    static let verticalPadding: CGFloat = 20
    static let messageLineLimit = 4
    static let failurePreviewLineLimit = 2
    static let backgroundOpacity = 0.86
    static let closeTarget = VPSpace.minTapTarget
}

enum PlayerStartupStateOverlayPolicy {
    enum PrimaryRecovery: Equatable { case restart, nextSource, chooseSource, retry, none }

    static func primaryRecovery(prefersAlternateSource: Bool, canRestart: Bool,
                                hasNextStream: Bool, canChooseSource: Bool, canRetry: Bool = true) -> PrimaryRecovery {
        if !canRetry {
            if hasNextStream { return .nextSource }
            return canChooseSource ? .chooseSource : .none
        }
        if canRestart {
            if prefersAlternateSource {
                if canChooseSource { return .chooseSource }
                if hasNextStream { return .nextSource }
            }
            return .restart
        }
        if prefersAlternateSource {
            if hasNextStream { return .nextSource }
            if canChooseSource { return .chooseSource }
        }
        return .retry
    }

    static func secondaryRecovery(beside primary: PrimaryRecovery, canRestart: Bool,
                                  hasNextStream: Bool, canRetry: Bool) -> PrimaryRecovery {
        switch primary {
        case .nextSource, .chooseSource: canRetry ? (canRestart ? .restart : .retry) : .none
        case .retry: hasNextStream ? .nextSource : .none
        case .restart, .none: .none
        }
    }

    static func isLoading(for playbackState: PlayerPlaybackState, hasPlayedOnce: Bool, isPlaybackRequested: Bool,
                          isPreparingPausedSource: Bool = false) -> Bool {
        playbackState != .failed && playbackState != .playing && !hasPlayedOnce
            && (isPlaybackRequested || isPreparingPausedSource)
    }

    static func isVisible(for playbackState: PlayerPlaybackState, hasPlayedOnce: Bool, isPlaybackRequested: Bool,
                          isPreparingPausedSource: Bool = false) -> Bool {
        playbackState == .failed || isLoading(for: playbackState, hasPlayedOnce: hasPlayedOnce,
            isPlaybackRequested: isPlaybackRequested, isPreparingPausedSource: isPreparingPausedSource)
    }
}

struct PlayerStartupRecoveryScope: Equatable {
    let sourceID: String
    let episodeID: String?
    let sourceRevision: UUID
    let dataGeneration: UInt64
}

struct PlayerStartupRecoveryGate {
    struct Check: Equatable {
        let id: UUID
        let scope: PlayerStartupRecoveryScope
        let roomRevision: UInt64?
        let automaticOpening: Bool
    }
    private(set) var pending: Check?

    func admitsAction(from rendered: PlayerStartupRecoveryScope?, in current: PlayerStartupRecoveryScope?) -> Bool {
        guard let rendered else { return false }
        return rendered == current && pending?.scope != rendered
    }

    mutating func begin(_ id: UUID, in scope: PlayerStartupRecoveryScope, roomRevision: UInt64? = nil) -> Bool {
        guard pending == nil else { return false }
        pending = .init(id: id, scope: scope, roomRevision: roomRevision, automaticOpening: false)
        return true
    }

    // Failure clears the failed transport's Play flag on the next view update.
    // Claim the opening once; explicit Pause, Cancel and Close retire this ID.
    mutating func beginOpening(_ id: UUID, in scope: PlayerStartupRecoveryScope,
                               requested: Bool, hasProgress: Bool, position: TimeInterval?) -> Bool {
        guard pending == nil, requested, !hasProgress, position == 0 else { return false }
        pending = .init(id: id, scope: scope, roomRevision: nil, automaticOpening: true)
        return true
    }

    func owns(_ id: UUID, in scope: PlayerStartupRecoveryScope?) -> Bool {
        pending?.id == id && pending?.scope == scope
    }

    func owns(_ id: UUID, in scope: PlayerStartupRecoveryScope?, currentRoomRevision: UInt64?) -> Bool {
        owns(id, in: scope) && (pending?.roomRevision == nil || pending?.roomRevision == currentRoomRevision)
    }

    @discardableResult
    mutating func retire(_ id: UUID? = nil) -> Check? {
        guard let pending, id == nil || pending.id == id else { return nil }
        self.pending = nil
        return pending
    }
}

#if os(visionOS)
struct ImmersiveStartupRecovery: Equatable {
    struct Owner: Equatable {
        let failure: PlayerStartupRecoveryScope
        let roomRevision: UInt64
    }

    enum Action: Equatable {
        case nextSource, retry, cancelCheck(UUID), exitRoom
    }

    struct Request: Equatable {
        let owner: Owner
        let action: Action
    }

    let owner: Owner
    let title: String
    let message: String
    let canCheckNextSource: Bool
    let canRetry: Bool
    let checkingID: UUID?

    func request(_ action: Action) -> Request { .init(owner: owner, action: action) }

    func admits(_ request: Request) -> Bool {
        guard request.owner == owner else { return false }
        switch request.action {
        case .nextSource: return checkingID == nil && canCheckNextSource
        case .retry: return checkingID == nil && canRetry
        case .cancelCheck(let id): return checkingID == id
        case .exitRoom: return true
        }
    }
}
#endif

/// Opening is the first point at which a viewer can confirm what a Play
/// or Next action chose. Never substitute the source or a transfer name.
struct PlayerOpeningIdentity: Equatable {
    let title: String
    let episode: String?
    let number: String?
    var compactTitle: String { number.map { "\($0) · \(title)" } ?? title }

    init?(scope: PlaybackSessionScope, mediaTitle: String?, fileName: String,
          episodeID: String?, episodeTitle: String?, details: PlayerEpisodeDetails?) {
        guard scope.tracksLocalViewing, fileName.utf8.count <= 2_048 else { return nil }
        let sourceName = PlayerMetadataTextPolicy.text(fileName, limit: 240)
        func displayText(_ text: String?) -> String? {
            guard let text, text.utf8.count <= 2_048,
                  let label = PlayerMetadataTextPolicy.text(text, limit: 240),
                  sourceName?.caseInsensitiveCompare(label) != .orderedSame,
                  !label.lowercased().hasPrefix("magnet:"), !label.lowercased().hasPrefix("file:"),
                  !label.contains("://"), !label.hasPrefix("/"), !label.contains("\\") else { return nil }
            return label
        }
        guard let title = displayText(mediaTitle) else { return nil }
        self.title = title
        guard let episodeID, !episodeID.isEmpty else { episode = nil; number = nil; return }

        let coordinate = details?.matching(episodeID)?.playbackCoordinate ?? EpisodePlaybackCoordinate(episodeID: episodeID)
        var name = displayText(episodeTitle)
        // Episode.displayTitle already carries a coordinate; a handoff may
        // instead give us just a name, or still hold the previous label.
        var resolved = coordinate
        if let label = name, let first = label.split(separator: " ", maxSplits: 1).first,
           first.first?.lowercased() == "s", !first.contains("-"), !first.contains("_"),
           let prefix = EpisodePlaybackCoordinate(episodeID: String(first)) {
            resolved = coordinate ?? prefix
            let rest = String(label.dropFirst(first.count).drop(while: { " -–—·".contains($0) }))
            name = prefix == resolved ? displayText(rest) : nil
        }
        if name == title { name = nil }
        number = resolved.map { "S\($0.season) E\($0.episode)" }
        if let number {
            episode = name.map { "\(number)  ·  \($0)" } ?? number
        } else {
            episode = name
        }
    }
}

/// The opening slate's close button inset; the Expand control sits in the
/// window's top-right corner at the same inset while a video opens (journey J28).
enum PlayerOpeningCorner {
    static let trailingInset: CGFloat = 24
    static let edgeInset: CGFloat = 16
}

struct PlayerOpeningCornerPlacement: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.trailing, PlayerOpeningCorner.trailingInset)
            .padding(.top, PlayerOpeningCorner.edgeInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    }
}

private struct PlayerOpeningSlate<Close: View>: View {
    let identity: PlayerOpeningIdentity
    let status: String
    @ViewBuilder let close: () -> Close

    var body: some View {
        ViewThatFits(in: .vertical) {
            copy(compact: false)
            copy(compact: true)
            shortWindowCopy
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .allowsHitTesting(false)
        .overlay(alignment: .bottomTrailing) { close() }
        .padding(.horizontal, PlayerOpeningCorner.trailingInset)
        .padding(.bottom, PlayerOpeningCorner.edgeInset)
        .padding(.top, 8)
        .background {
            LinearGradient(colors: [.black.opacity(0.6), .black.opacity(0.92)], startPoint: .top, endPoint: .bottom)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 88)
                        .offset(y: -88)
                }
                .allowsHitTesting(false)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .clipped()
    }

    private func copy(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            Text(identity.title)
                .font(compact ? .headline : .largeTitle.weight(.semibold))
                .lineLimit(compact ? 1 : 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("player.opening.title")
            if let episode = identity.episode {
                Text(episode)
                    .font(.body.weight(.medium))
                    .lineLimit(compact ? 1 : 2)
                    .accessibilityIdentifier("player.opening.episode")
            }
            progress
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var shortWindowCopy: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(identity.compactTitle)
                .font(.headline)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("player.opening.title")
            progress
        }
    }

    private var progress: some View {
        HStack(spacing: 10) {
            VPQuietLoadingRing(diameter: 16)
                .accessibilityHidden(true)
            Text(status)
                .font(.subheadline)
                .lineLimit(4)
                .accessibilityIdentifier("player.opening.status")
        }
        .frame(minHeight: PlayerStartupFailureOverlayPolicy.closeTarget, alignment: .leading)
        .padding(.trailing, PlayerStartupFailureOverlayPolicy.closeTarget + 12)
        .foregroundStyle(.white.opacity(0.86))
    }
}

struct PlayerStartupStateOverlayView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let playbackState: PlayerPlaybackState
    let title: String
    let message: String?
    let hasPlayedOnce: Bool
    var isPlaybackRequested: Bool = true
    var isPreparingPausedSource = false
    let hasNextStream: Bool
    var nextVersionSummary: String? = nil
    let onRetry: () -> Void
    let onTryNextStream: () -> Void
    var onClose: (() -> Void)? = nil
    var onShowDetails: (() -> Void)? = nil
    var onFindSources: (() -> Void)? = nil
    var onChooseSources: (() -> Void)? = nil
    var detailsIncludePlaybackSettings = false
    var onPlayFromBeginning: (() -> Void)? = nil
    var startsAtAuthoredEpisode = false
    var prefersAlternateSource = false
    var refusedMode: PlayerPlaybackMode? = nil
    var isSourceRemoved = false
    var onCancelSourceCheck: (() -> Void)? = nil
    var checkingOpeningAlternative = false
    var keepsPausedOnRetry = false
    var openingIdentity: PlayerOpeningIdentity? = nil
    var recoveryIdentity: PlayerOpeningIdentity? = nil

    private var canRetry: Bool { !isSourceRemoved && refusedMode == nil }

    private var primaryRecovery: PlayerStartupStateOverlayPolicy.PrimaryRecovery {
        // Another copy can retain a saved time, but cannot carry over a
        // rejected bookmark in a file with multiple authored episodes.
        let canPreserveSavedTime = onPlayFromBeginning != nil && !startsAtAuthoredEpisode
        return PlayerStartupStateOverlayPolicy.primaryRecovery(
            prefersAlternateSource: onPlayFromBeginning != nil ? canPreserveSavedTime : prefersAlternateSource,
            canRestart: onPlayFromBeginning != nil, hasNextStream: hasNextStream,
            canChooseSource: onChooseSources != nil || onFindSources != nil, canRetry: canRetry)
    }

    private var secondaryRecovery: PlayerStartupStateOverlayPolicy.PrimaryRecovery {
        PlayerStartupStateOverlayPolicy.secondaryRecovery(beside: primaryRecovery,
            canRestart: onPlayFromBeginning != nil, hasNextStream: hasNextStream, canRetry: canRetry)
    }

    private var offersAdditionalSources: Bool {
        primaryRecovery != .chooseSource && (onChooseSources != nil || onFindSources != nil)
    }

    // Keep the full technical reason in Details. A queued version still
    // needs validation, so never promise a working link or an identical cut.
    var recoveryExplanation: String? {
        guard playbackState == .failed, onShowDetails != nil, onPlayFromBeginning == nil,
              refusedMode == nil, prefersAlternateSource else { return message }
        switch primaryRecovery {
        case .nextSource:
            guard let nextVersionSummary, !nextVersionSummary.isEmpty else {
                return "Another version is available to try."
            }
            return "Next version: \(nextVersionSummary)"
        case .chooseSource:
            return onChooseSources != nil
                ? "Choose a different version to keep using this player."
                : "Look for another version that works with this player."
        default: return message
        }
    }

    private var recoveryTitle: String {
        if playbackState == .failed, prefersAlternateSource, refusedMode == nil, onPlayFromBeginning == nil {
            return "This version won’t play"
        }
        return title
    }

    private var isLoading: Bool {
        PlayerStartupStateOverlayPolicy.isLoading(for: playbackState, hasPlayedOnce: hasPlayedOnce,
            isPlaybackRequested: isPlaybackRequested, isPreparingPausedSource: isPreparingPausedSource)
    }

    var body: some View {
        overlayContent
    }

    @ViewBuilder
    private var overlayContent: some View {
        if playbackState == .failed {
            if let onCancelSourceCheck {
                sourceCheckOverlay(cancel: onCancelSourceCheck).transition(.opacity)
            } else {
                VPDeferredSection { AnyView(self.failureOverlay) }
                    .transition(.opacity)
            }
        } else if isLoading {
            if let openingIdentity {
                PlayerOpeningSlate(identity: openingIdentity, status: openingStatus) { closeButton }
                    .transition(.opacity)
            } else {
                loadingOverlay.transition(.opacity)
            }
        }
    }

    private func sourceCheckOverlay(cancel: @escaping () -> Void) -> some View {
        ViewThatFits(in: .vertical) {
            sourceCheckCard(compact: false, cancel: cancel)
                .fixedSize(horizontal: false, vertical: true)
            sourceCheckCard(compact: true, cancel: cancel)
        }
        .padding(PlayerStartupFailureOverlayPolicy.windowMargin)
    }

    private func sourceCheckCard(compact: Bool, cancel: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VPQuietLoadingRing(diameter: 20)
                    .frame(width: 24, height: PlayerStartupFailureOverlayPolicy.closeTarget)
                VStack(alignment: .leading, spacing: 6) {
                    Text(checkingOpeningAlternative ? "Trying another copy…" : "Checking next source…")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if !compact {
                        if checkingOpeningAlternative {
                            if let recoveryIdentity { messageText(recoveryIdentity.compactTitle, lineLimit: 2) }
                        } else {
                            messageText("Your saved position stays unchanged.", lineLimit: nil)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                closeButton
            }
            Button(action: cancel) {
                Label("Cancel Check", systemImage: "xmark")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .accessibilityHint("Returns to recovery without closing the video or changing your saved position.")
            .accessibilityIdentifier("player.startup.cancelSourceCheck")
        }
        .modifier(PlayerStartupCardSurface(maxWidth: dynamicTypeSize.isAccessibilitySize
            ? PlayerStartupFailureOverlayPolicy.roomyMaxWidth : PlayerStartupFailureOverlayPolicy.maxWidth,
            verticalPadding: compact ? PlayerStartupFailureOverlayPolicy.recoveryVerticalPadding
                : PlayerStartupFailureOverlayPolicy.verticalPadding))
    }

    private var failureOverlay: some View {
        // Measure full-height content first. A compressed VStack can otherwise
        // claim to fit while its fixed-size labels paint over recovery buttons.
        ViewThatFits(in: .vertical) {
            failureCard(width: PlayerStartupFailureOverlayPolicy.maxWidth)
                .fixedSize(horizontal: false, vertical: true)
            failureCard(width: PlayerStartupFailureOverlayPolicy.roomyMaxWidth)
                .fixedSize(horizontal: false, vertical: true)
            if let refusedMode {
                compactEngineRefusal(mode: refusedMode)
                    .fixedSize(horizontal: false, vertical: true)
            }
            compactFailureCard(scrollsMessage: false)
                .fixedSize(horizontal: false, vertical: true)
            compactFailureCard(scrollsMessage: true)
        }
        .padding(PlayerStartupFailureOverlayPolicy.windowMargin)
    }

    private func compactFailureCard(scrollsMessage: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Text(refusedMode.map { "\($0.title) can’t open this copy" } ?? recoveryIdentity?.compactTitle ?? recoveryTitle)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                closeButton
            }

            if let explanation = refusedMode == nil ? recoveryExplanation : "Default player unchanged.", !explanation.isEmpty {
                if scrollsMessage {
                    ScrollView {
                        messageText(explanation, lineLimit: nil)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.trailing, 8)
                    }
                    .accessibilityIdentifier("player.startup.failureMessageScroll")
                } else {
                    messageText(explanation, lineLimit: onShowDetails == nil ? nil : 2)
                }
            }

            HStack(spacing: 8) {
                primaryRecoveryAction
                if secondaryRecovery != .none || offersAdditionalSources || onShowDetails != nil {
                    compactRecoveryOptions
                }
            }
            .controlSize(.regular)
            .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(PlayerStartupCardSurface(maxWidth: PlayerStartupFailureOverlayPolicy.roomyMaxWidth,
            verticalPadding: PlayerStartupFailureOverlayPolicy.recoveryVerticalPadding))
    }

    private var compactRecoveryOptions: some View {
        Menu {
            secondaryRecoveryAction
            additionalSourcesAction
            if let onShowDetails {
                Button(detailsIncludePlaybackSettings ? "Details & Playback Settings" : "View Details",
                       systemImage: "info.circle", action: onShowDetails)
                    .accessibilityIdentifier("player.startup.details")
            }
        } label: {
            VPCompactGlassIconLabel(systemName: "ellipsis", tint: .white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More recovery options")
        .accessibilityIdentifier("player.startup.moreRecovery")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func compactEngineRefusal(mode: PlayerPlaybackMode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Text("\(mode.title) can’t open this copy")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                closeButton
            }
            messageText("Default player unchanged.", lineLimit: nil)
            if primaryRecovery != .none {
                primaryRecoveryAction.frame(maxWidth: .infinity)
            }
            if primaryRecovery == .nextSource, onChooseSources != nil || onFindSources != nil {
                HStack(alignment: .top, spacing: 12) {
                    if let onChooseSources {
                        compactRefusalLink("Versions", icon: "film.stack", action: onChooseSources)
                            .accessibilityLabel("Choose version")
                            .accessibilityIdentifier("player.startup.chooseSources")
                    } else if let onFindSources {
                        compactRefusalLink("Find Versions", icon: "magnifyingglass", action: onFindSources)
                            .accessibilityLabel("Find versions")
                            .accessibilityIdentifier("player.startup.findSources")
                    }
                    if let onShowDetails {
                        compactRefusalLink("Details", icon: "chevron.right", action: onShowDetails)
                            .accessibilityLabel(detailsIncludePlaybackSettings ? "Playback details and settings" : "Read full playback message")
                            .accessibilityIdentifier("player.startup.details")
                    }
                }
            } else if let onShowDetails {
                failureDetailsButton(action: onShowDetails, includesMessage: false)
            }
        }
        .modifier(PlayerStartupCardSurface(maxWidth: PlayerStartupFailureOverlayPolicy.roomyMaxWidth,
            verticalPadding: PlayerStartupFailureOverlayPolicy.recoveryVerticalPadding))
    }

    private func compactRefusalLink(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func failureCard(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: usesReflowedEpisodeRecovery ? .top : .center, spacing: 12) {
                if let identity = recoveryIdentity {
                    Text(identity.compactTitle)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("\(title): \(identity.compactTitle)")
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("player.startup.failedSelection")
                } else {
                    if !usesReflowedEpisodeRecovery { failureIcon }
                    statusTitle
                }
                closeButton
            }
            .fixedSize(horizontal: false, vertical: true)

            if recoveryExplanation?.isEmpty == false || onShowDetails != nil {
                statusMessage
                    .fixedSize(horizontal: false, vertical: true)
            }

            if primaryRecovery != .none {
                failureActions
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(PlayerStartupCardSurface(maxWidth: width,
                                          verticalPadding: PlayerStartupFailureOverlayPolicy.recoveryVerticalPadding))
    }

    private var usesReflowedEpisodeRecovery: Bool {
        startsAtAuthoredEpisode && dynamicTypeSize.isAccessibilitySize
    }

    private var failureActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                primaryRecoveryAction
                additionalSourcesAction
                secondaryRecoveryAction
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(spacing: 6) {
                primaryRecoveryAction
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        additionalSourcesAction
                        secondaryRecoveryAction
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 6) {
                        additionalSourcesAction
                        secondaryRecoveryAction
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .controlSize(.regular)
    }

    private var failureIcon: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.title2)
            .foregroundStyle(.orange)
            .accessibilityHidden(true)
    }

    var openingStatus: String {
        let paused = isPreparingPausedSource && !isPlaybackRequested
        guard let message, !message.isEmpty else { return paused ? "Opening while paused" : title }
        return paused ? "Opening while paused · \(message)" : message
    }

    private var loadingOverlay: some View {
        HStack(alignment: .top, spacing: 12) {
            VPQuietLoadingRing(diameter: 20)
                .frame(width: 24, height: PlayerStartupFailureOverlayPolicy.closeTarget)
            VStack(alignment: .leading, spacing: 6) {
                statusTitle
                statusMessage
            }
            closeButton
        }
        .modifier(PlayerStartupCardSurface(maxWidth: dynamicTypeSize.isAccessibilitySize
            ? PlayerStartupFailureOverlayPolicy.roomyMaxWidth : PlayerStartupFailureOverlayPolicy.maxWidth))
    }

    private var statusTitle: some View {
        Text(isLoading && isPreparingPausedSource && !isPlaybackRequested ? "Opening while paused" : recoveryTitle)
            .font(.headline)
            .foregroundStyle(.white)
            .lineLimit(playbackState == .failed ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
    }

    @ViewBuilder
    private var statusMessage: some View {
        if playbackState == .failed, let onShowDetails {
            if !canRetry {
                if let message, !message.isEmpty { messageText(message, lineLimit: nil) }
                failureDetailsButton(action: onShowDetails, includesMessage: false)
            } else {
                failureDetailsButton(action: onShowDetails, includesMessage: true)
            }
        } else if let message, !message.isEmpty, onPlayFromBeginning != nil || !canRetry {
            messageText(message, lineLimit: nil)
        } else if let message, !message.isEmpty {
            messageText(message, lineLimit: PlayerStartupFailureOverlayPolicy.messageLineLimit)
        }
    }

    private func failureDetailsButton(action: @escaping () -> Void, includesMessage: Bool) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                if includesMessage, let message = recoveryExplanation, !message.isEmpty {
                    messageText(message, lineLimit: dynamicTypeSize.isAccessibilitySize ? 3 : PlayerStartupFailureOverlayPolicy.failurePreviewLineLimit)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(detailsIncludePlaybackSettings ? "Details & Playback Settings" : "View Details")
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "chevron.right")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(detailsIncludePlaybackSettings ? "Playback details and settings" : "Read full playback message")
        .accessibilityValue(includesMessage ? message ?? "" : "")
        .accessibilityHint("Opens playback details without restarting the movie or changing engines.")
        .accessibilityIdentifier("player.startup.details")
        #if os(visionOS)
        .hoverEffect(.highlight)
        #endif
    }

    private func messageText(_ message: String, lineLimit: Int?) -> some View {
        Text(message)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.86))
            .lineLimit(lineLimit)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var closeButton: some View {
        if let onClose {
            Button(action: onClose) {
                VPCompactGlassIconLabel(systemName: "xmark", tint: .white)
            }
            .buttonStyle(.plain)
            #if os(visionOS)
            .hoverEffect(.highlight)
            #endif
            // A plain button takes any width it is offered. Beside the title, which goes first, that was none: the X
            // was drawn, but there was nothing to press.
            .fixedSize()
            .accessibilityLabel(playbackState == .failed ? "Close video" : isPreparingPausedSource ? "Cancel opening" : "Cancel playback")
            .accessibilityHint("Return to browsing without starting another source.")
            .accessibilityIdentifier("player.startup.close")
            .keyboardShortcut(playbackState == .failed || openingIdentity != nil ? .cancelAction : nil)
        }
    }

    @ViewBuilder
    private var primaryRecoveryAction: some View {
        switch primaryRecovery {
        case .restart:
            restartButton(kind: .primary)
        case .nextSource:
            nextSourceButton(kind: .primary)
        case .chooseSource:
            sourceActionButton(kind: .primary)
        case .retry:
            retryButton(kind: .primary)
        case .none:
            EmptyView()
        }
    }

    @ViewBuilder
    private var secondaryRecoveryAction: some View {
        switch secondaryRecovery {
        case .restart:
            restartButton(kind: .secondary)
        case .retry:
            retryButton(kind: .secondary)
        case .nextSource:
            nextSourceButton(kind: .secondary)
        case .chooseSource, .none:
            EmptyView()
        }
    }

    @ViewBuilder
    private var additionalSourcesAction: some View {
        if offersAdditionalSources {
            sourceActionButton(kind: .secondary)
        }
    }

    @ViewBuilder
    private func restartButton(kind: VPButtonKind) -> some View {
        if let onPlayFromBeginning {
            Button(action: onPlayFromBeginning) {
                Label(startsAtAuthoredEpisode ? "Play Episode from Start" : "Play From Beginning", systemImage: "backward.end.fill")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: kind))
            .accessibilityHint(startsAtAuthoredEpisode
                ? "Plays the chapter for this episode instead of the saved position."
                : "Plays this copy from the start instead of the saved position.")
            .accessibilityIdentifier("player.startup.playFromBeginning")
        }
    }

    private func retryButton(kind: VPButtonKind) -> some View {
        Button(action: onRetry) {
            Label(keepsPausedOnRetry ? "Retry Opening" : "Try Again", systemImage: "arrow.clockwise")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: kind))
        .accessibilityHint(keepsPausedOnRetry ? "Reopens this copy at the same position and keeps it paused." : "")
        .accessibilityIdentifier("player.startup.retry")
    }

    private func nextSourceButton(kind: VPButtonKind) -> some View {
        Button(action: onTryNextStream) {
            Label("Try Another Version", systemImage: "arrow.triangle.2.circlepath")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: kind))
        .accessibilityLabel("Try another version")
        .accessibilityHint(keepsPausedOnRetry ? "Checks another copy and keeps the video paused." : "")
        .accessibilityIdentifier("player.startup.nextSource")
    }

    @ViewBuilder
    private func sourceActionButton(kind: VPButtonKind) -> some View {
        if let onChooseSources {
            Button(action: onChooseSources) {
                Label("Choose Version", systemImage: "film.stack")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: kind))
            .accessibilityHint("Browses other copies without restarting playback.")
            .accessibilityIdentifier("player.startup.chooseSources")
        } else if let onFindSources {
            Button(action: onFindSources) {
                Label("Find Versions", systemImage: "magnifyingglass")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: kind))
            .accessibilityHint("Opens available sources for this video without starting playback.")
            .accessibilityIdentifier("player.startup.findSources")
        }
    }
}

private struct PlayerStartupCardSurface: ViewModifier {
    var maxWidth = PlayerStartupFailureOverlayPolicy.maxWidth
    var verticalPadding = PlayerStartupFailureOverlayPolicy.verticalPadding

    func body(content: Content) -> some View {
        let surface = RoundedRectangle(cornerRadius: PlayerStartupFailureOverlayPolicy.cornerRadius, style: .continuous)
        content
        .padding(.vertical, verticalPadding)
        .padding(.horizontal, PlayerStartupFailureOverlayPolicy.horizontalPadding)
        .frame(maxWidth: maxWidth)
        .background(.black.opacity(PlayerStartupFailureOverlayPolicy.backgroundOpacity), in: surface)
        .background(.regularMaterial, in: surface)
        .overlay {
            surface
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.24), .white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        }
        .shadow(color: .black.opacity(0.07), radius: 24, y: 0)
        .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
    }
}
