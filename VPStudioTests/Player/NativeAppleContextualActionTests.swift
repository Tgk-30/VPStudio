#if os(visionOS)
import AVKit
import Testing
@testable import VPStudio

@Suite("Native expanded episode actions")
@MainActor
struct NativeAppleContextualActionTests {
    private func state() -> PlayerNextEpisodeActionState {
        PlayerNextEpisodeActionState(sourceID: "source-1",
            episode: .init(episodeId: "s1e2", seasonNumber: 1, episodeNumber: 2, title: "S01E02 · Episode 2"),
            countdown: nil, isResolving: false, failureMessage: nil, canRetry: true, canChooseSources: true)
    }

    private func controller() -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = AVPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        controller.showsPlaybackControls = true
        return controller
    }

    private func action(_ id: String, in controller: AVPlayerViewController) throws -> UIAction {
        try #require(controller.contextualActions.first { $0.identifier.rawValue == id })
    }

    private func perform(_ action: UIAction) {
        UIControl().sendAction(action)
    }

    @Test func nativeInfoRestartRetainsTheSameActionAndUsesTheCurrentChapterHandler() throws {
        let owner = NativeAppleEpisodeRestartAction(), controller = controller()
        let normal = controller.infoViewActions.map(\.title)
        let chapter = NativeAppleEpisodeRestart.Chapter(episodeID: "s2e2",
            chapter: .init(id: 2, title: "S02E02", startTime: 16, endTime: 128),
            context: .init(sourceRevision: UUID(), expansionID: UUID()))
        var handled: [NativeAppleEpisodeRestart.Chapter] = []
        owner.update(.verified(chapter), for: controller, onRestart: { _ in Issue.record("Old handler retained") })
        let action = try #require(controller.infoViewActions.first)
        #expect(controller.infoViewActions.map(\.title) == ["Restart Episode"])
        owner.update(.verified(chapter), for: controller, onRestart: { handled.append($0) })
        #expect(controller.infoViewActions.first === action)
        perform(action)
        #expect(handled == [chapter])
        #expect(controller.player?.rate == 0)

        owner.update(.systemDefault, for: controller, onRestart: { _ in Issue.record("Movie must use Apple's action") })
        #expect(controller.infoViewActions.map(\.title) == normal)
        perform(action)
        #expect(handled == [chapter])
    }

    @Test func nativeInfoNeverRestartsFromZeroWhileTheEpisodeIsUnverified() throws {
        let owner = NativeAppleEpisodeRestartAction(), controller = controller()
        let chapter = NativeAppleEpisodeRestart.Chapter(episodeID: "s2e2",
            chapter: .init(id: 2, title: "S02E02", startTime: 16, endTime: 128),
            context: .init(sourceRevision: UUID(), expansionID: UUID()))
        owner.update(.unavailable, for: controller, onRestart: { _ in Issue.record("Unknown episode restarted") })
        #expect(controller.infoViewActions.isEmpty)
        var starts = 0
        owner.update(.verified(chapter), for: controller, onRestart: { _ in starts += 1 })
        let first = try #require(controller.infoViewActions.first)
        let replacement = AVPlayerItem(asset: AVMutableComposition())
        controller.player?.replaceCurrentItem(with: replacement)
        perform(first)
        #expect(starts == 0)
        owner.update(.verified(chapter), for: controller, onRestart: { _ in starts += 1 })
        let newer = try #require(controller.infoViewActions.first)
        #expect(newer !== first)
        perform(newer)
        #expect(starts == 1)
        owner.reset()
        perform(newer)
        #expect(starts == 1)
    }

    @Test func nextAndCancelUseActualPublicAVKitActions() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        var played = 0, cancelled = 0
        owner.updateNext(state(), onPlay: { played += 1 }, onCancel: { cancelled += 1 }, onChooseSources: {})
        owner.bind(to: controller, isActive: true)
        #expect(controller.contextualActions.map(\.title) == ["Play Next", "Cancel"])
        perform(try action("play-next", in: controller))
        perform(try action("cancel-next", in: controller))
        #expect(played == 1 && cancelled == 1)
        #expect(controller.contextualActionsInfoView.subviews.contains { $0 is UIStackView })
        owner.reset()
    }

    @Test func anAmbiguousDownloadOffersTheExactVersionPickerWithoutPlaying() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        var next = state()
        owner.bind(to: controller, isActive: true)
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: {})
        let obsolete = try action("play-next", in: controller)
        next.episode.requiresDownloadChoice = true
        #if VPSTUDIO_CONTEXTUAL_VERSION_BASELINE
        owner.updateNext(next, onPlay: { Issue.record("A version has not been selected") }, onCancel: {}, onChooseSources: {})
        #else
        next.canChooseDownloadVersion = true
        var requested: [PlayerSessionRequest.NextEpisodeCandidate] = []
        owner.updateNext(next, onPlay: { Issue.record("A version has not been selected") }, onCancel: {},
            onChooseSources: { Issue.record("Downloaded versions must not use the source indexers") },
            onChooseDownloadVersion: { requested.append($0) })
        #endif
        try #require(controller.contextualActions.map(\.title) == ["Choose Version in Window", "Cancel"])
        #if !VPSTUDIO_CONTEXTUAL_VERSION_BASELINE
        let content = controller.contextualActionsInfoView.subviews.compactMap { $0 as? UIStackView }
            .flatMap(\.arrangedSubviews).compactMap { ($0 as? UILabel)?.text }
        #expect(content.contains("Choose a downloaded version in the movie window."))
        perform(obsolete)
        let choose = try action("choose-download-version", in: controller)
        let originalItem = controller.player?.currentItem
        perform(choose)
        #expect(requested == [next.episode])
        #expect(controller.player?.currentItem === originalItem && controller.player?.rate == 0)

        next.isResolving = true
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: {}, onChooseDownloadVersion: { requested.append($0) })
        #expect(try action("choose-download-version", in: controller) === choose)
        #expect(choose.attributes.contains(.disabled))
        perform(choose)
        #expect(requested.count == 1)

        next.isResolving = false
        next.episode.episodeId = "s1e3"
        next.episode.episodeNumber = 3
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: {}, onChooseDownloadVersion: { requested.append($0) })
        perform(choose)
        #expect(requested.count == 1)
        let replaces = try action("choose-download-version", in: controller)
        perform(replaces)
        #expect(requested.last?.episodeNumber == 3 && requested.count == 2)
        owner.bind(to: controller, isActive: false)
        perform(replaces)
        #expect(requested.count == 2)
        #else
        perform(obsolete)
        #endif
        owner.reset()
    }

    #if !VPSTUDIO_CONTEXTUAL_VERSION_BASELINE
    @Test func missingVersionDestinationNeverOffersPlayOrAnInertChooser() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        var next = state()
        next.episode.requiresDownloadChoice = true
        next.canChooseDownloadVersion = true
        owner.bind(to: controller, isActive: true)
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: {})
        #expect(controller.contextualActions.map(\.title) == ["Cancel"])
        next.episode.seasonNumber = -1
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: {},
            onChooseDownloadVersion: { _ in Issue.record("Invalid season reached the chooser") })
        #expect(controller.contextualActions.map(\.title) == ["Cancel"])
        owner.reset()
    }
    #endif

    @Test func skipUpdatesCannotEraseUpNextAndCancelRestoresCurrentSkip() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        let marker = PlayerSkipMarkerPolicy.Marker(kind: .credits, startTime: 90, endTime: 120)
        var skipped = 0
        owner.bind(to: controller, isActive: true)
        owner.updateNext(state(), onPlay: {}, onCancel: {}, onChooseSources: {})
        owner.updateSkip(nil, onSkip: { _ in skipped += 1 })
        #expect(controller.contextualActions.map(\.title) == ["Play Next", "Cancel"])
        owner.updateSkip(marker, onSkip: { _ in skipped += 1 })
        owner.updateNext(nil, onPlay: {}, onCancel: {}, onChooseSources: {})
        #expect(controller.contextualActions.map(\.title) == ["Skip Credits"])
        perform(try action("skip", in: controller))
        #expect(skipped == 1)
        owner.reset()
    }

    @Test func countdownAndResolutionUpdatesPreserveActionIdentityAndCurrentHandlers() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        owner.bind(to: controller, isActive: true)
        var next = state(), played = 0
        next.countdown = 10
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: {})
        let original = try action("play-next", in: controller)
        next.countdown = 9
        owner.updateNext(next, onPlay: { played += 1 }, onCancel: {}, onChooseSources: {})
        owner.bind(to: controller, isActive: true)
        #expect(try action("play-next", in: controller) === original)
        perform(original)
        #expect(played == 1)
        next.isResolving = true
        owner.updateNext(next, onPlay: { played += 1 }, onCancel: {}, onChooseSources: {})
        #expect(try action("play-next", in: controller) === original)
        #expect(original.attributes.contains(.disabled))
        perform(original)
        #expect(played == 1)
        owner.reset()
    }

    @Test func cancelRemainsAvailableWhileResolutionIsPending() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        var next = state(), cancelled = 0
        next.isResolving = true
        owner.bind(to: controller, isActive: true)
        owner.updateNext(next, onPlay: { Issue.record("Pending resolve must not restart") },
                         onCancel: { cancelled += 1 }, onChooseSources: {})
        let cancel = try action("cancel-next", in: controller)
        #expect(!cancel.attributes.contains(.disabled))
        perform(cancel)
        #expect(cancelled == 1)
        owner.reset()
    }

    @Test func failedResolutionOffersRealRetryAndSourceRecovery() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        var next = state(), retried = 0, sources = 0
        next.failureMessage = "No playable source."
        owner.bind(to: controller, isActive: true)
        owner.updateNext(next, onPlay: { retried += 1 }, onCancel: {}, onChooseSources: { sources += 1 })
        #expect(controller.contextualActions.map(\.title) == ["Retry", "Choose Sources in Window", "Cancel"])
        perform(try action("play-next", in: controller))
        perform(try action("choose-sources", in: controller))
        #expect(retried == 1 && sources == 1)
        next.canRetry = false
        owner.updateNext(next, onPlay: { retried += 1 }, onCancel: {}, onChooseSources: { sources += 1 })
        let retry = try action("play-next", in: controller)
        #expect(retry.attributes.contains(.disabled))
        perform(retry)
        #expect(retried == 1)
        owner.reset()
    }

    @Test func localRecoveryReplacesTheOnlineActionAndRetiresItsCallback() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        var next = state(), online = 0, downloads = 0
        next.failureMessage = "Next episode unavailable"
        owner.bind(to: controller, isActive: true)
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: { online += 1 })
        let obsolete = try action("choose-sources", in: controller)
        next.canChooseSources = false
        next.canBrowseDownloads = true
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: { online += 1 },
            onBrowseDownloads: { downloads += 1 })
        #expect(controller.contextualActions.map(\.title) == ["Retry", "Downloads in Window", "Cancel"])
        perform(obsolete)
        let local = try action("browse-downloads", in: controller)
        perform(local)
        #expect(online == 0 && downloads == 1)
        next.isResolving = true
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: { online += 1 },
            onBrowseDownloads: { downloads += 1 })
        #expect(local.attributes.contains(.disabled))
        perform(local)
        #expect(downloads == 1)
        owner.bind(to: controller, isActive: false)
        perform(local)
        #expect(downloads == 1)
        owner.reset()
    }

    @Test(arguments: ["episode", "source", "item", "collapse", "reset", "controller"])
    func oldActionCannotControlAChangedOrClosedSession(change: String) throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        var next = state(), played = 0
        owner.bind(to: controller, isActive: true)
        owner.updateNext(next, onPlay: { played += 1 }, onCancel: {}, onChooseSources: {})
        let old = try action("play-next", in: controller)
        switch change {
        case "episode":
            next.episode.episodeId = "s1e3"
            next.episode.episodeNumber = 3
            owner.updateNext(next, onPlay: { played += 1 }, onCancel: {}, onChooseSources: {})
        case "source":
            next.sourceID = "source-2"
            owner.updateNext(next, onPlay: { played += 1 }, onCancel: {}, onChooseSources: {})
        case "item": controller.player?.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        case "collapse": owner.bind(to: controller, isActive: false)
        case "reset": owner.reset()
        default: owner.bind(to: self.controller(), isActive: true)
        }
        perform(old)
        #expect(played == 0)
        owner.reset()
    }

    @Test func collapseRemovesOnlyOwnedMetadataAndReexpansionRebindsFreshControls() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        owner.bind(to: controller, isActive: true)
        owner.updateNext(state(), onPlay: {}, onCancel: {}, onChooseSources: {})
        let unrelated = UIView()
        controller.contextualActionsInfoView.addSubview(unrelated)
        owner.bind(to: controller, isActive: false)
        #expect(controller.contextualActions.isEmpty)
        #expect(unrelated.superview === controller.contextualActionsInfoView)
        controller.showsPlaybackControls = false
        controller.showsPlaybackControls = true
        owner.bind(to: controller, isActive: true)
        #expect(controller.contextualActions.map(\.title) == ["Play Next", "Cancel"])
        #expect(controller.contextualActionsInfoView.subviews.contains { $0 is UIStackView })
        owner.reset()
    }

    @Test func nativeMetadataHasItsOwnContrastBackingAndScalableText() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        let next = state()
        owner.bind(to: controller, isActive: true)
        owner.updateNext(next, onPlay: {}, onCancel: {}, onChooseSources: {})
        let stack = try #require(controller.contextualActionsInfoView.subviews.compactMap { $0 as? UIStackView }.first)
        #expect(stack.backgroundColor == UIColor.black.withAlphaComponent(0.88))
        #expect(stack.isLayoutMarginsRelativeArrangement)
        #expect(stack.directionalLayoutMargins.leading > 0 && stack.directionalLayoutMargins.top > 0)
        let labels = stack.arrangedSubviews.compactMap { $0 as? UILabel }
        try #require(labels.count == 3)
        #expect(labels.map(\.text) == ["Up Next", next.episodeTitle, next.status])
        #expect(labels[0].accessibilityTraits.contains(.header))
        #expect(labels[1].textColor == .white)
        #expect(labels.allSatisfy { $0.numberOfLines == 0 })
        owner.reset()
    }

    @Test func nativeMetadataFollowsTheInformationContainersTextSizeUntilCollapse() throws {
        let owner = NativeAppleContextualActions(), controller = controller()
        let container = controller.contextualActionsInfoView
        let category = UIContentSizeCategory.accessibilityExtraExtraExtraLarge
        container.traitOverrides.preferredContentSizeCategory = category
        container.updateTraitsIfNeeded()
        try #require(container.traitCollection.preferredContentSizeCategory == category)
        owner.bind(to: controller, isActive: true)
        owner.updateNext(state(), onPlay: {}, onCancel: {}, onChooseSources: {})
        let stack = try #require(container.subviews.compactMap { $0 as? UIStackView }.first)
        let expected = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: container.traitCollection)
        let standard = UIFont.preferredFont(forTextStyle: .headline,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let episode = try #require(stack.arrangedSubviews.dropFirst().first as? UILabel)
        #expect(expected.pointSize > standard.pointSize)
        #expect(episode.font.pointSize == expected.pointSize)
        let play = try action("play-next", in: controller)
        container.traitOverrides.preferredContentSizeCategory = .large
        container.updateTraitsIfNeeded()
        #expect(episode.font.pointSize == standard.pointSize)
        #expect(try action("play-next", in: controller) === play)
        owner.bind(to: controller, isActive: false)
        container.traitOverrides.preferredContentSizeCategory = category
        container.updateTraitsIfNeeded()
        #expect(stack.superview == nil)
        #expect(episode.font.pointSize == standard.pointSize)
        owner.reset()
    }

    @Test func nativeMetadataDescribesActualAutoplayResolutionAndFailures() {
        var next = state()
        #expect(next.episodeTitle == "S01E02 · Episode 2")
        #expect(next.status == "Play when you’re ready")
        next.countdown = 2
        #expect(next.status == "Playing in 2 seconds")
        next.countdown = 1
        #expect(next.status == "Playing in 1 second")
        next.countdown = -1
        #expect(next.status == "Playing in 0 seconds")
        next.failureMessage = "No source"
        #expect(next.status == "No source")
        next.isResolving = true
        #expect(next.status == "Finding a source…")
        next.episode.title = " \n "
        #expect(next.episodeTitle == "S01E02")
    }

    @Test func downloadedMetadataDifferentiatesReadyFromOpeningAndMissingFiles() throws {
        var next = state()
        let file = try #require(PlayerSavedEpisode(download: DownloadTask(
            mediaId: "series-omdb-tt1234567", episodeId: next.episode.episodeId,
            fileName: "S01E02.mp4", status: .completed, mediaType: MediaType.series.rawValue
        )))
        next.episode.savedFile = .init(file)
        #expect(next.status == "Downloaded · Play when you’re ready")
        next.countdown = 1
        #expect(next.status == "Downloaded · Playing in 1 second")
        next.isResolving = true
        #expect(next.status == "Opening download…")
        next.isResolving = false
        next.failureMessage = "This download is missing."
        #expect(next.status == "This download is missing.")
    }
}
#endif
