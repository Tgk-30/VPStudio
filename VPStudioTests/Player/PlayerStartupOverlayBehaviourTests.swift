#if os(visionOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// What the startup and failure card does, read from the mounted card (and,
/// for Close, from a mounted player). Replaces source-text checks in
/// PlayerStartupStateOverlayViewTests. No media is played: the player test
/// opens a file that does not exist.
@MainActor
@Suite("Startup and failure card behaviour", .serialized)
struct PlayerStartupOverlayBehaviourTests {
    private final class Calls {
        var retry = 0, next = 0, close = 0, details = 0
        var total: Int { retry + next + close + details }
    }

    private func host<V: View>(_ view: V, width: CGFloat = 420, height: CGFloat = 520) -> SwiftUIViewDiagnosticHost.LiveHost {
        SwiftUIViewDiagnosticHost.LiveHost(view.frame(width: width, height: height).background(.black)
            .environment(\.colorScheme, .dark), width: width, height: height)
    }

    private func element(_ host: SwiftUIViewDiagnosticHost.LiveHost, _ match: (NSObject) -> Bool) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first(where: match)
    }

    private static let longMessage = Array(repeating: "The server kept the connection open but sent no picture data before the deadline.",
                                           count: 14).joined(separator: " ")

    /// Was failureOverlayCapsDiagnosticMessageCopy: a long diagnostic in the
    /// card (no Details page offered) is cut to four lines, not grown to fit.
    @Test func aLongFailureMessageIsCutToFourLines() async throws {
        func messageHeight(_ message: String) async throws -> CGFloat {
            let card = host(PlayerStartupStateOverlayView(playbackState: .failed, title: "Playback failed",
                message: message, hasPlayedOnce: true, hasNextStream: false, onRetry: {}, onTryNextStream: {},
                onClose: {}), height: 900)
            defer { card.close() }
            var frame: CGRect?
            _ = await SwiftUIViewDiagnosticHost.waitUntil {
                frame = element(card) { ($0.accessibilityLabel ?? "") == message }?.accessibilityFrame
                return frame != nil
            }
            return try #require(frame, "message not shown: \(card.accessibleText())").height
        }
        // Short lines that cannot wrap, so these are exactly three and four
        // lines tall in the card's own font and spacing.
        let three = try await messageHeight("Connection lost.\nNo picture yet.\nStill waiting.")
        let four = try await messageHeight("Connection lost.\nNo picture yet.\nStill waiting.\nTry again soon.")
        let long = try await messageHeight(Self.longMessage)
        try #require(four > three, "three lines \(three), four lines \(four)")
        #expect(long <= four + 0.5, "cut to four lines: four lines \(four), long \(long)")
        #expect(long > three + 0.5, "a long message should use all four lines: three lines \(three), long \(long)")
    }

    /// Was startupFeedbackUsesBoundedContrastInsteadOfTheUnboundedGenericLoader: over a white
    /// picture, the opening card and the failure card are each one dark panel no wider than
    /// the card's limit (wider only at accessibility sizes), never a light material or a
    /// full-width loader. The failure card offers "Try another version" when one exists
    /// (that button's action is checked in recoveryActionsAreFullSizeTargetsThatRunOnlyTheirOwnAction).
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func startupCardsAreBoundedDarkPanelsOverABrightPicture(size: DynamicTypeSize) async throws {
        let limit = size.isAccessibilitySize ? PlayerStartupFailureOverlayPolicy.roomyMaxWidth
            : PlayerStartupFailureOverlayPolicy.maxWidth
        let cards: [(String, PlayerPlaybackState, Bool)] = [("opening", .preparing, false), ("failure", .failed, true)]
        for (name, state, hasNext) in cards {
            let card = PlayerStartupStateOverlayView(playbackState: state, title: state == .failed ? "Playback failed" : "Opening",
                message: "The source stopped responding.", hasPlayedOnce: false, hasNextStream: hasNext,
                onRetry: {}, onTryNextStream: {}, onClose: {})
            let canvas = ZStack { Color.white; card }
                .frame(width: 1_000, height: 700)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: canvas)
            renderer.scale = 1
            let image = try #require(renderer.cgImage, "\(name) did not render")
            let pixels = try TestBitmap.rgba(image)
            let width = image.width, height = image.height
            func luma(_ x: Int, _ y: Int) -> Int {
                let i = (y * width + x) * 4
                return (Int(pixels[i]) * 299 + Int(pixels[i + 1]) * 587 + Int(pixels[i + 2]) * 114) / 1_000
            }
            // The card is the region the white picture shows through darkly.
            var minX = width, maxX = -1, minY = height, maxY = -1
            for y in 0..<height { for x in 0..<width where luma(x, y) < 96 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            } }
            try #require(maxX > minX && maxY > minY, "\(name): no dark card over the picture")
            let cardWidth = CGFloat(maxX - minX + 1)
            #expect(cardWidth <= limit + 2, "\(name) at \(size): card \(cardWidth) pt wide, limit \(limit)")
            #expect(cardWidth >= 200, "\(name) at \(size): card only \(cardWidth) pt wide")
            var lumas: [Int] = []
            for y in stride(from: minY, through: maxY, by: 2) { for x in stride(from: minX, through: maxX, by: 2) { lumas.append(luma(x, y)) } }
            lumas.sort()
            let median = lumas[lumas.count / 2]
            // 86 % black over white leaves about 36; a light material would sit far above 60.
            #expect(median <= 60, "\(name) at \(size): card median brightness \(median)")
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_OPENING_RENDER"] {
                try #require(UIImage(cgImage: image).pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("startup-card-\(name)-\(size.isAccessibilitySize ? "ax5" : "large").png"))
            }
        }
        let failure = host(PlayerStartupStateOverlayView(playbackState: .failed, title: "Playback failed",
            message: "The source stopped responding.", hasPlayedOnce: false, hasNextStream: true,
            onRetry: {}, onTryNextStream: {}, onClose: {}).environment(\.dynamicTypeSize, size))
        defer { failure.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil {
            element(failure) { $0.accessibilityLabel == "Try another version" && $0.accessibilityTraits.contains(.button) } != nil
        }, "\(failure.accessibleText())")
    }

    /// Was midPlaybackRebufferingDoesNotRenderFromStartupOverlay: once the
    /// movie has played, rebuffering shows nothing from the startup card;
    /// before first playback the same state is a startup status.
    @Test func rebufferingAfterPlaybackShowsNothingFromTheStartupCard() async throws {
        func text(hasPlayedOnce: Bool) async -> [String] {
            let card = host(PlayerStartupStateOverlayView(playbackState: .buffering, title: "Buffering",
                message: "Rebuffering...", hasPlayedOnce: hasPlayedOnce, hasNextStream: false,
                onRetry: {}, onTryNextStream: {}, onClose: {}))
            defer { card.close() }
            _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1)) { !card.accessibleText().isEmpty }
            return card.accessibleText()
        }
        let opening = await text(hasPlayedOnce: false)
        #expect(!opening.isEmpty, "the opening status should show before first playback")
        let midPlayback = await text(hasPlayedOnce: true)
        #expect(midPlayback.isEmpty, "\(midPlayback)")
    }

    /// Was the overlay half of closeIsTheProductionTransactionRatherThanRetryOrAnEngineChange:
    /// in each state the close control is named for what it does and runs
    /// only the close action, never a retry or another version.
    @Test(arguments: [("failed", "Close video"), ("loading", "Cancel playback"), ("pausedOpening", "Cancel opening")])
    func closeRunsOnlyTheCloseAction(state: String, label: String) async throws {
        let calls = Calls()
        let card = host(PlayerStartupStateOverlayView(
            playbackState: state == "failed" ? .failed : .preparing, title: state == "failed" ? "Playback failed" : "Opening",
            message: state == "failed" ? "This copy couldn’t be opened." : nil, hasPlayedOnce: false,
            isPlaybackRequested: state != "pausedOpening", isPreparingPausedSource: state == "pausedOpening",
            hasNextStream: true, onRetry: { calls.retry += 1 }, onTryNextStream: { calls.next += 1 },
            onClose: { calls.close += 1 }))
        defer { card.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            element(card) { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) } != nil
        }, "\(card.accessibleText())")
        let button = try #require(element(card) { $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button) })
        #expect(button.accessibilityFrame.height >= VPSpace.minTapTarget - 1 && button.accessibilityFrame.width >= VPSpace.minTapTarget - 1,
                "close target \(button.accessibilityFrame)")
        try #require(button.accessibilityActivate())
        #expect(calls.close == 1 && calls.total == 1)
    }

    /// The X takes a press over all of its 60 points, beside a short or a long title. Accessibility reported the full
    /// size also when the button had been laid out with no width, so this asks the window what a touch there reaches.
    @Test(arguments: ["Playback failed", "This version won’t play because its picture uses a format nobody here knows"],
          [DynamicTypeSize.large, .accessibility5])
    func theWholeCloseTargetTakesAPress(title: String, size: DynamicTypeSize) async throws {
        for (state, label) in [(PlayerPlaybackState.failed, "Close video"), (.preparing, "Cancel playback")] {
            let card = host(PlayerStartupStateOverlayView(playbackState: state, title: title,
                message: "This copy couldn’t be played.", hasPlayedOnce: false, hasNextStream: false, onRetry: {},
                onTryNextStream: {}, onClose: {}, onShowDetails: {}).environment(\.dynamicTypeSize, size),
                width: 1_100, height: 900)
            defer { card.close() }
            func close() -> NSObject? { element(card) { $0.accessibilityLabel == label } }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { close() != nil }, "\(card.accessibleText())")
            try? await Task.sleep(for: .milliseconds(300))
            let frame = try #require(close()).accessibilityFrame
            let window = try #require(card.rootView.window)
            for (x, y) in [(0, 0), (-24, 0), (24, 0), (0, -24), (0, 24)] {
                let point = window.convert(CGPoint(x: frame.midX + CGFloat(x), y: frame.midY + CGFloat(y)), from: nil)
                let hit = window.hitTest(point, with: nil)
                #expect(hit != nil && hit !== card.rootView, "\(label), \(x),\(y) from the middle of \(frame): nothing to press")
            }
            if let heading = element(card, { $0.accessibilityLabel == title }) {
                #expect(heading.accessibilityFrame.maxX <= frame.minX + 0.5, "the title lies under the X")
            }
        }
    }

    /// Was recoveryActionsUseReadableCanonicalSpatialTargets: every recovery
    /// action is a full-size spatial target (60 pt) that runs only its own action.
    @Test func recoveryActionsAreFullSizeTargetsThatRunOnlyTheirOwnAction() async throws {
        let calls = Calls()
        let card = host(PlayerStartupStateOverlayView(playbackState: .failed, title: "Playback failed",
            message: "The source stopped responding.", hasPlayedOnce: true, hasNextStream: true,
            onRetry: { calls.retry += 1 }, onTryNextStream: { calls.next += 1 }, onClose: { calls.close += 1 },
            onShowDetails: { calls.details += 1 }, onChooseSources: {}), width: 600, height: 900)
        defer { card.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { card.accessibleText().contains("Try Again") },
                     "\(card.accessibleText())")
        let actions: [(String, () -> Int)] = [("Try Again", { calls.retry }), ("Try another version", { calls.next }),
                                              ("Read full playback message", { calls.details }), ("Close video", { calls.close })]
        for (label, count) in actions {
            let button = try #require(element(card) { ($0.accessibilityLabel ?? "").hasPrefix(label) && $0.accessibilityTraits.contains(.button) },
                                      "\(label) missing: \(card.accessibleText())")
            #expect(button.accessibilityFrame.height >= VPSpace.minTapTarget - 1, "\(label) target \(button.accessibilityFrame)")
            let before = calls.total
            try #require(button.accessibilityActivate())
            #expect(count() == 1 && calls.total == before + 1, "\(label) ran another action")
        }
    }

    /// Was compactFailurePreviewHasAnExplicitSpatialSizedDetailsAction: with a
    /// Details page, the card shows a short preview of the message inside a
    /// full-size Details target that carries the whole message for VoiceOver.
    @Test func theDetailsTargetCarriesTheWholeMessageButPreviewsOnlyTwoLines() async throws {
        func details(_ message: String) async throws -> (frame: CGRect, value: String) {
            let card = host(PlayerStartupStateOverlayView(playbackState: .failed, title: "Playback failed",
                message: message, hasPlayedOnce: true, hasNextStream: false, onRetry: {}, onTryNextStream: {},
                onClose: {}, onShowDetails: {}), height: 900)
            defer { card.close() }
            var found: NSObject?
            _ = await SwiftUIViewDiagnosticHost.waitUntil {
                found = element(card) { $0.accessibilityLabel == "Read full playback message" }
                return found != nil
            }
            let button = try #require(found, "\(card.accessibleText())")
            return (button.accessibilityFrame, button.accessibilityValue ?? "")
        }
        let short = try await details("The server didn't respond.")
        let long = try await details(Self.longMessage)
        #expect(short.frame.height >= VPSpace.minTapTarget - 1)
        #expect(long.value == Self.longMessage, "VoiceOver must hear the whole message")
        #expect(long.frame.height <= short.frame.height * 2.5, "the preview grew: short \(short.frame), long \(long.frame)")
    }

    /// Was the player half of closeIsTheProductionTransactionRatherThanRetryOrAnEngineChange:
    /// Close on a failed opening closes this player session, nothing else.
    @Test func closeOnAFailedOpeningClosesThisPlayer() async throws {
        let state = IsolatedAppState.make()
        try await state.database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
        try await state.database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let missing = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("missing-\(UUID().uuidString).mkv")
        let stream = StreamInfo.nativeLocal(missing)
        var request = PlayerSessionRequest(stream: stream, availableStreams: [stream], mediaTitle: "Harbor", mediaId: "harbor")
        request.playbackScope = .downloadsOnly
        request.initialDownloadedStart = .beginning
        state.activePlayerSession = request
        let engine = VPPlayerEngine()
        let domain = "startup-close-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(PlayerOutputPreference.standard.togglingMute().encoded, forKey: PlayerOutputPreference.storageKey)
        var closed: [UUID] = []
        let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
            mediaId: request.mediaId, sessionID: request.id, sessionRequest: request)
            .environment(state).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
            .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true)
            .environment(\.closeBrowserHostedPlayback, { closed.append($0) })
            .frame(width: 1100, height: 680)
        let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1100, height: 680)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) {
            host.accessibleText().contains("Close video")
        }, "no failure card: \(host.accessibleText())")
        #expect(closed.isEmpty)
        try #require(host.activate("Close video"))
        let didClose = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { !closed.isEmpty }
        #expect(didClose && closed.allSatisfy { $0 == request.id }, "closed: \(closed)")
        #expect(!engine.isPlaybackRequested)
    }
}
#endif
