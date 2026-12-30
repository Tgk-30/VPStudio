import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Indexed AVI (classic idx1 or bounded OpenDML frame indexes). The index is read by range; the
/// compressed pictures and audio are validated as their intervals are used.
struct NativeAVICueCatalog: Sendable {
    enum Failure: Error { case unsupported, invalidIndex }

    private static let pcmWidths = [8, 16, 24]
    private static let maximumIndexBytes = 8 * 1_024 * 1_024
    private static let maximumEntries = maximumIndexBytes / 16
    private static let maximumRIFFParts = 64

    private struct IndexedChunk: Equatable {
        let start: Int64
        let length: Int64
        let tag: UInt32
        let keyframe: Bool

        var end: Int64 { start + 8 + length + length % 2 }
        var track: Int? {
            guard tag & 0xff == 48, (48..<56).contains((tag >> 8) & 0xff) else { return nil }
            return Int((tag >> 8) & 0xff) - 48
        }
    }

    private struct MovieList {
        let body: Int64 // Address of 'movi', before the first media chunk.
        let end: Int64
        var firstMedia: Int64 { body + 4 }
    }

    private struct StreamHeaders {
        let tracks: [Track]
        let videoIndex: Int
        let firstRIFFVideoFrames: UInt32
        let totalVideoFrames: UInt32?
        let superIndexes: [Range<Int>?]
    }

    static func supportsPCMSource(_ format: NativePCMSourceFormat) -> Bool {
        format.kind == .pcmLittleEndian && pcmWidths.contains(format.bits)
    }

    enum Format: Sendable {
        case video(tag: UInt32, width: Int32, height: Int32, configuration: Data?)
        case pcm(channels: Int32, blockAlign: Int32, bits: Int)
        case mp3(channels: Int32, sampleRate: Int32, frameBytes: ClosedRange<Int64>, waveExtension: Data)
    }
    struct Track: Sendable {
        let format: Format
        let scale: UInt32
        let rate: UInt32
        let samples: UInt32
        var tick: Double { Double(scale) / Double(rate) }
        var duration: Double { Double(samples) * tick }

        func matches(_ stream: AVStream) throws -> Bool {
            guard let parameters = stream.codecpar?.pointee,
                  stream.start_time == 0, stream.disposition & AV_DISPOSITION_ATTACHED_PIC == 0,
                  stream.time_base.num > 0, stream.time_base.den > 0,
                  Int64(stream.time_base.num) * Int64(rate) == Int64(stream.time_base.den) * Int64(scale) else { return false }
            switch format {
            case let .video(tag, width, height, configuration):
                guard parameters.codec_type == AVMEDIA_TYPE_VIDEO && parameters.codec_tag == tag
                    && stream.duration == Int64(samples) && stream.avg_frame_rate.num > 0 && stream.avg_frame_rate.den > 0
                    && Int64(stream.avg_frame_rate.num) * Int64(scale) == Int64(stream.avg_frame_rate.den) * Int64(rate)
                    && parameters.width == width && parameters.height == height
                    && NativeLegacyVideoFormat.usesVFWClock(parameters)
                    && parameters.profile == FF_PROFILE_MPEG4_SIMPLE && parameters.video_delay == 0 else { return false }
                guard let configuration else { return true }
                guard parameters.extradata_size == configuration.count, let extra = parameters.extradata else { return false }
                return Data(bytes: extra, count: configuration.count) == configuration
            case let .pcm(channels, blockAlign, bits):
                guard let pcm = NativePCMSourceFormat.format(for: parameters.codec_id),
                      NativeAVICueCatalog.supportsPCMSource(pcm), pcm.bits == bits else { return false }
                let frameBytes = try pcm.frameBytes(for: parameters)
                return parameters.codec_type == AVMEDIA_TYPE_AUDIO && parameters.codec_tag == 1
                    && parameters.sample_rate == Int32(rate) && parameters.ch_layout.nb_channels == channels
                    && parameters.block_align == blockAlign
                    && frameBytes == Int(blockAlign)
            case let .mp3(channels, rate, _, waveExtension):
                guard parameters.extradata_size == waveExtension.count, let extra = parameters.extradata else { return false }
                return parameters.codec_type == AVMEDIA_TYPE_AUDIO && parameters.codec_id == AV_CODEC_ID_MP3
                    && parameters.codec_tag == 0x55 && parameters.sample_rate == rate
                    && parameters.ch_layout.nb_channels == channels && stream.duration == Int64(samples)
                    && Data(bytes: extra, count: waveExtension.count) == waveExtension
            }
        }
    }
    let tracks: [Track]
    let videoIndex: Int32
    let boundaries: [Double]
    private let byteBoundaries: [Int64]
    private let heldPictureTicks: Set<Int64>
    var duration: Double { boundaries.last! }
    var frameDuration: Double { tracks[Int(videoIndex)].tick }

    /// Bound source read-ahead to the size of the interleaved keyframe
    /// interval. This also applies to the next segments AVPlayer may
    /// request before presenting its first picture.
    func intervalReadAheadBytes(sequence: Int) -> Int? {
        guard sequence >= 0, sequence < byteBoundaries.count - 1 else { return nil }
        let length = byteBoundaries[sequence + 1] - byteBoundaries[sequence]
        return Int(min(1_024 * 1_024, max(32 * 1_024, length)))
    }

    func authoredMP3End(track index: Int32) -> Double? {
        guard tracks.indices.contains(Int(index)), case .mp3 = tracks[Int(index)].format else { return nil }
        return tracks[Int(index)].duration
    }

    func videoTimeline(interval: Range<TimeInterval>) throws -> NativeVideoRendition.Timeline? {
        guard !heldPictureTicks.isEmpty else { return nil }
        let video = tracks[Int(videoIndex)]
        guard interval.lowerBound >= 0, interval.upperBound <= video.duration,
              let scale = Int32(exactly: video.scale), let rate = Int32(exactly: video.rate) else { throw Failure.invalidIndex }
        let start = Int64((interval.lowerBound / video.tick).rounded())
        let end = Int64((interval.upperBound / video.tick).rounded())
        guard end > start, end - start <= 1_807,
              abs(Double(start) * video.tick - interval.lowerBound) <= 1e-7,
              abs(Double(end) * video.tick - interval.upperBound) <= 1e-7,
              !heldPictureTicks.contains(start) else { throw Failure.invalidIndex }
        let ticks = (start..<end).filter { !heldPictureTicks.contains($0) }
        let base = AVRational(num: scale, den: rate), output = AVRational(num: 1, den: 90_000)
        let times = (ticks + [end]).map { av_rescale_q($0, base, output) }
        return try .init(pictures: zip(times, times.dropFirst()).map {
            .init(presentation: $0, duration: $1 - $0)
        })
    }

    static func read(from reader: any NativeMediaByteReader, checkCancellation: () throws -> Void = {}) throws -> Self {
        func read(_ offset: Int64, _ count: Int) throws -> Data {
            try checkCancellation()
            guard try reader.seek(to: offset, relativeTo: SEEK_SET) == offset else { throw Failure.invalidIndex }
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { raw in
                let buffer = raw.bindMemory(to: UInt8.self).baseAddress!
                var filled = 0
                while filled < count {
                    let received = try reader.read(into: buffer.advanced(by: filled), count: count - filled)
                    guard received > 0, received <= count - filled else { throw Failure.invalidIndex }
                    filled += received
                }
            }
            return data
        }
        let length = try reader.size()
        guard length >= 12, length <= Int64(maximumRIFFParts) * (Int64(UInt32.max) + 9) else {
            throw Failure.unsupported
        }
        var riffStart: Int64 = 0
        var lists: [MovieList] = []
        var header: Data?
        var legacyIndex: Range<Int64>?
        while riffStart < length {
            guard lists.count < maximumRIFFParts, riffStart <= length - 12 else { throw Failure.invalidIndex }
            let riff = try read(riffStart, 12), lengthField = Int64(riff.word(4))
            let first = lists.isEmpty
            guard riff.code(0) == "RIFF", riff.code(8) == (first ? "AVI " : "AVIX"),
                  lengthField >= 4, lengthField + lengthField % 2 <= length - riffStart - 8
            else { throw Failure.unsupported }
            let riffEnd = riffStart + 8 + lengthField
            var cursor = riffStart + 12, topCount = 0
            var movie: MovieList?
            while cursor < riffEnd {
                topCount += 1
                guard topCount <= 64, cursor <= riffEnd - 8 else { throw Failure.invalidIndex }
                let chunk = try read(cursor, 8)
                let size = Int64(chunk.word(4)), body = cursor + 8, end = body + size
                guard end + size % 2 <= riffEnd else { throw Failure.invalidIndex }
                switch chunk.code(0) {
                case "LIST":
                    guard size >= 4 else { throw Failure.invalidIndex }
                    switch try read(body, 4).code(0) {
                    case "hdrl":
                        guard first, header == nil, movie == nil, size > 4, size <= 256 * 1_024 else { throw Failure.unsupported }
                        header = try read(body + 4, Int(size - 4))
                    case "movi":
                        guard header != nil, movie == nil else { throw Failure.unsupported }
                        movie = MovieList(body: body, end: end)
                    case "INFO": break
                    default: throw Failure.unsupported
                    }
                case "idx1":
                    guard first, movie != nil, legacyIndex == nil, size > 0, size <= Int64(maximumIndexBytes),
                          size.isMultiple(of: 16) else { throw Failure.unsupported }
                    legacyIndex = body..<end
                case "JUNK": break
                default: throw Failure.unsupported
                }
                cursor = end + size % 2
            }
            guard let movie, movie.end > movie.firstMedia else { throw Failure.unsupported }
            lists.append(movie)
            riffStart = riffEnd + lengthField % 2
        }
        guard let header, let first = lists.first else { throw Failure.unsupported }
        let authored = try streamHeaders(in: header)
        let tracks = authored.tracks
        let videoIndex = authored.videoIndex
        let video = tracks[videoIndex]
        let segments: [IndexedRIFF]
        if let total = authored.totalVideoFrames {
            // Nonzero video counts from the extended header and the stream
            // clock must agree. FFmpeg muxed MP3 counts packet frames in dmlh
            // as well, while its strh still records the real video length.
            let muxerTotal = tracks.reduce(Int64(video.samples)) { result, track in
                if case .mp3 = track.format { return result + Int64(track.samples) }
                return result
            }
            guard total == video.samples || Int64(total) == muxerTotal else { throw Failure.invalidIndex }
            segments = try openDMLIndexes(header: header, authored: authored, lists: lists,
                                          read: read, checkCancellation: checkCancellation)
            if let legacyIndex {
                let bytes = try read(legacyIndex.lowerBound, Int(legacyIndex.count))
                let fallback = try classicEntries(bytes, movie: first, checkCancellation: checkCancellation)
                guard fallback == segments[0].entries else { throw Failure.invalidIndex }
            }
        } else {
            guard lists.count == 1, let legacyIndex, authored.superIndexes.allSatisfy({ $0 == nil }),
                  authored.firstRIFFVideoFrames == video.samples else { throw Failure.unsupported }
            let data = try read(legacyIndex.lowerBound, Int(legacyIndex.count))
            segments = [.init(entries: try classicEntries(data, movie: first, checkCancellation: checkCancellation),
                              mediaEnd: first.end)]
        }

        var samples = Array(repeating: Int64(0), count: tracks.count), boundaries: [Double] = []
        var byteBoundaries: [Int64] = [], heldPictureTicks = Set<Int64>()
        for (sequence, segment) in segments.enumerated() {
            var cursor = lists[sequence].firstMedia
            for (index, entry) in segment.entries.enumerated() {
                if index.isMultiple(of: 1_024) { try checkCancellation() }
                guard entry.start == cursor, entry.end <= segment.mediaEnd,
                      let track = entry.track, tracks.indices.contains(track) else { throw Failure.invalidIndex }
                cursor = entry.end
                let contribution = try duration(of: entry, track: tracks[track])
                if track == videoIndex {
                    if entry.length == 0 {
                        // AVI can hold the previous picture for one tick. Prove
                        // the actual chunk is empty, not just an index entry.
                        guard !entry.keyframe, !boundaries.isEmpty, heldPictureTicks.count < 512 else { throw Failure.invalidIndex }
                        let chunk = try read(entry.start, 8)
                        guard chunk.word(0) == entry.tag, chunk.word(4) == 0 else { throw Failure.invalidIndex }
                        heldPictureTicks.insert(samples[track])
                    } else if entry.keyframe {
                        guard boundaries.count < 20_000 else { throw Failure.unsupported }
                        boundaries.append(Double(samples[track]) * video.tick)
                        byteBoundaries.append(entry.start)
                    }
                }
                samples[track] += contribution
            }
            guard cursor == segment.mediaEnd else { throw Failure.invalidIndex }
            if sequence == 0, samples[videoIndex] != Int64(authored.firstRIFFVideoFrames) { throw Failure.invalidIndex }
        }
        guard boundaries.first == 0, zip(samples, tracks).allSatisfy({ $0 == Int64($1.samples) })
        else { throw Failure.invalidIndex }
        boundaries.append(video.duration)
        byteBoundaries.append(segments.last!.mediaEnd)
        guard zip(boundaries, boundaries.dropFirst()).allSatisfy({ $1 > $0 && $1 - $0 <= 30 }),
              tracks.allSatisfy({ abs($0.duration - video.duration) <= video.tick + 1e-8 }) else { throw Failure.unsupported }
        return Self(tracks: tracks, videoIndex: Int32(videoIndex), boundaries: boundaries,
                    byteBoundaries: byteBoundaries, heldPictureTicks: heldPictureTicks)
    }

    private struct IndexedRIFF {
        let entries: [IndexedChunk]
        let mediaEnd: Int64
    }

    private static func classicEntries(_ index: Data, movie: MovieList,
                                       checkCancellation: () throws -> Void) throws -> [IndexedChunk] {
        let absolute = Int64(index.word(8)) == movie.firstMedia
        return try stride(from: 0, to: index.count, by: 16).map { row in
            if row.isMultiple(of: 16 * 1_024) { try checkCancellation() }
            let flags = index.word(row + 4)
            guard flags == 0 || flags == 0x10 else { throw Failure.invalidIndex }
            return .init(start: Int64(index.word(row + 8)) + (absolute ? 0 : movie.body),
                         length: Int64(index.word(row + 12)), tag: index.word(row), keyframe: flags == 0x10)
        }
    }

    private static func duration(of entry: IndexedChunk, track: Track) throws -> Int64 {
        switch track.format {
        case .video:
            guard entry.tag >> 16 == 0x6364, entry.length <= 16 * 1_024 * 1_024 else { throw Failure.invalidIndex }
            return 1
        case let .pcm(_, blockAlign, _):
            guard entry.tag >> 16 == 0x6277, entry.length > 0, entry.length <= 1_024 * 1_024,
                  entry.length.isMultiple(of: Int64(blockAlign)) else { throw Failure.invalidIndex }
            return entry.length / Int64(blockAlign)
        case let .mp3(_, _, frameBytes, _):
            guard entry.tag >> 16 == 0x6277, frameBytes.contains(entry.length) else { throw Failure.invalidIndex }
            return 1
        }
    }

    /// Admit one standard frame index per stream per RIFF, at the end of its
    /// movi list. Verify the complete partition before publishing a timeline.
    /// Field indexes, chained masters and unindexed gaps are not guessed.
    private static func openDMLIndexes(header: Data, authored: StreamHeaders, lists: [MovieList],
                                       read: (Int64, Int) throws -> Data,
                                       checkCancellation: () throws -> Void) throws -> [IndexedRIFF] {
        var entries = Array(repeating: [IndexedChunk](), count: lists.count)
        var tails = Array(repeating: [Range<Int64>](), count: lists.count)
        var totalEntries = 0
        for (track, range) in authored.superIndexes.enumerated() {
            guard let range, range.count >= 24 else { throw Failure.unsupported }
            let base = range.lowerBound
            let partCount = Int(header.word(base + 4))
            guard header.half(base) == 4, header.byte(base + 2) == 0, header.byte(base + 3) == 0,
                  partCount == lists.count, (range.count - 24).isMultiple(of: 16),
                  partCount <= (range.count - 24) / 16,
                  header.word(base + 12) == 0, header.word(base + 16) == 0, header.word(base + 20) == 0
            else { throw Failure.unsupported }
            let tag = header.word(base + 8)
            let expectedTag = (UInt32(track + 48) << 8) | (track == authored.videoIndex ? 0x63640030 : 0x62770030)
            guard tag == expectedTag else { throw Failure.invalidIndex }
            for (part, list) in lists.enumerated() {
                let ref = base + 24 + part * 16
                let size = Int(header.word(ref + 8)), authoredDuration = Int64(header.word(ref + 12))
                guard let indexStart = Int64(exactly: header.long(ref)),
                      indexStart >= list.firstMedia, indexStart <= list.end,
                      (32...maximumIndexBytes).contains(size), Int64(size) <= list.end - indexStart
                else { throw Failure.invalidIndex }
                let range = indexStart..<(indexStart + Int64(size))
                // Read and charge each leaf's header before allocating its rows.
                let leaf = try read(indexStart, 32)
                let count = Int(leaf.word(12))
                guard leaf.code(0) == "ix0\(track)", leaf.word(4) == size - 8, leaf.half(8) == 2,
                      leaf.byte(10) == 0, leaf.byte(11) == 1, leaf.word(16) == tag, leaf.word(28) == 0,
                      count > 0, count <= maximumEntries - totalEntries, size == 32 + count * 8,
                      let baseOffset = Int64(exactly: leaf.long(20)), baseOffset <= list.end
                else { throw Failure.invalidIndex }
                totalEntries += count
                tails[part].append(range)
                let data = try read(indexStart + 32, size - 32)
                var lastEnd = list.firstMedia, sampleCount: Int64 = 0
                for row in stride(from: 0, to: data.count, by: 8) {
                    if row.isMultiple(of: 8 * 1_024) { try checkCancellation() }
                    let relative = Int64(data.word(row)), sizeAndFlag = data.word(row + 4)
                    let entry = IndexedChunk(start: baseOffset + relative - 8,
                        length: Int64(sizeAndFlag & 0x7fff_ffff), tag: tag, keyframe: sizeAndFlag & 0x8000_0000 == 0)
                    guard entry.start >= lastEnd, entry.end <= indexStart else { throw Failure.invalidIndex }
                    lastEnd = entry.end
                    sampleCount += try duration(of: entry, track: authored.tracks[track])
                    entries[part].append(entry)
                }
                guard sampleCount == authoredDuration else { throw Failure.invalidIndex }
            }
        }
        return try lists.indices.map { part in
            let indexes = tails[part].sorted { $0.lowerBound < $1.lowerBound }
            guard let mediaEnd = indexes.first?.lowerBound, indexes.last?.upperBound == lists[part].end,
                  zip(indexes, indexes.dropFirst()).allSatisfy({ $0.upperBound == $1.lowerBound })
            else { throw Failure.invalidIndex }
            return IndexedRIFF(entries: entries[part].sorted { $0.start < $1.start }, mediaEnd: mediaEnd)
        }
    }

    private static func chunks(_ data: Data, range: Range<Int>) throws -> [(String, Range<Int>)] {
        var cursor = range.lowerBound, result: [(String, Range<Int>)] = []
        while cursor < range.upperBound {
            guard result.count < 64, cursor <= range.upperBound - 8 else { throw Failure.unsupported }
            let count = Int(data.word(cursor + 4)), start = cursor + 8, end = start + count
            guard end + count % 2 <= range.upperBound else { throw Failure.invalidIndex }
            result.append((data.code(cursor), start..<end))
            cursor = end + count % 2
        }
        return result
    }

    private static func streamHeaders(in data: Data) throws -> StreamHeaders {
        let main = try chunks(data, range: 0..<data.count)
        guard let first = main.first, first.0 == "avih", first.1.count == 56 else { throw Failure.unsupported }
        let avih = first.1.lowerBound
        let flags = data.word(avih + 12)
        guard flags & 0x10 != 0, flags & ~UInt32(0x930) == 0,
              data.word(avih + 20) == 0,
              (1...8).contains(data.word(avih + 24)) else { throw Failure.unsupported }
        var tracks: [Track] = [], videoIndex: Int?
        var superIndexes: [Range<Int>?] = []
        var extendedFrames: UInt32?
        for (id, list) in main.dropFirst() {
            if id == "JUNK" { continue }
            if id == "LIST", list.count >= 4, data.code(list.lowerBound) == "odml" {
                let extensionChunks = try chunks(data, range: list.lowerBound + 4..<list.upperBound)
                guard extendedFrames == nil, extensionChunks.count == 1, let extensionHeader = extensionChunks.first,
                      extensionHeader.0 == "dmlh", (4...248).contains(extensionHeader.1.count)
                else { throw Failure.unsupported }
                let frames = data.word(extensionHeader.1.lowerBound)
                guard frames > 0 else { throw Failure.invalidIndex }
                extendedFrames = frames
                continue
            }
            guard id == "LIST", list.count >= 4, data.code(list.lowerBound) == "strl" else { throw Failure.unsupported }
            let contents = try chunks(data, range: list.lowerBound + 4..<list.upperBound)
            guard contents.count >= 2, contents[0].0 == "strh", contents[0].1.count == 56, contents[1].0 == "strf",
                  contents.dropFirst(2).allSatisfy({ ["JUNK", "vprp", "strn", "indx"].contains($0.0) }) else { throw Failure.unsupported }
            let masterIndexes = contents.dropFirst(2).filter { $0.0 == "indx" }
            guard masterIndexes.count <= 1 else { throw Failure.invalidIndex }
            superIndexes.append(masterIndexes.first?.1)
            let h = contents[0].1.lowerBound, f = contents[1].1.lowerBound
            let scale = data.word(h + 20), rate = data.word(h + 24), samples = data.word(h + 32)
            guard scale > 0, rate > 0, samples > 0, data.word(h + 8) == 0,
                  data.word(h + 16) == 0, data.word(h + 28) == 0 else { throw Failure.unsupported }
            let format: Format
            switch data.code(h) {
            case "vids":
                let formatSize = contents[1].1.count
                guard videoIndex == nil, (40...65_576).contains(formatSize),
                      data.word(f) == 40 || Int(data.word(f)) == formatSize,
                      NativeLegacyVideoFormat.supportsVFWTag(data.word(f + 16)),
                      data.word(h + 4) == data.word(f + 16), data.word(h + 44) == 0,
                      let width = Int32(exactly: data.word(f + 4)), let height = Int32(exactly: data.word(f + 8)),
                      (2...3840).contains(width), (2...2160).contains(height),
                      width.isMultiple(of: 2), height.isMultiple(of: 2),
                      data.half(f + 12) == 1, data.half(f + 14) == 24,
                      data.word(f + 32) == 0, data.word(f + 36) == 0,
                      data.word(avih + 32) == UInt32(width), data.word(avih + 36) == UInt32(height),
                      (1...60).contains(Double(rate) / Double(scale)),
                      abs(Double(data.word(avih)) - Double(scale) / Double(rate) * 1_000_000) <= 1 else { throw Failure.unsupported }
                var configuration: Data?
                if formatSize > 40 {
                    // Some classic AVI muxers append the MPEG-4 Visual
                    // sequence to BITMAPINFOHEADER. Require configuration,
                    // not coded pictures, and match the independent demux.
                    let sequence = Array(data[(f + 40)..<(f + formatSize)])
                    guard NativeLegacyVideoFormat.mpeg4Visual.validatesConfiguration(sequence[...])
                    else { throw Failure.unsupported }
                    configuration = Data(sequence)
                }
                format = .video(tag: data.word(f + 16), width: width, height: height, configuration: configuration)
                videoIndex = tracks.count
            case "auds":
                let formatSize = contents[1].1.count
                guard formatSize >= 16 else { throw Failure.unsupported }
                let channels = Int32(data.half(f + 2)), block = Int32(data.half(f + 12))
                let bits = Int(data.half(f + 14))
                if data.half(f) == 0x55 {
                    let sampleRate = data.word(f + 4), bytesPerSecond = Int64(data.word(f + 8))
                    let samplesPerFrame = NativeMPEGAudioSourceFormat.fullFrameSamples
                    guard let sampleRate = Int32(exactly: sampleRate),
                          NativeMPEGAudioSourceFormat.layerIII.supports(sampleRate: sampleRate, channels: channels),
                          NativeMPEGAudioSourceFormat.layerIII.samplesPerFrame(at: sampleRate) == samplesPerFrame,
                          Int64(scale) * Int64(sampleRate) == Int64(rate) * Int64(samplesPerFrame),
                          formatSize == 30, data.half(f + 16) == 12, data.half(f + 18) == 1,
                          data.word(f + 20) <= 2, data.half(f + 26) == 1,
                          // FFmpeg's frame-indexed AVI writes 1393 here even
                          // though the stream's coded clock begins at zero.
                          // Preserve the demuxed clock, not an invented edit.
                          [0, 1393].contains(data.half(f + 28)),
                          (4_000...40_000).contains(bytesPerSecond), bits == 0, data.word(h + 44) == 0
                    else { throw Failure.unsupported }
                    let scaled = 1152 * bytesPerSecond
                    let lower = scaled / Int64(sampleRate)
                    let upper = (scaled + Int64(sampleRate) - 1) / Int64(sampleRate)
                    let waveBlock = Int64(data.half(f + 24))
                    guard (lower...upper).contains(waveBlock) || waveBlock == Int64(samplesPerFrame),
                          Int64(block) == waveBlock || (lower...upper).contains(Int64(block)) else { throw Failure.unsupported }
                    format = .mp3(channels: channels, sampleRate: sampleRate, frameBytes: lower...upper,
                                  waveExtension: Data(data[f + 18..<f + 30]))
                    break
                }
                guard scale == 1, [32_000, 44_100, 48_000].contains(rate),
                      data.word(f + 4) == rate else { throw Failure.unsupported }
                guard (1...2).contains(channels), pcmWidths.contains(bits),
                      block == channels * Int32(bits / 8),
                      data.word(f + 8) == rate * UInt32(block), data.word(h + 44) == UInt32(block) else { throw Failure.unsupported }
                switch data.half(f) {
                case 1:
                    guard formatSize == 16 || (formatSize == 18 && data.half(f + 16) == 0) else { throw Failure.unsupported }
                case 0xfffe:
                    // Full-width integer PCM with canonical mono or stereo
                    // positions. Do not guess valid bits, layout or subformat.
                    guard formatSize == 40, data.half(f + 16) == 22, data.half(f + 18) == UInt16(bits),
                          data.word(f + 20) == (channels == 1 ? 4 : 3),
                          data[f + 24..<f + 40].elementsEqual(pcmSubtypeGUID) else { throw Failure.unsupported }
                default: throw Failure.unsupported
                }
                format = .pcm(channels: channels, blockAlign: block, bits: bits)
            default: throw Failure.unsupported
            }
            tracks.append(Track(format: format, scale: scale, rate: rate, samples: samples))
        }
        guard let videoIndex, tracks.count == Int(data.word(avih + 24)) else { throw Failure.unsupported }
        return StreamHeaders(tracks: tracks, videoIndex: videoIndex, firstRIFFVideoFrames: data.word(avih + 16),
                             totalVideoFrames: extendedFrames, superIndexes: superIndexes)
    }

    // KSDATAFORMAT_SUBTYPE_PCM in RIFF byte order.
    private static let pcmSubtypeGUID: [UInt8] = [
        1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113
    ]
}

private extension Data {
    func byte(_ offset: Int) -> Int { Int(self[offset]) }
    func half(_ offset: Int) -> UInt16 {
        withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) }
    }
    func word(_ offset: Int) -> UInt32 {
        withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }
    func long(_ offset: Int) -> UInt64 {
        withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) }
    }
    func code(_ offset: Int, _ count: Int = 4) -> String {
        String(decoding: self[offset..<offset + count], as: UTF8.self)
    }
}
