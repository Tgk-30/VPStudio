import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Transport layout respects preferences and available space")
struct PlayerTransportLayoutRegressionTests {
    @Test func bridgeFailureIsScopedToTheOriginalWindowedCopy() throws {
        let stream = StreamInfo(streamURL: try #require(URL(string: "https://8.8.8.8/video")),
            quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Feature.H264.mkv", sizeBytes: nil, debridService: "fixture")
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple, nativeBridgeSupported: true) == [.avPlayer])
        let refusal = NativePlaybackStartupIssue.bridge(.unableToPrepare)
        #expect(selector.canTryCompatibility(refusal, stream: stream, scope: .standard, requiresNative: false))
        #expect(!selector.canTryCompatibility(refusal, stream: stream, scope: .downloadsOnly, requiresNative: false))
        #expect(!selector.canTryCompatibility(refusal, stream: stream, scope: .standard, requiresNative: true))
        #expect(!selector.canTryCompatibility(.bridge(.busy), stream: stream, scope: .standard, requiresNative: false))
        #expect(!selector.canTryCompatibility(.delivery(.linkUnavailable), stream: stream, scope: .standard, requiresNative: false))
        let route = PlayerPlaybackEngineRoute(streamID: stream.id, playbackMode: .apple, orderedEngines: [.ksPlayer])
        #expect(route.isCompatibilityRecovery(for: stream.id))
        #expect(!route.isCompatibilityRecovery(for: "another"))
        #expect(!route.needsSavedNativeMode(.apple, for: stream.id))
        #expect(route.engineOrder(for: "another") == [])
    }

    @Test func autoFitsPresentationDimensionsWithoutEnlargingTheWindowOnEverySwitch() {
        let wide = PlayerAspectRatioPolicy.fittedWindow(width: 960, ratio: 2.4)
        #expect(wide == CGSize(width: 960, height: 400))
        #expect(PlayerAspectRatioPolicy.fittedWindow(width: 960, ratio: 4 / 3).height == 720)
        #expect(PlayerAspectRatioPolicy.changedPresentationRatio(.init(width: 1920, height: 800), previous: 16 / 9) == 2.4)
        #expect(PlayerAspectRatioPolicy.changedPresentationRatio(.init(width: 1280, height: 533), previous: 2.4) == nil)
        #expect(PlayerAspectRatioPolicy.changedPresentationRatio(.zero, previous: nil) == nil)
        #expect(PlayerAspectRatioPolicy.resolvedRatio(for: .freeform, detectedRatio: 2.4) == nil)
    }

    @Test func toolbarAddsRealTargetsOnlyAfterTheExistingControlsFit() {
        for width in stride(from: CGFloat(320), through: 840, by: 4) {
            for layout in PlayerControlPreferences.Layout.allCases {
                let original = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: true,
                    prefersSpeed: true, layout: layout)
                let plan = original.addingShortcuts(width: width, episodes: true, audio: true, shape: true)
                #expect(plan.showsNextInRow == original.showsNextInRow && plan.showsSpeedInRow == original.showsSpeedInRow)
                if plan.showsGuide || plan.showsAudio || plan.showsShape {
                    let base = PlayerChromeLayoutPolicy.transportClusterWidth(includesNext: plan.showsNextInRow)
                        + PlayerChromeLayoutPolicy.actionClusterSpacing + 2 * PlayerChromeLayoutPolicy.horizontalPadding
                    let volume = plan.showsInlineVolume
                        ? PlayerChromeLayoutPolicy.inlineVolumeWidth + PlayerChromeLayoutPolicy.actionClusterSpacing : 0
                    let rail = layout == .compact
                        ? PlayerChromeLayoutPolicy.compactTimelineMinimumWidth + PlayerChromeLayoutPolicy.actionClusterSpacing : 0
                    #expect(base + plan.toolbarWidth + volume + rail <= width)
                }
            }
        }
        let wide = PlayerChromeLayoutPolicy.dockPlan(width: 840, reservesNext: true, prefersSpeed: true)
            .addingShortcuts(width: 840, episodes: true, audio: true, shape: true)
        #expect(wide.showsGuide && wide.showsAudio)
    }

    @Test func advancingNearTheEndDoesNotMarkSkippedOrSampledEpisodesWatched() {
        var history = WatchHistory(id: "h", mediaId: "show", episodeId: "42-s2e5", title: "Five",
            progress: 940, duration: 1200, watchedAt: Date(), isCompleted: false)
        func advances(_ season: Int, _ number: Int) -> Bool {
            PlayerWatchProgressPolicy.finishedByAdvancing(history, from: .init(season: 2, episode: 5),
                to: .init(episodeId: "42-s\(season)e\(number)", seasonNumber: season, episodeNumber: number, title: "Next"),
                inCredits: false)
        }
        #expect(advances(2, 6))
        #expect(!advances(2, 7) && !advances(2, 4) && !advances(3, 6))
        history.progress = 45
        #expect(!advances(2, 6))
    }

    @Test @MainActor func timelineBuildsOneLiveControlForEitherArrangement() {
        var constructed = 0
        let strip = PlayerTimelineStrip(readout: .init(displayTime: 3_723, duration: 7_800)) {
            constructed += 1
            return Color.cyan.frame(height: 22)
        }
        _ = strip.body
        #expect(constructed == 1)
    }

    #if os(visionOS)
    @Test @MainActor func timelineLayoutKeepsTheFullRailAndClocksInBothArrangements() throws {
        let readout = PlayerTimelineReadout(displayTime: 3_723, duration: 7_800)
        for size: DynamicTypeSize in [.large, .accessibility5] {
            for width: CGFloat in [620, 224] {
                let renderer = ImageRenderer(content: PlayerTimelineStrip(readout: readout) {
                    Capsule().fill(.cyan).frame(height: 6).frame(height: 22)
                }
                .frame(width: width)
                .padding(16)
                .background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size))
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width + 32)
                #expect(image.size.height > 32)
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_TIMELINE_REFLOW_OUTPUT"] {
                    let path = URL(fileURLWithPath: output).appendingPathComponent("timeline-\(Int(width))-\(size).png")
                    try #require(image.pngData()).write(to: path)
                }
            }
        }
    }

    @Test(arguments: [false, true], [false, true])
    @MainActor func successorAvailabilityKeepsTheDockTargetsStill(compact: Bool, largest: Bool) throws {
        let width: CGFloat = compact ? 704 : 816
        let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: true,
            prefersSpeed: true, layout: compact ? .compact : .comfortable)
        try #require(plan.showsNextInRow)

        func render(next: Bool) throws -> (markers: [CGRect], height: Int) {
            let preview = PlayerTransportDeck(plan: plan, timeline: AnyView(PlayerTimelineStrip(
                readout: .init(displayTime: 752, duration: 2_280)) {
                    Capsule().fill(.cyan).frame(height: 5).frame(height: 22)
                }), leading: plan.showsInlineVolume ? AnyView(
                    Image(systemName: "speaker.wave.2").frame(width: PlayerChromeLayoutPolicy.inlineVolumeWidth,
                        height: VPSpace.minTapTarget)) : nil, transport: AnyView(
                    HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
                        dockGlyph("gobackward.10")
                        dockGlyph("play.fill", background: .green)
                        dockGlyph("goforward.10")
                        if next { dockGlyph("forward.end.fill", background: .orange) }
                    }.frame(maxWidth: .infinity)), toolbar: AnyView(
                    HStack(spacing: 0) {
                        dockGlyph("captions.bubble")
                        if plan.showsSpeedInRow { dockGlyph("speedometer") }
                        dockGlyph("ellipsis")
                        dockGlyph("arrow.up.left.and.arrow.down.right")
                    }))
                .frame(width: width)
                .padding(12)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: preview)
            let image = try #require(renderer.cgImage)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_READY_REFLOW_OUTPUT"] {
                let name = "\(compact ? "compact" : "comfortable")-\(largest ? "largest" : "standard")-\(next ? "next" : "pending").png"
                try #require(UIImage(cgImage: image).pngData()).write(
                    to: URL(fileURLWithPath: output).appendingPathComponent(name))
            }
            return (try playAndRailBounds(in: image), image.height)
        }

        let pending = try render(next: false)
        let ready = try render(next: true)
        #expect(pending.height == ready.height)
        #expect(pending.markers == ready.markers, "Play and the seek rail must not move when Next becomes available")
    }

    @Test(arguments: [false, true])
    @MainActor func compactSpeedFitsOnTheSameRowWithoutMovingPlayOrRemovingNext(series: Bool) throws {
        let width = PlayerChromeLayoutPolicy.compactInlineWidth(includesNext: series) + VPSpace.minTapTarget
        func render(speed: Bool, width: CGFloat) throws -> (marks: [CGRect], height: Int) {
            let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: series,
                prefersSpeed: speed, layout: .compact)
            #expect(plan.showsSpeedInRow == speed)
            #expect(plan.showsNextInRow == series && !plan.showsInlineVolume)
            let deck = PlayerTransportDeck(plan: plan, timeline: AnyView(PlayerTimelineStrip(
                readout: .init(displayTime: 752, duration: 2_280)) {
                    Capsule().fill(.cyan).frame(height: 5).frame(height: 22)
                }), transport: AnyView(HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
                    dockGlyph("gobackward.10")
                    dockGlyph("play.fill", background: .green)
                    dockGlyph("goforward.10")
                    if plan.showsNextInRow { dockGlyph("forward.end.fill", background: .orange) }
                }), toolbar: AnyView(HStack(spacing: 0) {
                    dockGlyph("captions.bubble")
                    if plan.showsSpeedInRow {
                        Text("1×").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                    }
                    dockGlyph("ellipsis")
                    dockGlyph("arrow.up.left.and.arrow.down.right")
                }))
                .frame(width: width)
                .padding(12)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, .large)
            let image = try #require(ImageRenderer(content: deck).cgImage)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_COMPACT_SPEED_OUTPUT"] {
                let name = "\(series ? "series" : "movie")-\(speed ? "speed" : "tools")-\(Int(width)).png"
                let path = URL(fileURLWithPath: output).appendingPathComponent(name)
                try #require(UIImage(cgImage: image).pngData()).write(to: path)
            }
            #expect(image.width == Int(width) + 24)
            return (try playAndRailBounds(in: image), image.height)
        }
        let withoutSpeed = try render(speed: false, width: width)
        let withSpeed = try render(speed: true, width: width)
        #expect(withoutSpeed.height == withSpeed.height && withSpeed.height <= 102)
        #expect(withoutSpeed.marks[0] == withSpeed.marks[0])
        #expect(withSpeed.marks[1].width >= 182)
        #expect(withSpeed.marks[1].maxX <= withoutSpeed.marks[1].maxX - VPSpace.minTapTarget + 2)
        let tighter = PlayerChromeLayoutPolicy.dockPlan(width: width - 0.5, reservesNext: series,
            prefersSpeed: true, layout: .compact)
        #expect(!tighter.showsSpeedInRow && tighter.showsNextInRow == series)

        let base = PlayerChromeLayoutPolicy.maximumDeckWidth(layout: .compact, reservesNext: series)
        var preferences = PlayerControlPreferences.standard
        preferences.prefersVolumeInDock = false
        let wide = PlayerChromeLayoutPolicy.deckWidth(containerWidth: 1120, compactPreference: true,
                                                     reservesNext: series, preferences: preferences)
        let original = try render(speed: true, width: base)
        let extended = try render(speed: true, width: wide)
        #expect(original.height == extended.height && extended.height == withSpeed.height)
        #expect(original.marks[0] == extended.marks[0])
        #expect(original.marks[1].minX == extended.marks[1].minX)
        #expect(original.marks[1].width + 120 == extended.marks[1].width)
    }

    @Test(arguments: ["movie", "series", "tight-series", "largest"])
    @MainActor func shortWindowDockSavesARowOnlyWhenTheRailAndActionsFit(_ scenario: String) throws {
        let isSeries = scenario.contains("series")
        let isLargest = scenario == "largest"
        let width: CGFloat = scenario == "series" ? 700 : 640
        let choice = PlayerControlPreferences.standard
        let layout = PlayerChromeLayoutPolicy.presentationLayout(preferred: choice.layout,
            container: .init(width: width, height: 360), usesAccessibilityText: isLargest, reservesNext: isSeries)
        let deckWidth = PlayerChromeLayoutPolicy.deckWidth(containerWidth: width,
            compactPreference: layout == .compact, reservesNext: isSeries)
        let plan = PlayerChromeLayoutPolicy.dockPlan(width: deckWidth,
            hasEpisodes: isSeries, preferences: choice, presentationLayout: layout)
        #expect(plan.showsNextInRow == isSeries)
        let deck = PlayerTransportDeck(plan: plan, timeline: AnyView(PlayerTimelineStrip(
            readout: .init(displayTime: 3_723, duration: 7_800)) {
                Capsule().fill(.cyan).frame(height: 5).frame(height: 22)
            }), transport: AnyView(HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
                dockGlyph("gobackward.10")
                dockGlyph("play.fill", background: .green)
                dockGlyph("goforward.10")
                if plan.showsNextInRow { dockGlyph("forward.end.fill", background: .orange) }
            }), toolbar: AnyView(HStack(spacing: 0) {
                dockGlyph("captions.bubble")
                if plan.showsSpeedInRow { dockGlyph("speedometer") }
                dockGlyph("ellipsis")
                dockGlyph("arrow.up.left.and.arrow.down.right")
            }))
            .frame(width: deckWidth)
            .padding(12)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, isLargest ? .accessibility5 : .large)
        let image = try #require(ImageRenderer(content: deck).cgImage)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_READY_REFLOW_OUTPUT"] {
            let target = URL(fileURLWithPath: output).appendingPathComponent("short-window-\(scenario).png")
            try #require(UIImage(cgImage: image).pngData()).write(to: target)
        }
        let marks = try playAndRailBounds(in: image)
        let oneRow = scenario == "movie" || scenario == "series"
        #expect(layout == (oneRow ? .compact : .comfortable))
        #expect(image.width == Int(deckWidth) + 24)
        if oneRow {
            #expect(image.height <= 102)
            #expect(marks[0].maxX < marks[1].minX && marks[1].width >= 182)
        } else {
            #expect(image.height > 102 && marks[1].width > 250)
        }
    }

    @Test @MainActor func wideDockCentersPlayAcrossPinsAndNextWithoutMovingTheRail() throws {
        var reference: [CGRect]?
        var preferences = PlayerControlPreferences.standard
        typealias Shortcut = PlayerControlPreferences.DockShortcut
        var configurations = Shortcut.allCases.map { [$0] }
        #if os(visionOS)
        configurations += [[.versions, .viewing, .window], [.versions, .viewing, .audio, .window, .episodes]]
        #endif
        for pins in configurations {
            preferences.dockShortcut = .automatic
            for pin in pins { preferences.toggleDockShortcut(pin) }
            for series in [false, true] {
                for volume in [true, false] {
                    preferences.prefersVolumeInDock = volume
                    let plan = PlayerChromeLayoutPolicy.dockPlan(width: 840, hasEpisodes: series,
                        preferences: preferences, shortcuts: .init(episodes: series, audio: true, window: .auto, versionsAvailable: true))
                    let extras = HStack(spacing: 0) {
                        ForEach(plan.shortcuts) { dockGlyph($0.symbol) }
                    }
                    let deck = PlayerTransportDeck(plan: plan, timeline: AnyView(
                        Capsule().fill(.cyan).frame(height: 6).frame(height: 22)),
                        leading: plan.showsInlineVolume ? AnyView(Color.gray.frame(width: 156, height: 60)) : nil,
                        transport: AnyView(HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
                            dockGlyph("gobackward.10")
                            dockGlyph("play.fill", background: .green)
                            dockGlyph("goforward.10")
                            if series { dockGlyph("forward.end.fill") }
                        }),
                        toolbar: AnyView(Color.gray.frame(width: 240, height: 60)),
                        shortcuts: plan.shortcuts.isEmpty ? nil : AnyView(extras))
                        .frame(width: 840).background(.black)
                    let image = try #require(ImageRenderer(content: deck).cgImage)
                    let bounds = try playAndRailBounds(in: image)
                    #expect(bounds[0].midX == 420 && bounds[1].width == 816)
                    if let reference { #expect(bounds == reference) }
                    else { reference = bounds }
                }
            }
        }
    }

    @MainActor @Test
    func pictureFirstHostsScrubPreviewInTheMovieWithoutMovingItsRail() throws {
        let width: CGFloat = 640
        let movieHeight: CGFloat = 360
        let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: false,
            prefersSpeed: false, layout: .comfortable)
        let marker = try #require(ImageRenderer(content: Color(red: 0, green: 1, blue: 0)
            .frame(width: 160, height: 90)).uiImage)
        func render(_ time: Double?) throws -> CGImage {
            let preview = time.map {
                PlayerDetachedScrubPreview(time: $0, duration: 100, chapter: "Arrival",
                    image: Image(uiImage: marker), maximumWidth: width, bottomInset: 24)
            }
            let content = VStack(spacing: 0) {
                // An opaque caption plane hides every green pixel if the
                // movie layers are reversed, even if the card still lays out.
                PlayerPictureCaptionLayers(captions: Color.red, preview: preview)
                    .frame(width: width, height: movieHeight)
                PlayerTransportDeck(plan: plan,
                    timeline: AnyView(Capsule().fill(.cyan).frame(height: 6).frame(height: 22)),
                    transport: AnyView(dockGlyph("pause.fill")), toolbar: AnyView(dockGlyph("ellipsis")),
                    floatsAgainstEnvironment: true)
                    .frame(width: width)
            }
            return try #require(ImageRenderer(content: content).cgImage)
        }
        let idle = try render(nil)
        let baseline = try playAndRailBounds(in: idle, requiresGreen: false)
        #expect(baseline[0].isNull && baseline[1].minY >= movieHeight)
        for time in [25.0, 50.0, 75.0] {
            let active = try render(time)
            let marks = try playAndRailBounds(in: active)
            #expect(active.height == idle.height && marks[1] == baseline[1])
            #expect(marks[0].minY > 0 && marks[0].maxY < movieHeight)
            let expectedX = 16 + (width - 32) * CGFloat(time / 100)
            #expect(abs(marks[0].midX - expectedX) <= 2)
        }
    }

    private func playAndRailBounds(in image: CGImage, requiresGreen: Bool = true) throws -> [CGRect] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var markers = Array(repeating: CGRect.null, count: 2)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let i = (y * image.width + x) * 4
                guard bytes[i] < 100, bytes[i + 1] > 160 else { continue }
                // Reject intermediate colours on the lit button edge rather
                // than letting those pixels inflate the cyan rail bounds.
                let blue = Int(bytes[i + 2]), green = Int(bytes[i + 1])
                guard blue < 100 || blue > green + 15 else { continue }
                let marker = blue < 100 ? 0 : 1
                markers[marker] = markers[marker].union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        try #require((!requiresGreen || !markers[0].isNull) && !markers[1].isNull)
        return markers
    }

    @MainActor private func dockGlyph(_ symbol: String, background: Color = .clear) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(background, in: Circle())
            .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
    }
    #endif

    @Test func detachedTimelineOmitsTheInlinePreviewAndItsCardIgnoresHits() throws {
        let player = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let deck = try source("VPStudio/Views/Windows/Player/PlayerTransportDeck.swift")
        #expect(player.contains("if isScrubbing, transportDockPresentation == .belowPicture,"))
        #expect(player.contains("rendersPreviewInTimeline: transportDockPresentation != .belowPicture"))
        #expect(player.contains("if isScrubbing && rendersPreviewInTimeline"))
        let start = try #require(deck.range(of: "struct PlayerDetachedScrubPreview: View"))
        let end = try #require(deck.range(of: "struct PlayerTimelineStrip<", range: start.upperBound..<deck.endIndex))
        let stage = deck[start.lowerBound..<end.lowerBound]
        #expect(stage.contains("PlayerScrubPreviewCard(time: time, chapter: chapter, image: image"))
        #expect(stage.contains(".allowsHitTesting(false)"))
    }

    @Test func shortWindowBorrowsCompactOnlyWhenAllSixTargetsAndTimelineFit() {
        func effective(width: CGFloat, height: CGFloat, ax: Bool = false,
                       preferred: PlayerControlPreferences.Layout = .comfortable) -> PlayerControlPreferences.Layout {
            PlayerChromeLayoutPolicy.presentationLayout(preferred: preferred,
                container: .init(width: width, height: height), usesAccessibilityText: ax)
        }
        #expect(effective(width: 632, height: 500) == .compact)
        #expect(effective(width: 631, height: 500) == .comfortable)
        #expect(effective(width: 840, height: 501) == .comfortable)
        #expect(effective(width: 840, height: 0) == .comfortable)
        #expect(effective(width: .infinity, height: 450) == .comfortable)
        #expect(effective(width: 840, height: .nan) == .comfortable)
        #expect(effective(width: 840, height: 450, ax: true) == .comfortable)
        #expect(effective(width: 340, height: 720, ax: true, preferred: .compact) == .compact)
    }

    @Test func automaticLayoutKeepsTheSavedChoiceAndDefersAFitChangeDuringScrubbing() {
        let saved = PlayerControlPreferences.standard
        let narrowHeight = CGSize(width: 830, height: 450)
        let adapt = PlayerChromeLayoutPolicy.presentationLayout(preferred: saved.layout, container: narrowHeight,
            usesAccessibilityText: false, reservesNext: saved.prefersNextInDock)
        let width = PlayerChromeLayoutPolicy.deckWidth(containerWidth: narrowHeight.width,
            compactPreference: adapt == .compact, reservesNext: saved.prefersNextInDock)
        let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: true,
            preferences: saved, presentationLayout: adapt)
        #expect(plan.layout == .compact)
        #expect(!plan.showsInlineVolume && plan.showsNextInRow && plan.showsSpeedInRow)
        #expect(PlayerControlPreferences.decode(saved.encoded).layout == .comfortable)
        #expect(PlayerChromeLayoutPolicy.presentationLayout(preferred: saved.layout, container: narrowHeight,
            usesAccessibilityText: false, heldForScrub: .comfortable) == .comfortable)
        #expect(PlayerChromeLayoutPolicy.presentationLayout(preferred: saved.layout, container: .init(width: 780, height: 600),
            usesAccessibilityText: false, heldForScrub: .compact) == .compact)
    }

    @Test(arguments: [3599.1, 3600.1, 4200.0, 4201.0])
    func theClockReservesForTheWholeMovieNotTheCurrentLabel(time: Double) {
        let readout = PlayerTimelineReadout(displayTime: time, duration: 7_800)
        #expect(readout.widthReference == "2:10:00")
        #expect(readout.canSeek)
        #expect(readout.elapsed == time.formattedDuration)
        #expect(readout.remaining == "-\((7_800 - time).formattedDuration)")
    }

    @Test func clockLanesRespectShortVideosAndAPlayheadPastTheEnd() {
        let readout = PlayerTimelineReadout(displayTime: 36_000, duration: 582)
        #expect(readout.widthReference == "9:42")
        #expect(readout.elapsed == "9:42" && readout.remaining == "-0:00")
        let preroll = PlayerTimelineReadout(displayTime: -1, duration: 582)
        #expect(preroll.elapsed == "0:00" && preroll.remaining == "-9:42")
    }

    @Test func confirmedCompletionReplacesAStaleTickWithoutResizingTheTimeline() {
        let playback = PlayerTimelineReadout(displayTime: 35.875, duration: 36.083)
        let finished = PlayerTimelineReadout(displayTime: 35.875, duration: 36.083,
            isAtEnd: true, completedPosition: 36.166667)
        #expect(playback.elapsed == "0:35" && playback.remaining == "-0:00")
        #expect(finished.elapsed == "0:36" && finished.remaining == "0:00")
        #expect(finished.position == 36.083)
        #expect(finished.widthReference == playback.widthReference)
        #expect(finished.accessibilityValue == "Finished at 0:36")
        #expect(finished.canSeek)
        let rewind = PlayerViewPolicy.scrubberAdjustmentTarget(.decrement, currentTime: finished.position,
            duration: 36.083, seekInterval: 10)
        #expect(abs((rewind ?? 0) - 26.083) < 0.000_001)
    }

    @Test func aConfirmedEarlyEndDoesNotTurnTheMetadataEstimateIntoWatchedTime() {
        let finished = PlayerTimelineReadout(displayTime: 39.4, duration: 40.165,
            isAtEnd: true, completedPosition: 39.948)
        #expect(finished.position == 39.948)
        #expect(finished.elapsed == "0:39" && finished.remaining == "0:00")
        #expect(finished.accessibilityValue == "Finished at 0:39")
        #expect(finished.widthReference == "0:40")

        let preview = PlayerTimelineReadout(displayTime: 18, duration: 40.165,
            isAtEnd: false, completedPosition: 39.948)
        #expect(preview.position == 18)
        #expect(preview.elapsed == "0:18" && preview.remaining == "-0:22")
        #expect(preview.accessibilityValue == "0:18 of 0:40")
    }

    @Test func completedTimelineStaysPassiveWithUnknownDurationOrInvalidClock() {
        let unknown = PlayerTimelineReadout(displayTime: 34, duration: .nan,
            isAtEnd: true, completedPosition: 39.948)
        #expect(!unknown.canSeek && unknown.remaining == "—")
        #expect(unknown.elapsed == "0:39")
        let invalid = PlayerTimelineReadout(displayTime: 34, duration: 40,
            isAtEnd: true, completedPosition: .infinity)
        #expect(invalid.position == 34)
    }

    @Test(arguments: [0.0, -1, .infinity, .nan, Double(Int.max)])
    func unavailableDurationIsNotAnEndOfVideoOrSeekTarget(duration: Double) {
        let readout = PlayerTimelineReadout(displayTime: 64, duration: duration)
        #expect(readout.widthReference == "0:00:00")
        #expect(readout.elapsed == "1:04" && readout.remaining == "—")
        #expect(!readout.canSeek)
    }

    @Test func scrubGestureCancellationReleasesTheOwnedPreviewWithoutSeeking() throws {
        let player = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(player.range(of: "struct PlayerProgressScrubberView: View"))
        let end = try #require(player.range(of: "struct PlayerSkipMarkerOverlay: View",
            range: start.upperBound..<player.endIndex))
        let scrubber = player[start.lowerBound..<end.lowerBound]
        #expect(scrubber.contains(".updating($isDragActive)"))
        #expect(scrubber.contains(".onChange(of: isDragActive)"))
        let reset = try #require(scrubber.range(of: "private func discardResetDrag()"))
        let release = try #require(scrubber.range(of: "private func releaseScrub()", range: reset.upperBound..<scrubber.endIndex))
        let cancellation = scrubber[reset.lowerBound..<release.lowerBound]
        #expect(cancellation.contains("ownsSource()"))
        #expect(cancellation.contains("canDiscardAfterReset("))
        #expect(cancellation.contains("releaseScrub()") && !cancellation.contains("onSeek("))
    }

    @Test(arguments: [false, true])
    func wideMovieStopsGrowingOnceTheInlineTimelineIsExtended(compact: Bool) {
        #expect(PlayerChromeLayoutPolicy.deckWidth(containerWidth: 2_000, compactPreference: compact) == (compact ? 964 : 840))
    }

    @Test(arguments: [80.0, 320, 600, 680, 720, 1_000], [false, true])
    func requestedWidthRetainsTheWindowMargin(width: Double, compact: Bool) {
        let actual = PlayerChromeLayoutPolicy.deckWidth(containerWidth: width, compactPreference: compact)
        #expect(actual >= 0 && actual <= max(0, width - 40))
        #expect(actual <= (compact ? 964 : 840))
    }

    @Test(arguments: [0.0, -20, Double.nan, .infinity, -.infinity], [false, true])
    func unmeasuredWindowStillRespectsThePreference(width: Double, compact: Bool) {
        let actual = PlayerChromeLayoutPolicy.deckWidth(containerWidth: width, compactPreference: compact)
        let layout: PlayerControlPreferences.Layout = compact ? .compact : .comfortable
        #expect(actual.isFinite && actual == layout.maximumWidth)
    }

    @Test func shrinkingAndGrowingDoesNotChangeThePreferenceLimit() {
        for compact in [false, true] {
            var previous: CGFloat = 0
            for width in stride(from: 80.0, through: 2_000, by: 10) {
                let actual = PlayerChromeLayoutPolicy.deckWidth(containerWidth: width, compactPreference: compact)
                #expect(actual >= previous)
                previous = actual
            }
        }
    }

    @Test func optionalControlsReturnInOrderAsTheDockWidens() {
        func plan(_ width: CGFloat, series: Bool = true, speed: Bool = true) -> PlayerChromeLayoutPolicy.DockPlan {
            PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: series, prefersSpeed: speed)
        }
        #expect(plan(440) == .init(showsNextInRow: false, showsSpeedInRow: false, showsInlineVolume: false))
        #expect(plan(464) == .init(showsNextInRow: true, showsSpeedInRow: false, showsInlineVolume: false))
        #expect(plan(524) == .init(showsNextInRow: true, showsSpeedInRow: true, showsInlineVolume: false))
        #expect(plan(688) == .init(showsNextInRow: true, showsSpeedInRow: true, showsInlineVolume: true))
        #expect(!plan(463.5).showsNextInRow)
        #expect(!plan(463.5).showsSpeedInRow)
        #expect(!plan(523.5).showsSpeedInRow)
        #expect(!plan(687.5).showsInlineVolume)
        #expect(plan(460, series: false).showsSpeedInRow)
        #expect(!plan(840, series: false).showsNextInRow)
        #expect(!plan(840, speed: false).showsSpeedInRow)
    }

    @Test(arguments: [false, true], [false, true])
    func widerWindowsNeverLoseAnActionThatFit(series: Bool, prefersSpeed: Bool) {
        var previous = PlayerChromeLayoutPolicy.dockPlan(width: 0, reservesNext: series, prefersSpeed: prefersSpeed)
        let tap = VPSpace.minTapTarget
        for width: CGFloat in stride(from: 340.0, through: 840.0, by: 1.0) {
            let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: series, prefersSpeed: prefersSpeed)
            #expect(!previous.showsNextInRow || plan.showsNextInRow)
            #expect(!previous.showsSpeedInRow || plan.showsSpeedInRow)
            #expect(!previous.showsInlineVolume || plan.showsInlineVolume)
            let transportSlots: CGFloat = plan.showsNextInRow ? 4 : 3
            let toolbar = PlayerChromeLayoutPolicy.primaryToolbarWidth(includesSpeed: plan.showsSpeedInRow)
            let gap = PlayerChromeLayoutPolicy.actionClusterSpacing
            let leading = plan.showsInlineVolume ? PlayerChromeLayoutPolicy.inlineVolumeWidth + gap : 0
            let used = transportSlots * tap + (transportSlots - 1) * PlayerChromeLayoutPolicy.transportButtonSpacing
                + toolbar + gap + leading + PlayerChromeLayoutPolicy.horizontalPadding * 2
            if plan.showsNextInRow || plan.showsSpeedInRow || plan.showsInlineVolume {
                #expect(used <= width)
            }
            previous = plan
        }
    }

    @Test(arguments: [0.0, -1, Double.nan, .infinity])
    func unmeasuredDockDoesNotPromiseOptionalSlots(width: Double) {
        #expect(PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: true, prefersSpeed: true)
            == .init(showsNextInRow: false, showsSpeedInRow: false, showsInlineVolume: false))
    }

    @Test(arguments: [340.0, 440, 591.5, 592, 651.5, 652, 655.5, 656, 680, 715.5, 716, 720], [false, true])
    func compactOnlyBringsNextInlineWhenSevenTargetsAndTheFullTimelineFit(width: Double, series: Bool) {
        let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: series, prefersSpeed: true, layout: .compact)
        #expect(plan.layout == .compact)
        #expect(plan.showsNextInRow == (series && width >= 656))
        #expect(plan.showsSpeedInRow == (width >= (series ? 716 : 652)) && !plan.showsInlineVolume)
        #expect(PlayerChromeLayoutPolicy.compactInlineWidth(includesNext: true) == 656)
        #expect(!PlayerChromeLayoutPolicy.dockPlan(width: width, reservesNext: series,
            prefersSpeed: false, layout: .compact).showsSpeedInRow)
    }

    @Test func aLongerRailKeepsTheWidthDifferenceForTheSeriesShortcut() {
        var preferences = PlayerControlPreferences.focused
        #expect(PlayerChromeLayoutPolicy.deckWidth(containerWidth: 1100, compactPreference: true,
            reservesNext: preferences.prefersNextInDock, preferences: preferences) == 1004)
        #expect(PlayerChromeLayoutPolicy.dockPlan(width: 720, hasEpisodes: true, preferences: preferences).showsNextInRow)
        #expect(!PlayerChromeLayoutPolicy.dockPlan(width: 720, hasEpisodes: false, preferences: preferences).showsNextInRow)
        preferences.prefersNextInDock = false
        #expect(PlayerChromeLayoutPolicy.deckWidth(containerWidth: 1100, compactPreference: true,
            reservesNext: preferences.prefersNextInDock, preferences: preferences) == 964)
        #expect(!PlayerChromeLayoutPolicy.dockPlan(width: 720, hasEpisodes: true, preferences: preferences).showsNextInRow)
    }

    @Test func compactUsesTheLiveTransportTimelineAndExpandOnceAsAnchors() throws {
        let player = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let source = try source("VPStudio/Views/Windows/Player/PlayerTransportDeck.swift")
        let anchors = try #require(source.range(of: "dockLayout {\n                timeline\n                stableTransport"))
        let layout = try #require(source.range(of: "private var dockLayout: AnyLayout", range: anchors.upperBound..<source.endIndex))
        let shared = source[anchors.lowerBound..<layout.lowerBound]
        #expect(shared.contains("toolbar.frame(width: plan.primaryWidth)"))
        #expect(shared.contains("if plan.layout == .compact {"))
        #expect(shared.contains("leading.frame(width: plan.volume.compactWidth, alignment: .leading)"))
        #expect(!shared.contains("Button") && !shared.contains("ViewThatFits"))
        #expect(source[layout.lowerBound...].contains("AnyLayout(PlayerCompactTransportLayout(allowsOneRow: !typeSize.isAccessibilitySize))"))
        #expect(source[layout.lowerBound...].contains("AnyLayout(PlayerComfortableTransportLayout())"))
        let start = try #require(player.range(of: "private var transportDockPlan:"))
        let end = try #require(player.range(of: "private var playerTimeline:", range: start.upperBound..<player.endIndex))
        let wiring = player[start.lowerBound..<end.lowerBound]
        #expect(wiring.contains("preferences: controlPreferences"))
        #expect(wiring.contains("presentationLayout: transportPresentationLayout"))
        #expect(player.contains("heldForScrub: isScrubbing ? scrubTransportLayout : nil"))
        #expect(wiring.contains("timeline: AnyView(playerTimeline)"))
        #expect(!wiring.contains(".onChange(of: plan.layout)"))
        #expect(!wiring.contains("isShowingPlaybackOptionsPopover = false"))
    }

    @Test func hiddenDockShortcutsUseTheSamePlanInThePreviewAndMovieWindow() throws {
        let player = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let settings = try source("VPStudio/Views/Windows/Player/PlayerCustomizationView.swift")
        #expect(player.contains("size: measuredChromeContainerSize, reservesEpisodeSpace: dockHasEpisodes"))
        #expect(settings.contains("PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: reservesEpisodeSpace,"))
        #expect(settings.contains("PlayerTransportDeck(plan: plan, timeline: AnyView(timeline)"))
        #expect(settings.contains(".allowsHitTesting(false)"))
        #expect(player.contains("transportDockPlan.showsNextInRow ? nil : queuedNextEpisode"))
        var preferences = PlayerControlPreferences.standard
        preferences.prefersNextInDock = false
        var plan = PlayerChromeLayoutPolicy.dockPlan(width: 840, hasEpisodes: true, preferences: preferences)
        #expect(!plan.showsNextInRow && plan.showsInlineVolume && plan.showsSpeedInRow)
        preferences.prefersNextInDock = true
        preferences.prefersVolumeInDock = false
        plan = PlayerChromeLayoutPolicy.dockPlan(width: 840, hasEpisodes: true, preferences: preferences)
        #expect(plan.showsNextInRow && !plan.showsInlineVolume && plan.showsSpeedInRow)
        #expect(!PlayerChromeLayoutPolicy.dockPlan(width: 840, hasEpisodes: false, preferences: preferences).showsNextInRow)
    }

    @MainActor @Test func volumeTheDockLeavesOutIsInToolsInThePreviewAndMovieWindow() throws {
        let context = try #require(PlayerDockPreviewContext(size: .init(width: 760, height: 460),
            reservesEpisodeSpace: true, hasNextEpisode: true))
        for volumeInDock in [true, false] {
            for nextInDock in [true, false] {
                for accessible in [false, true] {
                    var preferences = PlayerControlPreferences.standard
                    preferences.prefersVolumeInDock = volumeInDock
                    preferences.prefersNextInDock = nextInDock
                    let preview = context.arrangement(for: preferences, usesAccessibilityText: accessible)
                    // The movie window asks the same policy with the same inputs.
                    let layout = PlayerChromeLayoutPolicy.presentationLayout(preferred: preferences.layout,
                        container: context.size, usesAccessibilityText: accessible,
                        reservesNext: preferences.prefersNextInDock)
                    let movie = PlayerChromeLayoutPolicy.dockPlan(width: preview.width, hasEpisodes: true,
                        preferences: preferences, presentationLayout: layout, shortcuts: context.shortcuts,
                        usesAccessibilityText: accessible)
                    #expect(movie == preview.plan)
                    let tools = PlayerToolsMenuPlan.dockOverflow(movie, showsSpeedShortcut: preferences.showsSpeedShortcut,
                        hasNextEpisode: true)
                    let listed = context.overflow(for: preview.plan, preferences: preferences)
                    #expect(tools.contains(.volume) == !movie.showsInlineVolume)
                    #expect(tools.contains(.volume) == listed.contains { $0.hasPrefix("Volume") })
                    #expect(tools.contains(.speed) == listed.contains("Speed"))
                    #expect(tools.contains(.nextEpisode) == !movie.showsNextInRow)
                    if tools.contains(.volume) {
                        #expect(PlayerToolsMenuPlan(available: tools).sections.first { $0.group == .playback }?
                            .tools.first == .volume)
                    }
                    if !volumeInDock { #expect(tools.contains(.volume)) }
                }
            }
        }
    }

    @Test func overflowCallsTheLiveHandlersAndKeepsExpandDirect() throws {
        let source = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private var availablePlayerTools: Set<PlayerToolsMenuPlan.Tool>"))
        let end = try #require(source.range(of: "private var playbackToolsSettingsIndex", range: start.upperBound..<source.endIndex))
        let overflow = source[start.lowerBound..<end.lowerBound]
        #expect(PlayerToolsMenuPlan(available: [.nextEpisode, .volume, .speed]).tools.first == .nextEpisode)
        #expect(overflow.contains("dockNextEpisodeAction(for: next, dismissesTools: true)"))
        #expect(source.contains("action: dockNextEpisodeAction(for: next)"))
        let action = try #require(source.range(of: "private func dockNextEpisodeAction("))
        let nextMethod = try #require(source.range(of: "private func chooseNextEpisodeSources(", range: action.upperBound..<source.endIndex))
        let guarded = source[action.lowerBound..<nextMethod.lowerBound]
        #expect(guarded.contains("currentStream.id == sourceID, trackSourceRevision == revision"))
        #expect(guarded.contains("queuedNextEpisode == episode, !isResolvingAutoPlayNextEpisode"))
        #expect(guarded.contains("selectQuickPlayerTool(.nextEpisode(episode))"))
        #expect(guarded.contains("playNextEpisodeNow()"))
        #expect(overflow.contains("PlayerToolsVolumeControl(volume: playbackVolumeBinding, onToggleMute: togglePlayerMute)"))
        #expect(PlayerToolsMenuPlan.dockOverflow(.init(showsNextInRow: true, showsSpeedInRow: false,
            showsInlineVolume: true), showsSpeedShortcut: true, hasNextEpisode: true) == [.speed])
        let picker = try #require(source.range(of: "private var playbackToolsSpeedPicker: some View"))
        let afterPicker = try #require(source.range(of: "\n    private ", range: picker.upperBound..<source.endIndex))
        let speed = source[picker.upperBound..<afterPicker.lowerBound]
        #expect(speed.contains("PlayerDockSpeedChoices(engine: engine"))
        #expect(speed.contains("PlaybackStartDefaults.speedLabel(engine.playbackRate)"))
        #expect(speed.contains("setPlaybackRate(rate)"))
        #expect(!speed.contains("engine.playbackRate ="))
        #expect(source.contains("Binding(get: { engine.volume }, set: setPlayerVolume)"))
        let expandTarget = try #require(source.range(of: "private var playerExpandControl: some View"))
        let expandHandler = try #require(source.range(of: "private func expandPlaybackView()", range: expandTarget.upperBound..<source.endIndex))
        #expect(source[expandTarget.upperBound..<expandHandler.lowerBound].contains("expandPlaybackView()"))
        #expect(source[expandTarget.upperBound..<expandHandler.lowerBound].contains("player.primary.expand"))
        #expect(!overflow.contains("expandPlaybackView()"))
    }

    @Test func timelineKeepsItsLargeSeekTargetWithoutOverlappingTheButtons() throws {
        let source = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(PlayerCinematicChromePolicy.progressHitHeight + PlayerChromeLayoutPolicy.timelineHitInsetTop
            + PlayerChromeLayoutPolicy.timelineHitInsetBottom >= VPSpace.minTapTarget)
        #expect(PlayerChromeLayoutPolicy.timelineHitInsetBottom <= PlayerChromeLayoutPolicy.transportRowSpacing)
        #expect(source.contains("layout == .immersive ? 0 : PlayerChromeLayoutPolicy.timelineHitInsetBottom"))
        #expect(source.contains(".padding(.bottom, hitInsetBottom)"))
        #expect(source.contains(".padding(.bottom, -hitInsetBottom)"))
        #expect(source.contains("let target = session.finish(source: sourceRevision"))
        #expect(source.contains("let sourceTime = clock.seekTarget(at: target.time)"))
        #expect(source.contains("onSeek(sourceTime)"))
        #expect(source.contains("episodeTimeline: timeline, hasPlaybackEnded: engine.hasPlaybackEnded"))
        // The timeline's label (in the navigation language) and its accessible seek are behavioural in
        // PlayerSessionWindowContentTests.theDocksShortcutsExpandAndTimelineSpeakFrench and
        // PlayerWindowBehaviourTests (anAccessibleTimelineAdjustmentSeeksOnlyFromAnIdleOwnedTimeline,
        // theMovieTimelineSkipsByTheSavedIntervals). The enlarged hit area and the drag's seek path
        // have no behavioural route (a gesture content shape); they stay pinned.
    }

    @Test func quickToolHandoffWaitsForDismissalAndRejectsAReplacedSource() throws {
        let source = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(source.range(of: "private func selectQuickPlayerTool("))
        let end = try #require(source.range(of: "private func cancelQuickToolPresentation()", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        let dismiss = try #require(handler.range(of: "isShowingPlaybackOptionsPopover = false"))
        let wait = try #require(handler.range(of: "Task.sleep(for: PlayerCinemaEnvironmentPolicy.menuDismissalDelay)"))
        let show = try #require(handler.range(of: "case .audio: presentAudioPicker()"))
        #expect(dismiss.lowerBound < wait.lowerBound && wait.lowerBound < show.lowerBound)
        let next = try #require(handler.range(of: "case .nextEpisode(let next):"))
        #expect(wait.lowerBound < next.lowerBound)
        #expect(handler[next.lowerBound...].contains("guard nextEpisodeInTools == next, !isResolvingAutoPlayNextEpisode"))
        #expect(handler.contains("guard !Task.isCancelled"))
        #expect(handler.contains("currentStream.id == streamID"))
        #expect(handler.contains("trackSourceRevision == sourceRevision"))
        #expect(handler.contains("pendingResumePrompt == nil, !isControlModalPresented"))
        #expect(handler.contains("!nativeApplePlayer.isPresented, !nativeApplePlayer.isTransitioning"))
        #expect(handler.contains("case .episodes: presentEpisodeBrowser()"))
        #expect(handler.contains("requestEnvironmentPicker()"))
        let reset = try #require(source.range(of: "private func resetTransientPlayerUIForClose("))
        let resetBody = try #require(source.range(of: "{", range: reset.upperBound..<source.endIndex))
        #expect(source[resetBody.upperBound...].hasPrefix("\n        cancelQuickToolPresentation()"))
        #expect(source.contains("private func prepareForControlSheetPresentation() {\n        cancelQuickToolPresentation()"))
    }

    private func source(_ path: String) throws -> String {
        let root = TestSourceTree.url(#filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
