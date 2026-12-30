import Foundation
import Observation
import Synchronization
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

private let runtime: TimeInterval = 9_960   // 2:46:00

private func chapter(
    _ title: String,
    _ start: TimeInterval,
    _ end: TimeInterval
) -> (title: String, startTime: TimeInterval, endTime: TimeInterval) {
    (title: title, startTime: start, endTime: end)
}

@Suite("PlayerSkipMarkerPolicy Detection")
struct PlayerSkipMarkerDetectionTests {

    @Test("Recognises the usual opening chapter names")
    func detectsIntroTitles() {
        for title in ["Main Titles", "Opening Credits", "Opening Titles", "Intro", "Titles"] {
            #expect(
                PlayerSkipMarkerPolicy.kind(forTitle: title, startTime: 0, duration: runtime) != nil,
                "Expected \(title) to be detected"
            )
        }
    }

    @Test("Recognises recap chapters, which episodic releases label separately")
    func detectsRecap() {
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Previously On", startTime: 0, duration: runtime) == .recap)
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Recap", startTime: 30, duration: runtime) == .recap)
    }

    @Test("Recognises closing chapters late in the runtime")
    func detectsCredits() {
        for title in ["End Credits", "Closing Credits", "Credits", "Outro"] {
            #expect(
                PlayerSkipMarkerPolicy.kind(
                    forTitle: title, startTime: runtime - 400, duration: runtime) == .credits,
                "Expected \(title) to be detected"
            )
        }
    }

    @Test("Matching is case- and whitespace-insensitive")
    func matchingIsNormalized() {
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "  MAIN TITLES  ", startTime: 0, duration: runtime) == .intro)
    }

    // MARK: - False positives

    @Test("'Opening Credits' late in the film is not the end roll")
    func openingCreditsIsNotCredits() {
        // Contains "credits", but the intro keywords must win — and the
        // positional window rejects it anyway.
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Opening Credits", startTime: runtime - 300, duration: runtime) == nil)
    }

    @Test("A mid-film chapter merely named 'Credits' is a scene, not the end roll")
    func midFilmCreditsRejected() {
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Credits", startTime: runtime * 0.4, duration: runtime) == nil)
    }

    @Test("A late chapter named like an intro is rejected")
    func lateIntroRejected() {
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Main Titles", startTime: runtime * 0.8, duration: runtime) == nil)
    }

    @Test("A post- or mid-credits scene is never offered as skippable")
    func postCreditsSceneIsContentNotCredits() {
        // The viewer specifically stayed for these. Offering to skip them is
        // worse than offering nothing, and the seek would land on `duration`.
        for title in [
            "Post-Credits Scene", "Post Credits Scene", "Mid-Credits Scene",
            "Mid Credits", "After Credits", "Stinger"
        ] {
            #expect(
                PlayerSkipMarkerPolicy.kind(
                    forTitle: title, startTime: runtime - 120, duration: runtime) == nil,
                "\(title) must not be offered as skippable"
            )
        }
    }

    @Test("Phrasings the literal list misses are still excluded")
    func creditsSceneHeuristicCoversLoosePhrasing() {
        // "After the Credits" has a word between the tokens, so the literal
        // "after credits" entry misses it. Erring toward exclusion is deliberate:
        // a missed skip costs seconds, a wrong skip jumps past content.
        for title in ["After the Credits Scene", "Credits Scene", "Bonus Credits Scene"] {
            #expect(
                PlayerSkipMarkerPolicy.kind(
                    forTitle: title, startTime: runtime - 120, duration: runtime) == nil,
                "\(title) must not be offered as skippable"
            )
        }
        // The real end roll is still detected.
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "End Credits", startTime: runtime - 400, duration: runtime) == .credits)
    }

    @Test("Plural closing titles are detected, not vetoed by the intro keywords")
    func pluralEndTitlesDetected() {
        // "End Titles" contains "titles"; a bare "titles" intro keyword used to
        // veto the credits branch, so the far more common plural never matched.
        for title in ["End Titles", "End Title", "Closing Titles", "Final Credits"] {
            #expect(
                PlayerSkipMarkerPolicy.kind(
                    forTitle: title, startTime: runtime - 400, duration: runtime) == .credits,
                "\(title) should be detected as credits"
            )
        }
    }

    @Test("An opening must be early in absolute terms, not just proportionally")
    func leadingWindowHasAnAbsoluteCap() {
        // 25% of a very long film is over 40 minutes; without an absolute cap an
        // "Introduction" chapter there would offer to skip a whole act.
        let longRuntime: TimeInterval = 10_000
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Intro", startTime: 2_400, duration: longRuntime) == nil)
        // Genuinely early still works.
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Intro", startTime: 60, duration: longRuntime) == .intro)
    }

    @Test("Ordinary chapter names are never skippable")
    func ordinaryChaptersRejected() {
        for title in ["Arrakis", "The Fremen", "The Battle", "Finale", "Opening"] {
            #expect(
                PlayerSkipMarkerPolicy.kind(forTitle: title, startTime: 0, duration: runtime) == nil,
                "\(title) should not be treated as skippable"
            )
        }
    }

    @Test("Empty and whitespace titles are rejected")
    func emptyTitlesRejected() {
        #expect(PlayerSkipMarkerPolicy.kind(forTitle: "", startTime: 0, duration: runtime) == nil)
        #expect(PlayerSkipMarkerPolicy.kind(forTitle: "   ", startTime: 0, duration: runtime) == nil)
    }

    @Test("A missing or invalid runtime disables detection")
    func invalidDurationRejected() {
        // The positional check cannot be evaluated without a runtime, and
        // guessing would risk skipping real content.
        #expect(PlayerSkipMarkerPolicy.kind(forTitle: "Main Titles", startTime: 0, duration: 0) == nil)
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Main Titles", startTime: 0, duration: .nan) == nil)
        #expect(PlayerSkipMarkerPolicy.kind(
            forTitle: "Main Titles", startTime: .nan, duration: runtime) == nil)
    }
}

@Suite("PlayerSkipMarkerPolicy Markers")
struct PlayerSkipMarkerBuildTests {

    private var realisticChapters: [(title: String, startTime: TimeInterval, endTime: TimeInterval)] {
        [
            chapter("Main Titles", 0, 95),
            chapter("Opening", 95, 600),
            chapter("Arrakis", 600, 2_400),
            chapter("The Fremen", 2_400, 4_200),
            chapter("The Battle", 4_200, 7_200),
            chapter("Finale", 7_200, runtime - 420),
            chapter("End Credits", runtime - 420, runtime)
        ]
    }

    @Test("A realistic chapter list yields exactly the two bookends")
    func buildsBookendMarkers() {
        let markers = PlayerSkipMarkerPolicy.markers(
            chapters: realisticChapters, duration: runtime
        )
        #expect(markers.count == 2)
        #expect(markers.first?.kind == .intro)
        #expect(markers.last?.kind == .credits)
    }

    @Test("A chapter list with no bookends yields nothing")
    func noMarkersWithoutBookends() {
        let markers = PlayerSkipMarkerPolicy.markers(
            chapters: [chapter("Arrakis", 0, 2_400), chapter("The Fremen", 2_400, 4_200)],
            duration: runtime
        )
        #expect(markers.isEmpty)
    }

    @Test("An opening long enough to contain content is not offered")
    func overlongOpeningIsRejected() {
        // The leading window bounds where a segment may START, not how far the
        // skip JUMPS. On a coarse chapter list an "Opening Credits" chapter can
        // run to the first scene break, so one tap would jump minutes into the
        // film. No real title sequence runs this long.
        let markers = PlayerSkipMarkerPolicy.markers(
            chapters: [chapter("Opening Credits", 0, 720)], duration: runtime
        )
        #expect(markers.isEmpty)

        // A believable title sequence still qualifies.
        #expect(PlayerSkipMarkerPolicy.markers(
            chapters: [chapter("Opening Credits", 0, 120)], duration: runtime
        ).count == 1)
    }

    @Test("A long end roll is still skippable — the cap is for openings only")
    func longCreditsStillOffered() {
        // Ten minutes of credits is normal, and skipping all of it is the point.
        let markers = PlayerSkipMarkerPolicy.markers(
            chapters: [chapter("End Credits", runtime - 600, runtime)], duration: runtime
        )
        #expect(markers.count == 1)
        #expect(markers.first?.kind == .credits)
    }

    @Test("A segment too short to be worth a button is dropped")
    func tooShortSegmentDropped() {
        let markers = PlayerSkipMarkerPolicy.markers(
            chapters: [chapter("Main Titles", 0, 3)], duration: runtime
        )
        #expect(markers.isEmpty)
    }

    @Test("No chapters at all is handled, not crashed")
    func noChapters() {
        #expect(PlayerSkipMarkerPolicy.markers(chapters: [], duration: runtime).isEmpty)
    }
}

@Suite("PlayerSkipMarkerPolicy Activation")
struct PlayerSkipMarkerActivationTests {

    private let intro = PlayerSkipMarkerPolicy.Marker(kind: .intro, startTime: 0, endTime: 95)
    private let credits = PlayerSkipMarkerPolicy.Marker(
        kind: .credits, startTime: runtime - 420, endTime: runtime
    )

    private var markers: [PlayerSkipMarkerPolicy.Marker] { [intro, credits] }

    @Test("Offered while inside the segment")
    func offeredInsideSegment() {
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: 40, in: markers)?.kind == .intro)
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: runtime - 300, in: markers)?.kind == .credits)
    }

    @Test("Not offered outside any segment")
    func notOfferedMidFilm() {
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: 3_501, in: markers) == nil)
    }

    @Test("Withdrawn just before the segment ends, not under a moving finger")
    func withdrawnBeforeSegmentEnd() {
        // Still offered comfortably inside…
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: 90, in: markers) != nil)
        // …and gone once within the suppression window of the end.
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: 94.5, in: markers) == nil)
    }

    @Test("Exactly at the start boundary counts as inside")
    func startBoundaryInclusive() {
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: 0, in: markers)?.kind == .intro)
    }

    @Test("A non-finite position offers nothing")
    func nonFinitePosition() {
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: .nan, in: markers) == nil)
    }

    @Test("Skipping lands at the end of the segment, inside the runtime")
    func skipTarget() {
        #expect(PlayerSkipMarkerPolicy.skipTarget(for: intro, duration: runtime) == 95)
        // Skipping the credits must not run past the end and trip
        // end-of-playback handling.
        #expect(PlayerSkipMarkerPolicy.skipTarget(for: credits, duration: runtime) == runtime)
        let overrun = PlayerSkipMarkerPolicy.Marker(
            kind: .credits, startTime: runtime - 10, endTime: runtime + 500
        )
        #expect(PlayerSkipMarkerPolicy.skipTarget(for: overrun, duration: runtime) == runtime)
    }

    @Test("No skip is offered before playback is live, or after it failed")
    func offersSkipGatesOnPlaybackState() {
        // Chapters can hydrate during `.preparing`, so a resume position inside
        // the opening titles would otherwise float the button over the
        // "Preparing Playback" spinner.
        #expect(PlayerSkipMarkerPolicy.offersSkip(
            playbackState: .preparing, hasPlayedOnce: false, isControlsLocked: false) == false)
        #expect(PlayerSkipMarkerPolicy.offersSkip(
            playbackState: .failed, hasPlayedOnce: true, isControlsLocked: false) == false)

        #expect(PlayerSkipMarkerPolicy.offersSkip(
            playbackState: .playing, hasPlayedOnce: false, isControlsLocked: false))
    }

    @Test("Buffering offers a skip only after the first frame has been shown")
    func bufferingOnlyAfterFirstPlay() {
        // The startup overlay renders while `!hasPlayedOnce`, so allowing
        // `.buffering` outright floated the Skip button over the spinner.
        #expect(PlayerSkipMarkerPolicy.offersSkip(
            playbackState: .buffering, hasPlayedOnce: false, isControlsLocked: false) == false)
        // A mid-playback stall inside a long credits roll still offers it.
        #expect(PlayerSkipMarkerPolicy.offersSkip(
            playbackState: .buffering, hasPlayedOnce: true, isControlsLocked: false))
    }

    @Test("Locked controls offer no skip in any state")
    func lockedControlsOfferNoSkip() {
        for state in [PlayerPlaybackState.playing, .buffering, .preparing, .failed] {
            #expect(PlayerSkipMarkerPolicy.offersSkip(
                playbackState: state, hasPlayedOnce: true, isControlsLocked: true) == false)
        }
    }

    @Test("Each kind names what is being skipped")
    func actionTitles() {
        #expect(PlayerSkipMarkerPolicy.MarkerKind.intro.actionTitle == "Skip Intro")
        #expect(PlayerSkipMarkerPolicy.MarkerKind.recap.actionTitle == "Skip Recap")
        #expect(PlayerSkipMarkerPolicy.MarkerKind.credits.actionTitle == "Skip Credits")
        for kind in [PlayerSkipMarkerPolicy.MarkerKind.intro, .recap, .credits] {
            #expect(kind.accessibilityHint.isEmpty == false)
        }
    }
}

@Suite("Player Skip Affordance Wiring")
struct PlayerSkipAffordanceWiringTests {

    private func playerViewSource() throws -> String {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
            encoding: .utf8
        )
    }

    @Test func chapterActionTracksTheDeckAndLeavesRoomForCaptions() {
        func inset(_ visible: Bool, _ bottom: CGFloat, _ height: CGFloat, captions: CGFloat? = nil,
                   font: CGFloat = 22) -> CGFloat {
            PlayerChromeLayoutPolicy.chapterActionInset(controlsVisible: visible, dockBottomPadding: bottom,
                deckHeight: height, captionBottomInset: captions, captionFontSize: font)
        }
        #expect(inset(true, 18, 76) == 112)
        #expect(inset(true, 56, 122) == 196)
        #expect(inset(false, 56, 122) == 24)
        #expect(inset(true, 18, .nan) == 180)
        #expect(inset(true, 18, 76, captions: 112, font: 22) > 180)
        #expect(inset(false, 56, 122, captions: 36, font: 30) == 130)
        #expect(inset(false, .nan, .nan, captions: .infinity) == 24)
    }
}

#if os(visionOS)
@MainActor
@Suite("Immersive Chapter Skip")
struct ImmersiveChapterSkipTests {
    private func engineWithChapters() -> VPPlayerEngine {
        let engine = VPPlayerEngine()
        engine.loadChapters([
            .init(id: 4, title: "Post-Credits Scene", startTime: 588, endTime: 600),
            .init(id: 3, title: "End Credits", startTime: 540, endTime: 588),
            .init(id: 2, title: "Main Titles", startTime: 8.125, endTime: 26.75),
            .init(id: 1, title: "Previously On", startTime: 0, endTime: 8.125)
        ])
        return engine
    }

    @Test func indexesAuthoredMarkersWhenMetadataArrivesInEitherOrder() {
        let engine = engineWithChapters()
        #expect(engine.skipMarkers.isEmpty)
        engine.duration = 600
        #expect(engine.skipMarkers.map(\.kind) == [.recap, .intro, .credits])
        let original = engine.skipMarkers
        engine.chapters = []
        #expect(engine.skipMarkers.isEmpty)
        engine.chapters = engineWithChapters().chapters
        #expect(engine.skipMarkers == original)
        engine.duration = 1200
        #expect(engine.skipMarkers.map(\.kind) == [.recap, .intro])
        engine.resetSessionState()
        #expect(engine.skipMarkers.isEmpty)
        #expect(engine.activeSkipMarker == nil)
    }

    @Test func resolvesExactBoundaryWithoutSkippingPostCreditsContent() throws {
        let engine = engineWithChapters()
        engine.duration = 600
        let revision = engine.immersiveTimelineRevision
        for (clock, kind, expected) in [(2.0, PlayerSkipMarkerPolicy.MarkerKind.recap, 8.125),
                                       (10.0, .intro, 26.75), (555.0, .credits, 588.0)] {
            engine.currentTime = clock
            let marker = try #require(engine.activeSkipMarker)
            #expect(marker.kind == kind)
            let request = ImmersiveChapterSkipRequest(sourceRevision: revision, marker: marker)
            #expect(request.resolvedTime(sourceRevision: revision, markers: engine.skipMarkers,
                                         currentTime: clock, duration: engine.duration) == expected)
        }
        engine.currentTime = 590
        #expect(engine.activeSkipMarker == nil)
    }

    @Test func rejectsExpiredRetargetedAndReplacedSourceActions() throws {
        let engine = engineWithChapters()
        engine.duration = 600
        let originalRevision = engine.immersiveTimelineRevision
        let first = try #require(engine.activeSkipMarker)
        let request = ImmersiveChapterSkipRequest(sourceRevision: originalRevision, marker: first)
        for clock in [7.5, 8.125, 36, .nan, .infinity] {
            #expect(request.resolvedTime(sourceRevision: originalRevision, markers: engine.skipMarkers,
                                         currentTime: clock, duration: engine.duration) == nil)
        }
        #expect(request.resolvedTime(sourceRevision: originalRevision, markers: [],
                                     currentTime: 2, duration: engine.duration) == nil)
        #expect(request.resolvedTime(sourceRevision: originalRevision, markers: engine.skipMarkers,
                                     currentTime: 2, duration: 0) == nil)
        engine.isImmersiveChapterSkipAvailable = true
        engine.invalidateImmersiveTimeline()
        #expect(!engine.isImmersiveChapterSkipAvailable)
        #expect(request.resolvedTime(sourceRevision: engine.immersiveTimelineRevision, markers: engine.skipMarkers,
                                     currentTime: 2, duration: engine.duration) == nil)
    }

    @Test func skipControlsOnlyInvalidateAtAnAuthoredSegmentChange() throws {
        let engine = engineWithChapters()
        engine.duration = 600
        engine.currentTime = 10
        let invalidations = Mutex(0)
        for time in [10.25, 10.5, 11, 12, 14] {
            let marker = withObservationTracking {
                engine.activeSkipMarker
            } onChange: {
                invalidations.withLock { $0 += 1 }
            }
            #expect(marker?.kind == .intro)
            engine.currentTime = time
        }
        #expect(invalidations.withLock { $0 } == 0)
        engine.currentTime = 26.75
        #expect(engine.activeSkipMarker == nil)
        engine.currentTime = 545
        #expect(engine.activeSkipMarker?.kind == .credits)
        engine.chapters = []
        #expect(engine.activeSkipMarker == nil)
    }

    #if !VPSTUDIO_DETACHED_CHAPTER_BASELINE
    @Test(arguments: [false, true])
    func placementFollowsPictureFirstWithoutRequiringVisibleTransport(canDetach: Bool) {
        #expect(PlayerChapterActionPlacement.resolve(isAvailable: true, position: .belowPicture, canDetach: canDetach)
            == (canDetach ? .belowPicture : .overPicture))
        for position in PlayerControlPreferences.Position.allCases {
            #expect(PlayerChapterActionPlacement.resolve(isAvailable: false, position: position, canDetach: canDetach) == .hidden)
            if position != .belowPicture {
                #expect(PlayerChapterActionPlacement.resolve(isAvailable: true, position: position, canDetach: canDetach) == .overPicture)
            }
        }
    }
    #endif

    @Test func chapterActionRendersBelowThePictureAtBothTextSizes() throws {
        let directory = ProcessInfo.processInfo.environment["VPSTUDIO_PICTURE_FIRST_CHAPTER_RENDER"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let engine = engineWithChapters()
        engine.duration = 600
        let revision = UUID()
        var actions = 0
        for (size, width, name, time) in [(DynamicTypeSize.large, CGFloat(660), "regular", 11.0),
                                          (.accessibility5, 500, "largest", 550)] {
            engine.currentTime = time
            let marker = try #require(engine.activeSkipMarker)
            let stageHeight: CGFloat = 300
            func stage(overlay: Bool) -> some View {
                ZStack(alignment: .bottom) {
                    LinearGradient(colors: [.init(red: 0.18, green: 0.30, blue: 0.44),
                                            .init(red: 0.32, green: 0.45, blue: 0.57)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Text("We can still make it.")
                        .font(.title3.weight(.medium)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.bottom, 22)
                    if overlay {
                        PlayerSkipMarkerOverlay(engine: engine, isEnabled: true, sourceRevision: revision,
                            bottomPadding: PlayerChromeLayoutPolicy.chapterActionInset(controlsVisible: false,
                                dockBottomPadding: 18, deckHeight: 0, captionBottomInset: 22,
                                captionFontSize: size.isAccessibilitySize ? 34 : 22),
                            maximumWidth: width - 40, motionAnimationsEnabled: false, onSkip: { _ in actions += 1 })
                    }
                }
                .frame(width: width, height: stageHeight)
            }
            func render<V: View>(_ content: V, suffix: String) throws -> Int {
                let renderer = ImageRenderer(content: content.background(.black).foregroundStyle(.white)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark))
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                let pixels = try #require(image.cgImage)
                #expect(pixels.width == Int(width * 2))
                if let directory {
                    try #require(image.pngData()).write(to: directory.appendingPathComponent("\(name)-\(suffix).png"))
                }
                return pixels.height
            }
            #if VPSTUDIO_DETACHED_CHAPTER_BASELINE
            _ = marker
            #expect(try render(stage(overlay: true), suffix: "overlay") == Int(stageHeight * 2))
            #else
            let request = PlayerChapterSkipRequest(sourceRevision: revision, marker: marker)
            let deckWidth = width - 40
            let plan = PlayerChromeLayoutPolicy.dockPlan(width: deckWidth, reservesNext: false, prefersSpeed: false,
                                                         layout: .compact)
            let fixtureDock = AnyView(PlayerTransportDeck(plan: plan, timeline: AnyView(
                PlayerTimelineStrip(readout: .init(displayTime: time, duration: 600)) {
                    Capsule().fill(.white.opacity(0.7)).frame(height: 4).frame(height: 22)
                }), transport: AnyView(HStack(spacing: 4) {
                    ForEach(["gobackward.10", "pause.fill", "goforward.10"], id: \.self) {
                        Image(systemName: $0).frame(width: 60, height: 60)
                    }
                }), toolbar: AnyView(HStack(spacing: 0) {
                    ForEach(["captions.bubble", "ellipsis", "arrow.up.left.and.arrow.down.right"], id: \.self) {
                        Image(systemName: $0).frame(width: 60, height: 60)
                    }
                }), floatsAgainstEnvironment: true))
            func detached(transport: AnyView?, chapter: PlayerChapterSkipRequest?) -> some View {
                VStack(spacing: 0) {
                    stage(overlay: false)
                    PlayerDetachedTransportContent(width: deckWidth, transport: transport, chapter: chapter,
                        motionAnimationsEnabled: false, onSkip: { _ in actions += 1 })
                }
            }
            let picture = try render(stage(overlay: false), suffix: "picture")
            let only = try render(detached(transport: nil, chapter: request), suffix: "chapter")
            let dock = try render(detached(transport: fixtureDock, chapter: nil), suffix: "dock")
            let both = try render(detached(transport: fixtureDock, chapter: request), suffix: "both")
            #expect(picture == Int(stageHeight * 2) && only >= picture + 120 && only < dock && both >= dock + 120)
            #endif
        }
        #expect(actions == 0)
    }

    @Test func appRoomsUseTheSharedAttachmentAndNativeAVKitKeepsItsOwnAction() throws {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/Views/\(path).swift"), encoding: .utf8)
        }
        for room in ["Cinema/CinemaImmersiveContent", "CustomEnvironmentView", "HDRISkyboxEnvironment"] {
            let roomSource = try source("Immersive/\(room)")
            #expect(roomSource.contains("ImmersiveControlsAttachmentContent("))
            #expect(roomSource.contains("allowsContextualControls: !appState.isNativePlayerExpanded"))
        }
        let attachment = try source("Immersive/ImmersivePlayerControlsView")
        #expect(attachment.contains("sourceRevision: engine.immersiveTimelineRevision, marker: marker"))
        #expect(attachment.contains("post(name: .immersiveControlSkipChapter, object: request)"))
        let player = try source("Windows/Player/PlayerView")
        let observers = try source("Immersive/ImmersiveControlsPolicy")
        #expect(observers.contains("publisher(for: .immersiveControlSkipChapter)"))
        #expect(player.contains("onSkip: skipImmersiveChapter"))
        let handlerStart = try #require(player.range(of: "private var immersiveChapterSkipIsAvailable: Bool"))
        let handler = String(player[handlerStart.lowerBound...].prefix(1200))
        for boundary in ["acceptsPlayerLifecycleCallbacks", "canMutateSharedPlayerState", "isImmersiveSpaceOpen",
                         "isResettingAllData", "isImmersiveTransitionInFlight", "isNativePlayerExpanded",
                         "hasPlaybackEnded", "isControlsLocked", "immersiveTrackPicker.presentation == nil",
                         "request.resolvedTime(", "seek(to: time)"] {
            #expect(handler.contains(boundary), "Missing room Skip guard or commit: \(boundary)")
        }
        let native = try source("Windows/Player/NativeApplePlayerPresentation")
        #expect(native.contains("presentation.updateSkipAction(marker, onSkip: onSkip)"))
    }
}
#endif
