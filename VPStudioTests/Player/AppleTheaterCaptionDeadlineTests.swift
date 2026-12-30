import Foundation
import Testing
@testable import VPStudio
#if os(visionOS)
import AVFoundation
import AVKit
import CryptoKit
import SwiftUI
import UIKit
#endif

@MainActor
@Suite("Expanded subtitle preparation does not strand playback", .serialized)
struct AppleTheaterCaptionDeadlineTests {
    @Test(arguments: [false, true], [false, true])
    func onlyAMissingSelectedCaptionStopsExpand(requiresCaption: Bool, hasCaption: Bool) async {
        var notices = 0
        var roomExits = 0
        let result = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
            prepareCaptions: { hasCaption ? "selected subtitle" : nil },
            requiresLoadedCaption: requiresCaption,
            onCaptionTimeout: { Issue.record("The loader replied before the deadline.") },
            onCaptionUnavailable: { notices += 1 },
            leaveAppSpace: { roomExits += 1; return true })

        if requiresCaption && !hasCaption {
            #expect(result == nil)
            #expect(notices == 1 && roomExits == 0)
        } else {
            #expect(result != nil && result?.caption == (hasCaption ? "selected subtitle" : nil))
            #expect(notices == 0 && roomExits == 1)
        }
    }

    #if os(visionOS)
    @Test func unavailableCaptionFeedbackRendersAtNormalAndAccessibilityTextSizes() throws {
        guard let destination = ProcessInfo.processInfo.environment["VPSTUDIO_EXPAND_CAPTION_FEEDBACK_OUTPUT"] else { return }
        let folder = URL(fileURLWithPath: destination, isDirectory: true)
        let configurations: [(String, DynamicTypeSize, CGFloat)] = [
            ("standard", .large, 440), ("accessibility5", .accessibility5, 350)
        ]
        for (label, size, width) in configurations {
            #if VPSTUDIO_EXPANSION_RECOVERY_BEFORE
            let banner = PlayerTransientFeedbackBanner(message: PlayerAppleTheaterPolicy.requiredCaptionUnavailableMessage)
                .frame(width: width)
                .padding(12)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: banner)
            renderer.scale = 2
            let png = try #require(renderer.uiImage?.pngData())
            try png.write(to: folder.appendingPathComponent("expand-caption-feedback-\(label).png"))
            #else
            for (name, reason) in [("unavailable", PlayerSubtitleExpansionRecovery.Reason.unavailable),
                                   ("bitmap", .bitmapInVideoWindow),
                                   ("bitmap-choice", .bitmapRenditionAvailable),
                                   ("timeout", .timedOut)] {
                let banner = PlayerSubtitleExpansionRecoveryBanner(reason: reason, onAction: {}, onDismiss: {},
                    onSubtitles: reason == .bitmapRenditionAvailable ? {} : nil)
                    .frame(width: width)
                    .padding(12)
                    .background(VPColor.abyss)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: banner)
                renderer.scale = 2
                let png = try #require(renderer.uiImage?.pngData())
                try png.write(to: folder.appendingPathComponent("expand-caption-\(name)-\(label).png"))
            }
            #endif
        }
    }

    #if !VPSTUDIO_EXPANSION_RECOVERY_BEFORE
    @Test func recoveryDoesNotApplyToALaterItemOrCaptionAndOnlyTheTimeoutOffersRetry() {
        let original = AVPlayerItem(asset: AVMutableComposition())
        let another = AVPlayerItem(asset: AVMutableComposition())
        let source = UUID()
        let ticket = PlayerSubtitleExpansionRecovery(reason: .unavailable, sourceRevision: source,
            itemID: ObjectIdentifier(original), subtitleRevision: 3)
        #expect(ticket.matches(sourceRevision: source, itemID: ObjectIdentifier(original), subtitleRevision: 3))
        #expect(!ticket.matches(sourceRevision: source, itemID: ObjectIdentifier(another), subtitleRevision: 3))
        #expect(!ticket.matches(sourceRevision: UUID(), itemID: ObjectIdentifier(original), subtitleRevision: 3))
        #expect(!ticket.matches(sourceRevision: source, itemID: ObjectIdentifier(original), subtitleRevision: 4))
        #expect(!ticket.matches(sourceRevision: source, itemID: nil, subtitleRevision: 3))
        #expect(ticket.reason.action == .openSubtitles)
        #expect(PlayerSubtitleExpansionRecovery.Reason.timedOut.action == .retry)
    }

    @Test func windowedRecoveryUsesExistingControlsWithoutChangingTheSelectionOrEngine() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let view = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                              encoding: .utf8)
        let start = try #require(view.range(of: "private func performSubtitleExpansionRecovery("))
        let end = try #require(view.range(of: "private func prepareLoadedTextForExpanded(", range: start.upperBound..<view.endIndex))
        let action = view[start.lowerBound..<end.lowerBound]
        #expect(action.contains("guard currentSubtitleExpansionRecovery == recovery"))
        #expect(action.contains("case .openSubtitles: presentSubtitlePicker()"))
        #expect(action.contains("case .retry, .expandWithBitmap:"))
        #expect(action.contains("if recovery.destination == .expanded, !recovery.carriesBitmapApproval"))
        #expect(action.contains("expandPlaybackView()"))
        #expect(action.contains("await openCinemaEnvironment(recovery: recovery)"))
        #expect(!action.contains("selectSubtitlesOff"))
        #expect(!action.contains("startPlaybackPreparation"))
    }
    #endif

    @Test func delayedOptionalCatalogOffersExpandedTheSameDecodedMovieAndEmbeddedSubtitle() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeMediaForcedDialogue.mkv")
        let target = 3.25
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: target)
        let original = NativeMediaVODPlayerItem(url: endpoint, session: session)
        try #require(try await original.asset.loadTracks(withMediaType: .audio).isEmpty)
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .legible))
        let french = try #require(group.options.first { $0.extendedLanguageTag == "fr" })
        let track = try #require(original.authoredCaptionTrack(for: french))
        let cue = try #require(session.captionWindow(track: track, at: target))
        try #require(try await session.loadCaptionWindow(cue))
        let optional = try await NativeLoadedSubtitleRendition.prepareHLS(original: original,
            sources: [.init(id: 8, name: "Imported English", language: "en", offset: 0,
                            cues: [.init(id: 1, startTime: 2.75, endTime: 4, text: "OTHER SUBTITLE")])],
            preferredID: nil, sourceTime: target)
        #expect(optional.item !== original && optional.preferredLoadedOption == nil)

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        original.add(output)
        let player = AVPlayer(playerItem: original)
        player.isMuted = true
        // A fresh simulator has system captions off, which would deselect the
        // explicit choice below before the request under test is made.
        player.appliesMediaSelectionCriteriaAutomatically = false
        defer { player.replaceCurrentItem(with: nil); original.remove(output) }
        let gate = Gate()
        defer { gate.release() }
        let blank = AnyView(EmptyView()), info = NativePlayerInformation(title: "Embedded dialogue")
        var requests = 0, roomExits = 0
        var offered: Data?
        let presenter = NativeApplePlayerPresentation { _, destination in
            requests += 1
            #expect(destination == .expanded && player.currentItem === original && player.rate == 0)
            #expect(original.currentMediaSelection.selectedMediaOption(in: group) == french)
            do { offered = try await heldPicture() }
            catch { Issue.record("No decoded picture at the Expanded request: \(error)") }
            return .reversed(reason: .transitionCancelled)
        }
        defer { presenter.reset() }
        let controller = presenter.embeddedController(player: player, information: info, overlay: blank,
            interactiveOverlay: false, subtitles: blank, tools: blank, subtitleGroup: group)
        let seek = AVPlayerSeekRequest(player: player, to: target)
        try #require(await seek.wait(timeout: .seconds(8)) == .completed)
        let initial = try await heldPicture()
        original.select(french, in: group)
        try #require(original.currentMediaSelection.selectedMediaOption(in: group) == french)

        let prepared = await PlayerAppleTheaterPreflight.prepare(isCurrent: {
            controller.player === player && player.currentItem === original
        }, prepareCaptions: {
            _ = await gate.hold() // Holds the reply, not the original item or decoder.
            return NativeApplePlayerPresentation.LoadedTextRequest(rendition: optional, original: original,
                ownsPlayer: { controller.player === player }, ownsSelection: { true },
                selectSubtitleInWindow: { _ in Issue.record("Optional import changed embedded subtitles") },
                selectLoadedInWindow: { _ in Issue.record("Optional import changed the selected track") },
                selectAudioInWindow: { _ in Issue.record("Optional import changed audio") })
        }, captionBudget: .milliseconds(200), onCaptionTimeout: {
            Issue.record("Slow optional choices must not stop an Expand request.")
        }, leaveAppSpace: { roomExits += 1; return true })
        #expect(gate.isHeld && roomExits == 1)
        let admission = try #require(prepared)
        #expect(admission.caption == nil)
        let opened = await presenter.present(player: player, information: info, preferredPlaybackRate: 1,
            overlay: blank, interactiveOverlay: false, loadedText: admission.caption, configurePlacement: { _ in })
        #expect(!opened && requests == 1 && !presenter.routesLoadedTextNatively)
        #expect(player.currentItem === original && player.rate == 0)
        #expect(original.currentMediaSelection.selectedMediaOption(in: group) == french)
        #expect(presenter.captionContent(at: target)?.dialogue.map(\.text).joined().contains("DIALOGUE FRANÇAIS") == true)
        let returned = try await heldPicture()
        #expect(offered == initial && returned == initial)
        let sourceSHA = "43d5cc75d9e446e2d204ccd568e78ce04da72067da24210e13db802ba47c3af4"
        #expect(SHA256.hash(data: returned).map { String(format: "%02x", $0) }.joined() == sourceSHA)
        #expect(session.snapshot.videoEncodingAttempts == 0)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_TRANSITION_OUTPUT"] {
            let directory = URL(fileURLWithPath: folder, isDirectory: true)
            let requested = try #require(offered)
            for (name, frame) in [("original", initial), ("requested", requested), ("returned", returned)] {
                try frame.write(to: directory.appendingPathComponent("optional-catalog-\(name).y"))
            }
        }
        gate.release()
        try await requireBefore(.seconds(1)) { gate.returnedCancelled != nil }
        #expect(gate.returnedCancelled == true && requests == 1 && roomExits == 1)

        func heldPicture() async throws -> Data {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                try #require(player.currentItem === original && player.rate == 0)
                var pts = CMTime.invalid
                if let frame = output.copyPixelBuffer(forItemTime: original.currentTime(), itemTimeForDisplay: &pts),
                   AVPlayerSeekRequest.acceptsLanding(actual: pts.seconds, target: target) {
                    try #require(CVPixelBufferGetWidth(frame) == 320 && CVPixelBufferGetHeight(frame) == 180)
                    try #require(CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess)
                    defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
                    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(frame, 0))
                    let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
                    return (0..<180).reduce(into: Data()) { $0.append(Data(bytes: luma.advanced(by: $1 * stride), count: 320)) }
                }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    #endif

    @Test func aSilentSelectedSubtitleLoaderCannotBlockIndefinitelyOrDismissTheRoom() async throws {
        let gate = Gate()
        var finished = false
        var leftRoom = false
        let expansion = Task {
            let result = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
                prepareCaptions: { await gate.hold() }, requiresLoadedCaption: true,
                leaveAppSpace: { leftRoom = true; return true })
            finished = true
            return result
        }
        do {
            try await requireBefore(.seconds(1)) { gate.isHeld }
            try await Task.sleep(for: .milliseconds(4_350))
            #expect(finished)
            #expect(!leftRoom)
        } catch {
            expansion.cancel()
            gate.release()
            throw error
        }
        gate.release()
        #expect(await expansion.value == nil)
        #expect(!leftRoom)
    }

    @Test(arguments: [false, true])
    func aSlowUnselectedImportDoesNotPreventExpandButTheRoomMustStillExit(roomCanExit: Bool) async throws {
        let gate = Gate()
        defer { gate.release() }
        var exited = 0
        let result = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
            prepareCaptions: { await gate.hold() }, captionBudget: .milliseconds(180),
            onCaptionTimeout: { Issue.record("An unselected import should not interrupt the movie.") },
            onCaptionUnavailable: { Issue.record("There is no selected import to lose.") },
            leaveAppSpace: { exited += 1; return roomCanExit })

        #expect(gate.isHeld && exited == 1)
        #expect((result != nil) == roomCanExit)
        #expect(result?.caption == nil)
        gate.release()
        try await requireBefore(.seconds(1)) { gate.returnedCancelled != nil }
        #expect(gate.returnedCancelled == true && exited == 1)
    }

    @Test func cancelingTheExpandButtonRetiresAHeldRequestBeforeItsOldLoaderFinishes() async throws {
        let gate = Gate()
        var owns = true
        var finished = false
        var leftRoom = false
        let expansion = Task {
            let result = await PlayerAppleTheaterPreflight.prepare(isCurrent: { owns },
                prepareCaptions: { await gate.hold() }, leaveAppSpace: { leftRoom = true; return true })
            finished = true
            return result
        }
        do { try await requireBefore(.seconds(1)) { gate.isHeld } }
        catch { owns = false; expansion.cancel(); gate.release(); throw error }
        // UI Cancel can invalidate the request without cancelling the outer
        // task, e.g. when the request came from immersive controls.
        owns = false
        try? await Task.sleep(for: .milliseconds(220))
        #expect(finished)
        #expect(!leftRoom)
        gate.release()
        #expect(await expansion.value == nil)
        #expect(!leftRoom)
    }

    @Test func retryCanPrepareCurrentCaptionsWhileTheTimedOutLoaderIsStillSuspended() async throws {
        let gate = Gate()
        defer { gate.release() }
        var timeouts = 0
        var roomExits = 0
        func leaveRoom() async -> Bool { roomExits += 1; return true }
        let expired = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
            prepareCaptions: { await gate.hold() }, captionBudget: .milliseconds(90),
            requiresLoadedCaption: true, onCaptionTimeout: { timeouts += 1 }, leaveAppSpace: leaveRoom)
        #expect(expired == nil && gate.isHeld)
        #expect(timeouts == 1 && roomExits == 0)

        let retry = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
            prepareCaptions: { "current subtitle" },
            onCaptionTimeout: { Issue.record("The current subtitle was ready.") }, leaveAppSpace: leaveRoom)
        #expect(retry?.caption == "current subtitle")
        gate.release()
        try await requireBefore(.seconds(1)) { gate.returnedCancelled != nil }
        #expect(gate.returnedCancelled == true)
        #expect(timeouts == 1 && roomExits == 1)
    }

    @Test func cancellingTheParentDoesNotReportATimeoutOrWaitForItsLoader() async throws {
        let gate = Gate()
        defer { gate.release() }
        var finished = false
        let task = Task {
            let result = await PlayerAppleTheaterPreflight.prepare(isCurrent: { true },
                prepareCaptions: { await gate.hold() },
                onCaptionTimeout: { Issue.record("Cancellation is not a timeout.") },
                leaveAppSpace: { Issue.record("Cancellation must preserve the room."); return true })
            finished = true
            return result
        }
        defer { task.cancel() }
        try await requireBefore(.seconds(1)) { gate.isHeld }
        task.cancel()
        try await requireBefore(.seconds(1)) { finished }
        #expect(gate.isHeld && gate.returnedCancelled == nil)
        #expect(await task.value == nil)
    }

    private func requireBefore(_ budget: Duration, _ check: () -> Bool) async throws {
        let deadline = ContinuousClock.now + budget
        while !check(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(check())
    }

    @MainActor
    private final class Gate {
        private var pending: CheckedContinuation<String?, Never>?
        private(set) var returnedCancelled: Bool?
        var isHeld: Bool { pending != nil }
        func hold() async -> String? {
            let caption = await withCheckedContinuation { pending = $0 }
            returnedCancelled = Task.isCancelled
            return caption
        }
        func release() {
            // Deliberately ignores parent cancellation. Release after the
            // foreground decision so the test doesn't leak its worker.
            pending?.resume(returning: "old subtitle")
            pending = nil
        }
    }
}
