#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor @Suite("Player pause screen")
struct PlayerPauseScreenTests {
    typealias Policy = PlayerPauseScreenPolicy

    @Test func showsOnlyForAViewersPauseInTheMovieWindow() {
        #expect(Policy.shows(.init()))
        let blockers: [(String, (inout Policy.State) -> Void)] = [
            ("before the first frame", { $0.hasPlayedOnce = false }),
            ("while playing", { $0.isPausedByViewer = false }),
            ("while seeking", { $0.isSeeking = true }),
            ("before a skip's picture is there", { $0.isAwaitingPicture = true }),
            ("while buffering", { $0.isBuffering = true }),
            ("after a failure", { $0.hasFailed = true }),
            ("at the end", { $0.hasEnded = true }),
            ("in a room", { $0.isInRoom = true }),
            ("under another prompt", { $0.hasOtherPrompt = true }),
            ("with locked controls", { $0.isControlsLocked = true }),
        ]
        for (name, change) in blockers {
            var state = Policy.State()
            change(&state)
            #expect(!Policy.shows(state), "Shown \(name)")
        }
        #expect(Policy.revealDelay > .zero && Policy.revealDelay <= .seconds(2))
    }

    /// U72: at each skip in a paused film the card and its shade went for a second or more and came back.
    @Test func aSkipWhilePausedTakesNoCardAwayAndBringsNoneUp() async {
        #expect(Policy.stays(.init(isAwaitingPicture: true)) && Policy.stays(.init(isAwaitingPicture: true, isBuffering: true)))
        #expect(!Policy.stays(.init(isSeeking: true, isAwaitingPicture: true)), "the viewer moves the timeline, or the skip failed")
        #expect(!Policy.stays(.init(isPausedByViewer: false, isAwaitingPicture: true)), "Play was pressed")
        #expect(!Policy.stays(.init(isAwaitingPicture: true, hasFailed: true)))
        let reveal = PlayerPauseScreenReveal()
        await reveal.settle(interacting: false, awaitingPicture: true, delay: .zero)
        #expect(!reveal.isShown, "the card came up before the picture it stands on")
        await reveal.settle(interacting: false, delay: .zero)
        #expect(reveal.isShown)
        await reveal.settle(interacting: false, awaitingPicture: true, delay: .zero)
        #expect(reveal.isShown, "a skip took the card away")
        await reveal.settle(interacting: true, awaitingPicture: true, delay: .zero)
        #expect(!reveal.isShown, "the card stands in the way of the controls")
    }

    /// The card fits around captions instead of waiting for them to go:
    /// one in the upper half pushes its top down, any other its bottom up.
    @Test func captionsMoveTheCardsInsetsButNeverHideIt() {
        let stage = CGSize(width: 1280, height: 720)
        let none = Policy.clearInsets(stage: stage, top: 60, bottom: 120, captions: [])
        #expect(none.top == 60 && none.bottom == 120)
        let dialogue = CGRect(x: 400, y: 520, width: 480, height: 80)
        let sign = CGRect(x: 100, y: 90, width: 300, height: 50)
        let both = Policy.clearInsets(stage: stage, top: 60, bottom: 120, captions: [dialogue, sign])
        #expect(both.bottom == stage.height - dialogue.minY + Policy.captionGap - Policy.cardBottomPadding)
        #expect(both.top == sign.maxY + Policy.captionGap - Policy.cardTopPadding)
        // A caption already clear of the card's own insets changes nothing.
        let low = Policy.clearInsets(stage: stage, top: 60, bottom: 120, captions: [CGRect(x: 400, y: 650, width: 480, height: 40)])
        #expect(low.bottom == 120)
        #expect(Policy.shows(.init()), "the policy no longer reads captions at all")
    }

    /// Where the mounted card went, and the caption frames it was given.
    private final class CardLayout {
        var captions: [CGRect] = []
        var card: CGRect?
    }

    private enum CaptionKind: String, CaseIterable { case none, text, image, paddedImage, secondLine }

    private func captionLayer(_ kind: CaptionKind) throws -> AnyView {
        func loaded(_ text: String?, top: CGFloat) -> CompatibilityLoadedSubtitleOverlay {
            CompatibilityLoadedSubtitleOverlay(text: text, formatting: nil, fontSize: 32, appearance: .default,
                topInset: top, bottomInset: 120, videoAspectRatio: 16.0 / 9, fillsVideoSurface: false,
                onChangeFontSize: { _ in }, onTap: {})
        }
        switch kind {
        case .none:
            return AnyView(Color.clear)
        case .text:
            return AnyView(loaded("We should have left an hour ago.\nThe tide is already in.", top: 60))
        case .image:
            let bitmap = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 80)).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 640, height: 80))
            }
            var picture = VPSubtitlePart(start: 0, end: 10, image: bitmap.cgImage)
            picture.origin = CGPoint(x: 640, y: 900)
            picture.bitmapCanvasSize = CGSize(width: 1920, height: 1080)
            return AnyView(BitmapCaptionOverlay(regions: KSEmbeddedCaptionPolicy.bitmapRegions([picture]),
                videoAspectRatio: 16.0 / 9, fillsVideoSurface: false, topControlInset: 60, bottomControlInset: 120,
                fallbackBottomInset: 120))
        case .paddedImage:
            // A PGS box the size of the whole frame: transparent except a
            // strip of glyphs near the bottom (candidate 47 clipped the card).
            let size = CGSize(width: 1920, height: 1080)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let bitmap = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(x: 560, y: 940, width: 800, height: 90))
            }
            var picture = VPSubtitlePart(start: 0, end: 10, image: bitmap.cgImage)
            picture.origin = .zero
            picture.bitmapCanvasSize = size
            return AnyView(BitmapCaptionOverlay(regions: KSEmbeddedCaptionPolicy.bitmapRegions([picture]),
                videoAspectRatio: 16.0 / 9, fillsVideoSurface: false, topControlInset: 60, bottomControlInset: 120,
                fallbackBottomInset: 120))
        case .secondLine:
            let engine = VPPlayerEngine()
            let first = try engine.addEmbeddedTextCopy(.init(cues: [.init(id: 1, startTime: 4, endTime: 8, text: "Hello")]),
                session: UUID(), track: 1, name: "English", language: "en")
            _ = try engine.addEmbeddedTextCopy(.init(cues: [.init(id: 1, startTime: 4, endTime: 8, text: "Bonjour")]),
                session: UUID(), track: 1, name: "French", language: "fr")
            engine.selectSubtitleTrack(first)
            let choice = try #require(engine.secondSubtitleChoices.first)
            engine.selectSecondSubtitle(choice.id)
            engine.currentTime = 5
            engine.updateSubtitleText(at: 5)
            try #require(engine.currentSubtitleText == "Hello" && engine.secondSubtitleText == "Bonjour")
            return AnyView(PlayerWindowCaptionPair(engine: engine, fontSize: 32, topInset: 60, bottomInset: 120) { top in
                loaded(engine.currentSubtitleText, top: top)
            })
        }
    }

    // A pause on a caption shows the card like any other pause. The caption
    // stays above the dim and the card's text never overlaps it; a pause in
    // a gap places the card exactly as before.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func aPauseOnACaptionShowsTheCardBesideIt(size: DynamicTypeSize) async throws {
        let content = PlayerPauseScreenContent(title: "Harbor House", coordinate: .init(season: 2, episode: 4),
            episodeTitle: "The Long Night", details: movie(), episode: nil, elapsed: 900, duration: 2_820)
        for kind in CaptionKind.allCases {
            let layout = CardLayout()
            var resumed = 0
            let reveal = PlayerPauseScreenReveal()
            await reveal.settle(interacting: false, delay: .zero)
            let captions = try captionLayer(kind)
            let view = ZStack { Color(white: 0.55); captions }
                .pauseScreenUnderCaptions { frames in
                    PlayerPauseScreen(content: content, topInset: 60, bottomInset: 120, captionFrames: frames,
                        motionAnimationsEnabled: false, reveal: reveal, onCardFrame: { layout.card = $0 }) { resumed += 1 }
                        .onChange(of: frames, initial: true) { _, now in layout.captions = now }
                }
                .frame(width: 1280, height: 720)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let host = SwiftUIViewDiagnosticHost.LiveHost(view, width: 1280, height: 720)
            defer { host.close() }
            func labels() -> [String] { SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap(\.accessibilityLabel) }
            let expected = kind == .none ? 0 : kind == .secondLine ? 2 : 1
            try #require(await SwiftUIViewDiagnosticHost.waitUntil {
                layout.card != nil && layout.captions.count >= expected && labels().contains("Resume")
            }, "\(kind) at \(size): captions \(layout.captions), card \(String(describing: layout.card)), \(labels())")
            let card = try #require(layout.card)
            #expect(!layout.captions.contains { $0.intersects(card) }, "\(kind) at \(size): card \(card), captions \(layout.captions)")
            // "Paused", the title and Resume stay whole: the card never leaves the window.
            #expect(card.minY >= 0 && card.maxY <= 720 && card.minX >= 0 && card.maxX <= 1280,
                    "\(kind) at \(size): card \(card) outside the window")
            #expect(labels().contains { $0.caseInsensitiveCompare("Paused") == .orderedSame })
            #expect(labels().contains("Harbor House"))
            if kind == .none {
                #expect(layout.captions.isEmpty)
                #expect(abs(card.maxY - (720 - 120 - Policy.cardBottomPadding)) < 1, "a pause in a gap moved the card: \(card)")
            }
            #expect(host.activate("Resume"))
            #expect(resumed == 1, "\(kind) at \(size)")
        }
    }

    @Test func onlyTheViewersOwnPauseEarnsTheCard() {
        var intent = PlayerPauseIntent()
        // A call or Siri stopped the engine: no pause from the viewer.
        #expect(!intent.isViewerPause)
        intent.viewerPaused()
        #expect(intent.isViewerPause)
        // Resumed, then interrupted again: not the viewer's pause.
        intent.playbackRequested()
        #expect(!intent.isViewerPause)
    }

    @Test func pendingResumeOutlastsTheCardsGracePeriod() {
        let reveal = PlayerPauseScreenReveal(revealed: true)
        #expect(reveal.beginResume())
        let request = PlayerPendingPlay(action: .play, position: UUID(), source: UUID())
        reveal.resumeDidNotStart()
        #expect(request.presentation(for: .paused).action == .pause)
        #expect(!request.accepts(.play))
        #expect(!(reveal.isShown && Policy.shows(.init(hasPendingPlay: true))),
                "Resume reappeared while the saved player was still being checked")
        #expect(reveal.isShown && Policy.shows(.init(hasPendingPlay: false)))
    }

    /// VoiceOver and UI drivers read the card as the viewer sees it: the
    /// paused label, the title as a heading, the episode line and a Resume
    /// button that works once. Before it is revealed, none of it is there.
    @Test func theRevealedCardIsReadableAndItsResumeWorks() async throws {
        let content = PlayerPauseScreenContent(title: "Harbor House", coordinate: .init(season: 2, episode: 4),
            episodeTitle: "The Long Night", details: nil, episode: nil, elapsed: 900, duration: 2_820)
        for revealed in [false, true] {
            let reveal = PlayerPauseScreenReveal()
            if revealed { await reveal.settle(interacting: false, delay: .zero) }
            var resumed = 0
            let card = PlayerPauseScreen(content: content, topInset: 0, bottomInset: 120,
                motionAnimationsEnabled: false, reveal: reveal) { resumed += 1 }
            let host = SwiftUIViewDiagnosticHost.LiveHost(card.frame(width: 960, height: 540), width: 960, height: 540)
            defer { host.close() }
            func labels() -> [String] { SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap(\.accessibilityLabel) }
            guard revealed else {
                try await Task.sleep(for: .milliseconds(300))
                #expect(!labels().contains { $0.localizedCaseInsensitiveContains("Paused") || $0 == "Resume" },
                        "an unrevealed card is read: \(labels())")
                continue
            }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil { labels().contains("Resume") }, "\(labels())")
            let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
            #expect(labels().contains { $0.caseInsensitiveCompare("Paused") == .orderedSame })
            #expect(elements.contains { $0.accessibilityLabel == "Harbor House" && $0.accessibilityTraits.contains(.header) })
            #expect(labels().contains("S2 · E4 · The Long Night"))
            #expect(elements.contains { $0.accessibilityLabel == "Resume" && $0.accessibilityTraits.contains(.button) })
            #expect(host.activate("Resume"))
            #expect(resumed == 1)
        }
    }

    @Test func resumeHidesTheCardAtOnceAndTakesOneTap() async {
        let reveal = PlayerPauseScreenReveal()
        #expect(!reveal.beginResume(), "An unrevealed card has nothing to tap")
        await reveal.settle(interacting: false, delay: .zero)
        #expect(reveal.isShown)
        #expect(reveal.beginResume())
        #expect(!reveal.isShown, "The card goes while the saved mode is read")
        #expect(!reveal.beginResume(), "A second tap can't cancel the first")
        // Playback didn't start: the card comes back for another try.
        reveal.resumeDidNotStart()
        #expect(reveal.isShown)
        await reveal.settle(interacting: true, delay: .zero)
        #expect(!reveal.isShown)
        #expect(PlayerPauseScreenPolicy.resumeGrace > PlayerPauseScreenPolicy.revealDelay)
    }

    @Test func theLargestTextScrollsInsteadOfOutgrowingAShortWindow() async {
        let content = PlayerPauseScreenContent(title: "The Considerably Longer Title of a Feature Film",
            coordinate: .init(season: 12, episode: 104), episodeTitle: "An Episode Title That Also Runs Long",
            details: movie(), episode: nil, elapsed: 3_600, duration: 8_160)
        let reveal = PlayerPauseScreenReveal()
        await reveal.settle(interacting: false, delay: .zero)
        for (textSize, height) in [(DynamicTypeSize.accessibility5, CGFloat(420)), (.accessibility3, 360), (.large, 300)] {
            let host = UIHostingController(rootView: PlayerPauseScreen(content: content, topInset: 0, bottomInset: 120,
                motionAnimationsEnabled: false, reveal: reveal) {}
                .environment(\.dynamicTypeSize, textSize))
            let size = host.sizeThatFits(in: CGSize(width: 960, height: height))
            #expect(size.height <= height + 0.5, "\(textSize): \(size.height) in \(height)")
        }
    }

    private func movie() -> PlayerMediaDetails {
        PlayerMediaDetails(media: MediaItem(id: "tt0133093", type: .movie, title: "The Matrix", year: 1999,
            overview: "A hacker learns the world is a simulation.", imdbRating: 8.7, runtime: 136),
            preview: MediaPreview(id: "tt0133093", type: .movie, title: "The Matrix", year: 1999))
    }

    @Test func aMovieShowsYearRuntimeTimeLeftRatingAndSynopsis() {
        let content = PlayerPauseScreenContent(title: "The Matrix", coordinate: nil, episodeTitle: nil,
            details: movie(), episode: nil, elapsed: 3_600, duration: 8_160)
        #expect(content.title == "The Matrix")
        #expect(content.episodeLine == nil)
        #expect(content.facts == ["1999", "2h 16m", "1h 16m left", "★ 8.7"])
        #expect(content.synopsis == "A hacker learns the world is a simulation.")

        let bare = PlayerPauseScreenContent(title: "Home Video", coordinate: nil, episodeTitle: nil,
            details: nil, episode: nil, elapsed: .nan, duration: 0)
        #expect(bare.facts.isEmpty && bare.synopsis == nil && bare.episodeLine == nil)
    }

    @Test func anEpisodeNamesItsSeasonNumberAndTitleOnce() {
        let coordinate = EpisodePlaybackCoordinate(season: 2, episode: 4)
        #expect(PlayerPauseScreenContent.episodeLine(coordinate: coordinate, episodeTitle: "The Long Night",
            seriesTitle: "Harbor House") == "S2 · E4 · The Long Night")
        #expect(PlayerPauseScreenContent.episodeLine(coordinate: coordinate, episodeTitle: "S02E04 - The Long Night",
            seriesTitle: "Harbor House") == "S2 · E4 · The Long Night")
        #expect(PlayerPauseScreenContent.episodeLine(coordinate: coordinate, episodeTitle: "S02E04",
            seriesTitle: "Harbor House") == "S2 · E4")
        #expect(PlayerPauseScreenContent.episodeLine(coordinate: coordinate, episodeTitle: "Harbor House",
            seriesTitle: "Harbor House") == "S2 · E4")
        #expect(PlayerPauseScreenContent.episodeLine(coordinate: nil, episodeTitle: nil, seriesTitle: "X") == nil)
        #expect(PlayerPauseScreenContent.remainingLabel(elapsed: 2_790, duration: 2_820) == "1m left")
        #expect(PlayerPauseScreenContent.remainingLabel(elapsed: 2_820, duration: 2_820) == nil)
        #expect(PlayerPauseScreenContent.remainingLabel(elapsed: -1, duration: 2_820) == nil)
    }

    private func luminance(_ image: UIImage, in rect: CGRect) throws -> Double {
        let cg = try #require(image.cgImage)
        let scale = CGFloat(cg.width) / image.size.width
        let crop = try #require(cg.cropping(to: CGRect(x: rect.minX * scale, y: rect.minY * scale,
                                                       width: rect.width * scale, height: rect.height * scale)))
        var pixels = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let context = try #require(CGContext(data: &pixels, width: crop.width, height: crop.height, bitsPerComponent: 8,
            bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        var sum = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            sum += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1]) + 0.0722 * Double(pixels[index + 2])
        }
        return sum / Double(pixels.count / 4)
    }

    @Test func theCardDimsThePictureAboveTheDockAndStepsAsideForControls() async throws {
        let series = PlayerPauseScreenContent(title: "Harbor House",
            coordinate: .init(season: 2, episode: 4), episodeTitle: "The Long Night", details: nil, episode: nil,
            elapsed: 900, duration: 2_820)
        let size = CGSize(width: 960, height: 540)
        let dockHeight: CGFloat = 120
        let picture = LinearGradient(colors: [Color(red: 0.95, green: 0.8, blue: 0.5), Color(red: 0.4, green: 0.7, blue: 0.95)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
        for (name, content) in [("movie", PlayerPauseScreenContent(title: "The Matrix", coordinate: nil, episodeTitle: nil,
                                    details: movie(), episode: nil, elapsed: 3_600, duration: 8_160)),
                                ("series", series)] {
            for textSize in [DynamicTypeSize.large, .accessibility3] {
                // The card's own reveal: settled after the pause, then stepping
                // aside for the controls, as its .task drives it.
                let settled = PlayerPauseScreenReveal(), yielding = PlayerPauseScreenReveal()
                await settled.settle(interacting: false, delay: .zero)
                await yielding.settle(interacting: false, delay: .zero)
                await yielding.settle(interacting: true, delay: .zero)
                func render(interacting: Bool) throws -> UIImage {
                    let view = ZStack {
                        picture
                        PlayerPauseScreen(content: content, topInset: 0, bottomInset: dockHeight,
                            isInteracting: interacting, motionAnimationsEnabled: false,
                            reveal: interacting ? yielding : settled) {
                            Issue.record("Rendering must not resume")
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, textSize)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    return try #require(renderer.uiImage)
                }
                let paused = try render(interacting: false)
                let yielded = try render(interacting: true)
                let base = try #require({ () -> UIImage? in
                    let renderer = ImageRenderer(content: picture.frame(width: size.width, height: size.height))
                    renderer.scale = 2
                    return renderer.uiImage
                }())
                if let root = ProcessInfo.processInfo.environment["VPSTUDIO_PAUSE_SCREEN_OUTPUT"] {
                    try paused.pngData()?.write(to: URL(fileURLWithPath: root)
                        .appendingPathComponent("pause-\(name)-\(textSize).png"))
                }
                #expect(paused.size == size)
                // The dock strip stays clear of text: only the dim reaches it.
                let dock = CGRect(x: 0, y: size.height - dockHeight + 10, width: size.width, height: dockHeight - 20)
                let dimmed = try luminance(paused, in: dock), clear = try luminance(base, in: dock)
                #expect(dimmed < clear * 0.5)
                // The card sits in the lower left, above the dock.
                let card = CGRect(x: 40, y: size.height * 0.35, width: 400, height: size.height * 0.4)
                let shown = try luminance(paused, in: card), stepped = try luminance(yielded, in: card)
                let plain = try luminance(base, in: card)
                #expect(shown < plain * 0.8)
                // Working the controls leaves the plain picture.
                #expect(abs(stepped - plain) < 1)
                // So does a Resume under way.
                #expect(settled.beginResume())
                let resuming = try luminance(try render(interacting: false), in: card)
                #expect(abs(resuming - plain) < 1)
            }
        }
    }
}
#endif
