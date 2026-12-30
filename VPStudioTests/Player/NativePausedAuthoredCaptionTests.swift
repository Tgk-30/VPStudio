#if os(visionOS)
import AVKit
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Native paused authored subtitles", .serialized)
@MainActor
struct NativePausedAuthoredCaptionTests {
    @Test(arguments: [false, true])
    func exactSelectedCueSurvivesAQuietHoldWithoutNativeCueSamples(failShiftedReads: Bool) async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = Bundle(for: PausedCaptionFixture.self).url(forResource: "NativeMediaPausedCaptions", withExtension: "mkv")
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeMediaPausedCaptions.mkv")
        let failures = PausedCaptionReaderFaults()
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0,
            readerFactory: { _ in
                try failures.check()
                return try NativeMediaFileReader(url: file)
            })
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 0)
        // AVFoundation may prefetch the third (last) video fragment while
        // paused. Seed that cache before counting only the caption work.
        _ = try await session.resource(.segment(track: 0, sequence: 2))
        let bridge = try NativeMediaLoopbackServer { resource in
            // AVFoundation sees the actual inventory and valid empty caption
            // intervals. No native sample or HTTP request can fill the app's
            // authored cue cache through this test endpoint.
            if case .subtitle = resource { return Data("WEBVTT\n\n".utf8) }
            return try await session.resource(resource)
        }
        defer { bridge.stop() }
        let url = try await bridge.start()
        let item = NativeMediaVODPlayerItem(url: url, session: session)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let english = try #require(group.options.first { $0.extendedLanguageTag == "en" })
        let french = try #require(group.options.first { $0.extendedLanguageTag == "fr" })
        let enWindow = try #require(session.captionWindow(track: 1, at: 0))
        let frWindow = try #require(session.captionWindow(track: 2, at: 0))
        #expect(!session.hasCaptionWindow(enWindow) && !session.hasCaptionWindow(frWindow))
        let generations = session.snapshot.generations
        let presenter = NativeApplePlayerPresentation()
        let player = AVPlayer(playerItem: item)
        player.appliesMediaSelectionCriteriaAutomatically = false
        let empty = AnyView(EmptyView())
        defer { presenter.reset(); player.replaceCurrentItem(with: nil) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 10)
        item.select(english, in: group)
        _ = presenter.embeddedController(player: player, information: .init(title: "The Shore"), overlay: empty,
                                         interactiveOverlay: false, subtitles: empty, tools: empty, subtitleGroup: group)
        let outputs = item.outputs.filter { $0 is AVPlayerItemLegibleOutput }.map(ObjectIdentifier.init)
        #expect(outputs.count == 2)
        let clock = item.currentTime()
        #expect(!session.hasCaptionWindow(enWindow) && presenter.captionContent(at: 0) == nil)
        presenter.updateWindowedCaptionHold(for: player, isHolding: true)
        let enText = try await windowedText(presenter, expected: "I can see the shore.")
        #expect(enText == .plain("I can see the shore."))
        #expect(!session.hasCaptionWindow(frWindow))
        try capture(enText, named: "English")

        item.select(french, in: group)
        presenter.updateIndexedSubtitleTiming(0, for: player)
        presenter.refreshEmbeddedCaptions(for: item)
        #expect(presenter.captionContent(at: 0) != .plain("I can see the shore."))
        let frText = try await windowedText(presenter, expected: "Je vois la rive.")
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == french)
        #expect(frText == .plain("Je vois la rive."))
        try capture(frText, named: "French")
        #expect(item.outputs.filter { $0 is AVPlayerItemLegibleOutput }.map(ObjectIdentifier.init) == outputs)
        #expect(presenter.captionContentForImmersiveScreen(player: player, at: 0) == frText)
        try captureRoom(presenter, player: player, named: "Room-French")

        // Offset and Off still use the same owner and bounded source clock.
        let shiftedWindow = try #require(session.captionWindow(track: 2, at: 3.25))
        #expect(!session.hasCaptionWindow(shiftedWindow))
        if failShiftedReads { failures.failNext(2) }
        presenter.updateIndexedSubtitleTiming(3_250, for: player)
        if failShiftedReads {
            let failure = try await waitForTimingFailure(presenter)
            #expect(failures.deniedCount == 1)
            #expect(!session.hasCaptionWindow(shiftedWindow) && presenter.captionContent(at: 0) == nil)
            #expect(presenter.captionContentForImmersiveScreen(player: player, at: 0) == nil)
            try captureFeedback(presenter.indexedSubtitleTimingLoadState, named: "failed")
            #expect(!presenter.retryIndexedSubtitleTiming(failure, for: AVPlayer()))
            #expect(presenter.retryIndexedSubtitleTiming(failure, for: player))
            #expect(presenter.indexedSubtitleTimingLoadState == .loading)
            try captureFeedback(presenter.indexedSubtitleTimingLoadState, named: "loading")
            #expect(!presenter.retryIndexedSubtitleTiming(failure, for: player))

            let repeatFailure = try await waitForTimingFailure(presenter)
            #expect(repeatFailure != failure && failures.deniedCount == 2)
            #expect(presenter.captionContent(at: 0) == nil)
            #expect(!presenter.retryIndexedSubtitleTiming(failure, for: player))
            #expect(presenter.retryIndexedSubtitleTiming(repeatFailure, for: player))
        }
        let shifted = try await windowedText(presenter, expected: "Laisse la lumière allumée.")
        #expect(shifted == .plain("Laisse la lumière allumée."))
        #expect(session.hasCaptionWindow(shiftedWindow))
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == french)
        #expect(presenter.captionContentForImmersiveScreen(player: player, at: 0) == shifted)
        try captureRoom(presenter, player: player, named: failShiftedReads ? "Room-French-retried" : "Room-French-shifted")
        presenter.updateIndexedSubtitleTiming(2_000, for: player)
        #expect(presenter.captionContent(at: 0) == nil)
        #expect(presenter.captionContentForImmersiveScreen(player: player, at: 0) == nil)
        #expect(group.allowsEmptySelection)
        item.select(nil, in: group)
        presenter.updateIndexedSubtitleTiming(0, for: player)
        presenter.refreshEmbeddedCaptions(for: item)
        #expect(presenter.captionContent(at: 0) == nil)
        #expect(presenter.captionContentForImmersiveScreen(player: player, at: 0) == nil)
        try capture(presenter.captionContent(at: 0), named: "Off")
        #expect(player.currentItem === item && CMTimeCompare(item.currentTime(), clock) == 0)
        #expect(player.rate == 0 && player.timeControlStatus == .paused)
        #expect(item.outputs.filter { $0 is AVPlayerItemLegibleOutput }.map(ObjectIdentifier.init) == outputs)
        #expect(session.snapshot.generations == generations && session.snapshot.activeJobs == 0)
        presenter.reset()
        player.replaceCurrentItem(with: nil)
        await session.shutdown()
    }

    private func waitForTimingFailure(_ presenter: NativeApplePlayerPresentation) async throws -> UUID {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            if case .failed(let failure) = presenter.indexedSubtitleTimingLoadState { return failure }
            try await Task.sleep(for: .milliseconds(5))
        } while ContinuousClock.now < deadline
        throw PausedCaptionReaderFaults.Failure.missingFailureState
    }

    private func captureFeedback(_ state: IndexedSubtitleTimingLoadState, named name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_PAUSED_CAPTION_OUTPUT_ROOT"] else { return }
        for size in [DynamicTypeSize.large, .accessibility5] {
            let view = VStack(alignment: .leading, spacing: 12) {
                Text("3.25 seconds earlier").font(.headline)
                PlayerIndexedCaptionTimingFeedback(state: state) { _ in }
            }
            .padding(18)
            .frame(width: 360, alignment: .leading)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
            .background(Color(red: 0.09, green: 0.11, blue: 0.16))
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let url = URL(fileURLWithPath: folder).appendingPathComponent("timing-\(name)-\(size).png")
            try #require(renderer.uiImage?.pngData()).write(to: url)
        }
    }

    private func windowedText(_ presenter: NativeApplePlayerPresentation, expected: String) async throws -> NativeWindowCaptionContent? {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            if let cue = presenter.captionContent(at: 0), cue == .plain(expected) { return cue }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        return presenter.captionContent(at: 0)
    }

    private func capture(_ content: NativeWindowCaptionContent?, named name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_PAUSED_CAPTION_OUTPUT_ROOT"] else { return }
        let output = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".png")
        let renderer = ImageRenderer(content: ZStack {
            Color(red: 0.045, green: 0.06, blue: 0.085)
            if let content {
                NativeWindowCaptionLayer(content: content, fontSize: 26, appearance: .default,
                                         topInset: 0, bottomInset: 82, videoAspectRatio: 16 / 9)
            }
        }.frame(width: 720, height: 405))
        try #require(renderer.uiImage?.pngData()).write(to: output)
    }

    private func captureRoom(_ presenter: NativeApplePlayerPresentation, player: AVPlayer, named name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["VPSTUDIO_NATIVE_PAUSED_CAPTION_OUTPUT_ROOT"] else { return }
        let appState = AppState()
        appState.activeAVPlayer = player
        appState.activeNativeCaptionPresentation = presenter
        let engine = VPPlayerEngine()
        engine.subtitlesEnabled = true
        engine.currentTime = player.currentTime().seconds
        let view = ImmersiveScreenCaptions(baseFontSize: 36, fallbackFontSize: 24, maxWidth: 640)
            .environment(appState)
            .environment(engine)
            .padding(12)
            .frame(width: 640)
            .background(Color(red: 0.09, green: 0.11, blue: 0.16))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let output = URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name + ".png")
        try #require(renderer.uiImage?.pngData()).write(to: output)
    }
}

private final class PausedCaptionFixture {}

private final class PausedCaptionReaderFaults: @unchecked Sendable {
    enum Failure: Error { case temporary, missingFailureState }
    private let lock = NSLock()
    private var remaining = 0
    private var denied = 0
    var deniedCount: Int { lock.withLock { denied } }

    func failNext(_ count: Int) { lock.withLock { remaining = count } }

    func check() throws {
        try lock.withLock {
            guard remaining > 0 else { return }
            remaining -= 1
            denied += 1
            throw Failure.temporary
        }
    }
}
#endif
