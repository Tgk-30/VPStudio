import SwiftUI
import Testing
@testable import VPStudio

@Suite("Windowed timeline departures")
@MainActor
struct PlayerScrubReturnTests {
    private let owner = PlaybackCheckpointIdentity(streamID: "cut", episodeID: "s2e6", preparationID: UUID())
    private let clock = PlayerEpisodeTimeline(sourceDuration: 5400, sourceTime: 2459.75,
                                             episodeInterval: 1800..<3600)

    @Test func departureRemainsEpisodeRelativeButTheActionUsesTheOriginalSourceClock() throws {
        let origin = try #require(PlayerScrubDeparture(owner: owner, sourceTime: 2459.75, clock: clock))
        #expect(origin.elapsed.formattedDuration == "10:59")
        #expect(origin.deltaLabel(to: 660) == "+0:01")
        #expect(origin.deltaLabel(to: 59) == "−10:00")
        #expect(origin.deltaLabel(to: 659.1) == nil)
        for destination in [1820.0, 3192.25] {
            let action = try #require(PlayerScrubReturn(from: origin, to: destination, owner: owner, clock: clock))
            #expect(action.target(ifCurrent: action, owner: owner, clock: clock, position: destination) == 2459.75)
            #expect(action.target(ifCurrent: action, owner: owner, clock: clock, position: destination + 29.9) == 2459.75)
            #expect(action.target(ifCurrent: action, owner: owner, clock: clock, position: destination + 30) == nil)
            #expect(action.target(ifCurrent: action, owner: owner, clock: clock, position: destination - 8) == nil)
        }
    }

    @Test func secondJumpOrReplacementOfTheSameFileRetiresAnAlreadyRenderedButton() throws {
        let origin = try #require(PlayerScrubDeparture(owner: owner, sourceTime: 2459.75, clock: clock))
        let action = try #require(PlayerScrubReturn(from: origin, to: 2500, owner: owner, clock: clock))
        let again = PlayerScrubReturn(from: origin, to: 2500, owner: owner, clock: clock)
        #expect(again != nil && again != action)
        for current in [again, nil] {
            #expect(action.target(ifCurrent: current, owner: owner, clock: clock, position: 2500) == nil)
        }
        let replacement = PlaybackCheckpointIdentity(streamID: owner.streamID, episodeID: owner.episodeID, preparationID: UUID())
        let next = PlaybackCheckpointIdentity(streamID: owner.streamID, episodeID: "s2e7", preparationID: owner.preparationID)
        for other in [replacement, next, nil] {
            #expect(PlayerScrubReturn(from: origin, to: 2500, owner: other, clock: clock) == nil)
            #expect(action.target(ifCurrent: action, owner: other, clock: clock, position: 2500) == nil)
        }
        for interval in [nil, 1900.0..<3600, 1800.0..<3550] {
            let changed = PlayerEpisodeTimeline(sourceDuration: 5400, sourceTime: 2500, episodeInterval: interval)
            #expect(action.target(ifCurrent: action, owner: owner, clock: changed, position: 2500) == nil)
        }
    }

    @Test func returnsRequireADistinctValidJumpInsideTheCurrentEpisode() throws {
        #expect(PlayerScrubDeparture(owner: nil, sourceTime: 2459, clock: clock) == nil)
        for time in [Double.nan, .infinity, -1, 1799, 3600, 5400] {
            #expect(PlayerScrubDeparture(owner: owner, sourceTime: time, clock: clock) == nil)
        }
        let origin = try #require(PlayerScrubDeparture(owner: owner, sourceTime: 2459.75, clock: clock))
        #expect(origin.deltaLabel(to: .nan) == nil)
        for time in [Double.nan, .infinity, 0, 1799, 2430, 2459, 2489, 3600, 6000] {
            #expect(PlayerScrubReturn(from: origin, to: time, owner: owner, clock: clock) == nil)
        }
        let rewind = try #require(PlayerScrubReturn(from: origin, to: 2429.75, owner: owner, clock: clock))
        #expect(rewind.target(ifCurrent: rewind, owner: owner, clock: clock, position: 2459) == nil)
        let edge = try #require(PlayerScrubDeparture(owner: owner, sourceTime: 3599.99, clock: clock))
        let jump = try #require(PlayerScrubReturn(from: edge, to: 2000, owner: owner, clock: clock))
        #expect(jump.target(ifCurrent: jump, owner: owner, clock: clock, position: 2000) == 3599.75)
    }

    @Test func previousPositionFollowsRailResizingAndAvoidsTheSnapRing() throws {
        let origin = try #require(PlayerScrubDeparture(owner: owner, sourceTime: 2250, clock: clock))
        #expect(origin.markerX(duration: 1800, width: 600, thumbX: 300) == 150)
        #expect(origin.markerX(duration: 1800, width: 360, thumbX: 300) == 90)
        #expect(origin.markerX(duration: 1800, width: 360, thumbX: 109) == nil)
        #expect(origin.markerX(duration: .nan, width: 600, thumbX: 300) == nil)
        #expect(origin.markerX(duration: 1800, width: 0, thumbX: 300) == nil)
        let start = try #require(PlayerScrubDeparture(owner: owner, sourceTime: 1800, clock: clock))
        #expect(start.markerX(duration: 1800, width: 360, thumbX: 300) == 6)
    }

    #if os(visionOS)
    @Test func draggingAndReturningDoNotMoveTheTransportOrHideSeekRecovery() throws {
        let engine = VPPlayerEngine()
        engine.duration = 5400
        let origin = try #require(PlayerScrubDeparture(owner: owner, sourceTime: 2459.75, clock: clock))
        let request = try #require(PlayerScrubReturn(from: origin, to: 1830, owner: owner, clock: clock))
        let restore = PlayerScrubReturnButton(request: request) { _ in Issue.record("Unexpected return") }
        let skip = PlayerChapterSkipRequest(sourceRevision: UUID(), marker: .init(kind: .intro, startTime: 1800, endTime: 1890))
        let retry = PlayerPausedSeekStatusView(state: .failed(1830), episodeTimeline: clock) { Issue.record("Unexpected retry") }
        for (width, size) in [(CGFloat(760), DynamicTypeSize.large), (440, .xxxLarge), (440, .accessibility5)] {
            func render<V: View>(_ view: V, _ name: String) throws -> UIImage {
                let content = view.frame(width: width).background(Color(white: 0.18))
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let image = try #require(ImageRenderer(content: content).uiImage)
                #expect(image.size.width == width)
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                        .appendingPathComponent("\(name)-\(size).png"))
                }
                return image
            }
            let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: false,
                prefersSpeed: false, layout: .comfortable)
            func deck(_ drag: Bool, showOrigin: Bool = true) -> AnyView {
                let bar = PlayerProgressScrubberView(engine: engine, isScrubbing: .constant(drag),
                    scrubTime: .constant(1830), sourceRevision: skip.sourceRevision, ownsSource: { true },
                    motionAnimationsEnabled: false, seekInterval: 10, seekPreviewImage: nil, onScrubBegin: {},
                    onPreviewRequest: { _ in }, onSeek: { _ in Issue.record("Unexpected seek") }, onScrubEnd: {},
                    rendersPreviewInTimeline: false, episodeInterval: clock.episodeInterval, departure: showOrigin ? origin : nil)
                return AnyView(PlayerTransportDeck(plan: plan, timeline: AnyView(bar),
                    transport: AnyView(HStack(spacing: 4) {
                        ForEach(["gobackward.10", "pause.fill", "goforward.10"], id: \.self) {
                            Image(systemName: $0).font(.title2).frame(width: 60, height: 60)
                        }
                    }), toolbar: AnyView(HStack(spacing: 0) {
                        PlayerDockToolFace(symbol: "captions.bubble", title: "Subtitles")
                        PlayerDockToolFace(symbol: "ellipsis", title: "Player Tools")
                        PlayerDockToolFace(symbol: "arrow.up.left.and.arrow.down.right", title: "Expand", prominent: true)
                    }), floatsAgainstEnvironment: true))
            }
            engine.currentTime = 2459.75
            let plain = try render(deck(true, showOrigin: false), "unmarked")
            let marked = try render(deck(true), "marked")
            #expect(plain.size == marked.size && plain.pngData() != marked.pngData())
            let preview = PlayerDetachedScrubPreview(time: 30, duration: 1800, chapter: "Opening credits",
                image: nil, maximumWidth: width, bottomInset: 16, departure: origin)
            _ = try render(VStack(spacing: 0) { preview.frame(height: 220); deck(true) }, "preview")
            engine.currentTime = 1830
            func accessories(_ showReturn: Bool, chapter: Bool = false, failed: Bool = false) -> some View {
                PlayerDetachedTransportContent(width: width, transport: deck(false), chapter: chapter ? skip : nil,
                    seekStatus: failed ? retry : nil, returnButton: showReturn ? restore : nil,
                    motionAnimationsEnabled: false, onSkip: { _ in Issue.record("Unexpected skip") })
            }
            let alone = try render(accessories(false), "idle")
            let back = try render(accessories(true), "restore")
            let both = try render(accessories(true, chapter: true), "both")
            #expect(back.size.height >= alone.size.height + VPSpace.minTapTarget)
            #expect(both.size.height >= back.size.height)
            let failed = try render(accessories(false, failed: true), "failed")
            let competing = try render(accessories(true, chapter: true, failed: true), "competing")
            #expect(failed.pngData() == competing.pngData())
        }
        #expect(engine.currentTime == 1830 && !engine.isPlaying)
    }
    #endif
}
