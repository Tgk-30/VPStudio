#if os(visionOS)
import AVKit

/// AVKit removes contentOverlayView from the expanded picture. Contextual actions
/// are its public, native path for Skip Intro and Up Next while transport is hidden.
@MainActor
final class NativeAppleContextualActions {
    private weak var controller: AVPlayerViewController?
    private weak var item: AVPlayerItem?
    private var isActive = false
    private var revision = UUID()
    private var identity: Identity?
    private var next: PlayerNextEpisodeActionState?
    private var marker: PlayerSkipMarkerPolicy.Marker?
    private var onPlay: (() -> Void)?
    private var onCancel: (() -> Void)?
    private var onChooseSources: (() -> Void)?
    private var onBrowseDownloads: (() -> Void)?
    private var onChooseDownloadVersion: ((PlayerSessionRequest.NextEpisodeCandidate) -> Void)?
    private var onSkip: ((PlayerSkipMarkerPolicy.Marker) -> Void)?
    private weak var informationHost: UIView?
    private var typographyRegistration: (any UITraitChangeRegistration)?
    private var information: UIStackView?
    private var episodeLabel: UILabel?
    private var statusLabel: UILabel?

    private enum Identity: Equatable {
        case next(ObjectIdentifier, String, PlayerSessionRequest.NextEpisodeCandidate, PlayerNextEpisodeRecoveryAction?, Bool)
        case skip(ObjectIdentifier, PlayerSkipMarkerPolicy.Marker)
    }

    func bind(to controller: AVPlayerViewController, isActive: Bool) {
        if self.controller !== controller || item !== controller.player?.currentItem || self.isActive != isActive {
            clearPresentation()
        }
        self.controller = controller
        item = controller.player?.currentItem
        self.isActive = isActive
        refresh()
    }

    func updateNext(_ state: PlayerNextEpisodeActionState?, onPlay: @escaping () -> Void,
                    onCancel: @escaping () -> Void, onChooseSources: @escaping () -> Void,
                    onBrowseDownloads: (() -> Void)? = nil,
                    onChooseDownloadVersion: ((PlayerSessionRequest.NextEpisodeCandidate) -> Void)? = nil) {
        next = state
        self.onPlay = state == nil ? nil : onPlay
        self.onCancel = state == nil ? nil : onCancel
        self.onChooseSources = state == nil ? nil : onChooseSources
        self.onBrowseDownloads = state == nil ? nil : onBrowseDownloads
        self.onChooseDownloadVersion = state == nil ? nil : onChooseDownloadVersion
        refresh()
    }

    func updateSkip(_ marker: PlayerSkipMarkerPolicy.Marker?, onSkip: @escaping (PlayerSkipMarkerPolicy.Marker) -> Void) {
        self.marker = marker
        self.onSkip = marker == nil ? nil : onSkip
        refresh()
    }

    func reset() {
        clearPresentation()
        controller = nil
        item = nil
        isActive = false
        next = nil
        marker = nil
        onPlay = nil
        onCancel = nil
        onChooseSources = nil
        onBrowseDownloads = nil
        onChooseDownloadVersion = nil
        onSkip = nil
    }

    private func clearPresentation() {
        revision = UUID()
        identity = nil
        controller?.contextualActions = []
        removeInformation()
    }

    private func removeInformation() {
        if let typographyRegistration {
            informationHost?.unregisterForTraitChanges(typographyRegistration)
        }
        typographyRegistration = nil
        informationHost = nil
        information?.removeFromSuperview()
        information = nil
        episodeLabel = nil
        statusLabel = nil
    }

    private func refresh() {
        guard isActive, let controller, controller.showsPlaybackControls,
              let item, controller.player?.currentItem === item else {
            clearPresentation()
            return
        }
        let desired: Identity?
        let offersVersionChoice = next?.downloadVersionChoice != nil && onChooseDownloadVersion != nil
        if let next {
            desired = .next(ObjectIdentifier(item), next.sourceID, next.episode, next.recoveryAction, offersVersionChoice)
        } else if let marker {
            desired = .skip(ObjectIdentifier(item), marker)
        } else {
            desired = nil
        }
        if desired != identity {
            clearPresentation()
            identity = desired
            let token = revision
            if let next {
                var actions: [UIAction] = []
                if offersVersionChoice {
                    // AVKit owns the selected info tab. Return explicitly to
                    // the movie window rather than changing a hidden pane.
                    actions.append(action("Choose Version in Window", symbol: next.episode.nextActionSymbol,
                        id: "choose-download-version", token: token) { owner in
                        guard let state = owner.next, !state.isResolving, let target = state.downloadVersionChoice else { return }
                        owner.onChooseDownloadVersion?(target)
                    })
                } else if !next.episode.needsDownloadChoice {
                    actions.append(action("Play Next", symbol: "play.fill", id: "play-next", token: token) { owner in
                        guard let state = owner.next, !state.isResolving,
                              state.failureMessage == nil || state.canRetry else { return }
                        owner.onPlay?()
                    })
                }
                if let recovery = next.recoveryAction {
                    actions.append(action(recovery.returnToWindowTitle, symbol: recovery.symbol, id: recovery.identifier, token: token) { owner in
                        guard let state = owner.next, !state.isResolving,
                              state.recoveryAction == recovery else { return }
                        switch recovery {
                        case .sources: owner.onChooseSources?()
                        case .downloads: owner.onBrowseDownloads?()
                        }
                    })
                }
                actions.append(action("Cancel", symbol: "xmark", id: "cancel-next", token: token) { owner in owner.onCancel?() })
                controller.contextualActions = actions
            } else if let marker {
                controller.contextualActions = [action(marker.kind.actionTitle, symbol: "forward.end.fill", id: "skip", token: token) { owner in
                    guard let current = owner.marker, owner.next == nil else { return }
                    owner.onSkip?(current)
                }]
            }
        }
        guard let next else { return }
        // Preserve UIAction identity through countdown ticks and source resolution,
        // so a gaze/pinch spanning a clock update still targets the same action.
        for action in controller.contextualActions {
            if action.identifier.rawValue == "play-next" {
                action.title = next.failureMessage == nil ? "Play Next" : "Retry"
                action.attributes = next.isResolving || next.failureMessage != nil && !next.canRetry ? [.disabled] : []
            } else if action.identifier.rawValue == next.recoveryAction?.identifier
                        || action.identifier.rawValue == "choose-download-version" {
                action.attributes = next.isResolving ? [.disabled] : []
            }
        }
        let container = controller.contextualActionsInfoView
        if information?.superview !== container { installInformation(in: container) }
        episodeLabel?.text = next.episodeTitle
        statusLabel?.text = offersVersionChoice && !next.isResolving
            ? "Choose a downloaded version in the movie window." : next.status
    }

    private func action(_ title: String, symbol: String, id: String, token: UUID,
                        perform: @escaping (NativeAppleContextualActions) -> Void) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol), identifier: UIAction.Identifier(id)) { [weak self] _ in
            guard let self, self.revision == token, self.isActive, let item = self.item,
                  self.controller?.showsPlaybackControls == true,
                  self.controller?.player?.currentItem === item else { return }
            perform(self)
        }
    }

    private func installInformation(in container: UIView) {
        removeInformation()
        let secondary = UIColor.white.withAlphaComponent(0.90)
        let heading = label()
        heading.text = "Up Next"
        heading.textColor = secondary
        heading.accessibilityTraits.insert(.header)
        let episode = label()
        let status = label()
        status.textColor = secondary
        let stack = UIStackView(arrangedSubviews: [heading, episode, status])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        // This is our information view, not AVKit's action-button container.
        // Keep its text readable on bright pictures without adding a second
        // playback overlay or drawing over the system controls.
        stack.backgroundColor = .black.withAlphaComponent(0.88)
        stack.layer.cornerRadius = 14
        stack.layer.cornerCurve = .continuous
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 9, leading: 13, bottom: 9, trailing: 13)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        let width = stack.widthAnchor.constraint(equalToConstant: 320)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor), width
        ])
        // The AVKit host can report a new text size before its reparented labels
        // inherit the trait. Observe the host and size all three labels together.
        let applyFonts: (UITraitCollection) -> Void = { traits in
            heading.font = .preferredFont(forTextStyle: .caption1, compatibleWith: traits)
            episode.font = .preferredFont(forTextStyle: .headline, compatibleWith: traits)
            status.font = .preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
        }
        applyFonts(container.traitCollection)
        informationHost = container
        typographyRegistration = container.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
            (host: UIView, _: UITraitCollection) in
            applyFonts(host.traitCollection)
        }
        information = stack
        episodeLabel = episode
        statusLabel = status
    }

    private func label() -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.textColor = .white
        return label
    }
}
#endif
