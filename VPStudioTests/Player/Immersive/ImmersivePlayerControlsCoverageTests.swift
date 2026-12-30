#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("Immersive Player Controls Coverage")
struct ImmersivePlayerControlsCoverageTests {
    @Test func returningFromRoomMenusKeepsBodyResolutionBounded() {
        var layers = [
            ("ImmersivePlayerControlsView", MemoryLayout<ImmersivePlayerControlsView.Body>.stride),
            ("ImmersiveControlsAttachmentContent", MemoryLayout<ImmersiveControlsAttachmentContent.Body>.stride),
            ("ImmersiveRoomToolsPanel", MemoryLayout<ImmersiveRoomToolsPanel.Body>.stride),
            ("ImmersiveMediaHeader", MemoryLayout<ImmersiveMediaHeader.Body>.stride),
            ("ImmersivePlayerTimeline", MemoryLayout<ImmersivePlayerTimeline.Body>.stride),
            ("ImmersiveCaptionAppearanceEditor", MemoryLayout<ImmersiveCaptionAppearanceEditor.Body>.stride),
            ("ImmersiveAudioTrackMenu", MemoryLayout<ImmersiveAudioTrackMenu.Body>.stride),
            ("ImmersiveStartupRecoveryCard", MemoryLayout<ImmersiveStartupRecoveryCard.Body>.stride),
            ("ImmersiveExpansionStatus", MemoryLayout<ImmersiveExpansionStatus.Body>.stride),
            ("ImmersiveSubtitleExpansionRecovery", MemoryLayout<ImmersiveSubtitleExpansionRecovery.Body>.stride)
        ]
        layers += [
            ("PlayerView", MemoryLayout<PlayerView.Body>.stride),
            ("PlayerTransportDeck", MemoryLayout<PlayerTransportDeck.Body>.stride),
            ("PlayerDetachedTransportContent", MemoryLayout<PlayerDetachedTransportContent.Body>.stride),
            ("PlayerDetachedTransportOrnament", MemoryLayout<PlayerDetachedTransportOrnament.Body>.stride),
            ("PlayerProgressScrubberView", MemoryLayout<PlayerProgressScrubberView.Body>.stride),
            ("PlayerBoundMenu", MemoryLayout<PlayerBoundMenu<EmptyView, EmptyView>.Body>.stride),
            ("PlayerRelativeSeekAvailability", MemoryLayout<PlayerRelativeSeekAvailability.Body>.stride)
        ]
        #if DEBUG
        layers += ImmersivePlayerControlsView.privateLayerStrides
        #endif
        for (name, bytes) in layers {
            print("Room controls: \(name) body=\(bytes)")
            #expect(bytes <= 8_192, "\(name): \(bytes) bytes")
        }
    }

    @Test
    func controlsHostPlayingStateWithChaptersSubtitlesAndScreenSize() throws {
        let engine = VPPlayerEngine()
        engine.currentTitle = "Coverage Episode"
        engine.currentTime = 42
        engine.duration = 300
        engine.bufferedPercent = 0.65
        engine.playbackState = .playing
        engine.isPlaying = true
        engine.isBuffering = false
        engine.playbackRate = 1.25
        engine.subtitlesEnabled = true
        engine.currentSubtitleText = "A short subtitle."
        engine.chapters = [
            VPPlayerEngine.ChapterInfo(id: 1, title: "Opening", startTime: 0, endTime: 60),
            VPPlayerEngine.ChapterInfo(id: 2, title: "Middle", startTime: 60, endTime: 240),
            VPPlayerEngine.ChapterInfo(id: 3, title: "Finale", startTime: 240, endTime: 300),
        ]

        let hosted = try hostInVisibleImmersiveCoverageWindow(
            ImmersivePlayerControlsView(showsScreenSizeControl: true)
                .environment(engine)
                .frame(width: 560, height: 280)
        )
        defer { parkImmersiveCoverageWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        #expect(hosted.host.view.bounds.width > 0)
        #expect(hosted.host.view.subviews.isEmpty == false)
        #expect(engine.currentChapter(at: engine.currentTime)?.title == "Opening")
        #expect(engine.progressPercent > 0)
    }

    @Test
    func controlsHostErrorBufferingAndNoScreenSizeBranch() throws {
        let engine = VPPlayerEngine()
        engine.currentTitle = "Coverage Movie"
        engine.currentTime = 0
        engine.duration = 0
        engine.bufferedPercent = 0
        engine.isPlaying = false
        engine.isBuffering = true
        engine.playbackRate = 2.0
        engine.error = "Decoder failed"

        let hosted = try hostInVisibleImmersiveCoverageWindow(
            ImmersivePlayerControlsView(showsScreenSizeControl: false)
                .environment(engine)
                .frame(width: 560, height: 260)
        )
        defer { parkImmersiveCoverageWindow(hosted.window) }

        hosted.host.view.setNeedsLayout()
        hosted.host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))

        #expect(hosted.host.view.bounds.height > 0)
        #expect(hosted.host.view.subviews.isEmpty == false)
        #expect(engine.durationFormatted == "0:00")
        #expect(engine.remainingFormatted == "0:00")
    }

    @Test
    func controlsSourcePostsEveryExpectedImmersiveNotification() throws {
        let source = try sourceContents(of: "VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift")

        for expectedNotification in [
            ".immersiveControlSeekToTime",
            ".immersiveControlPreviousChapter",
            ".immersiveControlSeekBack",
            ".immersiveControlTogglePlayPause",
            ".immersiveControlSeekForward",
            ".immersiveControlNextChapter",
            ".immersiveControlChooseSpeed",
            ".immersiveControlToggleSubtitles",
            ".immersiveControlToggleAudio",
            ".immersiveControlCycleScreenSize",
            ".immersiveControlRequestEnvironmentSwitch",
            ".immersiveControlDismiss"
        ] {
            // Each notification is either posted directly or routed through a
            // small helper (chapterControl / toggleControl) that posts its
            // `notification:` parameter — accept either wiring.
            let directPost = source.contains("post(name: \(expectedNotification)")
            let routedPost = source.contains("notification: \(expectedNotification)")
                || source.contains(": \(expectedNotification)\n")
            #expect(directPost || routedPost, "\(expectedNotification) is not wired to a post")
        }
        // The shared helpers must actually forward their routed notification.
        #expect(source.contains("NotificationCenter.default.post(name: notification"))
        #expect(source.contains("NotificationCenter.default.post(name: action.notification, object: nil)"))
        #expect(source.contains(".animation(accessibilityReduceMotion ? nil : .easeInOut(duration: 0.18), value: hasChapters)"))

        #expect(source.contains("Action.available(screenSize: showsScreenSizeControl, cinemaSeats: showsCinemaSeatControl)"))
        #expect(source.contains("PlayerProgressScrubberView(engine: engine"))
        #expect(source.contains("onScrubEnd: endDrag, forwardSeekInterval: forwardSeekInterval,"))
        #expect(source.contains("rendersPreviewInTimeline: false, layout: .immersive, episodeInterval: engine.immersiveEpisodeInterval"))
        #expect(source.contains("seekInterval: controlPreferences.skipBackwardSeconds"))
        #expect(source.contains("forwardSeekInterval: controlPreferences.skipForwardSeconds"))
        #expect(source.contains("engine.immersiveTimelineRevision == source"))
        #expect(source.contains(".id(source)"))
        #expect(source.contains("ImmersiveTimelineSeek(sourceRevision: source, time: time, episodeInterval: interval)"))
        #expect(source.contains("post(name: .immersiveControlSeekToTime, object: request)"))
        #expect(source.contains(".onDisappear(perform: endDrag)"))
        let player = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let start = try #require(player.range(of: "struct PlayerProgressScrubberView"))
        let end = try #require(player.range(of: "struct PlayerSkipMarkerOverlay", range: start.upperBound..<player.endIndex))
        let timeline = player[start.lowerBound..<end.lowerBound]
        #expect(timeline.contains("ImmersiveControlsPolicy.scrubberHitTargetHeight"))
        #expect(timeline.contains("isImmersiveTrackHovered = $0"))
        #expect(timeline.contains("PlayerTimelineStrip(readout: readout)"))
        #expect(timeline.contains("if readout.canSeek"))
        #expect(timeline.contains("PlayerScrubPolicy.DragSession"))
        #expect(timeline.contains("let target = session.finish("))
        #expect(timeline.contains("PlayerViewPolicy.scrubberAdjustmentTarget(direction"))
        #expect(timeline.contains("PlayerScrubPolicy.previewChapterTitle("))
        #expect(source.contains("ImmersiveControlsPolicy.bufferingIndicatorTransitionDuration"))
        #expect(source.contains("accessibilityReduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.92))"))
        #expect(source.contains("Playback is loading."))
        #expect(source.contains("ViewThatFits(in: .horizontal)"))
        #expect(source.contains("private func exitImmersiveButton"))
        #expect(source.contains("Text(\"Exit\")"))
        // The room bar's Exit became a neutral control in the 2026-12-19 restyle.
        // Its outline is the app's one silhouette, so it follows the corner preference.
        #expect(source.contains(".background(.white.opacity(0.08), in: VPPillShape())"))
        #expect(!source.contains("x: width * max(0, min(1, displayPercent))"))
        #expect(!source.contains(".foregroundStyle(.white.opacity(0.55))"))
    }

    @Test
    func speedChooserUsesTheExistingOwnedRateSetterInTheRoom() throws {
        let controls = try sourceContents(of: "VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift")
        let player = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let activity = try sourceContents(of: "VPStudio/Views/Immersive/ImmersiveControlsPolicy.swift")
        #expect(controls.contains("case .speed: .immersiveControlChooseSpeed"))
        #expect(!controls.contains("post(name: .immersiveControlCycleRate, object: nil)"))
        #expect(controls.contains("post(name: presentation.kind.notification, object: nil)"))
        #expect(player.contains("onChooseSpeed: { presentImmersiveTrackPicker(.speed) }"))
        #expect(player.contains("engine.immersiveTrackPicker.showSpeed(currentRate: engine.playbackRate, ownsInventory: ownsInventory,"))
        #expect(player.contains("onSelect: setPlaybackRate)"))
        #expect(activity.contains(".immersiveControlChooseSpeed,"))
    }

    @Test
    func seatChooserOnlyAppearsInCinemaAndRechecksRoomOwnershipBeforeSelection() throws {
        let controls = try sourceContents(of: "VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift")
        let player = try sourceContents(of: "VPStudio/Views/Windows/Player/PlayerView.swift")
        let activity = try sourceContents(of: "VPStudio/Views/Immersive/ImmersiveControlsPolicy.swift")
        #expect(controls.contains("case .cinemaSeats: cinemaSeats"))
        #expect(controls.contains("case .cinemaSeats: .immersiveControlChooseCinemaSeat"))
        #expect(player.contains("presentImmersiveTrackPicker(.cinemaSeats)"))
        #expect(player.contains("guard appState.activeEnvironment == .cinemaEnvironment else { return }"))
        #expect(player.contains("ownsInventory() && appState.activeEnvironment == .cinemaEnvironment"))
        #expect(activity.contains(".immersiveControlChooseCinemaSeat,"))
    }
}

@MainActor
private func hostInVisibleImmersiveCoverageWindow<Content: View>(
    _ rootView: Content
) throws -> (host: UIHostingController<Content>, window: UIWindow) {
    let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    )
    let host = UIHostingController(rootView: rootView)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 640, height: 360)
    window.rootViewController = host
    window.makeKeyAndVisible()
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.08))
    return (host, window)
}

@MainActor
private func parkImmersiveCoverageWindow(_ window: UIWindow) {
    window.endEditing(true)
    window.resignKey()
    window.isHidden = true
    window.rootViewController = nil
    ImmersiveCoverageWindowRetainer.windows.append(window)
}

@MainActor
private enum ImmersiveCoverageWindowRetainer {
    static var windows: [UIWindow] = []
}

private func sourceContents(of relativePath: String) throws -> String {
    let root = TestSourceTree.url(#filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
}
#endif
