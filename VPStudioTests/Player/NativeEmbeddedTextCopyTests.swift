import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Copy indexed embedded subtitles", .serialized)
@MainActor
struct NativeEmbeddedTextCopyTests {
    @Test func copiesTheExactNativeTrackAndKeepsItsSourceClockThroughTranslation() async throws {
        let file = try fixture("NativeMediaSeekableAVC")
        let raw = try Data(contentsOf: file)
        let origin = try NativeMediaRangeFixtureServer(media: raw)
        defer { origin.stop() }
        let stream = Fixtures.stream(url: try origin.start().absoluteString, codec: .h264, fileName: file.lastPathComponent)
            .markingTrustedConfiguredServerURL()
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        let master = try await session.start(preparingSourceTime: 5.35)
        let item = AVPlayerItem(url: master)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let french = try #require(group.options.first { $0.extendedLanguageTag == "fr" })
        item.select(french, in: group)
        let originalChoice = try #require(item.currentMediaSelection.selectedMediaOption(in: group))
        let track = try #require(session.authoredCaptionTrack(names: [french.displayName], language: french.extendedLanguageTag))
        #expect(session.canCopyEmbeddedText(track: track) && !session.canCopyEmbeddedText(track: 0))
        let authoredBefore = try await session.resource(.subtitle(track: track, sequence: 5))
        let timeline = try await session.prepareEmbeddedTextCopy(track: track)
        #expect(timeline.cues.count == 3)
        #expect(timeline.cues.map(\.text) == (1...3).map { "Native French cue \($0)" })
        #expect(abs(timeline.cues[1].startTime - 4.1) < 0.000_01)
        #expect(abs(timeline.cues[1].endTime - 7.8) < 0.000_01)
        #expect(timeline.frame(at: 4.11)?.text == "Native French cue 2", "A +83ms remux shift would lose this cue.")
        #expect(timeline.frame(at: 7.81)?.text == nil)
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == originalChoice)

        let engine = VPPlayerEngine()
        engine.currentTime = 5.35
        engine.playbackRate = 1.5
        let oldSelection = engine.selectedSubtitleTrack
        let id = try engine.addEmbeddedTextCopy(timeline, session: session.subtitleCopyIdentity,
            track: track, name: "French", language: "fr")
        #expect(engine.selectedSubtitleTrack == oldSelection && engine.isEmbeddedTextCopy(id))
        #expect(engine.subtitleTracks.map(\.name) == ["French · Text Copy"])
        #expect(try engine.addEmbeddedTextCopy(timeline, session: session.subtitleCopyIdentity,
            track: track, name: "French", language: "fr") == id)
        engine.selectSubtitleTrack(id)
        #expect(engine.currentSubtitleText == "Native French cue 2")
        let source = try #require(engine.subtitleTranslationSource)
        let translated = source.cues.map {
            SubtitleParser.SubtitleCue(id: $0.id, startTime: $0.startTime, endTime: $0.endTime, text: "Offline translation \($0.id)")
        }
        let translatedID = try engine.installSubtitleTranslation(translated, from: source, language: .english)
        engine.selectSubtitleTrack(translatedID)
        #expect(engine.currentSubtitleText == "Offline translation 1")
        #expect(engine.currentTime == 5.35 && engine.playbackRate == 1.5 && !engine.isPlaying)

        let selected = try #require(engine.nativeLoadedSubtitleSnapshot)
        let (url, endpoint, choices) = try await session.loadedSubtitleEndpoint(sources: selected.sources,
            requiredID: translatedID, sourceTime: 5.35)
        defer { endpoint.stop() }
        let option = try #require(choices.first { $0.id == translatedID })
        let segment = url.deletingLastPathComponent().appendingPathComponent(NativeMediaLoopbackResource.subtitle(track: option.track, sequence: 5).path)
        let (vtt, response) = try await URLSession.shared.data(from: segment)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: vtt, as: UTF8.self).contains("Offline translation 1"))
        #expect(try await session.resource(.subtitle(track: track, sequence: 5)) == authoredBefore)
        #expect(origin.receivedRequests.contains { $0.lowercased().contains("\r\nrange: bytes=") })
        #expect(try Data(contentsOf: file) == raw)
        #expect(engine.removeLoadedSubtitleTrack(id) && engine.subtitleTracks.isEmpty)
        await session.shutdown()
        #expect(session.snapshot.stopped && session.snapshot.activeJobs == 0)
    }

    @Test func unsupportedAndRetiredSessionsDoNotProduceTextCopies() async throws {
        let source = try fixture("NativeMatroskaASSWithCover")
        let stream = Fixtures.stream(url: source.absoluteString, fileName: source.lastPathComponent)
        let session = try NativeMediaVODSession(stream: stream)
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 4.2)
        #expect(!session.canCopyEmbeddedText(track: 2))
        await #expect(throws: NativeMediaVODSession.Failure.unsupported) {
            _ = try await session.prepareEmbeddedTextCopy(track: 2)
        }
        await session.shutdown()
        #expect(!session.canCopyEmbeddedText(track: 2) && session.snapshot.activeJobs == 0)
    }

    @Test func webVTTDialogueCopiesWithoutChangingTheAuthoredRendition() async throws {
        let file = try fixture("NativeMediaWebMVP9Clock", extension: "webm")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true }) { _ in
            try NativeMediaFileReader(url: file)
        }
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 4.5)
        let track = try #require(session.authoredCaptionTrack(names: [], language: "fr"))
        let original = try await session.resource(.subtitle(track: track, sequence: 2))
        #expect(String(decoding: original, as: UTF8.self).contains("line:75%"))
        let timeline = try await session.prepareEmbeddedTextCopy(track: track)
        let text = try #require(timeline.frame(at: 4.5)?.text)
        #expect(text.contains("Français deuxième sous-titre") && text.contains("Français 3"))
        #expect(!text.contains("Narratrice") && !text.contains("<"))
        #expect(try await session.resource(.subtitle(track: track, sequence: 2)) == original)
        await session.shutdown()
        #expect(session.snapshot.activeJobs == 0)
    }

    @Test func interruptedExtractionCannotReturnAPartialTimeline() async throws {
        let file = try fixture("NativeMediaSeekableAVC")
        try await Task.detached {
            let reader = try NativeMediaFileReader(url: file)
            defer { reader.cancel() }
            let catalog = try NativeMatroskaCueCatalog.read(from: reader)
            var reads = 0
            #expect(throws: CancellationError.self) {
                _ = try catalog.textCopy(trackIndex: 3, from: reader) {
                    reads += 1
                    if reads == 2 { throw CancellationError() }
                }
            }
            #expect(reads == 2)
        }.value
    }

    @Test func copyUsesDialogueWithoutInterpretingEncodedTagsTwice() {
        #expect(SubtitleParser.plainTextFromCuePayload("<i>Dialogue</i> &amp;lt; line") == "Dialogue &lt; line")
        #expect(SubtitleParser.plainTextFromCuePayload("<v Narrator>Line") == "Line")
    }

    private func fixture(_ name: String, extension suffix: String = "mkv") throws -> URL {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: FixtureMarker.self).url(forResource: name, withExtension: suffix)
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/\(name).\(suffix)")
        try #require(FileManager.default.fileExists(atPath: url.path))
        return url
    }

    private final class FixtureMarker {}
}
