import Foundation
import Testing
@testable import VPStudio

/// Batch 53c (P13): Translate for VPStudio Player's embedded text tracks.
/// The whole track is read through the Matroska index (SRT and ASS here),
/// counted before any wait, and sent through a stand-in translator. Silent
/// generated fixtures (one adds a placeholder font attachment): video only, no
/// provider contact.
@Suite("Embedded text translation")
struct NativeEmbeddedTextTranslationTests {
    private static let fixture = "NativeTranslateTextTracksSilent.mkv"

    /// The tracks as VPStudio Player holds them: the session the player uses
    /// opens the file, and Subtitle Tools passes its track and stream.
    @MainActor
    private func playerTracks(_ fixture: String = NativeEmbeddedTextTranslationTests.fixture) async throws -> (session: VPPlaybackSession, stream: StreamInfo,
                                                                         srt: NativeSubtitleTrack, ass: NativeSubtitleTrack) {
        let stream = StreamInfo.nativeLocal(try NativeEngineFixtures.url(fixture))
        let session = VPPlaybackSession(muted: true)
        session.prepare(.init(stream: stream))
        let loaded = await NativeEngineFixtures.wait(10) { session.subtitles.tracks.count == 2 }
        try #require(loaded, "the player lists both text tracks")
        let tracks = session.subtitles.tracks.compactMap { $0 as? NativeSubtitleTrack }
        return (session, stream, try #require(tracks.first { $0.codecName == "subrip" }),
                try #require(tracks.first { $0.codecName == "ass" }))
    }

    /// P13 on candidate 74: every track was refused as "not indexed". The copy
    /// looked tracks up by FFmpeg's stream `id`, which FFmpeg leaves at 0 for
    /// Matroska. The old tests passed a number read from the index itself.
    @MainActor @Test func thePlayersOwnTracksAreCountedThenCopiedWhole() async throws {
        let (session, stream, srt, ass) = try await playerTracks()
        defer { session.shutdown() }
        #expect(srt.trackStreamCount == 3 && ass.trackStreamCount == 3)

        let english = try await NativeEmbeddedTextCopySource.prepare(for: srt, stream: stream)
        #expect(english.lineCount == 3, "the count is known before the copy")
        #expect(PlayerNativeTextTranslationCopy.readyLine(lines: english.lineCount)
                == "About 3 lines will be sent to the translator you choose. The translation is plain text.")
        let cues = try await english.copy().cues
        #expect(cues.map(\.text) == ["Hello there.", "Another speaker.", "Goodbye, friend."])
        #expect(abs(cues[0].startTime - 0.5) < 0.01 && abs(cues[0].endTime - 1.2) < 0.01)
        #expect(abs(cues[2].startTime - 2.6) < 0.01)

        let french = try await NativeEmbeddedTextCopySource.prepare(for: ass, stream: stream)
        #expect(french.lineCount == 3)
        let lines = try await french.copy().cues
        #expect(lines.count == 3)
        for cue in lines {
            #expect(!cue.text.contains("{") && !cue.text.contains("\\"), "\(cue.text)")
        }
        #expect(lines[0].text == "Bonjour à tous.")
        #expect(lines[1].text.replacingOccurrences(of: "\n", with: " ") == "Un autre locuteur.")
        #expect(abs(lines[1].startTime - 1.5) < 0.01)

        // Through the translation pipeline with a stand-in translator.
        struct Reply: Encodable { let lines: [SubtitleTranslationPolicy.Line] }
        let translated = try await SubtitleTranslationService.translate(lines, language: .english) { batch, _ in
            String(decoding: try JSONEncoder().encode(Reply(lines: batch.lines.map { .init(id: $0.id, text: "EN: \($0.text)") })),
                   as: UTF8.self)
        }
        #expect(translated.map(\.text).first == "EN: Bonjour à tous.")
        #expect(translated.map(\.startTime) == lines.map(\.startTime), "timing is kept")
    }

    /// ASS releases usually carry their fonts as attachments, which FFmpeg
    /// adds as streams after the tracks. Same file plus a placeholder font.
    @MainActor @Test func aFontAttachmentDoesNotHideTheTracks() async throws {
        let (session, stream, srt, ass) = try await playerTracks("NativeTranslateTextTracksFontAttachedSilent.mkv")
        defer { session.shutdown() }
        #expect(srt.trackStreamCount == 3, "the attachment is not a track")
        #expect(try await NativeEmbeddedTextCopySource.prepare(for: ass, stream: stream).lineCount == 3)
        let english = try await NativeEmbeddedTextCopySource.prepare(for: srt, stream: stream)
        #expect(try await english.copy().cues.map(\.text).last == "Goodbye, friend.")
    }

    /// FFmpeg makes one stream per TrackEntry, in order; the copy uses that
    /// only when FFmpeg kept every track and the codec agrees.
    @Test func aStreamIndexNamesATrackOnlyWhenEveryTrackWasKept() async throws {
        let url = try NativeEngineFixtures.url(Self.fixture)
        let catalog = try await Task.detached { try NativeMatroskaCueCatalog.read(from: NativeMediaFileReader(url: url)) }.value
        #expect(catalog.tracks.count == 3)
        #expect(catalog.textTrackIndex(streamIndex: 1, codec: "subrip", trackStreamCount: 3) == 1)
        #expect(catalog.textTrackIndex(streamIndex: 2, codec: "ass", trackStreamCount: 3) == 2)
        #expect(catalog.textTrackIndex(streamIndex: 2, codec: "subrip", trackStreamCount: 3) == nil, "codec disagrees")
        #expect(catalog.textTrackIndex(streamIndex: 0, codec: "h264", trackStreamCount: 3) == nil, "not a text track")
        #expect(catalog.textTrackIndex(streamIndex: 1, codec: "subrip", trackStreamCount: 2) == nil, "FFmpeg skipped a track")
        #expect(catalog.textTrackIndex(streamIndex: 9, codec: "subrip", trackStreamCount: 3) == nil)
    }

    @Test func aTrackWithoutIndexedLinesSaysWhy() async throws {
        let url = try NativeEngineFixtures.url(Self.fixture)
        await #expect(throws: NativeEmbeddedTextCopySource.Failure.notIndexed) {
            _ = try await NativeEmbeddedTextCopySource.prepare(
                stream: Fixtures.stream(url: url.absoluteString, fileName: Self.fixture),
                streamIndex: 9, codec: "subrip", trackStreamCount: 3)
        }
        #expect(PlayerNativeTextTranslationCopy.failure(NativeEmbeddedTextCopySource.Failure.notIndexed)
                == "This file’s subtitles aren’t indexed, so this track can’t be read ahead for translation.")
    }

    @Test func privacyModeAndBitmapTracksRefuseWithAReason() {
        #expect(PlayerNativeTextTranslationCopy.refusal(PlayerNetworkAccess(scope: .standard, mode: .offline))
                == NetworkModePolicy.refusalMessage(for: .offline))
        #expect(PlayerNativeTextTranslationCopy.refusal(PlayerNetworkAccess(scope: .standard, mode: .fullLocal))
                == NetworkModePolicy.refusalMessage(for: .fullLocal))
        #expect(!PlayerNetworkAccess(scope: .standard, mode: .offline).canTranslate)
        #expect(!PlayerNetworkAccess(scope: .standard, mode: .fullLocal).canTranslate)
        #expect(PlayerNativeTextTranslationCopy.bitmapReason().hasPrefix("This track is pictures of text"))
    }
}
