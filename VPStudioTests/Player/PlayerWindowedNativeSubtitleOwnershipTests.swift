import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Windowed native subtitle ownership")
@MainActor
struct PlayerWindowedNativeSubtitleOwnershipTests {
    @Test func windowedOffWinsBeforeRefreshCanRepublishAnAutomaticCaption() throws {
        let source = try playerSource()
        let refresh = try section(source, from: "private func refreshAVMediaOptions(", to: "private func boundedAVTrackOptions(")
        let publish = try #require(refresh.range(of: "nativeTrackInventory.publish(read, player: player)"))
        let audio = try #require(refresh.range(of: "restoreTitleAudioPreference()"))
        let enforce = try #require(refresh.range(of: "if maintainWindowedNativeSubtitleSelection(for: player)"))
        let resolve = try #require(refresh.range(of: "let subtitleSelection = resolveAVTrackSelection("))
        #expect(publish.lowerBound < audio.lowerBound && audio.lowerBound < enforce.lowerBound && enforce.lowerBound < resolve.lowerBound)
        let helper = try section(source, from: "private func maintainWindowedNativeSubtitleSelection(", to: "private func preserveExplicitNativeSubtitleSelection(")
        #expect(helper.contains("nativeTrackInventory.ownsPublishedOptions(item: item)"))
        #expect(helper.contains("hasOffIntent: subtitleSelectionMode == .manual && titlePlaybackPreferences.subtitlesOff == true"))
        #expect(helper.contains("engine.subtitlesEnabled = false"))
        #expect(helper.contains("retainSubtitleChoiceDuringNativePausedSeek(nil, in: group)"))
    }

    @Test func notificationAndCollapseReconcileTheCurrentItemWithoutWaitingForAListRead() throws {
        let source = try playerSource()
        let observer = try section(source, from: ".onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification)",
                                   to: ".onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.timeJumpedNotification)")
        let itemGuard = try #require(observer.range(of: "player.currentItem === item"))
        let enforce = try #require(observer.range(of: "maintainWindowedNativeSubtitleSelection(for: player)"))
        #expect(itemGuard.lowerBound < enforce.lowerBound)
        let collapse = try section(source, from: ".onChange(of: windowedSubtitleControlsAvailable)",
                                   to: ".onChange(of: nativeOverlayRefreshKey")
        #expect(collapse.contains("maintainWindowedNativeSubtitleSelection(for: player)"))
    }

    #if !QA_BEFORE_WINDOWED_SUBTITLE_OWNERSHIP
    @Test func offDoesNotTakeOverExpandedExplicitOrRequiredSourceCaptions() {
        let owner: (Bool, Bool, Bool, Bool, Bool) -> PlayerNativeSubtitlePolicy.WindowedSelectionOwner =
            PlayerNativeSubtitlePolicy.windowedSelectionOwner
        #expect(owner(true, false, true, true, false) == .off)
        #expect(owner(true, false, true, true, true) == .source)
        #expect(owner(true, false, true, false, false) == .source)
        #expect(owner(true, false, false, true, false) == .source)
        #expect(owner(false, false, true, true, false) == .source)
        #expect(owner(false, true, true, true, true) == .source)
        #expect(owner(true, true, true, true, true) == .appRendered)
        #expect(owner(true, true, false, false, false) == .appRendered)
    }

    @Test func idleCaptionOnlyAssetCanReclaimOffWithoutChangingAnExplicitSubtitleChoice() async throws {
        let fixtures = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/NativeMedia")
        let asset = AVURLAsset(url: fixtures.appendingPathComponent("NativeLocalEmbeddedCaption.mp4"))
        let item = AVPlayerItem(asset: asset)
        let group = try #require(try await asset.loadMediaSelectionGroup(for: .legible))
        let option = try #require(group.options.first)
        let time = item.currentTime()
        func owner() -> PlayerNativeSubtitlePolicy.WindowedSelectionOwner {
            PlayerNativeSubtitlePolicy.windowedSelectionOwner(item: item, group: group, isWindowed: true,
                hasAppRenderedCaption: false, hasOffIntent: true)
        }

        try #require(group.allowsEmptySelection)
        item.select(option, in: group)
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == option)
        #expect(owner() == .source)
        item.selectMediaOptionAutomatically(in: group)
        try #require(item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))
        #expect(owner() == .off)
        PlayerNativeTrackInventory.suppressEmbeddedSubtitles(in: group, item: item)
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == nil)
        #expect(!item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group))
        #expect(owner() == .off)
        #expect(item.currentTime() == time)
    }
    #endif

    private func playerSource() throws -> String {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
    }

    private func section(_ source: String, from: String, to: String) throws -> Substring {
        let start = try #require(source.range(of: from))
        let end = try #require(source.range(of: to, range: start.upperBound..<source.endIndex))
        return source[start.lowerBound..<end.lowerBound]
    }
}
