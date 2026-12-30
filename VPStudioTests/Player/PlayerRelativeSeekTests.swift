import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Directional skip admission")
struct PlayerRelativeSeekTests {
    @Test func forwardSkipNeverRewindsInTheEpisodeEndMargin() {
        let position = 19.875
        let clock = PlayerEpisodeTimeline(sourceDuration: 40, sourceTime: position, episodeInterval: 10..<20)
        #expect(clock.relativeSeek(from: position, offset: 10) == .atEnd)
        #expect(clock.relativeSeek(from: position, offset: -5) == .seek(14.875))
        #expect(clock.relativeSeek(from: 19.75, offset: 10) == .atEnd)
        #expect(clock.relativeSeek(from: 19.5, offset: 10) == .seek(19.75))
        #expect(clock.relativeSeek(from: 19.5, offset: -30) == .seek(10))
        #expect(clock.relativeSeek(from: 10, offset: -5) == .atBeginning)
    }

    @Test(arguments: [0.0, -1.0, .infinity, .nan, Double(Int.max)])
    func anUnavailableDurationHasNoRelativeTarget(_ duration: TimeInterval) {
        let clock = PlayerEpisodeTimeline(sourceDuration: duration, sourceTime: 42, episodeInterval: nil)
        #expect(clock.relativeSeek(from: 42, offset: -5) == .unavailable)
        #expect(clock.relativeSeek(from: 42, offset: 10) == .unavailable)
    }

    @Test func rejectsUnusableNumbersAndKeepsWholeFileSkipsDirectional() {
        let clock = PlayerEpisodeTimeline(sourceDuration: 40, sourceTime: 30, episodeInterval: nil)
        for offset in [0.0, .infinity, -.infinity, .nan] {
            #expect(clock.relativeSeek(from: 30, offset: offset) == .unavailable)
        }
        #expect(clock.relativeSeek(from: .nan, offset: 5) == .unavailable)
        #expect(clock.relativeSeek(from: .infinity, offset: -5) == .unavailable)
        #expect(clock.relativeSeek(from: 39, offset: 5) == .seek(40))
        #expect(clock.relativeSeek(from: 40, offset: 5) == .atEnd)
        #expect(clock.relativeSeek(from: 41, offset: -5) == .seek(35))
        #expect(clock.relativeSeek(from: 3, offset: -5) == .seek(0))
        #expect(clock.relativeSeek(from: 0, offset: -5) == .atBeginning)
    }

    @Test @MainActor func sharedEngineRejectsPreparationFailureAndForwardAtActualEarlyEnd() {
        let engine = VPPlayerEngine()
        engine.duration = 40
        engine.currentTime = 27
        let clock = PlayerEpisodeTimeline(sourceDuration: engine.duration, sourceTime: engine.currentTime,
                                          episodeInterval: nil)
        #expect(engine.relativeSeekDecision(in: clock, offset: 5, state: .preparing) == .unavailable)
        #expect(engine.relativeSeekDecision(in: clock, offset: 5, state: .failed) == .unavailable)
        #expect(engine.relativeSeekDecision(in: clock, offset: 5, state: .buffering) == .seek(32))

        engine.markPlaybackEnded(at: 28)
        #expect(engine.relativeSeekDecision(in: clock, offset: 5, state: .playing) == .atEnd)
        #expect(engine.relativeSeekDecision(in: clock, offset: -5, state: .playing) == .seek(23))
        #expect(engine.currentTime == 27 && engine.hasPlaybackEnded, "Admission must not write the playback clock")
    }

    @Test func accessibleAdjustmentUsesTheSameSourceClockWithoutMappingTheTargetTwice() {
        let clock = PlayerEpisodeTimeline(sourceDuration: 40, sourceTime: 19.875, episodeInterval: 10..<20)
        func adjust(_ direction: AccessibilityAdjustmentDirection, from time: Double, ended: Bool = false) -> Double? {
            PlayerViewPolicy.scrubberAdjustmentTarget(direction, currentTime: time, duration: clock.duration,
                seekInterval: 5, forwardSeekInterval: 15, episodeTimeline: clock, hasPlaybackEnded: ended)
        }
        #expect(adjust(.increment, from: 19.875) == nil)
        #expect(adjust(.increment, from: 19.5) == 19.75)
        #expect(adjust(.decrement, from: 19.875) == 14.875)
        #expect(adjust(.decrement, from: 10) == nil)
        #expect(adjust(.increment, from: 18, ended: true) == nil)
        #expect(adjust(.decrement, from: 18, ended: true) == 13)
    }

    @Test func disabledReasonsDescribeTheDirectionWithoutChangingTheButtonLabel() {
        #expect(PlayerRelativeSeekDecision.unavailable.unavailableReason == "Seeking unavailable")
        #expect(PlayerRelativeSeekDecision.atBeginning.unavailableReason == "At the beginning")
        #expect(PlayerRelativeSeekDecision.atEnd.unavailableReason == "At the end")
        #expect(PlayerRelativeSeekDecision.seek(14).unavailableReason == nil)
    }

    @Test func visibleAndNonButtonEntryPointsRespectTheSharedAdmission() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/Views/\(path)"), encoding: .utf8)
        }
        let window = try source("Windows/Player/PlayerView.swift")
        let room = try source("Immersive/ImmersivePlayerControlsView.swift")
        for (source, prefix) in [(window, "player.transport"), (room, "player.room")] {
            #expect(source.components(separatedBy: ".modifier(PlayerRelativeSeekAvailability {").count == 3)
            #expect(source.contains(".accessibilityIdentifier(\"\(prefix).skipBackward\")"))
            #expect(source.contains(".accessibilityIdentifier(\"\(prefix).skipForward\")"))
        }
        #expect(window.components(separatedBy: "if seekRelative(offset) { presentSeekFeedback(for: offset) }").count == 3)
        #expect(window.contains("guard let target = relativeSeekDecision(offset, in: episodeTransportInterval).target else { return false }"))
    }

    #if os(visionOS)
    @Test(arguments: [false, true])
    @MainActor func dimmingAButtonDoesNotMoveTheTransportTargets(largest: Bool) throws {
        func render(time: Double, name: String) throws -> (Int, Int, Double, CGRect) {
            let clock = PlayerEpisodeTimeline(sourceDuration: 40, sourceTime: time, episodeInterval: 10..<20)
            func skip(_ offset: TimeInterval, symbol: String, label: String) -> some View {
                Button {} label: {
                    Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.16), in: Circle())
                        .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                .modifier(PlayerRelativeSeekAvailability { clock.relativeSeek(from: time, offset: offset) })
            }

            let renderer = ImageRenderer(content: HStack(spacing: PlayerChromeLayoutPolicy.transportButtonSpacing) {
                skip(-5, symbol: "gobackward.5", label: "Back 5 seconds")
                Image(systemName: "play.fill").foregroundStyle(.black)
                    .frame(width: 48, height: 48)
                    .background(.green, in: Circle())
                    .frame(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget)
                skip(15, symbol: "goforward.15", label: "Forward 15 seconds")
            }.padding(12).background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large))
            let image = try #require(renderer.cgImage)
            if let out = ProcessInfo.processInfo.environment["VPSTUDIO_RELATIVE_SEEK_OUTPUT"] {
                let file = "\(largest ? "largest" : "standard")-\(name).png"
                try #require(UIImage(cgImage: image).pngData()).write(
                    to: URL(fileURLWithPath: out).appendingPathComponent(file))
            }
            let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            var rightBrightness = 0
            var playBounds = CGRect.null
            for y in 0..<image.height {
                for x in 0..<image.width {
                    let i = (y * image.width + x) * 4
                    if x > 2 * image.width / 3 { rightBrightness += Int(pixels[i]) }
                    if pixels[i] < 100 && pixels[i + 1] > 160 {
                        playBounds = playBounds.union(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }
            try #require(!playBounds.isNull)
            return (image.width, image.height, Double(rightBrightness), playBounds)
        }

        let available = try render(time: 16, name: "available")
        let atEpisodeEnd = try render(time: 19.875, name: "forward-unavailable")
        #expect(available.0 == atEpisodeEnd.0 && available.1 == atEpisodeEnd.1)
        #expect(available.3 == atEpisodeEnd.3)
        #expect(atEpisodeEnd.2 > 0 && atEpisodeEnd.2 < available.2 * 0.75)
    }
    #endif
}
