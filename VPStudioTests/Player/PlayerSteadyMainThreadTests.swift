#if os(visionOS)
import AVFoundation
import os
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// What the whole player asks of the main thread while a film simply plays. Measured on the mounted player with its own
/// engine; a film from disk, because what is counted is the same for a remote one.
@Suite("Player main thread in steady playback", .serialized)
@MainActor
struct PlayerSteadyMainThreadTests {
    /// The queue that hands the renderer its pictures and flushes it (`NativeEnginePlayer`).
    private static let feedQueue = "VPStudio.native.video"

    /// Counts the questions for the picture on screen that are put on the main thread, whoever puts them, and the queues
    /// of the others.
    private final class Questions: @unchecked Sendable {
        private typealias Copy = @convention(c) (AnyObject, Selector) -> Unmanaged<CVPixelBuffer>?
        struct Count { var main = 0, away = 0, queues: Set<String> = [] }
        /// One question that is held until the main thread stands still.
        struct Held { var isWanted = false, isUnderWay = false, isPressed = false, metAStandingMain = false, isAnswered = false }
        private let count = OSAllocatedUnfairLock(initialState: Count())
        let held = OSAllocatedUnfairLock(initialState: Held())
        private let method: Method
        private let original: IMP

        init() throws {
            let name = Selector(("copyDisplayedPixelBuffer"))
            method = try #require(class_getInstanceMethod(AVSampleBufferVideoRenderer.self, name))
            original = method_getImplementation(method)
            let call = unsafeBitCast(original, to: Copy.self), count = count, held = held
            let counted: @convention(block) (AnyObject) -> Unmanaged<CVPixelBuffer>? = { renderer in
                let isMain = Thread.isMainThread
                let queue = String(cString: __dispatch_queue_get_label(nil))
                count.withLock { if isMain { $0.main += 1 } else { $0.away += 1; $0.queues.insert(queue) } }
                guard !isMain, held.withLock({ held in
                    guard held.isWanted else { return false }
                    held.isWanted = false
                    held.isUnderWay = true
                    return true
                }) else { return call(renderer, name) }
                let stood = Self.waitForAStandingMain { held.withLock { $0.isPressed } }
                let picture = call(renderer, name)
                held.withLock { $0.metAStandingMain = stood; $0.isAnswered = true }
                return picture
            }
            method_setImplementation(method, imp_implementationWithBlock(counted))
        }

        /// True once the main thread has not answered for 0.4 s after the press.
        private static func waitForAStandingMain(isPressed: () -> Bool) -> Bool {
            let end = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < end {
                guard isPressed() else { Thread.sleep(forTimeInterval: 0.005); continue }
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                if answered.wait(timeout: .now() + 0.4) == .timedOut { return true }
            }
            return false
        }

        func take() -> Count { count.withLock { count in defer { count = .init() }; return count } }
        func stop() { method_setImplementation(method, original) }
    }

    /// The whole player with a silent film from disk, muted.
    @MainActor private final class Film {
        let state = IsolatedAppState.make(), engine = VPPlayerEngine(), domain = "steady-main-\(UUID())"
        let host: SwiftUIViewDiagnosticHost.LiveHost
        private(set) var closes = 0
        private let count: Closes
        @MainActor private final class Closes { var film: Film? }

        init(start: TimeInterval, keepsControls: Bool = false) async throws {
            try await state.database.setSetting(key: SettingsKeys.subtitleAutoSearch, value: "false")
            try await state.database.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
            let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url("NativeSeekSixMinutesSilent.mkv"))
            var request = PlayerSessionRequest(stream: stream, availableStreams: [stream], mediaTitle: "Harbor", mediaId: "harbor")
            request.playbackScope = .downloadsOnly
            request.initialDownloadedStart = start > 0 ? .resume(start) : .beginning
            state.activePlayerSession = request
            let defaults = try #require(UserDefaults(suiteName: domain))
            defaults.set(PlayerOutputPreference.standard.togglingMute().encoded, forKey: PlayerOutputPreference.storageKey)
            if keepsControls {
                var controls = PlayerControlPreferences()
                controls.hideAfterSeconds = 0
                defaults.set(controls.encoded, forKey: PlayerControlPreferences.storageKey)
            }
            let count = Closes()
            self.count = count
            let view = PlayerView(stream: stream, availableStreams: [stream], mediaTitle: request.mediaTitle,
                mediaId: request.mediaId, sessionID: request.id, sessionRequest: request)
                .environment(state).environment(engine).environment(CinemaSettings(loadPersisted: false, defaults: defaults))
                .defaultAppStorage(defaults).environment(\.artworkDemandSuspended, true).environment(\.scenePhase, .active)
                .environment(\.closeBrowserHostedPlayback, { _ in count.film?.closes += 1 })
                .frame(width: 1100, height: 680)
            host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1100, height: 680)
            count.film = self
        }

        func close() {
            host.close()
            count.film = nil
            UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain)
        }

        /// Two seconds of new pictures end the check's doubt; the rest is room for a busy Mac.
        func plays(from start: TimeInterval) async -> Bool {
            await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(30)) { engine.isPlaying && engine.currentTime >= start + 5 }
        }
    }

    /// From its beginning, and from a saved place. Only the second asks whether there has been a picture at all: until
    /// then the player shows the place the film opens at.
    @Test(arguments: [0.0, 60.0]) func aPlayingFilmDoesNotAskForItsPictureOnTheMainThread(start: TimeInterval) async throws {
        let questions = try Questions()
        defer { questions.stop() }
        let film = try await Film(start: start), engine = film.engine
        defer { film.close() }
        try #require(await film.plays(from: start), "the film did not play: \(engine.playbackState) at \(engine.currentTime)")
        #expect(engine.currentTime < start + 40, "the film opened somewhere else: \(engine.currentTime)")
        _ = questions.take()
        let from = engine.currentTime, began = ContinuousClock.now
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(20)) { engine.currentTime >= from + 5 })
        let asked = questions.take(), looks = (ContinuousClock.now - began) / .milliseconds(250)
        #expect(Double(asked.main) <= looks / 4, "asked \(asked.main) times on the main thread in \(Int(looks)) looks")
        #expect(asked.away >= 1, "the check for a frozen picture must still ask")
        #expect(asked.queues == [Self.feedQueue], "asked beside a flush or a change of screen: \(asked.queues)")
        #expect(engine.isPlaying && !engine.isBuffering)
    }

    /// A question for the picture is under way when the viewer jumps or closes. The main thread waits for it, and Apple's
    /// call has to end while the main thread stands still: should it ever need the main thread, both would wait for ever.
    @Test(arguments: ["Forward 10 seconds", "Close player"])
    func aQuestionUnderWayEndsWhileAJumpOrACloseWaitsForIt(press label: String) async throws {
        let questions = try Questions()
        defer { questions.stop() }
        let film = try await Film(start: 0, keepsControls: true), engine = film.engine
        defer { film.close() }
        try #require(await film.plays(from: 0), "the film did not play: \(engine.playbackState) at \(engine.currentTime)")
        let button = try #require(SwiftUIViewDiagnosticHost.elements(film.host.rootView).first { ($0.accessibilityLabel ?? "").hasPrefix(label) },
                                  "no \(label): \(film.host.accessibleText())")
        questions.held.withLock { $0.isWanted = true }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { questions.held.withLock { $0.isUnderWay } },
                     "nobody asked away from the main thread")
        let from = engine.currentTime
        questions.held.withLock { $0.isPressed = true }
        try #require(button.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) {
            label == "Close player" ? film.closes == 1
                : engine.isPlaying && engine.currentTime >= from + 9.5 && engine.currentTime < from + 25
        }, "\(engine.playbackState) at \(engine.currentTime), from \(from), closed \(film.closes) times")
        if label == "Close player" { film.host.close() }   // the window goes, as in the app
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(15)) { questions.held.withLock { $0.isAnswered } })
        #expect(questions.held.withLock { $0.metAStandingMain }, "the main thread never waited for the question: this run proves nothing")
    }
}
#endif
