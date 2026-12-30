import Foundation
import SwiftUI
import Testing
#if os(visionOS)
import UIKit
#endif
@testable import VPStudio

@Suite("Right-hand player clock")
struct PlayerTimelineClockPreferenceTests {
    @Test func oldAndUnknownClockPreferencesKeepTheExistingLayoutAndTimeLeft() throws {
        var prior = PlayerControlPreferences.standard
        prior.layout = .compact
        prior.position = .raised
        prior.skipForwardSeconds = 30
        let legacy = try #require(JSONSerialization.jsonObject(with: prior.encoded) as? [String: Any])
        #expect(legacy["timelineClockName"] == nil)
        var future = legacy
        future["timelineClockName"] = "unknown-future-mode"
        for record in [legacy, future] {
            let restored = PlayerControlPreferences.decode(try JSONSerialization.data(withJSONObject: record))
            #expect(restored.timelineClock == .remaining)
            #expect(restored.layout == .compact && restored.position == .raised && restored.skipForwardSeconds == 30)
        }
        #expect(PlayerControlPreferences.decode(Data()).timelineClock == .remaining)
    }

    @Test func theClockRoundTripsWithoutChangingOtherControlsOrPresets() throws {
        var configured = PlayerControlPreferences.decode(Data())
        configured.hideAfterSeconds = 12
        configured.skipBackwardSeconds = 5
        configured.prefersVolumeInDock = false
        let original = configured
        configured.timelineClock = .totalDuration
        let reopened = PlayerControlPreferences.decode(configured.encoded)
        #expect(reopened == configured)
        #expect(PlayerControlPreset.allCases.allSatisfy { $0.applying(to: reopened).timelineClock == .totalDuration })
        configured.timelineClock = .remaining
        #expect(configured == original)
    }

    @Test func bothClocksReadTheExactEpisodeWithoutChangingTheSourceSeek() {
        let timeline = PlayerEpisodeTimeline(sourceDuration: 7_800, sourceTime: 3_723, episodeInterval: 3_600..<6_000)
        let elapsed = timeline.elapsed(at: 3_723)
        let left = PlayerTimelineReadout(displayTime: elapsed, duration: timeline.duration)
        let total = PlayerTimelineReadout(displayTime: elapsed, duration: timeline.duration, clock: .totalDuration)
        #expect(left.elapsed == "2:03" && left.trailingTime == "-37:57" && total.trailingTime == "40:00")
        #expect(left.position == total.position && left.widthReference == total.widthReference)
        #expect(left.accessibilityValue == total.accessibilityValue && total.accessibilityValue == "2:03 of 40:00")
        #expect(timeline.seekTarget(at: total.position) == 3_723)
    }

    @Test func totalDurationDoesNotInventADurationOrMoveAnEarlyConfirmedEnd() {
        let missing = PlayerTimelineReadout(displayTime: 372, duration: .nan, clock: .totalDuration)
        #expect(missing.elapsed == "6:12" && missing.trailingTime == "—" && !missing.canSeek)
        let early = PlayerTimelineReadout(displayTime: 39.4, duration: 40.165, isAtEnd: true,
                                          completedPosition: 39.948, clock: .totalDuration)
        #expect(early.position == 39.948 && early.elapsed == "0:39" && early.trailingTime == "0:40")
        #expect(early.accessibilityValue == "Finished at 0:39")
    }

    @Test func savedClockReachesThePreviewWindowAndRoomButNotAppleControls() throws {
        let repo = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String { try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8) }
        let window = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        let room = try source("VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift")
        let settings = try source("VPStudio/Views/Windows/Player/PlayerCustomizationView.swift")
        let native = try source("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift")
        #expect(window.contains("timelineClock: controlPreferences.timelineClock") && window.contains("clock: timelineClock"))
        #expect(room.contains("timelineClock: controlPreferences.timelineClock") && room.contains("timelineClock: timelineClock"))
        #expect(settings.contains("PlayerTimelineClockSettings(clock: binding(\\.timelineClock))"))
        #expect(settings.contains("clock: preferences.timelineClock"))
        #expect(!native.contains("timelineClock"))
    }

    #if os(visionOS)
    @MainActor @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func clockChangesItsTextWithoutMovingTheSeekLane(size: DynamicTypeSize) throws {
        let width: CGFloat = size.isAccessibilitySize ? 224 : 620
        func capture<V: View>(_ view: V, name: String, width: CGFloat) throws -> CGSize {
            let preview = view.frame(width: width)
                .padding(16)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: preview)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_TIMELINE_CLOCK_RENDER"] {
                let suffix = size.isAccessibilitySize ? "largest" : "standard"
                let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(suffix).png")
                try #require(image.pngData()).write(to: url)
            }
            return image.size
        }
        var stripSizes = Set<Int>()
        for clock in PlayerControlPreferences.TimelineClock.allCases {
            let strip = PlayerTimelineStrip(readout: .init(displayTime: 3_723, duration: 7_800, clock: clock)) {
                Capsule().fill(.cyan).frame(height: 6).frame(height: 22)
            }
            let measured = try capture(strip, name: "rail-\(clock.id)", width: width)
            #expect(measured.width == width + 32)
            stripSizes.insert(Int(measured.height * 2))
            let settings = PlayerTimelineClockSettings(clock: .constant(clock))
            let settingsSize = try capture(settings, name: "settings-\(clock.id)", width: size.isAccessibilitySize ? 320 : 620)
            #expect(settingsSize.height > 95)
        }
        #expect(stripSizes.count == 1)
    }
    #endif
}
