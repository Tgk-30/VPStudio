import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Windowed native subtitle admission")
@MainActor
struct PlayerNativeSubtitleAdmissionTests {
    @Test func windowChecksNativeSelectionBeforeDiscardingTheCurrentCaption() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                                encoding: .utf8)
        let start = try #require(source.range(of: "private func selectAVSubtitle("))
        let end = try #require(source.range(of: "private func selectKSSubtitle(", range: start.upperBound..<source.endIndex))
        let action = source[start.upperBound..<end.lowerBound]
        let admission = try #require(action.range(of: "PlayerNativeSubtitlePolicy.selectSourceOption("))
        let ownership = try #require(action.range(of: "nativeTrackInventory.ownsPublishedOptions("))
        #expect(ownership.lowerBound < admission.lowerBound)
        #expect(action[admission.lowerBound...].hasPrefix(
            "PlayerNativeSubtitlePolicy.selectSourceOption(track.option, in: avSubtitleGroup, on: item) else { return false }"))
        for mutation in ["clearNativeBitmapSubtitle()", "cancelAutomaticSubtitleLoadForManualSelection()",
                         "clearKSSubtitleSelection()", "engine.clearSubtitleSelection()", "rememberTitleSubtitle("] {
            let range = try #require(action.range(of: mutation))
            #expect(admission.lowerBound < range.lowerBound)
        }
    }

    #if !QA_BEFORE_WINDOWED_SUBTITLE_ADMISSION
    @Test func actualNativeGroupRejectsAForeignChoiceAndKeepsTheSelectedOption() async throws {
        let fixtures = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Fixtures/NativeMedia")
        let file = fixtures.appendingPathComponent("NativeMediaForcedDialogue.mkv")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 3.25)
        #expect(session.authoredRenditionCounts?.audio == 0)
        let item = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let available = PlayerNativeTrackInventory.selectableOptions(for: item, group: group)
        try #require(available.count >= 2)
        let clock = item.currentTime()

        let first = available[0]
        let second = available[1]
        try #require(PlayerNativeSubtitlePolicy.selectSourceOption(first, in: group, on: item))
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == first)

        let loaded = [NativeLoadedSubtitleHLS.Source(id: 20, name: "Separate loaded captions", language: "pt-BR",
            offset: 0, cues: [.init(id: 1, startTime: 2.75, endTime: 4, text: "INDEPENDENT CAPTION")])]
        let other = try await NativeLoadedSubtitleRendition.prepareHLS(original: item, sources: loaded,
            preferredID: nil, sourceTime: 3.25)
        let foreign = try #require(other.group.options.first { other.loadedID(for: $0) == 20 })
        #expect(!group.options.contains(foreign))
        #expect(!PlayerNativeSubtitlePolicy.selectSourceOption(foreign, in: group, on: item))
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == first)
        #expect(PlayerNativeSubtitlePolicy.selectSourceOption(second, in: group, on: item))
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == second)
        #expect(item.currentTime() == clock)
        #expect(session.snapshot.videoEncodingAttempts == 0)
    }
    #endif
}
