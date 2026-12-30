import Foundation
import Libavformat

/// Opens the byte source for a stream: a local file, or the HTTP range reader
/// (which honours Privacy mode and the stream-URL safety policy).
enum NativeEngineSource {
    enum Failure: Error, Equatable { case unsupportedContainer }

    /// Debrid CDN URLs have no extension, so the provider's file name decides.
    static func container(for stream: StreamInfo) -> NativeMediaInput.Container? {
        let names = stream.sourceInput != nil ? [stream.fileName] : [stream.fileName, stream.streamURL.lastPathComponent]
        for name in names {
            switch (name as NSString).pathExtension.lowercased() {
            case "mkv", "webm", "mk3d": return .matroska
            case "mp4", "m4v", "mov", "3gp": return .isoBaseMedia
            case "avi", "divx": return .avi
            case "ts", "m2ts", "mts", "m2t", "tp", "trp", "tsv": return .mpegts
            case "mpg", "mpeg", "vob", "m2p", "ps", "mpe": return .mpegps
            case "wmv", "asf": return .asf
            case "flv": return .flv
            case "ogm", "ogv", "ogg": return .ogg
            case "rm", "rmvb": return .realMedia
            case "m3u8", "m3u": return .hls
            default: continue
            }
        }
        return nil
    }

    /// Must be called off the main thread. Unknown containers are probed in
    /// the order debrid libraries most often hold them. A Matroska file with no
    /// (or an unlisted) seek index gets one rebuilt from its clusters, so seeking
    /// a remote file never means reading it from the start.
    /// Tried in order when neither the name nor the first bytes identify the
    /// file: the families debrid libraries most often hold.
    static let probeOrder: [NativeMediaInput.Container] = [.matroska, .isoBaseMedia, .avi]
    /// Range size for VPStudio Player's network reads: 4 MB keeps a 10 Mbps
    /// film to about one request every 3 s, where 1 MB meant several a second.
    static let networkChunkBytes = 4 * 1_024 * 1_024

    /// The first piece after an opening or a seek. A whole 4 MB one kept the
    /// viewer waiting 11 s on a 3 Mbps link before a byte of it could be used.
    static let openingPieceBytes = 256 * 1_024

    /// A single opening worker moves from sniffing to the index and then the
    /// demuxer. Cancellation must reach whichever blocking read it owns now.
    private final class Opening: @unchecked Sendable {
        private let lock = NSLock()
        private var interrupt: (@Sendable () -> Void)?

        func watch(_ reader: any NativeMediaByteReader, hls: NativeHLSSource? = nil) throws {
            lock.withLock { interrupt = { reader.cancel(); hls?.cancel() } }
            // Cancellation may have won the race with installing the reader.
            try Task.checkCancellation()
        }

        func cancel() {
            let action = lock.withLock { interrupt }
            action?()
        }
    }

    /// Cancel and await this task's result before replacing a one-connection
    /// source. The task does not finish until the open worker has unwound.
    static func openTask(_ stream: StreamInfo, configuration: URLSessionConfiguration = .ephemeral) -> Task<NativeMediaInput, Error> {
        Task.detached(priority: .userInitiated) {
            let opening = Opening()
            return try await withTaskCancellationHandler {
                do {
                    let input = try open(stream, networkChunkBytes: networkChunkBytes, configuration: configuration, opening: opening)
                    try Task.checkCancellation()
                    return input
                } catch {
                    try Task.checkCancellation()
                    throw error
                }
            } onCancel: {
                opening.cancel()
            }
        }
    }

    /// - Parameter networkChunkBytes: the range size for network reads (tests
    ///   use small ranges so a few-megabyte fixture spans many requests).
    static func open(_ stream: StreamInfo, networkChunkBytes: Int = NativeEngineSource.networkChunkBytes) throws -> NativeMediaInput {
        try open(stream, networkChunkBytes: networkChunkBytes, configuration: .ephemeral, opening: nil)
    }

    private static func openBound(_ source: any NativeSourceInput, stream: StreamInfo,
                                  opening: Opening?) throws -> NativeMediaInput {
        // Never give a placeholder or a referenced playlist child to a URL
        // loader. One sniff (only if necessary), then one pinned cursor.
        let container: NativeMediaInput.Container?
        if let known = Self.container(for: stream) {
            container = known
        } else {
            let probe = try source.makeReader()
            try opening?.watch(probe)
            container = try sniff(probe)
        }
        guard let container else { throw Failure.unsupportedContainer }
        guard container != .hls else { throw NativeSourceFailure.blocked }
        try Task.checkCancellation()
        let reader = try source.makeReader()
        try opening?.watch(reader)
        do {
            try Task.checkCancellation()
            if let expected = stream.sizeBytes, expected > 0, try reader.size() != expected {
                throw NativeSourceFailure.changed
            }
            let input = try NativeMediaInput(reader: reader, container: container, boundSource: source)
            // Its cursors are independent. A disc's lines are pictures in the transport itself.
            @Sendable func cursor(_ watch: NativeSubtitleSideSource.Watch) throws -> any NativeMediaByteReader {
                let reader = try source.makeReader()
                watch { reader.cancel() }
                return reader
            }
            input.subtitleSide = NativeSubtitleSideSource(index: nil, lines: cursor) { watch in
                try NativeMediaInput(reader: cursor(watch), container: container, boundSource: source)
            }
            return input
        } catch {
            reader.cancel()
            throw error
        }
    }

    private static func open(_ stream: StreamInfo, networkChunkBytes: Int, configuration: URLSessionConfiguration,
                             opening: Opening?) throws -> NativeMediaInput {
        try Task.checkCancellation()
        if let source = stream.sourceInput {
            do { return try openBound(source, stream: stream, opening: opening) }
            catch NativeSourceFailure.cancelled { throw NativeMediaInput.Failure.cancelled }
        }
        guard !StreamInfo.isSourcePlaceholder(stream.streamURL) else { throw NativeSourceFailure.blocked }
        let delivery = stream.streamURL.isFileURL ? nil : NativeOpeningDelivery()
        // One small read decides an unnamed file, instead of a connection per demuxer.
        let detected = container(for: stream) ?? (try? sniff(stream, configuration: configuration, opening: opening, delivery: delivery))
        let candidates = detected.map { [$0] } ?? probeOrder
        var lastError: Error = Failure.unsupportedContainer
        for container in candidates {
            try Task.checkCancellation()
            // One line per open: a provider that allows one connection per
            // link (TorBox) starves if a start opens the file twice.
            PlaybackTrace.emit("native source open container=\(container) remote=\(!stream.streamURL.isFileURL)")
            do {
                // Both readers share one pin, so the recovered index can only
                // be used against the exact same representation of the file.
                let httpPin = NativeMediaHTTPRangeReader.RepresentationPin()
                let filePin = NativeMediaFileReader.RepresentationPin()
                func reader(hls: NativeHLSSource? = nil) throws -> any NativeMediaByteReader {
                    try Task.checkCancellation()
                    let reader: any NativeMediaByteReader = stream.streamURL.isFileURL
                        ? try NativeMediaFileReader(url: stream.streamURL, representationPin: filePin)
                        : try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: networkChunkBytes,
                                                         openingPieceBytes: min(openingPieceBytes, networkChunkBytes),
                                                         configuration: configuration, representationPin: httpPin, delivery: delivery)
                    try opening?.watch(reader, hls: hls)
                    return reader
                }
                if container == .hls {
                    // Playlist, keys and segments all go through NativeHLSSource.
                    let hls = NativeHLSSource(playlist: stream)
                    let input = try NativeMediaInput(reader: reader(hls: hls), container: .hls, hls: hls)
                    if !stream.streamURL.isFileURL { input.subtitleSide = side(ofPlaylist: stream, configuration: configuration) }
                    return input
                }
                var catalog: NativeMatroskaCueCatalog?
                if container == .matroska {
                    catalog = try? NativeMatroskaCueCatalog.read(from: reader())
                }
                let demux = try reader()
                let input = if let catalog, catalog.indexOrigin != .authored, catalog.ownsRecoveredIndex(for: demux) {
                    try NativeMediaInput.openingVOD(reader: demux, container: container, matroska: catalog)
                } else {
                    try NativeMediaInput(reader: demux, container: container)
                }
                input.subtitleSide = stream.streamURL.isFileURL
                    ? side(ofFile: stream.streamURL, pin: filePin, container, index: catalog)
                    : side(of: demux, container, index: catalog)
                return input
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        throw lastError
    }

    /// Another way into a remote film. It shares the film's connection and pin, so it reads the same bytes of the same
    /// file, one request at a time with it, and lets the film's own requests go first.
    private static func side(of film: any NativeMediaByteReader, _ container: NativeMediaInput.Container,
                             index: NativeMatroskaCueCatalog?) -> NativeSubtitleSideSource? {
        guard let film = film as? NativeMediaHTTPRangeReader else { return nil }
        @Sendable func reader(chunk: Int, _ watch: NativeSubtitleSideSource.Watch) throws -> any NativeMediaByteReader {
            let reader = try NativeMediaHTTPRangeReader(beside: film, chunkBytes: chunk, openingPieceBytes: min(openingPieceBytes, chunk))
            watch { reader.cancel() }
            return reader
        }
        return NativeSubtitleSideSource(index: index, lines: { try reader(chunk: 32 * 1_024, $0) }) { watch in
            let cursor = try reader(chunk: 1_024 * 1_024, watch)
            if let index, index.indexOrigin != .authored, index.ownsRecoveredIndex(for: cursor) {
                return try NativeMediaInput.openingVOD(reader: cursor, container: container, matroska: index)
            }
            return try NativeMediaInput(reader: cursor, container: container)
        }
    }

    /// Another way into a file on this device, the same file as the film's own reader has.
    private static func side(ofFile url: URL, pin: NativeMediaFileReader.RepresentationPin, _ container: NativeMediaInput.Container,
                             index: NativeMatroskaCueCatalog?) -> NativeSubtitleSideSource {
        @Sendable func reader(_ watch: NativeSubtitleSideSource.Watch) throws -> any NativeMediaByteReader {
            let reader = try NativeMediaFileReader(url: url, representationPin: pin)
            watch { reader.cancel() }
            return reader
        }
        return NativeSubtitleSideSource(index: index, lines: reader) { watch in
            let cursor = try reader(watch)
            if let index, index.indexOrigin != .authored, index.ownsRecoveredIndex(for: cursor) {
                return try NativeMediaInput.openingVOD(reader: cursor, container: container, matroska: index)
            }
            return try NativeMediaInput(reader: cursor, container: container)
        }
    }

    /// A playlist's segments each have a reader of their own, so nothing is shared but the address.
    private static func side(ofPlaylist stream: StreamInfo, configuration: URLSessionConfiguration) -> NativeSubtitleSideSource {
        @Sendable func reader(_ watch: NativeSubtitleSideSource.Watch) throws -> any NativeMediaByteReader {
            let reader = try NativeMediaHTTPRangeReader(stream: stream, configuration: configuration, representationPin: .init())
            watch { reader.cancel() }
            return reader
        }
        return NativeSubtitleSideSource(index: nil, lines: reader) { watch in
            let hls = NativeHLSSource(playlist: stream)
            watch { hls.cancel() }
            return try NativeMediaInput(reader: reader(watch), container: .hls, hls: hls)
        }
    }

    /// The container FFmpeg's content probe sees in the first 64 kB, if it's
    /// one VPStudio Player opens (an HLS playlist is recognised by #EXTM3U).
    private static func sniff(_ stream: StreamInfo, configuration: URLSessionConfiguration, opening: Opening?,
                              delivery: NativeOpeningDelivery?) throws -> NativeMediaInput.Container? {
        let reader: any NativeMediaByteReader = stream.streamURL.isFileURL
            ? try NativeMediaFileReader(url: stream.streamURL)
            : try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 65_536, configuration: configuration, delivery: delivery)
        try opening?.watch(reader)
        return try sniff(reader)
    }

    private static func sniff(_ reader: any NativeMediaByteReader) throws -> NativeMediaInput.Container? {
        defer { reader.cancel() }
        let size = 65_536
        var bytes = [UInt8](repeating: 0, count: size + Int(AVPROBE_PADDING_SIZE))
        var filled = 0
        while filled < size {
            let amount = try bytes.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress! + filled, count: size - filled) }
            guard (0...(size - filled)).contains(amount) else { throw NativeSourceFailure.blocked }
            guard amount > 0 else { break }
            filled += amount
        }
        return container(probing: Array(bytes[0..<filled]))
    }

    static func container(probing data: [UInt8]) -> NativeMediaInput.Container? {
        if data.starts(with: Array("#EXTM3U".utf8)) { return .hls }
        guard data.count >= 16 else { return nil }
        var padded = data + [UInt8](repeating: 0, count: Int(AVPROBE_PADDING_SIZE))
        let name: String? = padded.withUnsafeMutableBufferPointer { buffer in
            "".withCString { empty in
                var probe = AVProbeData(filename: empty, buf: buffer.baseAddress, buf_size: Int32(data.count), mime_type: nil)
                var score: Int32 = 0
                return av_probe_input_format3(&probe, 1, &score).flatMap { $0.pointee.name.map { String(cString: $0) } }
            }
        }
        guard let name else { return nil }
        // Only demuxers VPStudio Player owns; anything else (concat scripts, images…) is refused.
        return NativeMediaInput.Container.allCases.first { container in
            container != .hls && container.rawValue.split(separator: ",").contains { name.split(separator: ",").contains($0) }
        }
    }
}
