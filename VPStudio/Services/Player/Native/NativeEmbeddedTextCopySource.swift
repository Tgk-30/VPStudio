import Foundation

/// Translate for VPStudio Player's embedded text tracks (batch 53c). The
/// player only holds the cues it has decoded so far, a few seconds ahead of
/// the clock. This reads the Matroska index once, says how many lines the
/// track has, and copies that track's text (SRT, WebVTT, ASS/SSA) through the
/// same reader into a timeline the translation page can send. The reader is
/// the streaming one, so privacy mode's gate applies to it as to playback.
final class NativeEmbeddedTextCopySource: @unchecked Sendable {
    enum Failure: Error, Equatable {
        /// The track has no indexed lines (not Matroska, or no index for it).
        case notIndexed
    }

    typealias OpenReader = @Sendable (StreamInfo) throws -> any NativeMediaByteReader

    /// What a copy would send: the indexed lines of this track.
    let lineCount: Int
    private let reader: any NativeMediaByteReader
    private let catalog: NativeMatroskaCueCatalog
    private let trackIndex: Int32

    private init(reader: any NativeMediaByteReader, catalog: NativeMatroskaCueCatalog, trackIndex: Int32, lineCount: Int) {
        self.reader = reader; self.catalog = catalog; self.trackIndex = trackIndex; self.lineCount = lineCount
    }

    deinit { reader.cancel() }

    /// The playing session's track, as Subtitle Tools passes it: `stream` is
    /// the one the session opened.
    @MainActor
    static func prepare(for track: NativeSubtitleTrack, stream: StreamInfo,
                        open: @escaping OpenReader = NativeEmbeddedTextCopySource.openReader) async throws -> NativeEmbeddedTextCopySource {
        guard let count = track.trackStreamCount, !track.isImageSubtitle else { throw Failure.notIndexed }
        return try await prepare(stream: stream, streamIndex: track.trackID, codec: track.codecName,
                                 trackStreamCount: count, open: open)
    }

    /// Reads the index only (no subtitle text yet), off the main thread.
    static func prepare(stream: StreamInfo, streamIndex: Int32, codec: String, trackStreamCount: Int,
                        open: @escaping OpenReader = NativeEmbeddedTextCopySource.openReader) async throws -> NativeEmbeddedTextCopySource {
        let work = Task.detached(priority: .userInitiated) { () throws -> NativeEmbeddedTextCopySource in
            let reader = try open(stream)
            do {
                let catalog = try NativeMatroskaCueCatalog.read(from: reader)
                guard let index = catalog.textTrackIndex(streamIndex: streamIndex, codec: codec,
                                                         trackStreamCount: trackStreamCount) else { throw Failure.notIndexed }
                let count = catalog.indexedCueCount(trackIndex: index)
                guard count > 0 else { throw Failure.notIndexed }
                return NativeEmbeddedTextCopySource(reader: reader, catalog: catalog, trackIndex: index, lineCount: count)
            } catch {
                reader.cancel()
                throw error
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Copies the track's lines with their timing; text only.
    func copy() async throws -> SubtitleCueTimeline {
        let reader = reader, catalog = catalog, trackIndex = trackIndex
        let work = Task.detached(priority: .userInitiated) { () throws -> SubtitleCueTimeline in
            try catalog.textCopy(trackIndex: trackIndex, from: reader, checkCancellation: { try Task.checkCancellation() })
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: {
            work.cancel()
            reader.cancel()
        }
    }

    /// The same source the engine opened: a bound source (a download or an
    /// imported file) before its URL, which can be a placeholder.
    static func openReader(_ stream: StreamInfo) throws -> any NativeMediaByteReader {
        if let source = stream.sourceInput { return try source.makeReader() }
        guard !StreamInfo.isSourcePlaceholder(stream.streamURL) else { throw NativeSourceFailure.blocked }
        return stream.streamURL.isFileURL
            ? try NativeMediaFileReader(url: stream.streamURL)
            : try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 32 * 1_024)
    }
}

/// What Subtitle Tools says about translating VPStudio Player's embedded track.
enum PlayerNativeTextTranslationCopy {
    static func bitmapReason() -> String {
        "This track is pictures of text, so its words can’t be read for translation. Choose a text subtitle track (such as SRT or ASS) to translate."
    }

    /// Offline and Full Local refuse with the gate’s own wording.
    static func refusal(_ access: PlayerNetworkAccess) -> String {
        NetworkModePolicy.allows(.ai, mode: access.mode, host: nil)
            ? "Translation isn’t available for this playback."
            : NetworkModePolicy.refusalMessage(for: access.mode)
    }

    static func readyLine(lines: Int) -> String {
        "About \(lines) lines will be sent to the translator you choose. The translation is plain text."
    }

    static func copyingTitle(lines: Int) -> String { "Reading about \(lines) lines…" }

    static func failure(_ error: Error) -> String {
        if (error as? NativeEmbeddedTextCopySource.Failure) == .notIndexed {
            return "This file’s subtitles aren’t indexed, so this track can’t be read ahead for translation."
        }
        if let translation = error as? SubtitleTranslationError { return translation.localizedDescription }
        return IndexerLogSanitizer.displayMessage(for: error)
    }
}
