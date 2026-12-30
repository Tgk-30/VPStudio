#if os(visionOS)
import AVKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Native transition transport recovery", .serialized)
@MainActor
struct NativeAppleTransportRecoveryTests {
    @Test func pausedBindingRefreshRetainsTheMovieAndClock() async {
        let fixture = Fixture(rate: 0)
        let item = fixture.player.currentItem
        // Ordinary Pause/Expand keeps the current binding and subtitles.
        #expect(await !fixture.presenter.refreshPausedTransportBinding(player: fixture.player))
        fixture.presenter.recordPausedRendererReset(for: fixture.player)
        #expect(await fixture.presenter.refreshPausedTransportBinding(player: fixture.player))
        #expect(await !fixture.presenter.refreshPausedTransportBinding(player: fixture.player))
        #expect(fixture.controller.player === fixture.player && fixture.player.currentItem === item)
        #expect(fixture.player.rate == 0 && fixture.player.currentTime().seconds == 55)
        #expect(fixture.player.seekCount == 0)
        fixture.presenter.reset()
    }

    @Test func pausedBindingRefreshRejectsPlayingReplacedAndDetachedPlayers() async {
        let fixture = Fixture(rate: 0)
        fixture.presenter.recordPausedRendererReset(for: fixture.player)
        fixture.player.rate = 1
        #expect(await !fixture.presenter.refreshPausedTransportBinding(player: fixture.player))
        #expect(fixture.player.rate == 1 && fixture.controller.player === fixture.player)
        let other = AVPlayer()
        #expect(await !fixture.presenter.refreshPausedTransportBinding(player: other))
        fixture.player.rate = 0
        fixture.player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        #expect(await !fixture.presenter.refreshPausedTransportBinding(player: fixture.player))
        fixture.presenter.recordPausedRendererReset(for: fixture.player)
        fixture.presenter.reset()
        #expect(await !fixture.presenter.refreshPausedTransportBinding(player: fixture.player))
    }

    @Test func cancellingBeforeRebindDoesNotConsumeOwnedRendererRecovery() async {
        let fixture = Fixture(rate: 0)
        fixture.presenter.recordPausedRendererReset(for: fixture.player)
        #expect(await !fixture.presenter.refreshPausedTransportBinding(player: fixture.player, canContinue: { false }))
        #expect(await fixture.presenter.refreshPausedTransportBinding(player: fixture.player))
        #expect(fixture.controller.player === fixture.player && fixture.player.rate == 0)
        fixture.presenter.reset()
    }

    @Test func interruptedSeekDoesNotResumeAtTheWrongPosition() async {
        let fixture = Fixture(rate: 1.5)
        let task = Task { await fixture.restore() }
        await fixture.waitForSeek()
        fixture.player.completeSeek(false)
        await task.value
        #expect(fixture.player.rate == 0)
        #expect(fixture.player.currentTime().seconds == 55)
        fixture.presenter.reset()
    }

    @Test func missingAcknowledgementCannotHoldTransitionForever() async {
        let fixture = Fixture(rate: 1)
        var finished = false
        let task = Task { await fixture.restore(); finished = true }
        await fixture.waitForSeek()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(finished, "The 30ms seek acknowledgement budget must release the transition")
        fixture.player.completeSeek(false)
        await task.value
        #expect(fixture.player.rate == 0)
        fixture.presenter.reset()
    }

    @Test func resetInvalidatesPendingRecoveryBeforeItsAcknowledgement() async {
        let fixture = Fixture(rate: 1.5)
        var finished = false
        let task = Task { await fixture.restore(timeout: .seconds(30)); finished = true }
        await fixture.waitForSeek()
        fixture.presenter.reset()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(finished, "Close must release a pending seek wait without AVFoundation's callback")
        fixture.player.completeSeek(true)
        await task.value
        #expect(fixture.player.rate == 0 && fixture.controller.player == nil)
    }

    @Test func cancelledRecoveryDoesNotWaitForAVFoundation() async {
        let fixture = Fixture(rate: 1)
        var finished = false
        let task = Task { await fixture.restore(timeout: .seconds(30)); finished = true }
        await fixture.waitForSeek()
        task.cancel()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(finished)
        fixture.player.completeSeek(true)
        await task.value
        #expect(fixture.player.rate == 0)
        fixture.presenter.reset()
    }

    @Test func successfulSeekRetainsTheSameMovieRateAndExactPosition() async {
        let fixture = Fixture(rate: 1.5)
        let task = Task { await fixture.restore() }
        await fixture.waitForSeek()
        fixture.player.completeSeek(true)
        await task.value
        #expect(fixture.player.currentItem === fixture.snapshot.item)
        #expect(fixture.player.rate == 1.5 && fixture.player.currentTime().seconds == 45)
        #expect(fixture.player.lastTolerancesAreZero)
        fixture.presenter.reset()
    }

    @Test(arguments: [true, false])
    func acknowledgementAtTheWrongFrameRetriesOnceBeforeRestoringRate(_ retryLands: Bool) async {
        let fixture = Fixture(rate: 1.5)
        defer { fixture.presenter.reset() }
        // A faulty same-item move can leave the original rate running at
        // the wrong clock. There must be no playback during correction.
        fixture.player.rate = 1.5
        let task = Task { await fixture.restore(timeout: .seconds(2)) }
        await fixture.waitForSeek()
        #expect(fixture.player.rate == 0)
        fixture.player.completeSeek(true, landing: 12)
        await fixture.waitForSeek(2)
        #expect(fixture.player.rate == 0)
        fixture.player.completeSeek(true, landing: retryLands ? nil : 45.04)
        await task.value
        #expect(fixture.player.seekCount == 2 && fixture.player.lastTolerancesAreZero)
        #expect(fixture.player.currentItem === fixture.snapshot.item)
        #expect(fixture.player.rate == (retryLands ? 1.5 : 0))
        #expect(abs(fixture.player.currentTime().seconds - (retryLands ? 45 : 45.04)) < 0.00001)
    }

    @Test func pausedRecoveryRequestsAnExactSeekWhenTheClockDisappears() async {
        let fixture = Fixture(rate: 0)
        defer { fixture.presenter.reset() }
        fixture.player.setClock(.nan)
        let task = Task { await fixture.restore(timeout: .seconds(2)) }
        await fixture.waitForSeek()
        fixture.player.completeSeek(true)
        await task.value
        #expect(fixture.player.rate == 0 && fixture.player.currentTime().seconds == 45)
        #expect(fixture.player.currentItem === fixture.snapshot.item && fixture.player.lastTolerancesAreZero)
    }

    @Test func reversedExpansionRecoversTheSamePausedDecodedPicture() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeFileCaptionPicture.mp4")
        let asset = AVURLAsset(url: file)
        try #require(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(output)
        let target = 2.25
        let displaced = 4.25
        func picture(at time: Double) async throws -> Data {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                var display = CMTime.invalid
                if let frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &display),
                   AVPlayerSeekRequest.acceptsLanding(actual: display.seconds, target: time) {
                    try #require(CVPixelBufferGetWidth(frame) == 96 && CVPixelBufferGetHeight(frame) == 64)
                    CVPixelBufferLockBaseAddress(frame, .readOnly)
                    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
                    let base = try #require(CVPixelBufferGetBaseAddressOfPlane(frame, 0))
                    let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
                    return (0..<64).reduce(into: Data()) { $0.append(Data(bytes: base.advanced(by: $1 * stride), count: 96)) }
                }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            throw CocoaError(.fileReadCorruptFile)
        }

        var shiftedPicture: Data?
        let presenter = NativeApplePlayerPresentation { _, destination in
            #expect(destination == .expanded)
            let displacedSeek = AVPlayerSeekRequest(player: player, to: displaced)
            #expect(await displacedSeek.wait(timeout: .seconds(4)) == .completed)
            shiftedPicture = try? await picture(at: displaced)
            return .reversed(reason: .transitionCancelled)
        }
        defer {
            presenter.reset()
            item.remove(output)
            player.replaceCurrentItem(with: nil)
        }
        let blank = AnyView(EmptyView())
        let title = NativePlayerInformation(title: "Silent position recovery")
        let controller = presenter.embeddedController(player: player, information: title, overlay: blank,
            interactiveOverlay: false, subtitles: blank, tools: blank)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 4)
        let initialSeek = AVPlayerSeekRequest(player: player, to: target)
        try #require(await initialSeek.wait(timeout: .seconds(4)) == .completed)
        let original = try await picture(at: target)
        let expanded = await presenter.present(player: player, information: title, preferredPlaybackRate: 1.5,
            overlay: blank, interactiveOverlay: false, configurePlacement: { _ in })
        #expect(!expanded && !presenter.isPresented && !presenter.isTransitioning)
        #expect(!controller.showsPlaybackControls && controller.player === player && player.currentItem === item)
        #expect(player.rate == 0 && AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
        let shifted = try #require(shiftedPicture)
        let restored = try await picture(at: target)
        #expect(restored == original && restored != shifted)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_TRANSITION_OUTPUT"] {
            let url = URL(fileURLWithPath: folder)
            try restored.write(to: url.appendingPathComponent("transition-restored-2.250-luma.raw"))
            try shifted.write(to: url.appendingPathComponent("transition-displaced-4.250-luma.raw"))
        }
    }

    @Test(arguments: [false, true])
    func obsoleteCaptionRequestReturnsTheOriginalAtTheHeldClock(usesRenditions: Bool) async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let asset = AVURLAsset(url: root.appendingPathComponent(
            "VPStudioTests/Fixtures/NativeMedia/NativeFileCaptionPicture.mp4"))
        try #require(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let original = AVPlayerItem(asset: asset)
        let originalOutput = AVPlayerItemVideoOutput()
        original.add(originalOutput)
        defer { original.remove(originalOutput) }
        let player = AVPlayer(playerItem: original)
        let target = 2.25
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let source = NativeLoadedSubtitleHLS.Source(id: 67, name: "Imported", language: "en", offset: 0.25,
            cues: [.init(id: 1, startTime: 2, endTime: 3.5, text: "BLUE WINDOW")])
        let other = NativeLoadedSubtitleHLS.Source(id: 73, name: "French", language: "fr", offset: 0,
            cues: [.init(id: 1, startTime: 2, endTime: 3.5, text: "FENÊTRE BLEUE")])
        let rendition = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original,
            sources: usesRenditions ? [source, other] : [source],
            preferredID: source.id, sourceTime: target, scratch: scratch)
        let alternate = rendition.item
        let alternateOutput = AVPlayerItemVideoOutput()
        alternate.add(alternateOutput)
        defer { alternate.remove(alternateOutput) }
        let vod = alternate as? NativeMediaVODPlayerItem
        defer { vod?.nativeMediaSession.stop() }
        try #require((vod != nil) == usesRenditions)
        let preferred = try #require(rendition.preferredLoadedOption)
        #expect(rendition.loadedID(for: preferred) == source.id)
        var unexpectedTransition = false
        let presenter = NativeApplePlayerPresentation { _, _ in
            unexpectedTransition = true
            return .reversed(reason: .transitionCancelled)
        }
        defer { presenter.reset(); player.replaceCurrentItem(with: nil) }
        let blank = AnyView(EmptyView())
        let title = NativePlayerInformation(title: "Silent caption rollback")
        let controller = presenter.embeddedController(player: player, information: title, overlay: blank,
            interactiveOverlay: false, subtitles: blank, tools: blank)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 4)
        let seek = AVPlayerSeekRequest(player: player, to: target)
        try #require(await seek.wait(timeout: .seconds(4)) == .completed)
        var alternateClock: Double?
        var alternateRate: Float?
        let loaded = NativeApplePlayerPresentation.LoadedTextRequest(rendition: rendition, original: original,
            ownsPlayer: { controller.player === player }, ownsSelection: {
                guard player.currentItem === alternate else { return true }
                // AVFoundation can apply automatic selection while the item
                // is mounting. This checks ownership before the presenter
                // reasserts a valid request's mapped choice for Expanded.
                alternateClock = player.currentTime().seconds
                alternateRate = player.rate
                return false
            }, selectSubtitleInWindow: { _ in Issue.record("Obsolete entry updated an embedded choice") },
            selectLoadedInWindow: { _ in Issue.record("Obsolete entry updated a loaded choice") },
            selectAudioInWindow: { _ in Issue.record("Obsolete entry updated an audio choice") })
        let expanded = await presenter.present(player: player, information: title, preferredPlaybackRate: 1.5,
            overlay: blank, interactiveOverlay: false, loadedText: loaded, configurePlacement: { _ in })
        let positioned = try #require(alternateClock)
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: positioned, target: target))
        #expect(alternateRate == 0 && !unexpectedTransition)
        #expect(!expanded && !presenter.isPresented && !presenter.isTransitioning && !presenter.routesLoadedTextNatively)
        #expect(controller.player === player && player.currentItem === original && player.rate == 0)
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
    }

    @Test(arguments: [false, true])
    func selectedLoadedCaptionMustStillOwnTheNativeEntry(stillSelected: Bool) async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let asset = AVURLAsset(url: root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeFileCaptionPicture.mp4"))
        try #require(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let original = AVPlayerItem(asset: asset), player = AVPlayer(playerItem: original)
        let target = 2.25
        let sources: [NativeLoadedSubtitleHLS.Source] = [
            .init(id: 67, name: "Imported", language: "en", offset: 0,
                  cues: [.init(id: 1, startTime: 2, endTime: 3.5, text: "BLUE WINDOW")]),
            .init(id: 73, name: "French", language: "fr", offset: 0,
                  cues: [.init(id: 1, startTime: 2, endTime: 3.5, text: "FENÊTRE BLEUE")])
        ]
        let rendition = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original,
            sources: sources, preferredID: 67, sourceTime: target, scratch: FileManager.default.temporaryDirectory)
        let alternate = try #require(rendition.item as? NativeMediaVODPlayerItem)
        defer { alternate.nativeMediaSession.stop() }
        let originalOutput = AVPlayerItemVideoOutput()
        let alternateOutput = AVPlayerItemVideoOutput()
        original.add(originalOutput)
        alternate.add(alternateOutput)
        defer { original.remove(originalOutput); alternate.remove(alternateOutput) }
        let preferred = try #require(rendition.preferredLoadedOption)
        #expect(rendition.loadedID(for: preferred) == 67)
        var transitionRequests = 0
        let presenter = NativeApplePlayerPresentation { _, _ in
            transitionRequests += 1
            if stillSelected {
                #expect(player.currentItem === alternate && player.rate == 0)
                #expect(alternate.currentMediaSelection.selectedMediaOption(in: rendition.group) == preferred)
                #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
            }
            return .reversed(reason: .transitionCancelled)
        }
        defer { presenter.reset(); player.replaceCurrentItem(with: nil) }
        let blank = AnyView(EmptyView()), title = NativePlayerInformation(title: "Preserve selected captions")
        let controller = presenter.embeddedController(player: player, information: title, overlay: blank,
            interactiveOverlay: false, subtitles: blank, tools: blank)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 4)
        try #require(await AVPlayerSeekRequest(player: player, to: target).wait(timeout: .seconds(4)) == .completed)
        let loaded = NativeApplePlayerPresentation.LoadedTextRequest(rendition: rendition, original: original,
            ownsPlayer: { controller.player === player }, ownsSelection: { stillSelected },
            selectSubtitleInWindow: { _ in Issue.record("Aborted expansion changed embedded subtitles") },
            selectLoadedInWindow: { _ in Issue.record("Aborted expansion changed imported subtitles") },
            selectAudioInWindow: { _ in Issue.record("Aborted expansion changed audio") })
        let opened = await presenter.present(player: player, information: title, preferredPlaybackRate: 1.25,
            overlay: blank, interactiveOverlay: false, loadedText: loaded, configurePlacement: { _ in })
        #expect(transitionRequests == (stillSelected ? 1 : 0), "A refused selection must not launch captionless Expand")
        #expect(!opened && !presenter.isTransitioning && !presenter.routesLoadedTextNatively)
        #expect(player.currentItem === original && player.rate == 0)
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
    }

    @Test(arguments: ["embedded", "import", "superseded", "optionalSeekFailure", "requiredSeekFailure",
                      "retiredOptionalSeek", "originalSeekFailure"])
    func indexedMatroskaLoadedCaptionHandoffKeepsTheDecodedPausedPicture(scenario: String) async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeMediaForcedDialogue.mkv")
        let target = 3.25
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: target)
        let original = NativeMediaVODPlayerItem(url: endpoint, session: session)
        try #require(try await original.asset.loadTracks(withMediaType: .audio).isEmpty)
        let originalGroup = try #require(try await original.asset.loadMediaSelectionGroup(for: .legible))
        let french = try #require(originalGroup.options.first { $0.extendedLanguageTag == "fr" })
        try #require(originalGroup.allowsEmptySelection)
        let selectsImport = scenario == "import" || scenario == "requiredSeekFailure"
        let refusesAlternate = ["optionalSeekFailure", "requiredSeekFailure", "retiredOptionalSeek", "originalSeekFailure"].contains(scenario)
        let refusesRecovery = scenario == "originalSeekFailure"
        let shouldRequestTransition = !refusesAlternate || scenario == "optionalSeekFailure"
        let originalChoice = selectsImport ? nil : french
        let captionTrack = try #require(original.authoredCaptionTrack(for: french))
        let captionWindow = try #require(session.captionWindow(track: captionTrack, at: target))
        try #require(try await session.loadCaptionWindow(captionWindow))

        let texts = [("Brazil Dialogue", "pt-BR", "DIALOGUE BRAZIL"),
                     ("Portugal Dialogue", "pt-PT", "DIALOGUE PORTUGAL"),
                     ("Japanese Dialogue", "ja", "DIALOGUE JAPANESE"),
                     ("Spanish Dialogue", "es", "DIALOGUE SPANISH")]
        let sources: [NativeLoadedSubtitleHLS.Source] = texts.enumerated().map { index, text in
            .init(id: 20 + index, name: text.0, language: text.1, offset: 0,
                  cues: [.init(id: 1, startTime: 2.75, endTime: 4, text: text.2)])
        }
        let rendition = try await NativeLoadedSubtitleRendition.prepareHLS(original: original,
            sources: sources, preferredID: selectsImport ? 20 : nil, sourceTime: target)
        let alternate = try #require(rendition.item as? NativeMediaVODPlayerItem)
        let preferred: AVMediaSelectionOption
        if selectsImport {
            preferred = try #require(rendition.preferredLoadedOption)
            #expect(rendition.loadedID(for: preferred) == 20)
        } else {
            let mapping = try #require(rendition.embedded)
            preferred = try #require(rendition.group.options.first { mapping.original(for: $0) == french })
        }
        #expect(rendition.group.options.count == 7)
        try #require(try await alternate.asset.loadTracks(withMediaType: .audio).isEmpty)

        let player = AlternateSeekFailurePlayer()
        player.isMuted = true
        func attachVideoOutput(_ item: AVPlayerItem) -> AVPlayerItemVideoOutput {
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
            item.add(output)
            return output
        }
        let originalOutput = attachVideoOutput(original)
        let alternateOutput = attachVideoOutput(alternate)
        player.replaceCurrentItem(with: original)
        defer {
            player.replaceCurrentItem(with: nil)
            original.remove(originalOutput)
            alternate.remove(alternateOutput)
        }
        func heldPicture(from item: AVPlayerItem, output: AVPlayerItemVideoOutput) async throws -> Data {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                try #require(player.currentItem === item && player.rate == 0)
                var display = CMTime.invalid
                if let frame = output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &display),
                   AVPlayerSeekRequest.acceptsLanding(actual: display.seconds, target: target) {
                    try #require(CVPixelBufferGetWidth(frame) == 320 && CVPixelBufferGetHeight(frame) == 180)
                    try #require(CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess)
                    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
                    let base = try #require(CVPixelBufferGetBaseAddressOfPlane(frame, 0))
                    let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
                    return (0..<180).reduce(into: Data()) {
                        $0.append(Data(bytes: base.advanced(by: $1 * stride), count: 320))
                    }
                }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            throw CocoaError(.fileReadCorruptFile)
        }

        let blank = AnyView(EmptyView()), title = NativePlayerInformation(title: "Forced dialogue")
        var transitionRequests = 0
        var ownsCaptionSelection = true
        var offeredPicture: Data?
        let presenter = NativeApplePlayerPresentation { _, destination in
            transitionRequests += 1
            let willOfferOriginal = scenario == "optionalSeekFailure"
            let item = willOfferOriginal ? original : alternate
            let group = willOfferOriginal ? originalGroup : rendition.group
            #expect(destination == .expanded && player.currentItem === item)
            #expect(item.currentMediaSelection.selectedMediaOption(in: group) == (willOfferOriginal ? french : preferred))
            #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
            do { offeredPicture = try await heldPicture(from: item, output: willOfferOriginal ? originalOutput : alternateOutput) }
            catch { Issue.record("The captioned HLS item did not draw the held picture: \(error)") }
            if scenario == "superseded" {
                ownsCaptionSelection = false
                original.select(nil, in: originalGroup)
            }
            return .reversed(reason: .transitionCancelled)
        }
        defer { presenter.reset() }
        let controller = presenter.embeddedController(player: player, information: title, overlay: blank,
            interactiveOverlay: false, subtitles: blank, tools: blank, subtitleGroup: originalGroup)
        let seek = AVPlayerSeekRequest(player: player, to: target)
        try #require(await seek.wait(timeout: .seconds(8)) == .completed)
        let initial = try await heldPicture(from: original, output: originalOutput)
        original.select(french, in: originalGroup)
        if originalChoice == nil { original.select(nil, in: originalGroup) }
        try #require(original.currentMediaSelection.selectedMediaOption(in: originalGroup) == originalChoice)
        try #require(!original.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: originalGroup))
        if refusesAlternate { player.refuseAlternate(alternate, andRecoveryOf: refusesRecovery ? original : nil) }
        let loaded = NativeApplePlayerPresentation.LoadedTextRequest(rendition: rendition, original: original,
            ownsPlayer: { controller.player === player }, ownsSelection: {
                ownsCaptionSelection && !(scenario == "retiredOptionalSeek" && player.didRefuseAlternate)
            },
            selectSubtitleInWindow: { _ in Issue.record("Reversed Expand changed original subtitles") },
            selectLoadedInWindow: { _ in Issue.record("Reversed Expand changed the selected import") },
            selectAudioInWindow: { _ in Issue.record("Reversed Expand changed audio") })
        let expanded = await presenter.present(player: player, information: title, preferredPlaybackRate: 1,
            overlay: blank, interactiveOverlay: false, loadedText: loaded, configurePlacement: { _ in })
        #expect(!expanded && !presenter.isTransitioning && !presenter.routesLoadedTextNatively)
        #expect(transitionRequests == (shouldRequestTransition ? 1 : 0), "Only an owned optional failure can still offer the restored movie to Expanded.")
        #expect(player.didRefuseAlternate == refusesAlternate && player.didRefuseRecovery == refusesRecovery)
        #expect(player.currentItem === original && player.rate == 0)
        if scenario != "retiredOptionalSeek" {
            #expect(original.currentMediaSelection.selectedMediaOption(in: originalGroup)
                == (scenario == "superseded" ? nil : originalChoice))
            if scenario != "superseded" {
                #expect(!original.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: originalGroup))
            }
        }
        let returnedCaption = presenter.captionContent(at: target)?.dialogue.map(\.text).joined()
        if scenario != "retiredOptionalSeek" && !refusesRecovery {
            #expect((returnedCaption?.contains("DIALOGUE FRANÇAIS") == true) == (originalChoice != nil && scenario != "superseded"))
        }
        guard !refusesRecovery else { return }
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
        if shouldRequestTransition { #expect(offeredPicture == initial) }
        else { #expect(offeredPicture == nil) }
        let returned = try await heldPicture(from: original, output: originalOutput)
        #expect(initial == returned)
        // Independent decode of source picture 78 at 24 fps; adjacent
        // pictures have different content, so a stale picture cannot pass.
        let expected = "43d5cc75d9e446e2d204ccd568e78ce04da72067da24210e13db802ba47c3af4"
        #expect(SHA256.hash(data: returned).map { String(format: "%02x", $0) }.joined() == expected)
        #expect(session.snapshot.videoEncodingAttempts == 0)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_TRANSITION_OUTPUT"] {
            let output = URL(fileURLWithPath: folder, isDirectory: true)
            var frames = [("matroska-original", initial), ("matroska-returned", returned)]
            if let offeredPicture { frames.append(("matroska-offered", offeredPicture)) }
            for (name, picture) in frames {
                try picture.write(to: output.appendingPathComponent("\(name)-\(scenario).y"))
            }
        }
    }

    @Test func directRemoteCaptionReachesNativeExpandWithoutDownloadingTheMovie() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeLocalChapteredCaption.mp4")
        let bytes = try Data(contentsOf: file)
        let origin = try NativeMediaRangeFixtureServer(media: bytes, avAssetContentType: "video/mp4")
        defer { origin.stop() }
        let url = try origin.start()
        let stream = StreamInfo(streamURL: url, quality: .hd1080p, codec: .h264, audio: .unknown, source: .unknown,
            hdr: .sdr, fileName: "Lighthouse.1080p.mp4", sizeBytes: Int64(bytes.count), debridService: "fixture")
            .markingTrustedConfiguredServerURL()
        #expect(url.pathExtension.isEmpty)
        let original = AVPlayerItem(url: url), player = AVPlayer(playerItem: original)
        try #require(try await original.asset.loadTracks(withMediaType: .audio).isEmpty)
        let target = 30.125
        let sources: [NativeLoadedSubtitleHLS.Source] = [
            .init(id: 67, name: "Imported English", language: "en", offset: 0.375,
                  cues: [.init(id: 1, startTime: 29.5, endTime: 33, text: "BLUE WINDOW")])
        ]
        let blank = AnyView(EmptyView()), title = NativePlayerInformation(title: "Lighthouse")
        var transitionRequests = 0
        var mountedAlternate: NativeMediaVODPlayerItem?
        var expectedCaption: (AVMediaSelectionGroup, AVMediaSelectionOption)?
        let presenter = NativeApplePlayerPresentation { _, destination in
            transitionRequests += 1
            #expect(destination == .expanded && player.currentItem === mountedAlternate && player.rate == 0)
            if let (group, option) = expectedCaption {
                #expect(mountedAlternate?.currentMediaSelection.selectedMediaOption(in: group) == option)
            } else {
                Issue.record("The selected import was not mapped to a native option")
            }
            #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
            return .reversed(reason: .transitionCancelled)
        }
        defer { presenter.reset(); player.replaceCurrentItem(with: nil) }
        let controller = presenter.embeddedController(player: player, information: title, overlay: blank,
            interactiveOverlay: false, subtitles: blank, tools: blank)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 4)
        try #require(await AVPlayerSeekRequest(player: player, to: target).wait(timeout: .seconds(4)) == .completed)
        let before = origin.responseBodyByteCount
        let beforeRequests = origin.receivedRequests.count
        var unavailable = false
        let prepared = await PlayerAppleTheaterPreflight.prepare(isCurrent: { player.currentItem === original },
            prepareCaptions: {
                #if VPSTUDIO_PRIOR_DIRECT_CAPTION
                // The shipped path treated this remote asset as a local file.
                try? await NativeLoadedSubtitleRendition.prepareLocalFile(original: original,
                    sources: sources, preferredID: 67, sourceTime: target, scratch: FileManager.default.temporaryDirectory)
                #else
                do {
                    return try await NativeLoadedSubtitleRendition.prepareRemoteProgressive(original: original, stream: stream,
                        sources: sources, preferredID: 67, sourceTime: target)
                } catch {
                    Issue.record("Remote caption adapter rejected the fixture: \(error)")
                    return nil
                }
                #endif
            }, requiresLoadedCaption: true, onCaptionTimeout: {
                Issue.record("Expansion timed out before preparing the selected caption")
            }, onCaptionUnavailable: { unavailable = true }, leaveAppSpace: { true })
        let rendition = try #require(prepared?.caption, "Direct remote media must carry the selected caption into Expand")
        #expect(!unavailable && player.rate == 0 && player.currentItem === original)
        let alternate = try #require(rendition.item as? NativeMediaVODPlayerItem)
        mountedAlternate = alternate
        let session = alternate.nativeMediaSession
        defer { session.stop() }
        let preferred = try #require(rendition.preferredLoadedOption)
        expectedCaption = (rendition.group, preferred)
        #expect(rendition.loadedID(for: preferred) == 67)
        #expect(alternate.authoredChapters?.map(\.startTime) == [0, target, 54.125])
        #expect(session.authoredRenditionCounts?.audio == 0 && session.authoredRenditionCounts?.text == 1)
        let masterURL = try #require((alternate.asset as? AVURLAsset)?.url)
        func fetch(_ url: URL) async throws -> String {
            let (data, response) = try await URLSession.shared.data(from: url)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)
            return String(decoding: data, as: UTF8.self)
        }
        let master = try await fetch(masterURL)
        let line = try #require(master.split(separator: "\n").first { $0.contains("NAME=\"Imported English") })
        let relative = try #require(line.components(separatedBy: "URI=\"").last?.dropLast())
        let variant = try #require(URL(string: String(relative), relativeTo: masterURL)?.absoluteURL)
        let playlist = try await fetch(variant)
        // The first demand near the held clock contains the import; don't
        // need to fetch the remaining source segments to establish readiness.
        var cueFound = false
        for path in playlist.split(separator: "\n") where path.hasSuffix(".vtt") {
            let segment = try #require(URL(string: String(path), relativeTo: variant)?.absoluteURL)
            if try await fetch(segment).contains("BLUE WINDOW") { cueFound = true; break }
        }
        #expect(cueFound && master.contains("TIME-OFFSET=30.125000,PRECISE=YES"))
        let loaded = NativeApplePlayerPresentation.LoadedTextRequest(rendition: rendition, original: original,
            ownsPlayer: { controller.player === player }, ownsSelection: { true },
            selectSubtitleInWindow: { _ in Issue.record("Reversed Expand changed embedded subtitles") },
            selectLoadedInWindow: { _ in Issue.record("Reversed Expand changed the imported track") },
            selectAudioInWindow: { _ in Issue.record("Reversed Expand changed audio") })
        let expanded = await presenter.present(player: player, information: title, preferredPlaybackRate: 1,
            overlay: blank, interactiveOverlay: false, loadedText: loaded, configurePlacement: { _ in })
        let transmitted = origin.responseBodyByteCount - before
        let requests = Array(origin.receivedRequests.dropFirst(beforeRequests))
        let ranges = requests.compactMap { request in
            request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range:") }
        }
        print("QA_REMOTE_CAPTION originBytes=\(transmitted) fullBytes=\(bytes.count) newRequests=\(requests.count) ranges=\(ranges)")
        #expect(transmitted > 0 && transmitted < bytes.count)
        #expect(ranges.count == requests.count)
        #expect(!expanded && transitionRequests == 1 && session.snapshot.videoEncodingAttempts == 0)
        #expect(player.currentItem === original && player.rate == 0)
        #expect(AVPlayerSeekRequest.acceptsLanding(actual: player.currentTime().seconds, target: target))
    }

    @Test func repeatedNativeReturnJoinsTheOriginalPositionRecovery() async throws {
        let player = ControlledTransportPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        player.setClock(45)
        var transition: CheckedContinuation<Void, Never>?
        var requests = 0
        let presenter = NativeApplePlayerPresentation { _, destination in
            #expect(destination == .embedded)
            requests += 1
            await withCheckedContinuation { transition = $0 }
            return .completed
        }
        let blank = AnyView(EmptyView())
        let controller = presenter.embeddedController(player: player, information: .init(title: "One Return"),
            overlay: blank, interactiveOverlay: false, subtitles: blank, tools: blank)
        defer {
            transition?.resume()
            presenter.reset()
        }
        var firstFinished = false
        let first = Task { await presenter.dismiss(); firstFinished = true }
        var deadline = ContinuousClock.now + .seconds(2)
        while transition == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let held = try #require(transition)
        // The framework has moved the clock, but the first Return still
        // owns the requested position. A repeated Return must not adopt 91.
        player.setClock(91)
        var repeatStarted = false
        var repeatFinished = false
        let repeated = Task {
            repeatStarted = true
            await presenter.dismiss()
            repeatFinished = true
        }
        deadline = ContinuousClock.now + .seconds(2)
        while !repeatStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        transition = nil
        held.resume()
        deadline = ContinuousClock.now + .seconds(2)
        while player.seekCount == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(80))
        #expect(requests == 1 && player.seekCount == 1)
        #expect(presenter.isTransitioning && !firstFinished && !repeatFinished,
                "Both Return requests must wait for the original transport recovery")
        player.completeSeek(true)
        await first.value
        await repeated.value
        #expect(controller.player === player && player.rate == 0)
        #expect(player.currentTime().seconds == 45)
        #expect(!presenter.isTransitioning && firstFinished && repeatFinished)
    }

    @Test func newerRecoverySupersedesTheOldWaitWithoutItsCallback() async {
        let fixture = Fixture(rate: 1.5)
        var finished = false
        let task = Task { await fixture.restore(timeout: .seconds(30)); finished = true }
        await fixture.waitForSeek()
        let newer = NativeApplePlayerPresentation.TransportSnapshot(player: fixture.player)
        await fixture.presenter.restoreTransport(newer, player: fixture.player, controller: fixture.controller)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(finished)
        fixture.player.completeSeek(true)
        await task.value
        #expect(fixture.player.rate == 0)
        fixture.presenter.reset()
    }

    @Test func successfulPausedRecoveryDoesNotStartPlayback() async {
        let fixture = Fixture(rate: 0)
        let task = Task { await fixture.restore() }
        await fixture.waitForSeek()
        fixture.player.completeSeek(true)
        await task.value
        #expect(fixture.player.rate == 0 && fixture.player.currentTime().seconds == 45)
        fixture.presenter.reset()
    }

    @Test func replacingTheMovieCannotResumeTheOldTransport() async {
        let fixture = Fixture(rate: 1.5)
        let task = Task { await fixture.restore() }
        await fixture.waitForSeek()
        let replacement = AVPlayerItem(asset: AVMutableComposition())
        fixture.player.replaceCurrentItem(with: replacement)
        fixture.player.completeSeek(true)
        await task.value
        #expect(fixture.player.currentItem === replacement && fixture.player.rate == 0)
        fixture.presenter.reset()
    }

    @Test func playingTransitionDoesNotSeekBackToAnEarlierFrame() async {
        let fixture = Fixture(rate: 1.5)
        fixture.player.rate = 1.5
        let snapshot = NativeApplePlayerPresentation.TransportSnapshot(
            item: fixture.player.currentItem, time: CMTime(seconds: 45, preferredTimescale: 600), rate: 1.5,
            playingSince: ProcessInfo.processInfo.systemUptime - 8)
        await fixture.presenter.restoreTransport(snapshot, player: fixture.player, controller: fixture.controller)
        #expect(fixture.player.seekCount == 0 && fixture.player.currentTime().seconds == 55)
        #expect(fixture.player.rate == 1.5)
        fixture.presenter.reset()
    }

    @Test func onlyPlausibleForwardProgressSkipsTimeRecovery() {
        let start = CMTime(seconds: 45, preferredTimescale: 600)
        let running = NativeApplePlayerPresentation.TransportSnapshot(item: nil, time: start, rate: 1.5, playingSince: 100)
        let held = NativeApplePlayerPresentation.TransportSnapshot(item: nil, time: start, rate: 0)
        #expect(!running.needsPositionRecovery(actual: 45, now: 102))
        #expect(!running.needsPositionRecovery(actual: 48, now: 102))
        #expect(running.needsPositionRecovery(actual: 44.8, now: 102))
        #expect(running.needsPositionRecovery(actual: 49, now: 102))
        #expect(running.needsPositionRecovery(actual: .nan, now: 102))
        #expect(held.needsPositionRecovery(actual: 48, now: 102))
    }

    @MainActor private final class Fixture {
        let presenter = NativeApplePlayerPresentation()
        let player = ControlledTransportPlayer(playerItem: AVPlayerItem(asset: AVMutableComposition()))
        let controller: AVPlayerViewController
        let snapshot: NativeApplePlayerPresentation.TransportSnapshot

        init(rate: Float) {
            player.setClock(45)
            player.rate = rate
            snapshot = .init(player: player)
            let empty = AnyView(EmptyView())
            controller = presenter.embeddedController(player: player, information: .init(title: "Transport control"), overlay: empty,
                interactiveOverlay: false, subtitles: empty, tools: empty)
            player.setClock(55)
            player.rate = 0
        }

        func restore(timeout: Duration = .milliseconds(30)) async {
            await presenter.restoreTransport(snapshot, player: player, controller: controller, seekTimeout: timeout)
        }

        func waitForSeek(_ expectedCount: Int = 1) async {
            let deadline = ContinuousClock.now + .seconds(2)
            while player.seekCount < expectedCount, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
            #expect(player.seekCount == expectedCount)
        }
    }
}

/// Fault-injects acknowledgements only for specified items; real AVFoundation
/// still loads, seeks and decodes the original picture for all other requests.
private final class AlternateSeekFailurePlayer: AVPlayer, @unchecked Sendable {
    private let lock = NSLock()
    private var alternate: ObjectIdentifier?
    private var original: ObjectIdentifier?
    private var refusedAlternate = false
    private var refusedRecovery = false

    var didRefuseAlternate: Bool { lock.withLock { refusedAlternate } }
    var didRefuseRecovery: Bool { lock.withLock { refusedRecovery } }

    func refuseAlternate(_ item: AVPlayerItem, andRecoveryOf original: AVPlayerItem?) {
        lock.withLock {
            alternate = ObjectIdentifier(item)
            self.original = original.map(ObjectIdentifier.init)
        }
    }

    override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
                       completionHandler: @escaping @Sendable (Bool) -> Void) {
        let identity = currentItem.map(ObjectIdentifier.init)
        let refuse = lock.withLock {
            guard let identity else { return false }
            if identity == alternate { refusedAlternate = true; return true }
            if refusedAlternate, identity == original { refusedRecovery = true; return true }
            return false
        }
        if refuse { completionHandler(false) }
        else { super.seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter, completionHandler: completionHandler) }
    }
}

/// Controls only transport acknowledgements. This is not a media-decoding oracle.
private final class ControlledTransportPlayer: AVPlayer, @unchecked Sendable {
    private let lock = NSLock()
    private var clock = CMTime.zero
    private var requestedTime = CMTime.zero
    private var transportRate: Float = 0
    private var completion: (@Sendable (Bool) -> Void)?
    private var seeks = 0
    private var zeroTolerances = false

    var seekCount: Int { lock.withLock { seeks } }
    var lastTolerancesAreZero: Bool { lock.withLock { zeroTolerances } }
    override var rate: Float {
        get { lock.withLock { transportRate } }
        set { lock.withLock { transportRate = newValue } }
    }
    override func currentTime() -> CMTime { lock.withLock { clock } }
    func setClock(_ seconds: Double) {
        lock.withLock { clock = seconds.isFinite ? CMTime(seconds: seconds, preferredTimescale: 600) : .invalid }
    }
    override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
                       completionHandler: @escaping @Sendable (Bool) -> Void) {
        lock.withLock {
            seeks += 1
            requestedTime = time
            zeroTolerances = toleranceBefore == .zero && toleranceAfter == .zero
            completion = completionHandler
        }
    }
    func completeSeek(_ completed: Bool, landing: Double? = nil) {
        let callback = lock.withLock {
            if completed, completion != nil {
                clock = landing.map { CMTime(seconds: $0, preferredTimescale: 600) } ?? requestedTime
            }
            let callback = completion
            completion = nil
            return callback
        }
        callback?(completed)
    }
}
#endif
