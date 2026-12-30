import Foundation
import Libavcodec
import Libavformat
import Libavutil

struct NativeMediaChapter: Equatable, Sendable {
    static let maximumCount = 256
    static let maximumTitleBytes = 256

    let id: Int
    let title: String
    let startTime: TimeInterval
    let endTime: TimeInterval

    var playerChapter: VPPlayerEngine.ChapterInfo {
        .init(id: id, title: title, startTime: startTime, endTime: endTime)
    }

    init?(index: Int, title: String?, start: Int64, end: Int64, numerator: Int32, denominator: Int32,
          duration: TimeInterval) {
        guard numerator > 0, denominator > 0, start >= 0, end > start, duration.isFinite, duration > 0 else { return nil }
        let scale = Double(numerator) / Double(denominator)
        let startTime = Double(start) * scale
        let endTime = min(duration, Double(end) * scale)
        guard startTime < endTime else { return nil }
        id = index
        self.title = PlayerMetadataTextPolicy.text(title, limit: Self.maximumTitleBytes) ?? "Chapter \(index + 1)"
        self.startTime = startTime
        self.endTime = endTime
    }
}

/// Owns one explicitly selected demuxer and its custom AVIO buffer. It is not a playback
/// session: publishing renditions/seek generations remains the session's job.
/// Context access is synchronous and exclusive on a non-main demux worker;
/// cancel only interrupts input and never frees a context still being used.
final class NativeMediaInput: @unchecked Sendable {
    enum Container: String, CaseIterable, Sendable {
        case matroska = "matroska,webm"
        case isoBaseMedia = "mov,mp4,m4a,3gp,3g2,mj2"
        case avi
        // VPStudio Player only (not the AVPlayer remux path). These clocks can
        // start far from zero or jump; NativeEnginePipeline normalises them.
        /// MPEG-TS, including Blu-ray M2TS (192-byte packets, detected by FFmpeg).
        case mpegts
        /// MPEG program streams (.mpg, .vob).
        case mpegps = "mpeg"
        /// Windows Media (.wmv, .asf).
        case asf
        case flv
        /// Ogg (.ogm, .ogv).
        case ogg
        /// RealMedia (.rm, .rmvb).
        case realMedia = "rm"
        /// An HLS playlist. Opened only with a `NativeHLSSource`, which reads
        /// every playlist, key and segment through VPStudio's readers.
        case hls

        /// Formats whose packets need start-time normalisation and keyframe-
        /// checked seeks in the native engine.
        var hasLooseTimeline: Bool { ![.matroska, .isoBaseMedia, .avi].contains(self) }
    }

    enum Failure: Error, Equatable {
        case invalidExecutor, concurrentAccess, cancelled, input
        case probeBudgetExceeded, unsupportedInput, ffmpeg(Int32)
        case streamDelivery(NativeStreamDeliveryIssue)
        case source(NativeSourceFailure)
    }

    /// What one search beside the film may read, asked before every read. One call into the demuxer can read a whole
    /// film: it only comes back with a packet of a track it was asked for, and there may be none left.
    final class ReadAllowance: @unchecked Sendable {
        /// What may still come in once nobody wants it: enough for the packet under way, so that the reader stays usable.
        static let grace = 1_024 * 1_024
        private let goOn: () -> Bool
        private let lock = NSLock()
        private var left: Int
        private var graceLeft = ReadAllowance.grace

        /// `goOn` may wait, and is asked on the thread that reads.
        init(atMost bytes: Int, while goOn: @escaping () -> Bool) { left = bytes; self.goOn = goOn }

        func admits() -> Bool {
            guard lock.withLock({ left > 0 }) else { return false }
            let isWanted = goOn()
            return lock.withLock {
                if isWanted { graceLeft = Self.grace }
                return graceLeft > 0
            }
        }

        func took(_ bytes: Int) { lock.withLock { left -= bytes; graceLeft -= bytes } }
    }

    private final class State: @unchecked Sendable {
        private(set) var reader: (any NativeMediaByteReader)?
        let lock = NSLock()
        var cancelled = false
        var cancellationForwarded = false
        var failure: Failure?
        var probing = true
        var probeBytes = 0
        var seekBytesRemaining: Int?
        /// Set and read only inside a worker's context loan.
        var allowance: ReadAllowance?
        init(reader: any NativeMediaByteReader) { self.reader = reader }

        func releaseReader() {
            let released = lock.withLock {
                defer { reader = nil }
                return reader
            }
            withExtendedLifetime(released) {}
        }

        func cancel() {
            lock.lock()
            cancelled = true
            failure = .cancelled
            let toCancel = cancellationForwarded ? nil : reader
            cancellationForwarded = true
            lock.unlock()
            toCancel?.cancel()
        }

        func abandonReadAhead() {
            let remote = lock.withLock { reader as? NativeMediaHTTPRangeReader }
            remote?.abandonReadAhead()
        }

        func setFilmInHand(_ seconds: @escaping @Sendable () -> TimeInterval?) {
            let remote = lock.withLock { reader as? NativeMediaHTTPRangeReader }
            try? remote?.setFilmInHand(seconds)
        }

        var hasFailed: Bool { lock.withLock { failure != nil } }

        func check() throws {
            lock.lock()
            let failure = failure
            lock.unlock()
            if case .source(let issue) = failure { throw issue }
            if let failure { throw failure }
        }

        func fail(_ value: Failure) -> Int32 {
            lock.lock()
            failure = failure ?? value
            if value == .cancelled { cancelled = true }
            let stopped = cancelled
            lock.unlock()
            return stopped ? -1_414_092_869 : -Int32(EIO)
        }

        func interrupted() -> Int32 {
            lock.lock()
            defer { lock.unlock() }
            return cancelled ? 1 : 0
        }

        func read(_ buffer: UnsafeMutablePointer<UInt8>?, count: Int32) -> Int32 {
            guard let buffer, count > 0 else { return -Int32(EINVAL) }
            do {
                try check()
                guard let reader else { return fail(.cancelled) }
                if let allowance, !allowance.admits() { return fail(.cancelled) }
                // Bound total demux-probe reads, including repeated range seeks.
                if probing && Int(count) > 8 * 1_024 * 1_024 - probeBytes { return fail(.probeBudgetExceeded) }
                if let remaining = seekBytesRemaining, Int(count) > remaining { return fail(.source(.rangeUnsupported)) }
                let amount = try reader.read(into: buffer, count: Int(count))
                guard amount >= 0, amount <= Int(count) else { return fail(.input) }
                if probing { probeBytes += amount }
                seekBytesRemaining? -= amount
                allowance?.took(amount)
                return amount == 0 ? -541_478_725 : Int32(amount)
            } catch NativeSourceFailure.cancelled {
                return fail(.cancelled)
            } catch let error as NativeSourceFailure {
                return fail(.source(error))
            } catch NativeMediaHTTPRangeReader.Failure.cancelled {
                return fail(.cancelled)
            } catch NativeMediaFileReader.Failure.cancelled {
                return fail(.cancelled)
            } catch let error as NativeMediaHTTPRangeReader.Failure {
                return fail(NativeStreamDeliveryIssue(error).map(Failure.streamDelivery) ?? .input)
            } catch {
                return fail(.input)
            }
        }

        func seek(_ offset: Int64, whence: Int32) -> Int64 {
            do {
                try check()
                guard let reader else { return Int64(fail(.cancelled)) }
                let origin = whence & ~AVSEEK_FORCE
                if origin == AVSEEK_SIZE { return try reader.size() }
                guard [SEEK_SET, SEEK_CUR, SEEK_END].contains(origin) else { return -Int64(EINVAL) }
                return try reader.seek(to: offset, relativeTo: origin)
            } catch NativeSourceFailure.invalidSeek {
                return -Int64(EINVAL)
            } catch NativeSourceFailure.cancelled {
                return Int64(fail(.cancelled))
            } catch let error as NativeSourceFailure {
                return Int64(fail(.source(error)))
            } catch NativeMediaHTTPRangeReader.Failure.invalidSeek {
                return -Int64(EINVAL)
            } catch NativeMediaFileReader.Failure.invalidSeek {
                return -Int64(EINVAL)
            } catch NativeMediaHTTPRangeReader.Failure.cancelled {
                return Int64(fail(.cancelled))
            } catch NativeMediaFileReader.Failure.cancelled {
                return Int64(fail(.cancelled))
            } catch let error as NativeMediaHTTPRangeReader.Failure {
                return Int64(fail(NativeStreamDeliveryIssue(error).map(Failure.streamDelivery) ?? .input))
            } catch {
                return Int64(fail(.input))
            }
        }
    }

    let container: Container
    private(set) var usesCodedAVIAspect = false
    private let state: State
    /// The bytes come from a server (a range reader or an HLS source), not a
    /// local file: read-ahead must stay modest, like any streaming player's.
    var readsFromNetwork: Bool { isBoundSource || hls != nil || state.reader is NativeMediaHTTPRangeReader }
    let isBoundSource: Bool
    let discTimeline: NativeDiscTimeline?
    let hasDiscDependentView: Bool
    // Release the lease only after the last context loan has unwound.
    private var sourceLease: (any NativeSourceInput)?
    /// Read only inside withSourceContext, under workerLock. A second
    /// transport cursor retains the same grant while it unwinds.
    var discSource: NativeDiscInput? { sourceLease as? NativeDiscInput }
    private let hls: NativeHLSSource?
    private let workerLock = NSLock()
    private var context: UnsafeMutablePointer<AVFormatContext>?
    private var io: UnsafeMutablePointer<AVIOContext>?

    init(reader: any NativeMediaByteReader, container: Container = .matroska, hls: NativeHLSSource? = nil,
         boundSource: (any NativeSourceInput)? = nil) throws {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        self.container = container
        isBoundSource = boundSource != nil
        discTimeline = (boundSource as? NativeDiscInput)?.timeline
        hasDiscDependentView = (boundSource as? NativeDiscInput)?.hasDependentView ?? false
        sourceLease = boundSource
        state = State(reader: reader)
        self.hls = container == .hls ? hls : nil
        guard let format = avformat_alloc_context() else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
        guard let buffer = av_malloc(32 * 1_024)?.assumingMemoryBound(to: UInt8.self) else {
            avformat_free_context(format)
            throw Failure.ffmpeg(-Int32(ENOMEM))
        }
        var ownedFormat: UnsafeMutablePointer<AVFormatContext>? = format
        var customIO: UnsafeMutablePointer<AVIOContext>?
        var options: OpaquePointer?
        var succeeded = false
        defer {
            av_dict_free(&options)
            if !succeeded {
                avformat_close_input(&ownedFormat)
                if let customIO { av_free(customIO.pointee.buffer) }
                avio_context_free(&customIO)
                state.cancel()
                self.hls?.cancel()
            }
        }
        let opaque = Unmanaged.passUnretained(state).toOpaque()
        customIO = avio_alloc_context(buffer, 32 * 1_024, 0, opaque, { opaque, buffer, count in
            guard let opaque else { return -Int32(EINVAL) }
            return Unmanaged<State>.fromOpaque(opaque).takeUnretainedValue().read(buffer, count: count)
        }, nil, { opaque, offset, whence in
            guard let opaque else { return -Int64(EINVAL) }
            return Unmanaged<State>.fromOpaque(opaque).takeUnretainedValue().seek(offset, whence: whence)
        })
        guard let customIO else { av_free(buffer); throw Failure.ffmpeg(-Int32(ENOMEM)) }
        customIO.pointee.seekable = AVIO_SEEKABLE_NORMAL
        format.pointee.pb = customIO
        format.pointee.flags |= AVFMT_FLAG_CUSTOM_IO
        format.pointee.probesize = 1_024 * 1_024
        format.pointee.max_analyze_duration = 2 * Int64(AV_TIME_BASE)
        format.pointee.max_probe_packets = 256
        format.pointee.max_streams = 32
        format.pointee.max_index_size = 1_024 * 1_024
        format.pointee.interrupt_callback = AVIOInterruptCB(callback: { opaque in
            guard let opaque else { return 1 }
            return Unmanaged<State>.fromOpaque(opaque).takeUnretainedValue().interrupted()
        }, opaque: opaque)
        guard let demuxer = av_find_input_format(container.rawValue) else { throw Failure.unsupportedInput }
        // No URL argument and no nested network/file protocols, even if the
        // input is malformed. Do not hand a remote URL to avformat_open_input.
        guard av_dict_set(&options, "protocol_whitelist", "", 0) >= 0 else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
        // HLS: the playlist's URL is the base for its relative entries. The
        // context already has its own pb (custom IO), so avformat never opens
        // it, and every other open goes to NativeHLSSource's io_open. Without
        // a source, FFmpeg's default io_open meets the empty whitelist above.
        var baseURL: String?
        if container == .hls, let hls = self.hls {
            hls.install(on: format)
            baseURL = hls.playlistURL.absoluteString
            // Connection reuse needs FFmpeg's own HTTP context. Extension
            // checks guard FFmpeg's own file/http opens, which never run here;
            // CDN segment URLs often have none.
            guard av_dict_set(&options, "http_persistent", "0", 0) >= 0,
                  av_dict_set(&options, "http_multiple", "0", 0) >= 0,
                  av_dict_set(&options, "extension_picky", "0", 0) >= 0 else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
        }
        if container == .isoBaseMedia {
            // MOV references must never open an external track outside this
            // validated reader, even if a future demuxer default changes.
            guard av_dict_set(&options, "enable_drefs", "0", 0) >= 0,
                  av_dict_set(&options, "use_absolute_path", "0", 0) >= 0,
                  // Keep the requested reference track's interleaved cursor;
                  // another track must not pull an earlier movie range back in.
                  av_dict_set(&options, "seek_streams_individually", "0", 0) >= 0 else { throw Failure.ffmpeg(-Int32(ENOMEM)) }
        }
        let opened = avformat_open_input(&ownedFormat, baseURL, demuxer, &options)
        try state.check()
        guard opened >= 0, let ownedFormat else { throw Failure.ffmpeg(opened) }
        let inspected = avformat_find_stream_info(ownedFormat, nil)
        try state.check()
        guard inspected >= 0 else { throw Failure.ffmpeg(inspected) }
        // Some of these demuxers "open" any bytes and find streams later;
        // nothing found means it isn't this format.
        if container.hasLooseTimeline, ownedFormat.pointee.nb_streams == 0 { throw Failure.ffmpeg(-1_094_995_529) }
        self.hls?.finishOpening()
        usesCodedAVIAspect = container == .avi && Self.adoptMissingAVIAspect(in: ownedFormat)
        state.probing = false
        self.context = ownedFormat
        self.io = customIO
        succeeded = true
    }

    /// AVI's optional vprp supplies AVStream's aspect. When absent, the
    /// MPEG-4 probe can still recover the explicitly coded pixel aspect.
    /// Use that same geometry for the source and every output generation;
    /// keep a nonempty container declaration for the decoder to check.
    private static func adoptMissingAVIAspect(in context: UnsafeMutablePointer<AVFormatContext>) -> Bool {
        let videos = (0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
            .filter { $0.pointee.codecpar?.pointee.codec_type == AVMEDIA_TYPE_VIDEO }
        guard videos.count == 1, let video = videos.first,
              video.pointee.sample_aspect_ratio.num == 0,
              video.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0,
              let parameters = video.pointee.codecpar?.pointee,
              NativeLegacyVideoFormat.usesVFWClock(parameters),
              parameters.profile == FF_PROFILE_MPEG4_SIMPLE, parameters.video_delay == 0,
              let extra = parameters.extradata, (12...65_536).contains(parameters.extradata_size)
        else { return false }
        let coded = parameters.sample_aspect_ratio
        guard (1...255).contains(coded.num), (1...255).contains(coded.den),
              NativeLegacyVideoFormat.mpeg4Visual.validatesConfiguration(
                Array(UnsafeBufferPointer(start: extra, count: Int(parameters.extradata_size)))[...])
        else { return false }
        video.pointee.sample_aspect_ratio = coded
        return true
    }

    deinit {
        cancel()
        releaseContext()
    }

    /// Wake a blocked read immediately. Waiting for FFmpeg to leave its
    /// context loan and closing any HLS children must not block the UI.
    func close() {
        cancel()
        DispatchQueue.global(qos: .utility).async { self.releaseContext() }
    }

    private func releaseContext() {
        workerLock.withLock {
            guard context != nil || io != nil else { return }
            avformat_close_input(&context)
            if let io { av_free(io.pointee.buffer) }
            avio_context_free(&io)
            if isBoundSource { state.releaseReader() }
            subtitleSide = nil
            sourceLease = nil
        }
    }

    func cancel() {
        state.cancel()
        hls?.cancel()
    }

    /// The next thing asked of this input is a seek: don't let it wait for a
    /// long read ahead of the old place. Any thread; nothing fails.
    func abandonReadAhead() { state.abandonReadAhead() }

    /// Lets a network reader keep its pieces to what comes before the film runs out. Off the main thread.
    func setFilmInHand(_ seconds: @escaping @Sendable () -> TimeInterval?) { state.setFilmInHand(seconds) }

    /// Another way into the same film, for lines a skip passed over. Set once, by whoever opened a network source.
    /// It keeps the source's grant, so closing this input lets go of it too.
    var subtitleSide: NativeSubtitleSideSource? {
        get { sideLock.withLock { side } }
        set { sideLock.withLock { side = newValue } }
    }
    private let sideLock = NSLock()
    private var side: NativeSubtitleSideSource?

    /// Nonblocking teardown observation: an active context loan is not closed.
    var hasReleasedContext: Bool {
        guard workerLock.try() else { return false }
        defer { workerLock.unlock() }
        return context == nil && io == nil
    }

    /// HLS child refusals so far (tests and diagnostics).
    var hlsRefusals: [NativeHLSSource.Refusal] { hls?.refusals ?? [] }

    /// Reads come over the network (an HTTP range reader, or HLS).
    var readsNetwork: Bool { readsFromNetwork }

    /// The source itself has failed, or was cancelled. Nothing clears this:
    /// every later use is refused before it reaches the reader.
    var sourceHasFailed: Bool { state.hasFailed }

    /// Used only inside a worker's context loan. Bound index lookup, not
    /// the timed subtitle preroll or ordinary high-bitrate playback.
    func boundedIndexSearch(_ search: () -> Bool) -> Bool {
        guard isBoundSource else { return search() }
        state.seekBytesRemaining = 8 * 1_024 * 1_024
        defer { state.seekBytesRemaining = nil }
        return search()
    }

    func refuseUnindexedSkip() {
        if isBoundSource { _ = state.fail(.source(.rangeUnsupported)) }
    }

    func withContext<T>(_ operation: (UnsafeMutablePointer<AVFormatContext>) throws -> T) throws -> T {
        try withSourceContext { context, _ in try operation(context) }
    }

    /// The same, reading no more than `allowance` lets it. Past that this input is cancelled for good, or a playlist
    /// would go on to try every segment that is left.
    func withContext<T>(reading allowance: ReadAllowance, _ operation: (UnsafeMutablePointer<AVFormatContext>) throws -> T) throws -> T {
        try withContext { context in
            state.allowance = allowance
            hls?.setAllowance(allowance) { [state] in state.cancel() }
            defer { state.allowance = nil; hls?.setAllowance(nil) {} }
            return try operation(context)
        }
    }

    /// Demuxed chapters use the source presentation clock, not the shifted
    /// fMP4 sample clock. Snapshot the inspected demuxer without new reads.
    func authoredChapters(duration: TimeInterval) throws -> [NativeMediaChapter] {
        try withContext { context in
            guard let entries = context.pointee.chapters else { return [] }
            let count = min(Int(context.pointee.nb_chapters), NativeMediaChapter.maximumCount)
            let chapters: [NativeMediaChapter] = (0..<count).compactMap { index in
                guard let chapter = entries[index]?.pointee else { return nil }
                let title = av_dict_get(chapter.metadata, "title", nil, 0)?.pointee.value.map { value in
                    let count = strnlen(value, NativeMediaChapter.maximumTitleBytes)
                    return String(decoding: UnsafeRawBufferPointer(start: value, count: count), as: UTF8.self)
                }
                return NativeMediaChapter(index: index, title: title, start: chapter.start, end: chapter.end,
                    numerator: chapter.time_base.num, denominator: chapter.time_base.den, duration: duration)
            }.sorted {
                $0.startTime == $1.startTime ? $0.id < $1.id : $0.startTime < $1.startTime
            }
            var starts = Set<TimeInterval>()
            return chapters.filter { starts.insert($0.startTime).inserted }
        }
    }

    /// Read a complete inventory for opening a bookmarked episode on a
    /// shared local file. Display chapters may be truncated or coalesced;
    /// neither is safe as evidence for a different episode's start.
    func completeEpisodeChapters() throws -> (duration: TimeInterval, chapters: [VPPlayerEngine.ChapterInfo])? {
        try withContext { context in
            let format = context.pointee
            let count = Int(format.nb_chapters)
            let duration = Double(format.duration) / Double(AV_TIME_BASE)
            guard duration.isFinite, duration > 0, (1...NativeMediaChapter.maximumCount).contains(count),
                  let entries = format.chapters else { return nil }
            var starts = Set<TimeInterval>()
            var chapters: [VPPlayerEngine.ChapterInfo] = []
            chapters.reserveCapacity(count)
            for index in 0..<count {
                try Task.checkCancellation()
                guard let chapter = entries[index]?.pointee, chapter.time_base.num > 0, chapter.time_base.den > 0,
                      chapter.start >= 0, chapter.end > chapter.start else { return nil }
                let scale = Double(chapter.time_base.num) / Double(chapter.time_base.den)
                let start = Double(chapter.start) * scale
                let end = Double(chapter.end) * scale
                guard start.isFinite, end.isFinite, start < end, start < duration,
                      starts.insert(start).inserted else { return nil }
                var title = ""
                if let value = av_dict_get(chapter.metadata, "title", nil, 0)?.pointee.value {
                    let limit = NativeMediaChapter.maximumTitleBytes
                    let size = strnlen(value, limit + 1)
                    guard size <= limit, let decoded = String(
                        bytes: UnsafeRawBufferPointer(start: value, count: size), encoding: .utf8) else { return nil }
                    title = decoded
                }
                chapters.append(.init(id: index, title: title, startTime: start, endTime: end))
            }
            return (duration, chapters)
        }
    }

    /// Metadata reads share the demux worker, not its AVIO buffer. They must
    /// restore the reader cursor before returning so buffered demux can resume.
    func withSourceContext<T>(_ operation: (UnsafeMutablePointer<AVFormatContext>, any NativeMediaByteReader) throws -> T) throws -> T {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        guard workerLock.try() else { throw Failure.concurrentAccess }
        defer { workerLock.unlock() }
        try state.check()
        guard let context, let reader = state.reader else { throw Failure.input }
        do {
            let result = try operation(context, reader)
            try state.check()
            return result
        } catch {
            try state.check()
            throw error
        }
    }
}
