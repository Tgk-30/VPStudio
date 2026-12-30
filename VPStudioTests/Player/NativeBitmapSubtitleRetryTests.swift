#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("Retrying a failed image subtitle")
struct NativeBitmapSubtitleRetryTests {
    @Test func aRetryCanReadTheSameIndexedCueWithoutWaitingForAnotherCue() async throws {
        let file = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/PGSTrackSwitch.mkv")
        let pin = NativeMediaFileReader.RepresentationPin()
        let timeline = try await Task.detached {
            let fileReader = try NativeMediaFileReader(url: file, representationPin: pin)
            let catalog = try NativeMatroskaCueCatalog.read(from: fileReader, allowsIndexedPGS: true)
            return try catalog.verifiedPGSTimeline(from: fileReader)
        }.value
        let window = try #require(timeline.displayWindow(trackNumber: 2, at: 5))
        var cue = try #require(NativeBitmapSubtitleCueRequest<NativeMediaVODSession.BitmapSubtitleWindow>().starting(window))
        let first = try #require(cue.requestID)
        cue.recordFailure(for: first)
        #expect(cue.failureID == first && cue.starting(window) == nil)
        cue = try #require(cue.starting(window, retrying: first))
        let retry = try #require(cue.requestID)
        #expect(retry != first && cue.failureID == nil)
        #expect(cue.starting(window, retrying: first) == nil) // double tap
        cue.recordFailure(for: first)
        #expect(cue.failureID == nil) // stale result
        let retryPixels = try await Task.detached {
            let reader = try NativeMediaFileReader(url: file, representationPin: pin)
            return try timeline.decode(window, from: reader)?.regions.count
        }.value
        #expect(retryPixels == 2)
    }

    @Test func retiredCueAndTrackActionsCannotRetryTheNewSelection() throws {
        var first = try #require(NativeBitmapSubtitleCueRequest<Int>().starting(4))
        let failure = try #require(first.requestID)
        first.recordFailure(for: failure)
        #expect(first.starting(19, retrying: failure) == nil)
        #expect(first.starting(nil, retrying: failure) == nil)
        var next = try #require(first.starting(19))
        let nextID = try #require(next.requestID)
        next.recordFailure(for: nextID)
        #expect(next.starting(19, retrying: failure) == nil)
        #expect(next.starting(19, retrying: nextID)?.requestID != nextID)
        let off = try #require(next.starting(nil))
        #expect(off.requestID == nil && off.failureID == nil && off.starting(19, retrying: nextID) == nil)
        var reselected = try #require(NativeBitmapSubtitleCueRequest<Int>().starting(19))
        reselected.recordFailure(for: nextID)
        #expect(reselected.failureID == nil && reselected.starting(19, retrying: nextID) == nil)
    }

    @Test func theSelectedSubtitleButtonRetriesOnlyTheCurrentWindowAndNeverChangesTransportOrPreferences() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "VPStudio/Views/Windows/Player")
        let player = try String(contentsOf: root.appending(path: "PlayerView.swift"), encoding: .utf8)
        let selected = try #require(player.range(of: #"Section("Selected Subtitle")"#))
        let retryControl = try #require(player.range(of: "retryNativeBitmapSubtitle(failure, item: bitmapItem)",
            range: selected.upperBound..<player.endIndex))
        let shown = player[selected.lowerBound..<retryControl.lowerBound]
        #expect(shown.contains("let failure = nativeBitmapSubtitle.failedCueRequest"))
        #expect(shown.contains("nativeBitmapSubtitle.selectedTrack(in: bitmapItem) != nil"))
        let handler = try #require(player.range(of: "private func retryNativeBitmapSubtitle("))
        let select = try #require(player.range(of: "private func selectNativeBitmapSubtitle(", range: handler.upperBound..<player.endIndex))
        let retry = player[handler.lowerBound..<select.lowerBound]
        #expect(retry.contains("isShowingSubtitlePicker") && retry.contains("nativeBitmapSubtitleItem === item"))
        #expect(retry.contains("nativeBitmapSubtitle.failedCueRequest == failure"))
        #expect(retry.contains("refreshNativeBitmapSubtitle(for: player, retrying: failure)"))
        for change in ["seek(", "play()", "startPlaybackPreparation", "rememberTitleSubtitle", "selectNativeBitmapSubtitle("] {
            #expect(!retry.contains(change))
        }
    }

    @Test(arguments: [false, true])
    func retryNoticeFitsStandardAndLargestText(largest: Bool) throws {
        var taps = 0
        let width: CGFloat = largest ? 360 : 640
        let notice = NativeBitmapSubtitleRetryNotice { taps += 1 }
            .padding(16).frame(width: width)
            .background(VPColor.abyss)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: notice)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height >= 92 && image.size.height < 270 && taps == 0)
        if let out = ProcessInfo.processInfo.environment["VPSTUDIO_BITMAP_SUBTITLE_RETRY_OUTPUT"] {
            let file = "bitmap-retry-\(largest ? "largest" : "standard").png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: out).appendingPathComponent(file))
        }
    }
}
#endif
