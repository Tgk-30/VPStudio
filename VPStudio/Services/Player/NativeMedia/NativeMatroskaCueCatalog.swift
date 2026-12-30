import Foundation
import Libavutil

/// Read Matroska seek/caption metadata without decoding or scanning coded
/// payloads. Completed local files can recover a missing table from their
/// actual block flags, timestamps and durations. Each worker owns its reader.
struct NativeMatroskaCueCatalog: Sendable {
    enum Failure: Error, Equatable { case malformed, unsupported, limitExceeded }
    enum IndexOrigin: Equatable, Sendable { case authored, unlisted, blockHeaders }
    struct Track: Sendable {
        let number: UInt64
        let type: UInt64
        let codecID: String
        let codecPrivate: Data
        let assHeader: NativeASSDialogue.Header?
        let matroskaWebVTTHeader: NativeWebVTTCue.MatroskaHeader?
        let defaultDurationNanoseconds: Int64?
        let codecDelayNanoseconds: Int64
        let seekPreRollNanoseconds: Int64
        let audioChannels: Int?
        let audioBitDepth: Int?
        let audioSampleRate: Double?
        let audioOutputSampleRate: Double?

        var isMatroskaWebVTT: Bool { type == 17 && codecID == "S_TEXT/WEBVTT" }
        var isWebVTT: Bool { isMatroskaWebVTT || (type == 17 && ["D_WEBVTT/SUBTITLES", "D_WEBVTT/CAPTIONS"].contains(codecID)) }
        var isASS: Bool { type == 17 && ["S_TEXT/ASS", "S_TEXT/SSA"].contains(codecID) }
        var isIndexedTextSubtitle: Bool { type == 17 && (codecID == "S_TEXT/UTF8" || isWebVTT || isASS) }
        var isPGS: Bool { type == 17 && codecID == "S_HDMV/PGS" && codecPrivate.isEmpty }

        init(number: UInt64, type: UInt64, codecID: String, codecPrivate: Data, defaultDurationNanoseconds: Int64? = nil,
             codecDelayNanoseconds: Int64 = 0, seekPreRollNanoseconds: Int64 = 0, audioChannels: Int? = nil,
             audioBitDepth: Int? = nil, audioSampleRate: Double? = nil, audioOutputSampleRate: Double? = nil) {
            self.number = number; self.type = type; self.codecID = codecID; self.codecPrivate = codecPrivate
            assHeader = type == 17 && ["S_TEXT/ASS", "S_TEXT/SSA"].contains(codecID)
                ? .init(codecPrivate: codecPrivate) : nil
            matroskaWebVTTHeader = type == 17 && codecID == "S_TEXT/WEBVTT" ? .init(codecPrivate) : nil
            self.defaultDurationNanoseconds = defaultDurationNanoseconds
            self.codecDelayNanoseconds = codecDelayNanoseconds; self.seekPreRollNanoseconds = seekPreRollNanoseconds
            self.audioChannels = audioChannels
            self.audioBitDepth = audioBitDepth; self.audioSampleRate = audioSampleRate
            self.audioOutputSampleRate = audioOutputSampleRate
        }
    }
    struct Cue: Sendable, Equatable {
        let trackNumber: UInt64
        let start: Int64
        let duration: Int64?
        let clusterOffset: Int64
        let relativeOffset: Int64?
    }
    let sourceLength: Int64
    let timestampScaleNanoseconds: Int64
    let durationTicks: Double
    let tracks: [Track]
    let cues: [Cue]
    let indexOrigin: IndexOrigin
    private let rangeRecoveryPin: NativeMediaHTTPRangeReader.RepresentationPin?
    private let localPGSRepresentationPin: NativeMediaFileReader.RepresentationPin?
    private let localPGSSegment: Range<Int64>?
    // Recovered subtitle offsets belong to the inspected bytes, not just
    // to a URL or a file length. They do not change the video seek table.
    private enum TextIndexOwner: Sendable {
        case file(NativeMediaFileReader.RepresentationPin)
        case ranges(NativeMediaHTTPRangeReader.RepresentationPin)

        func matches(_ reader: any NativeMediaByteReader) -> Bool {
            switch self {
            case .file(let pin): (reader as? NativeMediaFileReader)?.representationPin === pin
            case .ranges(let pin): (reader as? NativeMediaHTTPRangeReader)?.representationPin === pin
            }
        }
    }
    private var textIndexOwner: TextIndexOwner?

    init(sourceLength: Int64, timestampScaleNanoseconds: Int64, durationTicks: Double, tracks: [Track],
         cues: [Cue], indexOrigin: IndexOrigin = .authored,
         rangeRecoveryPin: NativeMediaHTTPRangeReader.RepresentationPin? = nil,
         localPGSRepresentationPin: NativeMediaFileReader.RepresentationPin? = nil,
         localPGSSegment: Range<Int64>? = nil) {
        self.sourceLength = sourceLength; self.timestampScaleNanoseconds = timestampScaleNanoseconds
        self.durationTicks = durationTicks; self.tracks = tracks; self.cues = cues
        self.indexOrigin = indexOrigin
        self.rangeRecoveryPin = rangeRecoveryPin
        self.localPGSRepresentationPin = localPGSRepresentationPin
        self.localPGSSegment = localPGSSegment
    }

    func ownsRecoveredIndex(for reader: any NativeMediaByteReader) -> Bool {
        if let rangeRecoveryPin {
            // A fresh demuxer may consume this index only as part of the
            // same validator-pinned playback session.
            return indexOrigin == .unlisted
                && (reader as? NativeMediaHTTPRangeReader)?.representationPin === rangeRecoveryPin
        }
        return indexOrigin != .authored && reader is NativeMediaFileReader
    }

    typealias SubtitleInterval = NativeSubtitleInterval

    /// The caller supplies the already established common media epoch. A cold
    /// caption request fetches only authored cues intersecting this interval.
    func webVTT(trackNumber: UInt64, sourceStart: Int64, sourceEnd: Int64, timestampShiftMicroseconds: Int64,
                from reader: any NativeMediaByteReader) throws -> Data {
        let interval = try subtitleInterval(trackNumber: trackNumber, sourceStart: sourceStart, sourceEnd: sourceEnd,
                                            timestampShiftMicroseconds: timestampShiftMicroseconds, from: reader)
        return try NativeSubtitleWebVTT.data(cues: interval.cues, intervalStartMilliseconds: interval.startMilliseconds,
                                            intervalEndMilliseconds: interval.endMilliseconds)
    }

    func subtitleInterval(trackNumber: UInt64, sourceStart: Int64, sourceEnd: Int64, timestampShiftMicroseconds: Int64,
                          timing: NativeIndexedSubtitleTiming? = nil, from reader: any NativeMediaByteReader) throws -> SubtitleInterval {
        guard textIndexOwner?.matches(reader) != false,
              sourceStart >= 0, sourceEnd > sourceStart, timestampShiftMicroseconds >= 0,
              timestampScaleNanoseconds > 0, timestampScaleNanoseconds <= 1_000_000_000,
              let ordinal = tracks.firstIndex(where: { $0.number == trackNumber && $0.isIndexedTextSubtitle }) else { throw Failure.unsupported }
        func gcd(_ lhs: Int64, _ rhs: Int64) -> Int64 { var a = lhs, b = rhs; while b != 0 { (a, b) = (b, a % b) }; return a }
        let divisor = gcd(timestampScaleNanoseconds, 1_000_000_000)
        let base = NativeRemuxTimestampBootstrap.Rational(numerator: Int32(timestampScaleNanoseconds / divisor), denominator: Int32(1_000_000_000 / divisor))
        let offset = av_rescale_q_rnd(timestampShiftMicroseconds, AVRational(num: 1, den: 1_000_000), base.avValue, AV_ROUND_UP)
        guard offset >= 0 else { throw Failure.malformed }
        var lower = sourceStart, upper = sourceEnd
        if let timing {
            // Round the lookup outwards. Final intersections use WebVTT precision.
            let ms = AVRational(num: 1, den: 1_000)
            let left = av_rescale_q_rnd(timing.milliseconds, ms, base.avValue, AV_ROUND_DOWN)
            let right = av_rescale_q_rnd(timing.milliseconds, ms, base.avValue, AV_ROUND_UP)
            guard left != .min, right != .min else { throw Failure.malformed }
            lower = max(0, try Self.add(sourceStart, left))
            upper = try Self.add(sourceEnd, right)
        }
        let selected = cues.filter { cue in
            guard upper > lower, cue.trackNumber == trackNumber, cue.start < upper, let duration = cue.duration else { return false }
            return duration > lower - cue.start
        }
        guard selected.count <= 1_024 else { throw Failure.limitExceeded }
        var native: [NativeSubtitleCue] = [], textBytes = 0
        for cue in selected {
            let end = try Self.add(cue.start, cue.duration!)
            guard end > lower else { continue }
            guard let payload = try subtitlePayload(for: cue, from: reader) else { continue }
            let text = payload.text
            let cost = payload.webVTT?.byteCount ?? text.utf8.count
            guard cost <= 512 * 1_024 - textBytes else { throw Failure.limitExceeded }
            textBytes += cost
            let start = try Self.add(cue.start, offset)
            // S_TEXT/WEBVTT stores inline timestamps relative to the Block;
            // D_WEBVTT already uses the source clock.
            let textOrigin = tracks[ordinal].isMatroskaWebVTT ? start : offset
            native.append(.init(trackIndex: Int32(ordinal), start: start, duration: cue.duration!,
                                timeBase: base, text: text, webVTT: payload.webVTT,
                                webVTTClockOffsetMilliseconds: av_rescale_q_rnd(textOrigin, base.avValue,
                                    AVRational(num: 1, den: 1_000), AV_ROUND_NEAR_INF)))
        }
        let start = av_rescale_q_rnd(try Self.add(sourceStart, offset), base.avValue, AVRational(num: 1, den: 1_000), AV_ROUND_NEAR_INF)
        let end = av_rescale_q_rnd(try Self.add(sourceEnd, offset), base.avValue, AVRational(num: 1, den: 1_000), AV_ROUND_NEAR_INF)
        return SubtitleInterval(cues: native, startMilliseconds: start, endMilliseconds: end,
                                clockOffsetSeconds: Double(offset) * Double(base.numerator) / Double(base.denominator))
    }

    static func read(from reader: any NativeMediaByteReader, allowsIndexedPGS: Bool = false) throws -> Self {
        guard !Thread.isMainThread else { throw Failure.unsupported }
        let cursor = try reader.seek(to: 0, relativeTo: SEEK_CUR)
        do {
            let result = try load(from: reader, allowsIndexedPGS: allowsIndexedPGS && reader is NativeMediaFileReader)
            _ = try reader.seek(to: cursor, relativeTo: SEEK_SET)
            return result
        } catch {
            _ = try? reader.seek(to: cursor, relativeTo: SEEK_SET)
            throw error
        }
    }

    func subtitleText(for cue: Cue, from reader: any NativeMediaByteReader) throws -> String {
        guard cues.contains(cue) else { throw Failure.unsupported }
        return try subtitlePayload(for: cue, from: reader)?.text ?? ""
    }

    /// Decode the exact indexed display or clear, not a statement that the
    /// container indexed *every* PGS change between this cue and the next.
    /// The AVPlayer bridge does not use this opt-in until its timeline can
    /// prove that ordinary playback and seeks cannot miss unindexed clears.
    func indexedPGSDisplay(for cue: Cue, from reader: NativeMediaFileReader) throws -> NativePGSDisplaySet {
        guard !Thread.isMainThread, indexOrigin == .authored,
              localPGSRepresentationPin === reader.representationPin,
              tracks.contains(where: { $0.number == cue.trackNumber && $0.isPGS }),
              cues.contains(cue), let relative = cue.relativeOffset else { throw Failure.unsupported }
        let cursor = try reader.seek(to: 0, relativeTo: SEEK_CUR)
        do {
            guard try reader.size() == sourceLength else { throw Failure.malformed }
            let source = Source(reader: reader, length: sourceLength)
            let cluster = try source.header(at: cue.clusterOffset)
            guard cluster.id == 0x1F43_B675, !cluster.unknownSize else { throw Failure.malformed }
            let stamp = try Self.indexedClusterTime(cluster, in: source)
            let offset = try Self.add(cluster.payload, relative)
            // Do not treat bytes in a coded packet as a nested EBML element.
            var start = cluster.payload
            for _ in 0..<2_048 where start < offset {
                start = try source.header(at: start, limit: cluster.end).end
            }
            guard start == offset else { throw Failure.malformed }
            let block = try source.header(at: offset, limit: cluster.end)
            guard block.id == 0xA3 else { throw Failure.unsupported }
            let bytes = try source.payload(block, maximum: NativePGSDisplaySet.maximumEncodedBytes + 11)
            let number = try bytes.vint(at: 0, identity: false, limit: bytes.count)
            guard !number.unknown, number.value == cue.trackNumber, bytes.count > number.width + 3 else { throw Failure.malformed }
            let relativeTime = Int16(bitPattern: UInt16(try bytes.uint(number.width..<(number.width + 2))))
            let flags = bytes[bytes.startIndex + number.width + 2]
            guard flags == 0x80, // Independently addressed, not laced.
                  try Self.add(stamp, Int64(relativeTime)) == cue.start
            else { throw Failure.malformed }
            let display = try NativePGSDisplaySet(decoding: bytes.subdata(in: (number.width + 3)..<bytes.count))
            _ = try reader.seek(to: cursor, relativeTo: SEEK_SET)
            return display
        } catch {
            _ = try? reader.seek(to: cursor, relativeTo: SEEK_SET)
            throw error
        }
    }

    /// Build display windows from real block headers, not from the optional
    /// Matroska subtitle seek index. An omitted cue can be a real clear.
    /// The scan is local-only and skips A/V packet bodies.
    func verifiedPGSTimeline(from reader: NativeMediaFileReader,
                             checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws -> PGSTimeline {
        guard !Thread.isMainThread, localPGSRepresentationPin === reader.representationPin,
              let segment = localPGSSegment else { throw Failure.unsupported }
        let subtitleTracks = tracks.filter(\.isPGS)
        guard !subtitleTracks.isEmpty,
              subtitleTracks.allSatisfy({ $0.defaultDurationNanoseconds == nil && $0.codecDelayNanoseconds == 0 })
        else { throw Failure.unsupported }
        let cursor = try reader.seek(to: 0, relativeTo: SEEK_CUR)
        do {
            let source = Source(reader: reader, length: sourceLength)
            guard try reader.size() == sourceLength, sourceLength == segment.upperBound else { throw Failure.malformed }
            let timeline = try scanPGSTimeline(in: segment, source: source, tracks: subtitleTracks,
                                               pin: reader.representationPin, checkCancellation: checkCancellation)
            _ = try reader.seek(to: cursor, relativeTo: SEEK_SET)
            return timeline
        } catch {
            _ = try? reader.seek(to: cursor, relativeTo: SEEK_SET)
            throw error
        }
    }

    struct PGSTimeline: Sendable {
        struct Window: Equatable, Sendable {
            let trackNumber: UInt64
            let startTime: TimeInterval
            let endTime: TimeInterval
            fileprivate let timelineID: UUID
            fileprivate let payload: Range<Int64>?
        }

        fileprivate struct Event: Sendable {
            let time: TimeInterval
            let payload: Range<Int64>
        }

        fileprivate let id = UUID()
        fileprivate let pin: NativeMediaFileReader.RepresentationPin
        fileprivate let length: Int64
        fileprivate let duration: TimeInterval
        fileprivate let events: [UInt64: [Event]]

        var trackNumbers: Set<UInt64> { Set(events.keys) }

        func displayWindow(trackNumber: UInt64, at sourceTime: TimeInterval) -> Window? {
            guard sourceTime.isFinite, sourceTime >= 0, sourceTime < duration,
                  let track = events[trackNumber], !track.isEmpty else { return nil }
            var left = 0, right = track.count
            while left < right {
                let middle = left + (right - left) / 2
                if track[middle].time <= sourceTime { left = middle + 1 }
                else { right = middle }
            }
            let event = left > 0 ? track[left - 1] : nil
            return Window(trackNumber: trackNumber, startTime: event?.time ?? 0,
                          endTime: left < track.count ? track[left].time : duration,
                          timelineID: id, payload: event?.payload)
        }

        /// Nil is the verified gap before the first event. An authored clear
        /// has a display set with zero regions; neither hides a decode error.
        func decode(_ window: Window, from reader: NativeMediaFileReader) throws -> NativePGSDisplaySet? {
            guard !Thread.isMainThread, window.timelineID == id, reader.representationPin === pin else { throw Failure.unsupported }
            let cursor = try reader.seek(to: 0, relativeTo: SEEK_CUR)
            guard let payload = window.payload else { return nil }
            do {
                let source = Source(reader: reader, length: length)
                let display = try NativePGSDisplaySet(decoding: source.bytes(at: payload.lowerBound, count: Int(payload.count)))
                _ = try reader.seek(to: cursor, relativeTo: SEEK_SET)
                return display
            } catch {
                _ = try? reader.seek(to: cursor, relativeTo: SEEK_SET)
                throw error
            }
        }
    }

    func ownsPGSTimeline(_ timeline: PGSTimeline) -> Bool {
        localPGSRepresentationPin === timeline.pin && sourceLength == timeline.length
            && Set(tracks.lazy.filter(\.isPGS).map(\.number)) == timeline.trackNumbers
    }

    private func scanPGSTimeline(in segment: Range<Int64>, source: Source, tracks subtitleTracks: [Track],
                                 pin: NativeMediaFileReader.RepresentationPin,
                                 checkCancellation: () throws -> Void) throws -> PGSTimeline {
        let knownTracks = Set(tracks.map(\.number)), pgsTracks = Set(subtitleTracks.map(\.number))
        let clock = ContinuousClock(), deadline = clock.now + .seconds(2)
        var events: [UInt64: [PGSTimeline.Event]] = [:], headerBudget = 600_000, eventCount = 0
        let secondsPerTick = Double(timestampScaleNanoseconds) / 1_000_000_000
        let duration = durationTicks * secondsPerTick
        func step(at offset: Int64, limit: Int64, lookahead: Int = 0) throws -> (Source.Element, Data) {
            guard headerBudget > 0 else { throw Failure.limitExceeded }
            headerBudget -= 1
            if headerBudget.isMultiple(of: 128) {
                try checkCancellation()
                guard clock.now < deadline else { throw Failure.limitExceeded }
            }
            let pair = try source.headerAndPrefix(at: offset, limit: limit, lookahead: lookahead)
            guard !pair.0.unknownSize else { throw Failure.unsupported }
            return pair
        }
        func numberPrefix(_ prefix: Data, bytes: Int64) throws -> (UInt64, Int) {
            let n = try prefix.vint(at: 0, identity: false, limit: prefix.count)
            guard !n.unknown, knownTracks.contains(n.value), prefix.count >= n.width + 3, bytes > n.width + 3
            else { throw Failure.malformed }
            return (n.value, n.width)
        }

        try checkCancellation()
        var top = segment.lowerBound
        while top < segment.upperBound {
            let (cluster, _) = try step(at: top, limit: segment.upperBound)
            top = cluster.end
            guard cluster.id != 0x1853_8067 else { throw Failure.unsupported }
            guard cluster.id == 0x1F43_B675 else { continue }
            var offset = cluster.payload, stamp: Int64?
            while offset < cluster.end {
                let (block, prefix) = try step(at: offset, limit: cluster.end, lookahead: 11)
                offset = block.end
                switch block.id {
                case 0xE7:
                    guard stamp == nil, (1...8).contains(prefix.count),
                          prefix.count == block.end - block.payload else { throw Failure.malformed }
                    stamp = try Self.signed(prefix.uint(0..<prefix.count))
                case 0xAF:
                    throw Failure.unsupported // EncryptedBlock
                case 0xA0:
                    // Rule out another packet form on a PGS track. Ignore
                    // other tracks' BlockGroup metadata, not their scope.
                    var childOffset = block.payload, sawBlock = false
                    while childOffset < block.end {
                        let (child, bytes) = try step(at: childOffset, limit: block.end, lookahead: 11)
                        childOffset = child.end
                        guard child.id != 0xAF else { throw Failure.unsupported }
                        guard child.id == 0xA1 else { continue }
                        guard !sawBlock else { throw Failure.malformed }
                        sawBlock = true
                        let (number, _) = try numberPrefix(bytes, bytes: child.end - child.payload)
                        guard !pgsTracks.contains(number) else { throw Failure.unsupported }
                    }
                    guard sawBlock else { throw Failure.malformed }
                case 0xA3:
                    let (number, width) = try numberPrefix(prefix, bytes: block.end - block.payload)
                    guard pgsTracks.contains(number) else { continue }
                    guard let stamp, prefix[prefix.startIndex + width + 2] == 0x80 else { throw Failure.unsupported }
                    let relative = Int16(bitPattern: UInt16(try prefix.uint(width..<(width + 2))))
                    let time = Double(try Self.add(stamp, Int64(relative))) * secondsPerTick
                    let payload = (block.payload + Int64(width + 3))..<block.end
                    guard time >= 0, time < duration else { throw Failure.malformed }
                    eventCount += 1
                    guard eventCount <= 32_768, payload.count <= NativePGSDisplaySet.maximumEncodedBytes
                    else { throw Failure.limitExceeded }
                    events[number, default: []].append(PGSTimeline.Event(time: time, payload: payload))
                default:
                    break
                }
            }
            guard stamp != nil else { throw Failure.malformed }
        }
        guard Set(events.keys) == pgsTracks else { throw Failure.unsupported }
        for key in pgsTracks {
            events[key]?.sort { $0.time < $1.time }
            guard let events = events[key], zip(events, events.dropFirst()).allSatisfy({ $0.time < $1.time })
            else { throw Failure.malformed }
        }
        try checkCancellation()
        guard clock.now < deadline else { throw Failure.limitExceeded }
        return PGSTimeline(pin: pin, length: sourceLength, duration: duration, events: events)
    }

    /// The TrackEntry FFmpeg opened as stream `streamIndex`. FFmpeg makes one
    /// stream per TrackEntry in order (the remux producer relies on the same),
    /// so the index names it only when FFmpeg kept every track
    /// (`trackStreamCount`, without attachments) and the codec agrees.
    func textTrackIndex(streamIndex: Int32, codec: String, trackStreamCount: Int) -> Int32? {
        guard trackStreamCount == tracks.count, tracks.indices.contains(Int(streamIndex)) else { return nil }
        let track = tracks[Int(streamIndex)]
        guard track.isIndexedTextSubtitle else { return nil }
        let agrees = switch codec {
        case "subrip", "srt", "text": track.codecID == "S_TEXT/UTF8"
        case "webvtt": track.isWebVTT
        case "ass", "ssa": track.isASS
        default: false
        }
        return agrees ? streamIndex : nil
    }

    /// How many indexed lines a track has: what a copy would send.
    func indexedCueCount(trackIndex: Int32) -> Int {
        guard tracks.indices.contains(Int(trackIndex)) else { return 0 }
        let number = tracks[Int(trackIndex)].number
        return cues.lazy.filter { $0.trackNumber == number }.count
    }

    /// Build an explicit, plain-text copy from verified cue entries. The
    /// copy's clock is the original source clock, not the HLS mux epoch.
    func textCopy(trackIndex: Int32, from reader: any NativeMediaByteReader,
                  checkCancellation: () throws -> Void) throws -> SubtitleCueTimeline {
        // ASS/SSA joins SRT and WebVTT (batch 53c): the dialogue adapter drops
        // override tags and drawings; the copy keeps the words and the timing.
        guard textIndexOwner?.matches(reader) != false, tracks.indices.contains(Int(trackIndex)),
              tracks[Int(trackIndex)].codecID == "S_TEXT/UTF8" || tracks[Int(trackIndex)].isWebVTT
                || tracks[Int(trackIndex)].isASS else {
            throw Failure.unsupported
        }
        let track = tracks[Int(trackIndex)]
        let selected = cues.filter { $0.trackNumber == track.number }
        guard selected.count <= SubtitleTranslationPolicy.maximumCues else { throw SubtitleTranslationError.tooLarge }
        let scale = Double(timestampScaleNanoseconds) / 1_000_000_000
        var result: [SubtitleParser.SubtitleCue] = []
        var rawBytes = 0
        for cue in selected {
            try checkCancellation()
            guard let duration = cue.duration, duration > 0,
                  let payload = try subtitlePayload(for: cue, from: reader) else { throw Failure.unsupported }
            rawBytes += payload.webVTT?.byteCount ?? payload.text.utf8.count
            guard rawBytes <= SubtitleTranslationPolicy.maximumSourceBytes else { throw SubtitleTranslationError.tooLarge }
            let text = SubtitleParser.plainTextFromCuePayload(payload.text,
                preservesSubRipLineBreaks: track.codecID == "S_TEXT/UTF8")
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let end = try Self.add(cue.start, duration)
            result.append(.init(id: result.count, startTime: Double(cue.start) * scale,
                                endTime: Double(end) * scale, text: text))
        }
        try SubtitleTranslationPolicy.validateSource(result)
        return SubtitleCueTimeline(cues: result)
    }

    func seconds(_ ticks: Int64) -> Double { Double(ticks) * Double(timestampScaleNanoseconds) / 1_000_000_000 }

    /// The lines that began before `time` and are still up there, by the index alone.
    /// Nil when the index can't tell: it lists none for this track, or one without its length.
    func lines(ofTrack trackIndex: Int32, at time: Double) -> [Cue]? {
        guard tracks.indices.contains(Int(trackIndex)) else { return nil }
        let number = tracks[Int(trackIndex)].number
        var found: [Cue] = [], isListed = false
        for cue in cues where cue.trackNumber == number {
            guard let duration = cue.duration else { return nil }
            isListed = true
            let start = seconds(cue.start)
            guard start <= time, time < start + seconds(duration) else { continue }
            // Without its place in the cluster, one of several lines that begin together can't be told from the others.
            if cue.relativeOffset == nil, found.contains(where: { $0.start == cue.start }) { return nil }
            found.append(cue)
        }
        return isListed ? found : nil
    }

    /// A line as FFmpeg's demuxer would hand it over. Older WebVTT blocks carry more than the words, which FFmpeg takes
    /// apart itself.
    func packet(of cue: Cue, from reader: any NativeMediaByteReader) throws -> Data {
        guard let track = tracks.first(where: { $0.number == cue.trackNumber }), !track.isWebVTT || track.isMatroskaWebVTT else {
            throw Failure.unsupported
        }
        return try textBlock(of: cue, from: reader).text
    }

    /// The block of an indexed line, checked against its index entry.
    private func textBlock(of cue: Cue, from reader: any NativeMediaByteReader) throws
        -> (track: Track, bytes: Data, children: [NativeEBMLElement], flags: UInt8, text: Data) {
        guard !Thread.isMainThread, textIndexOwner?.matches(reader) != false,
              let track = tracks.first(where: { $0.number == cue.trackNumber && $0.isIndexedTextSubtitle }),
              let duration = cue.duration else { throw Failure.unsupported }
        let source = Source(reader: reader, length: sourceLength)
        let cluster = try source.header(at: cue.clusterOffset)
        guard cluster.id == 0x1F43_B675 else { throw Failure.malformed }
        let clusterTime = try Self.indexedClusterTime(cluster, in: source)
        let group: Source.Element
        if let relative = cue.relativeOffset {
            let point = try Self.add(cluster.payload, relative)
            group = try source.header(at: point, limit: cluster.end)
        } else {
            var lookup = SubtitleIndexLookup(source: source, maximumHeaders: 1_024)
            group = try Self.findSubtitleGroup(for: cue, cluster: cluster, clusterTime: clusterTime,
                                               lookup: &lookup).element
        }
        guard group.id == 0xA0 else { throw Failure.unsupported }
        let bytes = try source.payload(group, maximum: 65_536)
        let children = try bytes.elements()
        let block = try children.one(0xA1), clock = try children.one(0x9B)
        guard try Self.signed(bytes.uint(clock.range)) == duration else { throw Failure.malformed }
        let number = try bytes.vint(at: block.range.lowerBound, identity: false, limit: block.range.upperBound)
        let timeOffset = block.range.lowerBound + number.width
        guard number.value == cue.trackNumber, block.range.upperBound - timeOffset >= 3 else { throw Failure.malformed }
        let relativeTime = Int64(Int16(bitPattern: UInt16(try bytes.uint(timeOffset..<(timeOffset + 2)))))
        let flags = bytes[bytes.startIndex + timeOffset + 2]
        guard flags & 6 == 0, try Self.add(clusterTime, relativeTime) == cue.start else { throw Failure.unsupported }
        if cue.relativeOffset == nil {
            guard flags & 0x08 == 0, try children.optional(0xFB) == nil,
                  try children.optional(0xA4) == nil else { throw Failure.unsupported }
        }
        let textRange = (timeOffset + 3)..<block.range.upperBound
        guard textRange.count <= 32_768 else { throw Failure.malformed }
        return (track, bytes, children, flags, bytes.subdata(in: textRange))
    }

    private func subtitlePayload(for cue: Cue, from reader: any NativeMediaByteReader) throws -> (text: String, webVTT: NativeWebVTTCue?)? {
        guard !Thread.isMainThread, textIndexOwner?.matches(reader) != false, cue.duration != nil else { throw Failure.unsupported }
        let cursor = try reader.seek(to: 0, relativeTo: SEEK_CUR)
        do {
            let (track, bytes, children, flags, raw) = try textBlock(of: cue, from: reader)
            guard let text = String(data: raw, encoding: .utf8), !text.contains("\0") else { throw Failure.malformed }
            if let header = track.assHeader {
                let dialogue = try NativeASSDialogue.cue(packet: text, header: header)
                _ = try reader.seek(to: cursor, relativeTo: SEEK_SET)
                return dialogue.map { ($0.text, $0) }
            }
            let payload: (text: String, webVTT: NativeWebVTTCue?)
            if track.isMatroskaWebVTT {
                guard let header = track.matroskaWebVTTHeader, flags & 0x08 == 0, try children.optional(0xFB) == nil,
                      try children.optional(0xA4) == nil else { throw Failure.unsupported }
                let addition = try Self.matroskaWebVTTAddition(in: bytes, children: children)
                let webVTT = header.applying(to: try NativeWebVTTCue(matroskaText: text, addition: addition))
                payload = (webVTT.text, webVTT)
            } else if track.isWebVTT {
                let webVTT = try NativeWebVTTCue(block: raw)
                payload = (webVTT.text, webVTT)
            } else {
                payload = NativeSubtitleWebVTT.subRipPayload(text)
            }
            _ = try reader.seek(to: cursor, relativeTo: SEEK_SET)
            return payload
        } catch {
            _ = try? reader.seek(to: cursor, relativeTo: SEEK_SET)
            throw error
        }
    }

    private static func matroskaWebVTTAddition(in bytes: Data, children: [NativeEBMLElement]) throws -> Data? {
        guard let element = try children.optional(0x75A1) else { return nil }
        let more = try bytes.elements(in: element.range).one(0xA6)
        let fields = try bytes.elements(in: more.range)
        if let identifier = try fields.optional(0xEE), try bytes.uint(identifier.range) != 1 { throw Failure.unsupported }
        let value = try fields.one(0xA5)
        guard value.range.count <= 16_384 else { throw Failure.limitExceeded }
        return bytes.subdata(in: value.range)
    }

    private static func indexedClusterTime(_ cluster: Source.Element, in source: Source) throws -> Int64 {
        var scan = cluster.payload
        for _ in 0..<64 {
            let child = try source.header(at: scan, limit: cluster.end)
            if child.id == 0xE7 {
                let data = try source.payload(child, maximum: 8)
                return try signed(data.uint(0..<data.count))
            }
            scan = child.end
        }
        throw Failure.malformed
    }

    /// CueRelativePosition is optional. Only search the cluster already named
    /// by the cue and require a unique block on that track at that time.
    /// Inspect headers and block prefixes, not unrelated video/audio payloads.
    private struct SubtitleIndexLookup {
        let source: Source
        private let deadline = ContinuousClock.now + .seconds(2)
        private var remainingHeaders: Int

        init(source: Source, maximumHeaders: Int) {
            self.source = source
            remainingHeaders = maximumHeaders
        }

        func checkTime() throws {
            guard ContinuousClock.now < deadline else { throw Failure.limitExceeded }
        }

        mutating func step(_ offset: Int64, limit: Int64, prefix: Int = 0) throws -> (Source.Element, Data) {
            try checkTime()
            guard remainingHeaders > 0 else { throw Failure.limitExceeded }
            remainingHeaders -= 1
            return try source.headerAndPrefix(at: offset, limit: limit, lookahead: prefix)
        }
    }

    private static func findSubtitleGroup(for cue: Cue, cluster: Source.Element,
                                         clusterTime: Int64, lookup: inout SubtitleIndexLookup) throws
        -> (position: Int64, element: Source.Element) {
        guard !cluster.unknownSize else { throw Failure.unsupported }
        func matches(_ prefix: Data) throws -> Bool {
            let number = try prefix.vint(at: 0, identity: false, limit: prefix.count)
            guard prefix.count >= number.width + 3 else { throw Failure.malformed }
            guard number.value == cue.trackNumber else { return false }
            let relative = Int64(Int16(bitPattern: UInt16(try prefix.uint(number.width..<(number.width + 2)))))
            return try add(clusterTime, relative) == cue.start
        }
        var cursor = cluster.payload, result: (Int64, Source.Element)?, sawClock = false
        while cursor < cluster.end {
            let position = cursor
            let (element, prefix) = try lookup.step(cursor, limit: cluster.end, prefix: 11)
            cursor = element.end
            if element.id == 0xE7 {
                guard !sawClock else { throw Failure.malformed }
                sawClock = true
            }
            if element.id == 0xAF { throw Failure.unsupported }
            if element.id == 0xA3, try matches(prefix) {
                // A matching SimpleBlock cannot prove the required duration,
                // even if another BlockGroup carries the same clock.
                throw Failure.unsupported
            }
            guard element.id == 0xA0 else { continue }
            var childOffset = element.payload, sawBlock = false
            while childOffset < element.end {
                let (child, prefix) = try lookup.step(childOffset, limit: element.end, prefix: 11)
                childOffset = child.end
                guard child.id == 0xA1 else { continue }
                guard !sawBlock else { throw Failure.malformed }
                sawBlock = true
                guard try matches(prefix) else { continue }
                guard result == nil else { throw Failure.malformed }
                result = (position, element)
            }
        }
        try lookup.checkTime()
        guard let result else { throw Failure.malformed }
        return result
    }

    /// No inferred end time: the referenced BlockGroup must contain its own
    /// duration. Only block prefixes and complete unsigned scalar fields are
    /// read. A trustworthy end is needed before choosing cues for a cold seek.
    private static func recoverSubtitleTiming(for cue: Cue, segmentEnd: Int64,
                                              lookup: inout SubtitleIndexLookup) throws -> Cue {
        let (cluster, _) = try lookup.step(cue.clusterOffset, limit: segmentEnd)
        guard cluster.id == 0x1F43_B675, !cluster.unknownSize else { throw Failure.malformed }
        var cursor = cluster.payload, timestamp: Int64?
        for _ in 0..<64 {
            let (child, prefix) = try lookup.step(cursor, limit: cluster.end, prefix: 8)
            if child.id == 0xE7 {
                guard Int64(prefix.count) == child.end - child.payload else { throw Failure.malformed }
                timestamp = try signed(prefix.uint(0..<prefix.count))
                break
            }
            cursor = child.end
        }
        guard let timestamp else { throw Failure.unsupported }
        let group: Source.Element, position: Int64
        if let offset = cue.relativeOffset {
            position = try add(cluster.payload, offset)
            (group, _) = try lookup.step(position, limit: cluster.end)
        } else {
            (position, group) = try findSubtitleGroup(for: cue, cluster: cluster, clusterTime: timestamp, lookup: &lookup)
        }
        guard group.id == 0xA0, group.end - group.payload <= 65_536 else { throw Failure.unsupported }
        cursor = group.payload
        var hasBlock = false, duration: Int64?
        while cursor < group.end {
            let (child, prefix) = try lookup.step(cursor, limit: group.end, prefix: 11)
            cursor = child.end
            switch child.id {
            case 0xA1:
                guard !hasBlock else { throw Failure.malformed }
                let number = try prefix.vint(at: 0, identity: false, limit: prefix.count)
                guard number.value == cue.trackNumber, prefix.count >= number.width + 3 else { throw Failure.malformed }
                let relative = Int64(Int16(bitPattern: UInt16(try prefix.uint(number.width..<(number.width + 2)))))
                guard try add(timestamp, relative) == cue.start,
                      prefix[prefix.startIndex + number.width + 2] & 0x0E == 0 else { throw Failure.unsupported }
                hasBlock = true
            case 0x9B:
                guard duration == nil, Int64(prefix.count) == child.end - child.payload else { throw Failure.malformed }
                duration = try signed(prefix.uint(0..<prefix.count))
            case 0xFB, 0xA4:
                throw Failure.unsupported
            default: break
            }
        }
        try lookup.checkTime()
        guard hasBlock, let duration, duration > 0 else { throw Failure.unsupported }
        _ = try add(cue.start, duration)
        return Cue(trackNumber: cue.trackNumber, start: cue.start, duration: duration,
                   clusterOffset: cue.clusterOffset, relativeOffset: position - cluster.payload)
    }

    private static func load(from reader: any NativeMediaByteReader, allowsIndexedPGS: Bool) throws -> Self {
        let length = try reader.size()
        guard length > 0 else { throw Failure.malformed }
        let source = Source(reader: reader, length: length)
        let ebml = try source.header(at: 0)
        guard ebml.id == 0x1A45_DFA3 else { throw Failure.unsupported }
        let headerBytes = try source.payload(ebml, maximum: 65_536)
        let header = try headerBytes.elements()
        let type = try header.one(0x4282)
        guard let documentType = String(data: headerBytes.subdata(in: type.range), encoding: .utf8),
              ["matroska", "webm"].contains(documentType) else { throw Failure.unsupported }
        let segment = try source.header(at: ebml.end)
        guard segment.id == 0x1853_8067 else { throw Failure.unsupported }
        var positions: [UInt64: Int64] = [:]
        var seekHeads: [Int64] = [], visited = Set<Int64>()
        var cursor = segment.payload
        for _ in 0..<64 {
            let element = try source.header(at: cursor, limit: segment.end)
            if element.id == 0x1F43_B675 { break }
            if [0x1549_A966, 0x1654_AE6B, 0x1C53_BB6B].contains(element.id) { positions[element.id] = cursor }
            if element.id == 0x114D_9B74 { seekHeads.append(cursor) }
            cursor = element.end
            if cursor == segment.end { break }
        }
        while let next = seekHeads.popLast() {
            if visited.contains(next) { continue }
            guard visited.count < 8 else { throw Failure.limitExceeded }
            visited.insert(next)
            let head = try source.header(at: next, limit: segment.end)
            guard head.id == 0x114D_9B74 else { throw Failure.malformed }
            let bytes = try source.payload(head, maximum: 1_024 * 1_024)
            for seek in try bytes.elements() where seek.id == 0x4DBB {
                let fields = try bytes.elements(in: seek.range)
                let id = try fields.one(0x53AB), offset = try fields.one(0x53AC)
                let target = try bytes.uint(id.range)
                let position = try add(segment.payload, signed(bytes.uint(offset.range)))
                guard position >= segment.payload, position < segment.end else { throw Failure.malformed }
                if target == 0x114D_9B74 { seekHeads.append(position) }
                else if [0x1549_A966, 0x1654_AE6B, 0x1C53_BB6B].contains(target) {
                    if let previous = positions[target], previous != position { throw Failure.malformed }
                    positions[target] = position
                }
            }
        }
        func metadata(_ id: UInt64, maximum: Int) throws -> Data {
            guard let offset = positions[id] else { throw Failure.unsupported }
            let element = try source.header(at: offset, limit: segment.end)
            guard element.id == id else { throw Failure.malformed }
            return try source.payload(element, maximum: maximum)
        }
        let info = try metadata(0x1549_A966, maximum: 1_024 * 1_024)
        let infoFields = try info.elements()
        let scaleField = try infoFields.optional(0x2AD7_B1)
        let scale = try scaleField.map { try signed(info.uint($0.range)) } ?? 1_000_000
        let durationField = try infoFields.one(0x4489)
        let durationBits = try info.uint(durationField.range)
        let duration: Double
        switch durationField.range.count {
        case 4: duration = Double(Float(bitPattern: UInt32(durationBits)))
        case 8: duration = Double(bitPattern: durationBits)
        default: throw Failure.malformed
        }
        guard scale > 0, scale <= 1_000_000_000, duration.isFinite, duration > 0, duration < Double(Int64.max) else { throw Failure.unsupported }
        let trackBytes = try metadata(0x1654_AE6B, maximum: 4 * 1_024 * 1_024)
        var tracks: [Track] = []
        for entry in try trackBytes.elements() where entry.id == 0xAE {
            guard tracks.count < 32 else { throw Failure.limitExceeded }
            let fields = try trackBytes.elements(in: entry.range)
            let numberField = try fields.one(0xD7), typeField = try fields.one(0x83), codecField = try fields.one(0x86)
            let number = try trackBytes.uint(numberField.range), kind = try trackBytes.uint(typeField.range)
            guard number > 0, !tracks.contains(where: { $0.number == number }), codecField.range.count <= 128,
                  let codec = String(data: trackBytes.subdata(in: codecField.range), encoding: .utf8) else { throw Failure.malformed }
            guard try fields.optional(0x6D80) == nil else { throw Failure.unsupported }
            if let scaling = try fields.optional(0x2331_4F) {
                let bits = try trackBytes.uint(scaling.range)
                let value = scaling.range.count == 4 ? Double(Float(bitPattern: UInt32(bits))) : scaling.range.count == 8 ? Double(bitPattern: bits) : .nan
                guard value == 1 else { throw Failure.unsupported }
            }
            let delay = try fields.optional(0x56AA).map { try signed(trackBytes.uint($0.range)) } ?? 0
            let preroll = try fields.optional(0x56BB).map { try signed(trackBytes.uint($0.range)) } ?? 0
            if kind == 17, delay != 0 { throw Failure.unsupported }
            let extra = try fields.optional(0x63A2).map { field -> Data in
                guard field.range.count <= 1_024 * 1_024 else { throw Failure.limitExceeded }
                return trackBytes.subdata(in: field.range)
            } ?? Data()
            var audioChannels: Int?, audioBitDepth: Int?, audioSampleRate: Double?, audioOutputSampleRate: Double?
            let pcmDepths = NativePCMSourceFormat.bitDepths(forMatroskaID: codec)
            let isMPEGAudio = NativeMPEGAudioSourceFormat.containsMatroskaID(codec)
            let isALAC = codec == "A_ALAC"
            let isParametricStereo: Bool
            if kind == 2, codec == "A_AAC" || codec.hasPrefix("A_AAC/"),
               case .highEfficiencyV2? = NativeAACAudioConfiguration(extra) {
                isParametricStereo = true
            } else {
                isParametricStereo = false
            }
            if codec == "A_OPUS" || codec == "A_VORBIS" || pcmDepths != nil || isMPEGAudio || isALAC || isParametricStereo {
                let channels: UInt64
                if let audio = try fields.optional(0xE1) {
                    let values = try trackBytes.elements(in: audio.range)
                    channels = try values.optional(0x9F).map { try trackBytes.uint($0.range) } ?? 1
                    if let pcmDepths {
                        guard let depth = try values.optional(0x6264) else { throw Failure.unsupported }
                        let depthValue = try trackBytes.uint(depth.range)
                        guard let bitDepth = Int(exactly: depthValue), pcmDepths.contains(bitDepth) else { throw Failure.unsupported }
                        audioBitDepth = bitDepth
                    } else if isALAC, let depth = try values.optional(0x6264) {
                        guard let bitDepth = Int(exactly: try trackBytes.uint(depth.range)),
                              [16, 24].contains(bitDepth) else { throw Failure.unsupported }
                        audioBitDepth = bitDepth
                    }
                    func sampleRate(_ id: UInt64) throws -> Double {
                        guard let field = try values.optional(id), [4, 8].contains(field.range.count) else { throw Failure.unsupported }
                        let bits = try trackBytes.uint(field.range)
                        let rate = field.range.count == 4 ? Double(Float(bitPattern: UInt32(bits))) : Double(bitPattern: bits)
                        guard rate.isFinite, (8_000...192_000).contains(rate) else { throw Failure.unsupported }
                        return rate
                    }
                    if pcmDepths != nil || isMPEGAudio || isALAC || isParametricStereo { audioSampleRate = try sampleRate(0xB5) }
                    if isParametricStereo { audioOutputSampleRate = try sampleRate(0x78B5) }
                    if isALAC, try values.optional(0x78B5) != nil { audioOutputSampleRate = try sampleRate(0x78B5) }
                } else { channels = 1 }
                guard (1...255).contains(channels) else { throw Failure.unsupported }
                audioChannels = Int(channels)
            }
            if kind == 1, let video = try fields.optional(0xE0) {
                let properties = try trackBytes.elements(in: video.range)
                // FFmpeg may report yuv420p even when WebM carries a separate
                // alpha plane. Opaque native renditions must not discard it.
                if let alpha = try properties.optional(0x53C0) {
                    guard try trackBytes.uint(alpha.range) == 0 else { throw Failure.unsupported }
                }
                if codec == "V_VP8" {
                    guard extra.isEmpty else { throw Failure.unsupported }
                    // An opaque AVC conversion must not discard authored
                    // crop, stereo placement, or projection information.
                    for id: UInt64 in [0x54AA, 0x54BB, 0x54CC, 0x54DD, 0x53B8, 0x53B9] {
                        if let property = try properties.optional(id), try trackBytes.uint(property.range) != 0 {
                            throw Failure.unsupported
                        }
                    }
                    guard try properties.optional(0x7670) == nil else { throw Failure.unsupported }
                }
            }
            if documentType == "webm" {
                let supported: Bool
                switch kind {
                case 1: supported = ["V_VP8", "V_VP9", "V_AV1"].contains(codec)
                case 2: supported = ["A_VORBIS", "A_OPUS"].contains(codec)
                case 17: supported = ["D_WEBVTT/SUBTITLES", "D_WEBVTT/CAPTIONS"].contains(codec) && extra.isEmpty
                default: supported = false
                }
                guard supported else { throw Failure.unsupported }
            }
            let defaultDuration = try fields.optional(0x23E383).map { try signed(trackBytes.uint($0.range)) }
            if let defaultDuration { guard defaultDuration > 0 else { throw Failure.malformed } }
            let track = Track(number: number, type: kind, codecID: codec, codecPrivate: extra, defaultDurationNanoseconds: defaultDuration,
                                codecDelayNanoseconds: delay, seekPreRollNanoseconds: preroll, audioChannels: audioChannels,
                                audioBitDepth: audioBitDepth, audioSampleRate: audioSampleRate, audioOutputSampleRate: audioOutputSampleRate)
            if track.isMatroskaWebVTT {
                guard track.matroskaWebVTTHeader != nil, try fields.optional(0x41E4) == nil else { throw Failure.unsupported }
            }
            tracks.append(track)
        }
        guard !tracks.isEmpty else { throw Failure.malformed }
        let isLocalFile = reader is NativeMediaFileReader
        let http = reader as? NativeMediaHTTPRangeReader
        let rangeRecoveryPin = (!segment.unknownSize && http?.maximumReadAheadBytes == 32 * 1_024
            && positions[0x1C53_BB6B] == nil) ? http?.representationPin : nil
        let recoversRemoteCues = rangeRecoveryPin != nil
        let clock = ContinuousClock()
        let remoteRecoveryDeadline = recoversRemoteCues ? clock.now + .seconds(2) : nil
        var recoveredClusters: [Int64: Source.Element]?
        if positions[0x1C53_BB6B] == nil, isLocalFile || recoversRemoteCues {
            // Follow declared top-level sizes, never scan packet bytes for an
            // ID. On HTTP, this exception is only for the bounded metadata
            // reader; don't spend decoder-sized reads or rebuild an index.
            var clusters: [Int64: Source.Element] = [:]
            let elementBudget = isLocalFile ? 16_384 : 32
            for _ in 0..<elementBudget {
                guard cursor < segment.end else { break }
                if let remoteRecoveryDeadline, clock.now >= remoteRecoveryDeadline { throw Failure.limitExceeded }
                let element = try source.header(at: cursor, limit: segment.end)
                if element.id == 0x1C53_BB6B {
                    guard positions[element.id] == nil else { throw Failure.malformed }
                    positions[element.id] = cursor
                } else if element.id == 0x1F43_B675 {
                    guard !element.unknownSize else { throw Failure.unsupported }
                    clusters[cursor] = element
                }
                cursor = element.end
            }
            guard cursor == segment.end else { throw Failure.limitExceeded }
            recoveredClusters = clusters
        }
        if positions[0x1C53_BB6B] == nil, isLocalFile, let recoveredClusters {
            let cues = try rebuildIndex(source: source, clusters: recoveredClusters, tracks: tracks, duration: duration, scale: scale)
            return Self(sourceLength: length, timestampScaleNanoseconds: scale, durationTicks: duration, tracks: tracks,
                        cues: cues, indexOrigin: .blockHeaders)
        }
        if let remoteRecoveryDeadline, clock.now >= remoteRecoveryDeadline { throw Failure.limitExceeded }
        let cueBytes = try metadata(0x1C53_BB6B, maximum: recoversRemoteCues ? 512 * 1_024 : 8 * 1_024 * 1_024)
        var cues: [Cue] = [], missingSubtitleDurations: [Int] = []
        for point in try cueBytes.elements() where point.id == 0xBB {
            let fields = try cueBytes.elements(in: point.range)
            let timeField = try fields.one(0xB3)
            let time = try signed(cueBytes.uint(timeField.range))
            for location in fields where location.id == 0xB7 {
                guard cues.count < 100_000 else { throw Failure.limitExceeded }
                let locationFields = try cueBytes.elements(in: location.range)
                let trackField = try locationFields.one(0xF7), clusterField = try locationFields.one(0xF1)
                let number = try cueBytes.uint(trackField.range)
                guard let track = tracks.first(where: { $0.number == number }) else { throw Failure.malformed }
                let position = try add(segment.payload, signed(cueBytes.uint(clusterField.range)))
                guard position >= segment.payload, position < segment.end,
                      recoveredClusters == nil || recoveredClusters?[position] != nil else { throw Failure.malformed }
                let relative = try locationFields.optional(0xF0).map { try signed(cueBytes.uint($0.range)) }
                let duration = try locationFields.optional(0xB2).map { try signed(cueBytes.uint($0.range)) }
                if let duration { guard duration > 0, !time.addingReportingOverflow(duration).overflow else { throw Failure.malformed } }
                if let state = try locationFields.optional(0xEA), try cueBytes.uint(state.range) != 0 { throw Failure.unsupported }
                // The physical bitmap scan doesn't depend on optional cue
                // relative positions or durations.
                if track.type == 17 && !(allowsIndexedPGS && track.isPGS) {
                    guard track.isIndexedTextSubtitle else { throw Failure.unsupported }
                    if duration == nil { missingSubtitleDurations.append(cues.count) }
                }
                cues.append(Cue(trackNumber: number, start: time, duration: duration, clusterOffset: position, relativeOffset: relative))
            }
        }
        guard !cues.isEmpty else { throw Failure.unsupported }
        var missingText = Set<UInt64>()
        for track in tracks where track.type == 1 || track.type == 17 {
            if allowsIndexedPGS && track.isPGS { continue }
            if !cues.contains(where: { $0.trackNumber == track.number }) {
                guard track.isIndexedTextSubtitle else { throw Failure.unsupported }
                missingText.insert(track.number)
            }
        }
        if !missingText.isEmpty {
            // Never chain two recovery scans or try to fix a contradictory
            // entry. The ordinary, fully indexed path needs no cluster walk.
            guard recoveredClusters == nil, missingSubtitleDurations.isEmpty,
                  !segment.unknownSize, segment.end == length else { throw Failure.unsupported }
            let catalog = Self(sourceLength: length, timestampScaleNanoseconds: scale, durationTicks: duration,
                               tracks: tracks, cues: cues)
            return try catalog.recoveringTextIndex(missingText, from: source, segment: segment, positions: positions)
        }
        if !missingSubtitleDurations.isEmpty {
            func recover() throws {
                var lookup = SubtitleIndexLookup(source: source, maximumHeaders: http == nil ? 32_768 : 4_096)
                for index in missingSubtitleDurations {
                    let corrected = try recoverSubtitleTiming(for: cues[index], segmentEnd: segment.end, lookup: &lookup)
                    cues[index] = corrected
                }
            }
            if let http {
                guard http.maximumReadAheadBytes <= 32 * 1_024, http.representationPin != nil else {
                    throw Failure.unsupported
                }
                do {
                    try http.withMetadataRequestBudget(64, seconds: 2, recover)
                } catch NativeMediaHTTPRangeReader.MetadataBudgetError.exceeded {
                    throw Failure.limitExceeded
                }
            } else {
                try recover()
            }
        }
        return Self(sourceLength: length, timestampScaleNanoseconds: scale, durationTicks: duration, tracks: tracks,
                    cues: cues, indexOrigin: recoveredClusters == nil ? .authored : .unlisted,
                    rangeRecoveryPin: rangeRecoveryPin,
                    localPGSRepresentationPin: allowsIndexedPGS ? (reader as? NativeMediaFileReader)?.representationPin : nil,
                    localPGSSegment: allowsIndexedPGS && !segment.unknownSize && segment.end == length
                        ? segment.payload..<segment.end : nil)
    }

    /// A video access point is not an inventory of clusters. Walk the entire
    /// finite Segment (including caption-only clusters), skipping packet bodies.
    /// Keep the authored seek coordinates; add only completely unlisted tracks.
    private func recoveringTextIndex(_ missing: Set<UInt64>, from source: Source, segment: Source.Element,
                                     positions: [UInt64: Int64]) throws -> Self {
        let http = source.reader as? NativeMediaHTTPRangeReader
        let owner: TextIndexOwner
        let pageBudget = 16
        if let local = source.reader as? NativeMediaFileReader {
            owner = .file(local.representationPin)
        } else if let http, http.maximumReadAheadBytes == 32 * 1_024, let pin = http.representationPin {
            // Don't spend the opening budget on a movie we already know
            // needs more metadata pages than this recovery permits.
            var pages = Set<Int64>()
            for cue in cues {
                pages.insert(cue.clusterOffset / Int64(http.maximumReadAheadBytes))
                guard pages.count <= pageBudget else { throw Failure.limitExceeded }
            }
            owner = .ranges(pin)
        } else {
            throw Failure.unsupported
        }
        let deadline = ContinuousClock.now + .seconds(2)
        func scan() throws -> [Cue] {
            var cursor = segment.payload, clusters: [Int64: Source.Element] = [:]
            var remaining = http == nil ? 16_384 : 128
            var metadata = positions
            while cursor < segment.end {
                guard remaining > 0, ContinuousClock.now < deadline else { throw Failure.limitExceeded }
                remaining -= 1
                let item = try source.header(at: cursor, limit: segment.end)
                guard !item.unknownSize else { throw Failure.unsupported }
                switch item.id {
                case 0x1F43_B675: clusters[cursor] = item
                case 0x1549_A966, 0x1654_AE6B, 0x1C53_BB6B:
                    guard metadata.removeValue(forKey: item.id) == cursor else { throw Failure.malformed }
                default: break
                }
                cursor = item.end
            }
            guard metadata.isEmpty, cues.allSatisfy({ clusters[$0.clusterOffset] != nil }) else { throw Failure.malformed }
            return try Self.rebuildIndex(source: source, clusters: clusters, tracks: tracks, duration: durationTicks,
                                         scale: timestampScaleNanoseconds, deadline: deadline,
                                         maximumHeaders: http == nil ? 600_000 : 4_096)
        }
        let physical: [Cue]
        do {
            physical = try http?.withMetadataRequestBudget(pageBudget, seconds: 2, scan) ?? scan()
        } catch NativeMediaHTTPRangeReader.MetadataBudgetError.exceeded {
            throw Failure.limitExceeded
        }
        struct Key: Hashable { let track: UInt64; let start: Int64 }
        var actual: [Key: Cue] = [:]
        let checked = Set(tracks.filter { $0.type == 1 || $0.type == 17 }.map(\.number))
        for cue in physical {
            let key = Key(track: cue.trackNumber, start: cue.start)
            guard actual.updateValue(cue, forKey: key) == nil else { throw Failure.unsupported }
        }
        for cue in cues where checked.contains(cue.trackNumber) {
            let key = Key(track: cue.trackNumber, start: cue.start)
            guard let block = actual.removeValue(forKey: key), block.clusterOffset == cue.clusterOffset,
                  cue.relativeOffset == nil || cue.relativeOffset == block.relativeOffset,
                  block.duration == nil || cue.duration == block.duration else { throw Failure.malformed }
        }
        // An existing partial subtitle index is not permission to merge
        // competing clocks. Video keyframes may legitimately be unlisted.
        guard actual.values.allSatisfy({ $0.duration == nil || missing.contains($0.trackNumber) }) else {
            throw Failure.unsupported
        }
        let additional = physical.filter { missing.contains($0.trackNumber) }
        guard additional.count <= 100_000 - cues.count, ContinuousClock.now < deadline else { throw Failure.limitExceeded }
        var result = Self(sourceLength: sourceLength, timestampScaleNanoseconds: timestampScaleNanoseconds,
                          durationTicks: durationTicks, tracks: tracks, cues: cues + additional)
        result.textIndexOwner = owner
        return result
    }

    private static func rebuildIndex(source: Source, clusters: [Int64: Source.Element], tracks: [Track],
                                     duration: Double, scale: Int64, deadline: ContinuousClock.Instant = .now + .seconds(2),
                                     maximumHeaders: Int = 600_000) throws -> [Cue] {
        guard let video = tracks.first(where: { $0.type == 1 }),
              tracks.filter({ $0.type == 1 }).count == 1, video.codecDelayNanoseconds == 0,
              scale <= 1_000_000, !clusters.isEmpty else { throw Failure.unsupported }
        let subtitles = tracks.filter { $0.type == 17 }
        guard subtitles.allSatisfy({ $0.isIndexedTextSubtitle && $0.codecDelayNanoseconds == 0 }) else { throw Failure.unsupported }
        let trackNumbers = Set(tracks.map(\.number)), captionNumbers = Set(subtitles.map(\.number))
        var visibleTracks = Set<UInt64>(), cues: [Cue] = []
        var remainingHeaders = maximumHeaders
        let clock = ContinuousClock()
        func step(_ cursor: Int64, limit: Int64) throws -> (Source.Element, Data) {
            guard remainingHeaders > 0 else { throw Failure.limitExceeded }
            remainingHeaders -= 1
            if remainingHeaders.isMultiple(of: 128), clock.now >= deadline { throw Failure.limitExceeded }
            return try source.headerAndPrefix(at: cursor, limit: limit, lookahead: 11)
        }
        func block(_ prefix: Data, length: Int64) throws -> (track: UInt64, time: Int64, flags: UInt8) {
            let number = try prefix.vint(at: 0, identity: false, limit: prefix.count)
            guard trackNumbers.contains(number.value), prefix.count >= number.width + 3, length > number.width + 3 else {
                throw Failure.malformed
            }
            let time = Int64(Int16(bitPattern: UInt16(try prefix.uint(number.width..<(number.width + 2)))))
            return (number.value, time, prefix[prefix.startIndex + number.width + 2])
        }
        for (offset, cluster) in clusters.sorted(by: { $0.key < $1.key }) {
            var scan = cluster.payload, clusterTime: Int64?, elementCount = 0
            while scan < cluster.end {
                let position = scan
                let (element, prefix) = try step(scan, limit: cluster.end)
                scan = element.end
                elementCount += 1
                if element.id == 0xE7 {
                    guard clusterTime == nil, (1...8).contains(prefix.count),
                          Int64(prefix.count) == element.end - element.payload else { throw Failure.malformed }
                    // The indexed caption reader locates the clock in the
                    // first 64 children when loading the matching payload.
                    guard subtitles.isEmpty || elementCount <= 64 else { throw Failure.unsupported }
                    clusterTime = try signed(prefix.uint(0..<prefix.count))
                    continue
                }
                if element.id == 0xAF { throw Failure.unsupported } // EncryptedBlock
                guard element.id == 0xA3 || element.id == 0xA0 else { continue }
                guard let clusterTime else { throw Failure.malformed }
                var parsed: (track: UInt64, time: Int64, flags: UInt8)?
                var hasReference = false, hasCodecState = false, blockDuration: Int64?
                if element.id == 0xA3 {
                    parsed = try block(prefix, length: element.end - element.payload)
                } else {
                    var field = element.payload
                    while field < element.end {
                        let (child, bytes) = try step(field, limit: element.end)
                        field = child.end
                        switch child.id {
                        case 0xA1:
                            guard parsed == nil else { throw Failure.malformed }
                            parsed = try block(bytes, length: child.end - child.payload)
                        case 0xFB: hasReference = true
                        case 0xA4: hasCodecState = true
                        case 0x9B:
                            guard blockDuration == nil, (1...8).contains(bytes.count),
                                  Int64(bytes.count) == child.end - child.payload else { throw Failure.malformed }
                            blockDuration = try signed(bytes.uint(0..<bytes.count))
                        default: break
                        }
                    }
                }
                guard let parsed else { throw Failure.malformed }
                let isCaption = captionNumbers.contains(parsed.track)
                guard parsed.track == video.number || isCaption else { continue }
                guard !hasCodecState else { throw Failure.unsupported }
                if isCaption {
                    guard element.id == 0xA0, element.end - element.payload <= 65_536, let blockDuration, blockDuration > 0,
                          parsed.flags & 0x0E == 0, !hasReference else { throw Failure.unsupported }
                } else {
                    // Neither an invisible/laced block nor an inter-frame
                    // dependency can be promoted to a random-access point.
                    guard parsed.flags & 0x0E == 0,
                          element.id == 0xA3 ? parsed.flags & 0x80 != 0 : !hasReference else { continue }
                }
                let start = try add(clusterTime, parsed.time)
                guard start >= 0, Double(start) < duration else { throw Failure.unsupported }
                if let blockDuration { _ = try add(start, blockDuration) }
                guard cues.count < 100_000 else { throw Failure.limitExceeded }
                cues.append(Cue(trackNumber: parsed.track, start: start, duration: isCaption ? blockDuration : nil,
                                clusterOffset: offset, relativeOffset: position - cluster.payload))
                visibleTracks.insert(parsed.track)
                // For video-only inventory the first marked access point per
                // cluster is sufficient when the bounded GOP check below passes.
                if !isCaption, subtitles.isEmpty { break }
            }
            guard clusterTime != nil else { throw Failure.malformed }
        }
        guard clock.now < deadline else { throw Failure.limitExceeded }
        guard visibleTracks == captionNumbers.union([video.number]) else { throw Failure.unsupported }
        cues.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.clusterOffset != $1.clusterOffset { return $0.clusterOffset < $1.clusterOffset }
            return ($0.relativeOffset ?? 0) < ($1.relativeOffset ?? 0)
        }
        let starts = cues.filter { $0.trackNumber == video.number }.map(\.start)
        let maximumGap = 30_000_000_000 / scale
        guard starts.count <= 20_000, starts.first == 0, let last = starts.last,
              duration - Double(last) <= Double(maximumGap),
              zip(starts, starts.dropFirst()).allSatisfy({ $0 < $1 && $1 - $0 <= maximumGap })
        else { throw Failure.unsupported }
        return cues
    }

    private static func signed(_ value: UInt64) throws -> Int64 { guard value <= UInt64(Int64.max) else { throw Failure.malformed }; return Int64(value) }
    private static func add(_ lhs: Int64, _ rhs: Int64) throws -> Int64 {
        let result = lhs.addingReportingOverflow(rhs)
        guard !result.overflow else { throw Failure.malformed }
        return result.partialValue
    }

    private struct Source {
        struct Element { let id: UInt64; let payload: Int64; let end: Int64; let unknownSize: Bool }
        let reader: any NativeMediaByteReader
        let length: Int64
        func bytes(at position: Int64, count: Int) throws -> Data {
            guard position >= 0, count >= 0, count <= 8 * 1_024 * 1_024, Int64(count) <= length - position else { throw Failure.limitExceeded }
            _ = try reader.seek(to: position, relativeTo: SEEK_SET)
            var result = Data(count: count)
            try result.withUnsafeMutableBytes { buffer in
                var offset = 0
                while offset < count {
                    let amount = try reader.read(into: buffer.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: offset), count: count - offset)
                    guard amount > 0, amount <= count - offset else { throw Failure.malformed }
                    offset += amount
                }
            }
            return result
        }
        func header(at position: Int64, limit: Int64? = nil) throws -> Element {
            try headerAndPrefix(at: position, limit: limit ?? length, lookahead: 0).0
        }
        func headerAndPrefix(at position: Int64, limit: Int64, lookahead: Int) throws -> (Element, Data) {
            let bound = min(limit, length)
            guard position >= 0, position < bound else { throw Failure.malformed }
            let data = try bytes(at: position, count: Int(min(Int64(16 + lookahead), bound - position)))
            let id = try data.vint(at: 0, identity: true, limit: data.count)
            let size = try data.vint(at: id.width, identity: false, limit: data.count)
            let start = try NativeMatroskaCueCatalog.add(position, Int64(id.width + size.width))
            if size.unknown {
                guard [0x1853_8067, 0x1F43_B675].contains(id.value) else { throw Failure.unsupported }
                return (Element(id: id.value, payload: start, end: bound, unknownSize: true), Data())
            }
            let end = try NativeMatroskaCueCatalog.add(start, NativeMatroskaCueCatalog.signed(size.value))
            guard end <= bound else { throw Failure.malformed }
            let element = Element(id: id.value, payload: start, end: end, unknownSize: false)
            guard lookahead > 0 else { return (element, Data()) }
            let headerCount = id.width + size.width
            let prefixCount = min(lookahead, Int(end - start), data.count - headerCount)
            return (element, data[headerCount..<(headerCount + prefixCount)])
        }
        func payload(_ element: Element, maximum: Int) throws -> Data {
            guard element.end - element.payload <= Int64(maximum) else { throw Failure.limitExceeded }
            return try bytes(at: element.payload, count: Int(element.end - element.payload))
        }
    }
}

private struct NativeEBMLElement {
    let id: UInt64
    let range: Range<Int>
}

private extension Data {
    func uint(_ range: Range<Int>) throws -> UInt64 {
        guard range.lowerBound >= 0, range.upperBound <= count, (1...8).contains(range.count) else { throw NativeMatroskaCueCatalog.Failure.malformed }
        return range.reduce(0) { ($0 << 8) | UInt64(self[startIndex + $1]) }
    }
    func vint(at offset: Int, identity: Bool, limit: Int) throws -> (value: UInt64, width: Int, unknown: Bool) {
        guard offset >= 0, offset < limit, limit <= count else { throw NativeMatroskaCueCatalog.Failure.malformed }
        let first = self[startIndex + offset]
        guard first != 0, let width = (1...8).first(where: { first & (1 << (8 - $0)) != 0 }),
              width <= limit - offset, !identity || width <= 4 else { throw NativeMatroskaCueCatalog.Failure.malformed }
        let mask: UInt64 = (1 << (7 * width)) - 1
        let raw = try uint(offset..<(offset + width))
        return (identity ? raw : raw & mask, width, !identity && raw & mask == mask)
    }
    func elements(in range: Range<Int>? = nil) throws -> [NativeEBMLElement] {
        let range = range ?? 0..<count
        guard range.lowerBound >= 0, range.upperBound <= count else { throw NativeMatroskaCueCatalog.Failure.malformed }
        var cursor = range.lowerBound, result: [NativeEBMLElement] = []
        while cursor < range.upperBound {
            guard result.count < 100_000 else { throw NativeMatroskaCueCatalog.Failure.limitExceeded }
            let id = try vint(at: cursor, identity: true, limit: range.upperBound)
            let size = try vint(at: cursor + id.width, identity: false, limit: range.upperBound)
            let start = cursor + id.width + size.width
            guard !size.unknown, size.value <= UInt64(range.upperBound - start) else { throw NativeMatroskaCueCatalog.Failure.malformed }
            let end = start + Int(size.value)
            result.append(NativeEBMLElement(id: id.value, range: start..<end))
            cursor = end
        }
        return result
    }
}

private extension Array where Element == NativeEBMLElement {
    func optional(_ id: UInt64) throws -> NativeEBMLElement? {
        let entries = filter { $0.id == id }
        guard entries.count <= 1 else { throw NativeMatroskaCueCatalog.Failure.malformed }
        return entries.first
    }
    func one(_ id: UInt64) throws -> NativeEBMLElement {
        guard let value = try optional(id) else { throw NativeMatroskaCueCatalog.Failure.malformed }
        return value
    }
}
