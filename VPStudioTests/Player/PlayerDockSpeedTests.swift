#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Time left in the speed chooser")
struct PlayerDockSpeedTests {
    @Test func ratesUseUnwatchedEpisodeTimeInsteadOfUnwatchedFileTime() throws {
        let clock = PlayerEpisodeTimeline(sourceDuration: 7200, sourceTime: 1500, episodeInterval: 1200..<2400)
        let estimates = try #require(PlayerSpeedEstimates(timeline: clock, position: 1500, ended: false))
        let values = PlayerControlPreferences.playbackSpeeds.map { estimates.estimate(at: $0) }
        #expect(values == [60, 30, 20, 15, 12, 10, 9, 8, 5].map { Duration.seconds($0 * 60) })
        let afterJump = PlayerEpisodeTimeline(sourceDuration: 7200, sourceTime: 3600, episodeInterval: 1200..<2400)
        let rest = try #require(PlayerSpeedEstimates(timeline: afterJump, position: 3600, ended: false))
        #expect(rest.estimate(at: 1.5) == .seconds(2400))
    }

    @Test func uncertainClocksAndEarlyEndNeverProduceAZeroOrInventedEstimate() throws {
        for duration in [0, -1, .nan, .infinity, Double(Int.max)] {
            let timeline = PlayerEpisodeTimeline(sourceDuration: duration, sourceTime: 0, episodeInterval: nil)
            #expect(PlayerSpeedEstimates(timeline: timeline, position: 0, ended: false) == nil)
        }
        let timeline = PlayerEpisodeTimeline(sourceDuration: 300, sourceTime: 12, episodeInterval: nil)
        for time in [-1, 300, 301, .infinity, Double.nan] {
            #expect(PlayerSpeedEstimates(timeline: timeline, position: time, ended: false) == nil)
        }
        #expect(PlayerSpeedEstimates(timeline: timeline, position: 12, ended: true) == nil)
        let finalMinute = try #require(PlayerSpeedEstimates(timeline: timeline, position: 240, ended: false))
        #expect(finalMinute.estimate(at: 1) == .seconds(60))
        #expect(finalMinute.estimate(at: 2) == .seconds(30))
        for rate in [0, -1, Float.nan, .infinity, .leastNonzeroMagnitude] {
            #expect(finalMinute.estimate(at: rate) == nil)
        }
    }

    @Test func shortAndWideMenusShareOneSelectionPath() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        for name in ["playbackToolsSpeedPicker", "playbackSpeedMenu"] {
            let start = try #require(source.range(of: "private var \(name): some View"))
            let end = try #require(source.range(of: "\n    private ", range: start.upperBound..<source.endIndex))
            let menu = source[start.upperBound..<end.lowerBound]
            #expect(menu.contains("PlayerDockSpeedChoices(engine: engine"))
            #expect(menu.contains("episodeTransportInterval"))
            #expect(menu.contains("setPlaybackRate(rate)"))
            #expect(menu.contains(name == "playbackToolsSpeedPicker"
                ? "dismissPlaybackOptionsPopover()" : "isShowingPlaybackSpeedPopover = false"))
        }
    }

    @Test func rateAndTimeChangesDoNotRearrangeTheGrid() throws {
        let state = VPPlayerEngine()
        state.duration = 7200
        state.currentTime = 1500
        state.playbackRate = 1.25
        for (width, size) in [(CGFloat(300), DynamicTypeSize.large), (388, .large), (388, .xxxLarge),
                              (460, .accessibility5), (388, .accessibility5),
                              (240, .accessibility5), (212, .accessibility5)] {
            let suffix = "\(Int(width))-\(size)"
            func render(_ name: String, interval: Range<TimeInterval>?) throws -> UIImage {
                let menu = PlayerDockSpeedChoices(engine: state, episodeInterval: interval) { _ in
                    Issue.record("Static rendering must not select a speed")
                }
                .frame(width: width).padding(16)
                .background(Color(white: 0.08)).environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
                let image = try #require(ImageRenderer(content: menu).uiImage)
                if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                    let url = URL(fileURLWithPath: path).appendingPathComponent("\(name)-\(suffix).png")
                    try #require(image.pngData()).write(to: url)
                }
                #expect(image.size.width == width + 32)
                return image
            }
            let episode = try render("rates", interval: 1200..<2400)
            let file = try render("file", interval: nil)
            #expect(episode.pngData() != file.pngData())
            #expect(episode.size == file.size)
            #expect(episode.size.height >= 3 * VPSpace.minTapTarget + 32)
            if width >= 300 { #expect(episode.size.height <= (size.isAccessibilitySize ? 450 : 350)) }
            state.playbackRate = 0.25
            let slow = try render("selected", interval: 1200..<2400)
            #expect(slow.size == episode.size && slow.pngData() != episode.pngData())
            state.currentTime = 2392
            let last = try render("last", interval: 1200..<2400)
            #expect(last.size == episode.size && last.pngData() != slow.pngData())
            state.hasPlaybackEnded = true
            let end = try render("ended", interval: 1200..<2400)
            state.hasPlaybackEnded = false
            state.duration = 0
            let loading = try render("loading", interval: nil)
            #expect(end.pngData() == loading.pngData())
            #expect(loading.size.height < episode.size.height)
            state.duration = 7200
            state.currentTime = 1500
            state.playbackRate = 1.25
        }
    }
}
#endif
