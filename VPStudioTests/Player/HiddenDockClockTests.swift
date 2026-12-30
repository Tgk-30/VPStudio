#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The dock stays built while the controls are hidden, so that the first pinch meets a finished layout. Hidden, it
/// must not be worked out again at every step of the film's clock; shown, it must be right at once.
@Suite("Hidden dock and the film's clock")
@MainActor
struct HiddenDockClockTests {
    /// Counts how often a view asks, without anything in the app that counts.
    @MainActor final class Asked {
        var timeline = 0, skips = 0, last: TimeInterval = -1
        /// Every time the Back button was worked out: was the dock shown, could Back be pressed?
        var backs: [(shown: Bool, enabled: Bool)] = []
    }

    @MainActor @Observable final class Controls { var shown = true }

    /// What a viewer would find on the button in the very pass in which it is worked out.
    private struct BackLabel: View {
        let shown: Bool
        let asked: Asked
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let _ = asked.backs.append((shown, isEnabled))
            Text("Back")
        }
    }

    private struct Dock: View {
        let engine: VPPlayerEngine
        let controls: Controls
        let asked: Asked
        let revision: UUID

        var body: some View {
            VStack {
                PlayerProgressScrubberView(engine: engine, isScrubbing: .constant(false),
                    // Read once each time the timeline is worked out.
                    scrubTime: Binding(get: { asked.timeline += 1; return 0 }, set: { _ in }),
                    sourceRevision: revision, ownsSource: { true }, motionAnimationsEnabled: true, seekInterval: 10,
                    seekPreviewImage: nil, onScrubBegin: {}, onPreviewRequest: { _ in }, onSeek: { _ in }, onScrubEnd: {})
                Button {} label: { BackLabel(shown: controls.shown, asked: asked) }
                    .modifier(PlayerRelativeSeekAvailability {
                        asked.skips += 1
                        asked.last = engine.currentTime
                        return PlayerEpisodeTimeline(sourceDuration: engine.duration, sourceTime: engine.currentTime,
                            episodeInterval: nil).relativeSeek(from: engine.currentTime, offset: -10)
                    })
            }
            .frame(width: 600)
            .playerTransportVisibility(controls.shown)
        }
    }

    @MainActor private struct Stage {
        let engine = VPPlayerEngine(), controls = Controls(), asked = Asked()
        let host: UIHostingController<AnyView>
        let window: UIWindow

        @MainActor init(at time: TimeInterval, shown: Bool = true) throws {
            engine.duration = 600
            engine.currentTime = time
            controls.shown = shown
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            host = UIHostingController(rootView: AnyView(Dock(engine: engine, controls: controls, asked: asked, revision: UUID())))
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 640, height: 240)
            window.rootViewController = host
            window.isHidden = false
            settle()
        }

        /// SwiftUI's own update, and what follows from it.
        @MainActor func settle(_ passes: Int = 4) {
            for _ in 0..<passes { host.view.setNeedsLayout(); host.view.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }

        /// Until nothing of the dock has been worked out for ten passes. The film's clock stands still meanwhile.
        @MainActor func waitUntilQuiet() throws {
            let end = Date().addingTimeInterval(5)
            var seen = (asked.timeline, asked.skips), still = 0
            while still < 10 {
                try #require(Date() < end, "the dock does not come to rest with the clock standing still")
                settle(1)
                if (asked.timeline, asked.skips) == seen { still += 1 } else { seen = (asked.timeline, asked.skips); still = 0 }
            }
        }

        /// How often the timeline was worked out at each of these steps.
        @MainActor func timelineAsked(during steps: Int) -> [Int] {
            (0..<steps).map { _ in
                let before = asked.timeline
                play(1)
                return asked.timeline - before
            }
        }

        /// Steps of a quarter of a second, as the player publishes them.
        @MainActor func play(_ steps: Int) {
            for _ in 0..<steps { engine.currentTime += 0.25; settle(1) }
        }

        @MainActor func close() { window.isHidden = true; window.rootViewController = nil }
    }

    @Test func aHiddenDockIsNotWorkedOutAsTheClockSteps() throws {
        let stage = try Stage(at: 100)
        defer { stage.close() }
        stage.asked.timeline = 0; stage.asked.skips = 0
        stage.play(8)
        #expect(stage.asked.timeline >= 8 && stage.asked.skips >= 8, "a shown dock follows: \(stage.asked.timeline), \(stage.asked.skips)")

        stage.controls.shown = false
        try stage.waitUntilQuiet()
        stage.asked.skips = 0
        let hidden = stage.timelineAsked(during: 20)
        // One look at the first step is left over from the shown dock, which watched the clock: that watch ends the first
        // time it fires, and the hidden timeline does not watch again. From then on every look would be a leak.
        #expect(hidden[0] <= 1 && hidden.dropFirst().allSatisfy { $0 == 0 }, "the hidden timeline was worked out at each step: \(hidden)")
        #expect(stage.asked.skips == 0, "the hidden skip buttons asked \(stage.asked.skips) times")
    }

    /// Hidden near the start, where Back is not offered, and shown five minutes in.
    @Test func aDockThatIsShownAsksInTheSamePass() throws {
        let stage = try Stage(at: 0)
        defer { stage.close() }
        #expect(stage.asked.backs.last?.enabled == false, "there is nothing to go back to at 0:00")
        stage.controls.shown = false
        stage.settle()
        stage.engine.currentTime = 300
        stage.settle()
        stage.asked.timeline = 0; stage.asked.skips = 0; stage.asked.last = -1; stage.asked.backs = []

        withAnimation(.easeInOut(duration: 1)) { stage.controls.shown = true }
        stage.host.view.setNeedsLayout()
        stage.host.view.layoutIfNeeded()
        #expect(stage.asked.timeline >= 1, "the timeline was not worked out in the pass that shows it")
        #expect(stage.asked.skips >= 1 && stage.asked.last == 300, "Back was not asked in the pass that shows it: \(stage.asked.last)")
        // Asked is not enough: an old answer kept over the hiding would still stand in the first picture of the dock.
        let first = try #require(stage.asked.backs.first { $0.shown }, "Back was not worked out")
        #expect(first.enabled, "Back came up with the answer it had when the dock was hidden")
        stage.settle()
        stage.asked.timeline = 0
        stage.play(4)
        #expect(stage.asked.timeline >= 4, "a dock that is shown again follows the clock")
    }

    /// Draws a length and writes down every value it is drawn with.
    private struct Bar: View, @MainActor Animatable {
        var length: Double
        let drawn: Drawn
        @MainActor final class Drawn { var values: [Double] = [] }
        nonisolated var animatableData: Double {
            get { MainActor.assumeIsolated { length } }
            set { MainActor.assumeIsolated { length = newValue } }
        }
        var body: some View {
            let _ = drawn.values.append(length)
            Color.white.frame(width: length, height: 4)
        }
    }

    private struct BarDock: View {
        let controls: Controls
        let drawn: Bar.Drawn
        let catchesUp: Bool
        var body: some View {
            Group {
                if catchesUp { BarHolder(drawn: drawn).modifier(PlayerDockCatchUp()) } else { BarHolder(drawn: drawn) }
            }
            .playerTransportVisibility(controls.shown)
        }
    }

    /// 10 long while hidden and 200 once shown, as the played part of the bar is.
    private struct BarHolder: View {
        let drawn: Bar.Drawn
        @Environment(\.playerDockFollowsClock) private var follows
        var body: some View { Bar(length: follows ? 200 : 10, drawn: drawn).frame(width: 220, alignment: .leading) }
    }

    @Test(arguments: [true, false]) func theBarDoesNotSlideToItsPlace(catchesUp: Bool) throws {
        let controls = Controls(), drawn = Bar.Drawn()
        controls.shown = false
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: BarDock(controls: controls, drawn: drawn, catchesUp: catchesUp))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 100)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        drawn.values = []
        withAnimation(.linear(duration: 0.4)) { controls.shown = true }
        let end = Date().addingTimeInterval(3)
        while drawn.values.last != 200, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let between = drawn.values.filter { $0 > 10.5 && $0 < 199.5 }
        #expect(drawn.values.last == 200)
        // Without the modifier it does slide: the test can tell the two apart.
        #expect(between.isEmpty == catchesUp, "drawn at \(drawn.values)")
    }

    /// The Back button as the app wraps it, around a length that is 10 while the button is off and 200 once it is on.
    private struct BackDock: View {
        let controls: Controls
        let drawn: Bar.Drawn
        let time: () -> TimeInterval
        private struct Label: View {
            let drawn: Bar.Drawn
            @Environment(\.isEnabled) private var isEnabled
            var body: some View { Bar(length: isEnabled ? 200 : 10, drawn: drawn).frame(width: 220, alignment: .leading) }
        }
        var body: some View {
            Label(drawn: drawn)
                .modifier(PlayerRelativeSeekAvailability {
                    PlayerEpisodeTimeline(sourceDuration: 600, sourceTime: time(), episodeInterval: nil)
                        .relativeSeek(from: time(), offset: -10)
                })
                .playerTransportVisibility(controls.shown)
        }
    }

    /// Hidden at the start, where Back is dim, and shown five minutes in: it stands there in its new look at once.
    @Test func aSkipButtonDoesNotFadeInFromItsOldLook() throws {
        let controls = Controls(), drawn = Bar.Drawn()
        var time = 0.0
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let host = UIHostingController(rootView: BackDock(controls: controls, drawn: drawn, time: { time }))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 400, height: 100)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try #require(drawn.values.last == 10, "Back must be off at 0:00")
        controls.shown = false
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        time = 300
        drawn.values = []
        withAnimation(.linear(duration: 0.4)) { controls.shown = true }
        let end = Date().addingTimeInterval(3)
        while drawn.values.last != 200, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        #expect(drawn.values.last == 200)
        #expect(!drawn.values.contains { $0 > 10.5 && $0 < 199.5 }, "drawn at \(drawn.values)")
    }

    /// What arrives while the dock is hidden decides its layout and must not wait.
    @Test func aLengthThatArrivesWhileHiddenIsThereWhenShown() throws {
        let stage = try Stage(at: 10, shown: false)
        defer { stage.close() }
        stage.asked.timeline = 0
        stage.engine.duration = 5400
        stage.settle()
        #expect(stage.asked.timeline >= 1, "a new length must still reach the hidden dock")
    }
}

#endif
