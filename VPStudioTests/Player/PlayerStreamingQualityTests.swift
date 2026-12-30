#if os(visionOS)
import AVFoundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Adaptive streaming quality")
struct PlayerStreamingQualityTests {
    private let small = CGSize(width: 640, height: 360)
    private let medium = CGSize(width: 854, height: 480)
    private let hd = CGSize(width: 1280, height: 720)
    private let full = CGSize(width: 1920, height: 1080)
    private let ultra = CGSize(width: 3840, height: 2160)

    @MainActor private final class Sink: StreamingQualityTarget {
        var writes = [CGSize]()
        var preferredMaximumResolution: CGSize = .zero {
            didSet { writes.append(preferredMaximumResolution) }
        }
        var presentationSize: CGSize = .zero
        var sizes: [CGSize] = []
        var reads = 0
        var fail = false
        func videoSizes() async throws -> [CGSize] {
            reads += 1
            if fail { throw URLError(.cannotDecodeContentData) }
            return sizes
        }
    }

    private func options(_ quality: VideoQuality? = nil, saver: Bool = false) -> SourceFilterOptions {
        var options = SourceFilterOptions.default
        options.maximumQuality = quality
        options.dataSaverEnabled = saver
        return options
    }

    @Test func storedCapsAreAppliedBeforeAnyChoiceReadAndOffReturnsToAuto() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.saveSourceFilterOptions(options(.uhd4k, saver: true))
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        await quality.bind(sink) { try await settings.sourceFilterOptions() }
        #expect(sink.writes == [hd])
        #expect(sink.reads == 0)
        for (cap, resolution) in [(VideoQuality.uhd4k, ultra), (.hd1080p, full), (.hd720p, hd),
                                  (.sd480p, medium), (.sd, small), (.unknown, .zero)] {
            try await settings.saveSourceFilterOptions(options(cap))
            await quality.refresh { try await settings.sourceFilterOptions() }
            #expect(sink.preferredMaximumResolution == resolution)
        }
        await quality.refresh { options(.sd480p, saver: true) }
        #expect(sink.preferredMaximumResolution == medium)
        #expect(sink.reads == 0)
    }

    @Test func autoUsesTheSavedCeilingAndOnlyTighterRealChoicesAreOffered() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.sizes = [hd, medium, full, small, hd, .zero, medium, CGSize(width: 2100, height: 700),
                      CGSize(width: CGFloat.infinity, height: 720), CGSize(width: CGFloat.nan, height: 10),
                      CGSize(width: 1280, height: -1), CGSize(width: 853.6, height: 479.1)]
        await quality.bind(sink) { options(.hd1080p, saver: true) }
        let item = try #require(quality.item(for: sink))
        await item.loadChoices()
        await item.loadChoices()
        #expect(sink.reads == 1)
        #expect(item.choices == [medium, small])
        item.select(full)
        item.select(CGSize(width: 768, height: 432))
        #expect(sink.writes == [hd])
        item.select(medium)
        item.select(medium)
        item.select(nil)
        #expect(sink.writes == [hd, medium, hd])
        await quality.refresh { .default }
        #expect(sink.preferredMaximumResolution == .zero)
        #expect(item.choices.contains(full))
        #expect(item.choices.contains(hd))
    }

    @Test func noDecorativeControlForFixedFilesDuplicateVariantsOrAnUnavailableLadder() async throws {
        for ladder in [[], [hd], [hd, hd], [hd, full, ultra], [full, ultra]] {
            let quality = PlayerStreamingQuality()
            let sink = Sink()
            sink.sizes = ladder
            await quality.bind(sink) { options(saver: true) }
            let item = try #require(quality.item(for: sink))
            await item.loadChoices()
            #expect(item.choices.isEmpty)
            item.select(small)
            #expect(sink.writes == [hd])
        }
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.sizes = [hd, small]
        sink.fail = true
        await quality.bind(sink) { .default }
        let item = try #require(quality.item(for: sink))
        await item.loadChoices()
        #expect(item.choices.isEmpty)
        sink.fail = false
        await item.loadChoices()
        #expect(item.choices == [small])
        #expect(sink.writes.isEmpty)
    }

    @Test func expansionReusesTheSameChoiceButAReplacementStartsOnAuto() async throws {
        let quality = PlayerStreamingQuality()
        let current = Sink()
        let replacement = Sink()
        current.sizes = [small, medium, hd, full]
        replacement.sizes = [small, hd, full]
        await quality.bind(current) { options(.hd1080p) }
        let item = try #require(quality.item(for: current))
        await item.loadChoices()
        let menu = PlayerStreamingQualityControl(item: item, isCurrent: { true })
        menu.choose(medium)
        await quality.bind(current) { .default }
        #expect(quality.item(for: current) === item)
        #expect(current.writes == [full, medium])
        await quality.bind(replacement) { .default }
        let next = try #require(quality.item(for: replacement))
        await next.loadChoices()
        #expect(next.selection == nil)
        #expect(replacement.writes == [full])
        await quality.refresh { options(saver: true) }
        #expect(replacement.writes == [full, hd])
        #expect(current.writes == [full, medium])
        PlayerStreamingQualityControl(item: item, isCurrent: { false }).choose(small)
        #expect(current.writes == [full, medium])
        #expect(replacement.writes == [full, hd])
        await quality.refresh { options(.sd) }
        menu.choose(medium)
        #expect(item.choices.isEmpty && item.selection == nil)
        #expect(current.preferredMaximumResolution == small)
        #expect(replacement.preferredMaximumResolution == small)
    }

    @Test func failedSettingsDoNotUncapAnItemOrOfferUnverifiedControls() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.sizes = [small, hd, full]
        await quality.bind(sink) { throw URLError(.timedOut) }
        let item = try #require(quality.item(for: sink))
        await item.loadChoices()
        #expect(item.choices.isEmpty)
        #expect(sink.writes.isEmpty)
        await quality.refresh { options(saver: true) }
        await quality.refresh { throw URLError(.cannotOpenFile) }
        await quality.refresh(timeout: .zero) { .default }
        #expect(item.choices == [small])
        #expect(sink.writes == [hd])
    }

    @Test func earlierReadCannotRestoreAReplacedPreference() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        await quality.bind(sink) { options(.hd1080p) }
        await quality.refresh {
            await quality.refresh { options(saver: true) }
            return .default
        }
        #expect(sink.writes == [full, hd])
    }

    @Test func interruptedPictureReadDoesNotInvalidateTheSaveInFlight() async {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        await quality.bind(sink) { .default }
        await quality.refresh {
            await quality.refresh { throw CancellationError() }
            return options(saver: true)
        }
        #expect(sink.writes == [hd])
    }

    @Test func releasedPlayerItemsArentKeptAliveByTheSettingsWindow() async throws {
        let quality = PlayerStreamingQuality()
        weak var probe: Sink?
        do {
            let target = Sink()
            probe = target
            await quality.bind(target) { options(saver: true) }
            #expect(quality.item(for: target) != nil)
        }
        #expect(probe == nil)
        await quality.refresh { .default }
    }

    @Test func bothNativePreparationPathsOptInBeforePlayerConstruction() throws {
        // The engine half is behavioural:
        // theEngineAppliesStreamingQualityBeforeBuildingThePlayerOnlyForRemoteItems. How the
        // movie window passes its choice in has no behavioural route (the window's AVPlayer
        // and quality item aren't readable from a test), so that wiring stays pinned here.
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "VPStudio")
        let view = try String(contentsOf: root.appending(path: "Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(view.components(separatedBy: "configureStreamingQuality: configureStreamingQuality").count == 3)
        #expect(view.contains("publisher(for: .sourceFilterOptionsDidChange)"))
        #expect(view.contains("canMutateSharedPlayerState && streamingQualityItem === item"))
    }

    private final class PreparationOrder {
        var events: [String] = []
        var configured: AVPlayerItem?
    }

    /// Was the engine half of bothNativePreparationPathsOptInBeforePlayerConstruction: the
    /// native engine applies the streaming-quality choice to a remote item before it builds the
    /// player on that same item, and skips it for a local file and for the Matroska bridge,
    /// which isn't adaptive. Neither fixture has an audio stream: NativeFileCaptionPicture.mp4
    /// is one H.264 stream; NativeMediaPausedCaptions.mkv is H.264 with two SubRip tracks (the
    /// file YAWFReadyPlaybackTests already prepares remotely through the bridge).
    @Test func theEngineAppliesStreamingQualityBeforeBuildingThePlayerOnlyForRemoteItems() async throws {
        let fixtures = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia")
        let mp4 = fixtures.appendingPathComponent("NativeFileCaptionPicture.mp4")
        let mkv = fixtures.appendingPathComponent("NativeMediaPausedCaptions.mkv")
        func run(_ stream: StreamInfo, bridge: Bool) async -> (events: [String], error: String?) {
            let order = PreparationOrder()
            let engine = AVPlayerEngine(resolveStream: { $0 })
            do {
                let prepared = try await engine.prepare(stream: stream, remuxMatroska: bridge, makePlayer: { item in
                    order.events.append(order.configured === item ? "player on the configured item" : "player")
                    let player = AVPlayer(playerItem: item)
                    player.isMuted = true
                    return player
                }, configureStreamingQuality: { item in
                    order.configured = item
                    order.events.append("quality")
                })
                prepared.avPlayer?.pause()
                await AVPlayerEngine.discardPreparedSession(prepared)
                return (order.events, nil)
            } catch {
                // The order up to a failure still answers the question.
                return (order.events, String(describing: error))
            }
        }
        func remote(_ file: URL, name: String, type: String?) throws -> (NativeMediaRangeFixtureServer, StreamInfo) {
            let origin = try NativeMediaRangeFixtureServer(media: try Data(contentsOf: file), avAssetContentType: type)
            let stream = StreamInfo(streamURL: try origin.start(), quality: .hd1080p, codec: .h264, audio: .unknown,
                source: .webDL, hdr: .sdr, fileName: name, sizeBytes: nil, debridService: "fixture")
                .markingTrustedConfiguredServerURL()
            return (origin, stream)
        }

        let (mp4Origin, remoteMP4) = try remote(mp4, name: "Remote.Picture.mp4", type: "video/mp4")
        defer { mp4Origin.stop() }
        let direct = await run(remoteMP4, bridge: false)
        #expect(Array(direct.events.prefix(2)) == ["quality", "player on the configured item"],
                "remote item: \(direct.events), \(direct.error ?? "prepared")")

        let local = await run(StreamInfo.nativeLocal(mp4), bridge: false)
        #expect(!local.events.contains("quality") && local.events.first == "player",
                "local file: \(local.events), \(local.error ?? "prepared")")

        let (mkvOrigin, remoteMKV) = try remote(mkv, name: "Remote.Episode.mkv", type: nil)
        defer { mkvOrigin.stop() }
        try #require(PlayerEngineSelector().supportsNativeBridge(for: remoteMKV), "the Matroska fixture has no bridge")
        let bridged = await run(remoteMKV, bridge: true)
        #expect(!bridged.events.contains("quality") && bridged.events.first == "player",
                "bridge: \(bridged.events), \(bridged.error ?? "prepared")")
    }

    private func stallActions(for item: PlayerStreamingQuality.Item, hasOtherCopy: Bool = false,
                              current: @escaping () -> Bool = { true }) throws -> PlayerBufferingRecoveryActions {
        let context = PlayerSourceChoicePolicy.WindowedContext(sourceID: "fixture", sourceRevision: UUID(),
            episodeID: nil, scope: .standard)
        let offer = try #require(PlayerBufferingPolicy.Recovery(context: context, hasQueuedVersion: hasOtherCopy,
            finder: nil, activeEngine: .avPlayer, qualityItemID: item.id))
        let status = try #require(PlayerBufferingPolicy.surfaceFeedbackText(playbackState: .buffering, hasPlayedOnce: true,
            bufferedSecondsAhead: 0, activeEngine: .avPlayer))
        return PlayerBufferingRecoveryActions(offer: offer, status: status,
            onReview: { _ in Issue.record("A quality change must not open Versions") },
            quality: item, isCurrent: current)
    }

    @Test func stallCanLowerQualityAndUndoOnTheSameItemWithoutAnotherCopy() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.sizes = [small, hd, full, ultra]
        sink.presentationSize = ultra
        await quality.bind(sink) { .default }
        let item = try #require(quality.item(for: sink))
        let controls = try stallActions(for: item)
        #expect(!controls.offer.canReviewVersions && controls.offer.finder == nil)
        #expect(sink.reads == 0 && item.suggestedReduction == nil)
        await item.loadChoices()
        let reduction = try #require(item.suggestedReduction)
        #expect(reduction.limit == full && sink.writes.isEmpty)
        #expect(controls.choose(reduction, undo: false))
        #expect(item.selection == full && sink.writes == [full])
        #expect(!controls.choose(reduction, undo: false))
        #expect(controls.choose(reduction, undo: true))
        #expect(item.selection == nil && sink.writes == [full, .zero])
        #expect(!controls.choose(reduction, undo: true))
        #expect(sink.reads == 1)
    }

    @Test func stallUsesActualPictureAndRestoresTheViewersEarlierLimit() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.sizes = [small, medium, hd, full, ultra]
        await quality.bind(sink) { .default }
        let item = try #require(quality.item(for: sink))
        await item.loadChoices()
        let controls = try stallActions(for: item, hasOtherCopy: true)
        #expect(controls.offer.canReviewVersions)
        for invalid in [CGSize.zero, CGSize(width: CGFloat.nan, height: 1080), small] {
            sink.presentationSize = invalid
            #expect(item.suggestedReduction == nil)
        }
        sink.presentationSize = ultra
        item.select(full)
        let suggestion = try #require(item.suggestedReduction)
        #expect(suggestion.limit == hd)
        sink.presentationSize = hd
        #expect(!controls.choose(suggestion, undo: false))
        let current = try #require(item.suggestedReduction)
        #expect(current.limit == medium)
        #expect(controls.choose(current, undo: false))
        #expect(controls.choose(current, undo: true))
        #expect(sink.writes == [full, medium, full])
    }

    @Test func revisedLimitsOrLostStallOwnershipInvalidateBothActions() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.presentationSize = ultra
        sink.sizes = [small, medium, hd, full, ultra]
        await quality.bind(sink) { options(saver: true) }
        let item = try #require(quality.item(for: sink))
        await item.loadChoices()
        let stale = try stallActions(for: item, current: { false })
        let controls = try stallActions(for: item)
        let reduction = try #require(item.suggestedReduction)
        #expect(reduction.limit == medium)
        #expect(!stale.choose(reduction, undo: false))
        #expect(controls.choose(reduction, undo: false))
        #expect(!stale.choose(reduction, undo: true))
        await quality.refresh { options(.sd) }
        #expect(!controls.choose(reduction, undo: true))
        #expect(!controls.choose(reduction, undo: false))
        #expect(item.suggestedReduction == nil && sink.writes == [hd, medium, small])
    }

    @Test func aChangeOfActualEngineRetiresTheOfferAndCannotLowerKSPlayerQuality() throws {
        let context = PlayerSourceChoicePolicy.WindowedContext(sourceID: "same-file", sourceRevision: UUID(),
            episodeID: nil, scope: .standard)
        let itemID = UUID()
        let native = PlayerBufferingPolicy.Recovery(context: context, hasQueuedVersion: true,
            finder: nil, activeEngine: .avPlayer)
        let direct = try #require(PlayerBufferingPolicy.Recovery(context: context, hasQueuedVersion: true,
            finder: nil, activeEngine: .ksPlayer, qualityItemID: itemID))
        #expect(direct != native && direct.canReviewVersions && direct.qualityItemID == nil)
        for engine: PlayerEngineKind? in [nil, .ksPlayer] {
            #expect(PlayerBufferingPolicy.Recovery(context: context, hasQueuedVersion: false, finder: nil,
                activeEngine: engine, qualityItemID: itemID) == nil)
        }
        #expect(PlayerBufferingPolicy.surfaceFeedbackText(playbackState: .buffering, hasPlayedOnce: true,
            bufferedSecondsAhead: 4, decoderReady: false, activeEngine: .ksPlayer) == "VPStudio Player · Buffering…")
        #expect(PlayerBufferingPolicy.surfaceFeedbackText(playbackState: .buffering, hasPlayedOnce: true,
            bufferedSecondsAhead: 4, activeEngine: .avPlayer) == "Apple's player · Resuming playback…")
        #expect(PlayerBufferingPolicy.surfaceFeedbackText(playbackState: .buffering, hasPlayedOnce: true,
            bufferedSecondsAhead: 0, activeEngine: nil) == "Buffering…")
    }

    @Test func aReplacementCannotInheritAnOldQualityButton() async throws {
        let quality = PlayerStreamingQuality()
        let first = Sink()
        let replacement = Sink()
        for sink in [first, replacement] {
            sink.sizes = [hd, full, ultra]
            sink.presentationSize = ultra
            await quality.bind(sink) { .default }
            await quality.item(for: sink)?.loadChoices()
        }
        let initial = try #require(quality.item(for: first))
        let next = try #require(quality.item(for: replacement))
        let reduction = try #require(initial.suggestedReduction)
        let nextActions = try stallActions(for: next)
        #expect(!nextActions.choose(reduction, undo: false))
        #expect(!nextActions.choose(reduction, undo: true))
        #expect(first.writes.isEmpty && replacement.writes.isEmpty)
        let context = nextActions.offer.context
        let original = PlayerBufferingPolicy.Recovery(context: context, hasQueuedVersion: false,
            finder: nil, activeEngine: .avPlayer, qualityItemID: initial.id)
        #expect(original != nextActions.offer)
    }

    @Test func delayedQualityButtonAndUndoFitThePictureWithoutApplyingTheChoice() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.sizes = [hd, full, ultra]
        sink.presentationSize = ultra
        await quality.bind(sink) { .default }
        let item = try #require(quality.item(for: sink))
        await item.loadChoices()
        let reduction = try #require(item.suggestedReduction)
        for queued in [true, false] {
            let controls = try stallActions(for: item, hasOtherCopy: queued)
            for (name, width, height, size) in [("wide", CGFloat(620), CGFloat(96), DynamicTypeSize.large),
                    ("narrow", 292, 96, .large), ("largest", 386, 104, .accessibility5), ("compact", 240, 72, .accessibility5)] {
                for undo in [false, true] {
                    let label = undo ? AnyView(controls.actions(for: reduction, undo: true)) : AnyView(controls)
                    let subject = label.frame(width: width, height: height)
                        .background(Color(white: 0.88)).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
                    let image = try #require(ImageRenderer(content: subject).uiImage)
                    #expect(image.size.width == width && image.size.height == height)
                    if let root = ProcessInfo.processInfo.environment["VPSTUDIO_QUALITY_OUTPUT"] {
                        let file = "\(name)-\(queued ? "queue" : "only")-\(undo ? "undo" : "limit").png"
                        try #require(image.pngData()).write(to: URL(fileURLWithPath: root).appending(path: file))
                    }
                }
            }
        }
        #expect(sink.writes.isEmpty)
    }

    @Test func pictureShowsOnlyActionableLimitsAndRestoresAutoAtTheSavedCeiling() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.sizes = [ultra, full, hd, medium, small]
        await quality.bind(sink) { options(.hd1080p) }
        let item = try #require(quality.item(for: sink))
        await item.loadChoices()
        let controls = PlayerStreamingQualityControl(item: item, isCurrent: { true })
        #expect(item.choices == [hd, medium, small])
        for (width, type) in [(CGFloat(236), DynamicTypeSize.large), (300, .large), (388, .xxxLarge),
                              (236, .accessibility5), (420, .accessibility5)] {
            func render(_ name: String) throws -> Data {
                let subject = controls.frame(width: width).padding(12).background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, type).environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: subject).uiImage)
                #expect(image.size.width == width + 24)
                #expect(image.size.height >= VPSpace.minTapTarget * (type.isAccessibilitySize ? 4 : 2))
                let bytes = try #require(image.pngData())
                if let root = ProcessInfo.processInfo.environment["VPSTUDIO_QUALITY_OUTPUT"] {
                    let file = "choices-\(name)-\(Int(width))-\(type).png"
                    try bytes.write(to: URL(fileURLWithPath: root).appending(path: file))
                }
                return bytes
            }
            let original = try render("auto")
            #expect(item.selection == nil && sink.preferredMaximumResolution == full)
            controls.choose(hd)
            let limited = try render("limit")
            #expect(limited != original && sink.preferredMaximumResolution == hd)
            controls.choose(nil)
            #expect(try render("restored") == original)
        }
        #expect(sink.reads == 1)
        #expect(sink.writes == [full] + Array(repeating: [hd, full], count: 5).flatMap { $0 })
    }

    @Test func streamMenuSummaryFitsCompactAndAccessibilityWidths() async throws {
        let quality = PlayerStreamingQuality()
        let sink = Sink()
        sink.sizes = [small, medium, hd, full]
        await quality.bind(sink) { options(saver: true) }
        let item = try #require(quality.item(for: sink))
        await item.loadChoices()
        let menu = PlayerStreamingQualityControl(item: item, isCurrent: { true })
        for (name, selected, width, type) in [("auto", nil, CGFloat(390), DynamicTypeSize.large),
                                             ("lower", medium, 390, .large), ("large", nil, 320, .accessibility5)] {
            menu.choose(selected)
            let subject = menu.summary.padding(16).frame(width: width)
                .background(VPColor.abyss).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, type)
            let image = try #require(ImageRenderer(content: subject).uiImage)
            #expect(image.size.width == width && image.size.height > 60)
            if let root = ProcessInfo.processInfo.environment["VPSTUDIO_QUALITY_OUTPUT"] {
                try #require(image.pngData()).write(to: URL(fileURLWithPath: root).appending(path: "\(name).png"))
            }
        }
    }
}
#endif
