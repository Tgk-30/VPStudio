import AVFoundation
import CoreMedia
import Foundation

/// Source-global timed-text intervals from authored samples and edits. Querying
/// a cold segment reads only intersecting sample payloads, not preceding video.
struct NativeISOSubtitleTrack: Sendable {
    enum Failure: Error, Equatable { case malformed, unsupported, invalidExecutor, invalidTiming, limitExceeded, truncated }
    private struct Entry: Sendable {
        let sample: Int
        let start: CMTime
        let end: CMTime
    }
    private let track: NativeISOSampleCatalog.Track
    private let sourceLength: Int64
    private let duration: CMTime
    private let nativeTrackIndex: Int32
    private let entries: [Entry]
    // Median-indexed interval tree: index of each subtree's greatest cue end.
    // Four bytes per entry, rather than another full CMTime per tree node.
    private let maximumEnds: [Int32]

    var sourceTrackID: CMPersistentTrackID { track.id }
    var outputTrackIndex: Int32 { nativeTrackIndex }
    var sourceByteCount: Int64 { sourceLength }
    let isForced: Bool

    init(catalog: NativeISOSampleCatalog, trackID: CMPersistentTrackID, nativeTrackIndex: Int32) throws {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        guard (0..<32).contains(nativeTrackIndex),
              let track = catalog.tracks.first(where: { $0.id == trackID }),
              !track.formats.isEmpty, track.timeScale > 0 else { throw Failure.unsupported }
        let flags = Set(try track.formats.map { try NativeTX3GSample.isEntireTrackForced($0.description) })
        guard flags.count == 1, let isForced = flags.first else { throw Failure.unsupported }
        var entries: [Entry] = []
        for (index, sample) in track.samples.enumerated() {
            if index % 64 == 0 { try Task.checkCancellation() }
            guard sample.cursorDuration >= 0 else { throw Failure.invalidTiming }
            if sample.cursorDuration == 0 { continue }
            let start = CMTime(value: sample.presentation, timescale: track.timeScale)
            let end = try Self.add(start, CMTime(value: sample.cursorDuration, timescale: track.timeScale))
            for edit in track.edits {
                guard let source = edit.source else { continue }
                let first = max(start, source.start), last = min(end, CMTimeRangeGetEnd(source))
                if last <= first { continue }
                let mappedFirst = CMTimeMapTimeFromRangeToRange(first, fromRange: source, toRange: edit.target)
                let mappedLast = CMTimeMapTimeFromRangeToRange(last, fromRange: source, toRange: edit.target)
                guard Self.exact(mappedFirst), Self.exact(mappedLast), mappedFirst >= .zero,
                      mappedLast > mappedFirst, mappedLast <= catalog.duration else { throw Failure.invalidTiming }
                guard entries.count < 1_000_000 else { throw Failure.limitExceeded }
                entries.append(Entry(sample: index, start: mappedFirst, end: mappedLast))
            }
        }
        entries.sort { $0.start == $1.start ? ($0.end == $1.end ? $0.sample < $1.sample : $0.end < $1.end) : $0.start < $1.start }
        var maximumEnds = [Int32](repeating: 0, count: entries.count)
        func build(_ low: Int, _ high: Int) -> Int? {
            if low >= high { return nil }
            let middle = low + (high - low) / 2
            var greatest = middle
            for child in [build(low, middle), build(middle + 1, high)].compactMap({ $0 }) {
                if entries[child].end > entries[greatest].end { greatest = child }
            }
            maximumEnds[middle] = Int32(greatest)
            return greatest
        }
        _ = build(0, entries.count)
        self.track = track; self.sourceLength = catalog.sourceLength; duration = catalog.duration
        self.isForced = isForced
        self.nativeTrackIndex = nativeTrackIndex; self.entries = entries; self.maximumEnds = maximumEnds
    }

    func interval(sourceRange: CMTimeRange, timestampShiftMicroseconds: Int64,
                  timing: NativeIndexedSubtitleTiming? = nil, from reader: any NativeMediaByteReader) throws -> NativeSubtitleInterval {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        let sourceEnd = CMTimeRangeGetEnd(sourceRange)
        guard Self.exact(sourceRange.start), Self.exact(sourceRange.duration), Self.exact(sourceEnd),
              sourceRange.start >= .zero, sourceRange.duration > .zero, sourceEnd <= duration,
              timestampShiftMicroseconds >= 0 else { throw Failure.invalidTiming }
        try Task.checkCancellation()
        guard try reader.size() == sourceLength else { throw Failure.malformed }
        // Only video segment boundaries must be sync samples. The text
        // lookup may start between them, in the presentation edit timeline.
        let delta = CMTime(value: timing?.milliseconds ?? 0, timescale: 1_000)
        let lower = timing == nil ? sourceRange.start : max(.zero, try Self.add(sourceRange.start, delta))
        let upper = timing == nil ? sourceEnd : min(duration, try Self.add(sourceEnd, delta))
        var selected: [Entry] = []
        func query(_ low: Int, _ high: Int) throws {
            if low >= high { return }
            let middle = low + (high - low) / 2
            if entries[Int(maximumEnds[middle])].end <= lower || entries[low].start >= upper { return }
            try query(low, middle)
            let entry = entries[middle]
            if entry.start < upper && entry.end > lower {
                guard selected.count < 1_024 else { throw Failure.limitExceeded }
                selected.append(entry)
            }
            if entry.start < upper { try query(middle + 1, high) }
        }
        if upper > lower { try query(0, entries.count) }
        let cues = try decodeCues(selected, from: reader, shiftMicroseconds: timestampShiftMicroseconds,
                                  byteLimit: 4 * 1_024 * 1_024)
        let shift = CMTime(value: timestampShiftMicroseconds, timescale: 1_000_000)
        let first = try Self.milliseconds(Self.add(sourceRange.start, shift))
        let last = try Self.milliseconds(Self.add(sourceEnd, shift))
        guard last > first else { throw Failure.invalidTiming }
        return NativeSubtitleInterval(cues: cues, startMilliseconds: first, endMilliseconds: last,
                                      clockOffsetSeconds: Double(timestampShiftMicroseconds) / 1_000_000)
    }

    /// A plain, source-clock copy. Never extend a cue into a gap or make a
    /// forced-only option display the whole dialogue track.
    func textCopy(from reader: any NativeMediaByteReader) throws -> SubtitleCueTimeline {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        guard !isForced, try reader.size() == sourceLength else { throw Failure.unsupported }
        guard entries.count <= SubtitleTranslationPolicy.maximumCues * 3 else { throw SubtitleTranslationError.tooLarge }
        let cues = try decodeCues(entries, from: reader, shiftMicroseconds: 0, byteLimit: 2 * 1_024 * 1_024)
        let plain = cues.enumerated().map { index, cue in
            let scale = Double(cue.timeBase.denominator)
            return SubtitleParser.SubtitleCue(id: index, startTime: Double(cue.start) / scale,
                endTime: (Double(cue.start) + Double(cue.duration)) / scale,
                text: SubtitleParser.plainTextFromCuePayload(cue.text))
        }
        try SubtitleTranslationPolicy.validateSource(plain)
        return SubtitleCueTimeline(cues: plain)
    }

    private func decodeCues(_ selection: [Entry], from reader: any NativeMediaByteReader,
                            shiftMicroseconds: Int64, byteLimit: Int) throws -> [NativeSubtitleCue] {
        let cursor = try reader.seek(to: 0, relativeTo: SEEK_CUR)
        do {
            let shift = CMTime(value: shiftMicroseconds, timescale: 1_000_000)
            var cues: [NativeSubtitleCue] = [], decoded: [Int: String?] = [:], bytesRead = 0
            for entry in selection {
                try Task.checkCancellation()
                let sample = track.samples[entry.sample]
                let text: String?
                if let cached = decoded[entry.sample] { text = cached }
                else {
                    guard sample.byteCount >= 2, sample.byteCount <= 32_768,
                          Int(sample.byteCount) <= byteLimit - bytesRead,
                          sample.byteOffset >= 0, sample.byteOffset <= sourceLength,
                          Int64(sample.byteCount) <= sourceLength - sample.byteOffset,
                          Int(sample.formatIndex) < track.formats.count else { throw Failure.limitExceeded }
                    guard try reader.seek(to: sample.byteOffset, relativeTo: SEEK_SET) == sample.byteOffset else { throw Failure.malformed }
                    var data = Data(count: Int(sample.byteCount)), offset = 0
                    while offset < data.count {
                        try Task.checkCancellation()
                        let remaining = data.count - offset
                        let count = try data.withUnsafeMutableBytes { bytes in
                            try reader.read(into: bytes.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: offset), count: remaining)
                        }
                        guard count > 0, count <= remaining else { throw Failure.truncated }
                        offset += count
                    }
                    bytesRead += data.count
                    let style = try Self.defaultStyle(track.formats[Int(sample.formatIndex)].description)
                    text = try NativeTX3GSample(data: data).nativeMarkup(defaultStyle: style, trackIsForced: isForced)
                    decoded[entry.sample] = .some(text)
                }
                guard let text else { continue }
                let start = try Self.add(entry.start, shift), end = try Self.add(entry.end, shift)
                let interval = CMTimeSubtract(end, start)
                guard Self.exact(interval), interval > .zero else { throw Failure.invalidTiming }
                var a = Int64(start.timescale), b = Int64(interval.timescale)
                while b != 0 { (a, b) = (b, a % b) }
                let common = Int64(start.timescale) / a * Int64(interval.timescale)
                guard common <= Int64(Int32.max) else { throw Failure.invalidTiming }
                let scale = Int32(common)
                let first = CMTimeConvertScale(start, timescale: scale, method: .roundTowardZero)
                let length = CMTimeConvertScale(interval, timescale: scale, method: .roundTowardZero)
                guard Self.exact(first), Self.exact(length), first == start, length == interval else { throw Failure.invalidTiming }
                cues.append(NativeSubtitleCue(trackIndex: nativeTrackIndex, start: first.value, duration: length.value,
                                              timeBase: .init(numerator: 1, denominator: scale), text: text))
            }
            _ = try reader.seek(to: cursor, relativeTo: SEEK_SET)
            return cues
        } catch {
            _ = try? reader.seek(to: cursor, relativeTo: SEEK_SET)
            throw error
        }
    }

    private static func exact(_ time: CMTime) -> Bool {
        time.isNumeric && time.timescale > 0 && time.epoch == 0 && !time.flags.contains(.hasBeenRounded)
    }

    private static func add(_ lhs: CMTime, _ rhs: CMTime) throws -> CMTime {
        let (first, second) = try aligned(lhs, rhs)
        let result = CMTimeAdd(first, second)
        guard exact(result) else { throw Failure.invalidTiming }
        return result
    }

    static func exactRange(start: CMTime, end: CMTime) throws -> CMTimeRange {
        let (first, last) = try aligned(start, end)
        let range = CMTimeRange(start: first, end: last)
        guard exact(range.duration), range.duration > .zero else { throw Failure.invalidTiming }
        return range
    }

    // CMTimeAdd/Subtract can round to the larger input scale rather than their
    // LCM. A 48 kHz audio tail plus a microsecond origin needs an exact common
    // scale; accepting its rounded flag would corrupt the authored boundary.
    private static func aligned(_ lhs: CMTime, _ rhs: CMTime) throws -> (CMTime, CMTime) {
        guard exact(lhs), exact(rhs) else { throw Failure.invalidTiming }
        var a = Int64(lhs.timescale), b = Int64(rhs.timescale)
        while b != 0 { (a, b) = (b, a % b) }
        let common = Int64(lhs.timescale) / a * Int64(rhs.timescale)
        guard common <= Int64(Int32.max) else { throw Failure.invalidTiming }
        let first = CMTimeConvertScale(lhs, timescale: Int32(common), method: .roundTowardZero)
        let second = CMTimeConvertScale(rhs, timescale: Int32(common), method: .roundTowardZero)
        guard exact(first), exact(second) else { throw Failure.invalidTiming }
        return (first, second)
    }

    private static func milliseconds(_ time: CMTime) throws -> Int64 {
        guard exact(time) else { throw Failure.invalidTiming }
        let result = CMTimeConvertScale(time, timescale: 1_000, method: .roundHalfAwayFromZero)
        guard result.isNumeric, result.epoch == 0 else { throw Failure.invalidTiming }
        return result.value
    }

    private static func defaultStyle(_ description: CMFormatDescription) throws -> NativeTX3GSample.Style {
        var font: UInt16 = 0, bold: DarwinBoolean = false, italic: DarwinBoolean = false, underline: DarwinBoolean = false
        var size: CGFloat = 0, colors = [CGFloat](repeating: 0, count: 4)
        let status = colors.withUnsafeMutableBufferPointer {
            CMTextFormatDescriptionGetDefaultStyle(description, localFontIDOut: &font, boldOut: &bold,
                italicOut: &italic, underlineOut: &underline, fontSizeOut: &size, colorComponentsOut: $0.baseAddress)
        }
        var flags: CMTextDisplayFlags = 0, horizontal: CMTextJustificationValue = 0, vertical: CMTextJustificationValue = 0
        var box = CGRect.zero
        guard status == noErr,
              CMTextFormatDescriptionGetDisplayFlags(description, displayFlagsOut: &flags) == noErr,
              CMTextFormatDescriptionGetJustification(description, horizontalOut: &horizontal, verticalOut: &vertical) == noErr,
              CMTextFormatDescriptionGetDefaultTextBox(description, originIsAtTopLeft: true, heightOfTextTrack: 0, defaultTextBoxOut: &box) == noErr,
              flags & ~0xc0000000 == 0, horizontal == 1, vertical == -1, box == .zero,
              colors.allSatisfy({ $0 == 1 }), let fontSize = UInt8(exactly: size) else { throw Failure.unsupported }
        var name: CFString?
        guard CMTextFormatDescriptionGetFontName(description, localFontID: font, fontNameOut: &name) == noErr,
              let name, ["arial", "helvetica", "sans-serif"].contains((name as String).lowercased()) else { throw Failure.unsupported }
        let face: UInt8 = (bold.boolValue ? 1 : 0) | (italic.boolValue ? 2 : 0) | (underline.boolValue ? 4 : 0)
        return .init(start: 0, end: 0, fontID: font, flags: face, fontSize: fontSize, color: 0xffffffff)
    }
}


enum NativeLocalEmbeddedTextCopy {
    enum Selection: Sendable, Equatable {
        case onlyTrack
        case language(String, inventory: [String])

        var language: String? {
            if case .language(let tag, _) = self { return tag }
            return nil
        }
    }

    struct Request: Sendable, Equatable {
        let fileURL: URL
        let selection: Selection
    }

    private static let knownLanguages = Set(Locale.LanguageCode.isoLanguageCodes.map(\.identifier))
    private static let maximumTracks = 8

    static func languageKey(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 64 else { return nil }
        let parts = raw.lowercased().split(separator: "-", omittingEmptySubsequences: false)
        guard let base = parts.first, (2...3).contains(base.utf8.count),
              base.utf8.allSatisfy({ (97...122).contains($0) }),
              !["und", "mul", "zxx", "mis"].contains(base),
              parts.dropFirst().allSatisfy({ part in
                  (1...8).contains(part.utf8.count)
                      && part.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) })
              }),
              let normalizedBase = NativeMediaVODPlan.language(String(base)),
              let language = Locale.Language(identifier: normalizedBase).languageCode?.identifier,
              knownLanguages.contains(language) else { return nil }
        // Canonicalize ISO 639 aliases, but retain the authored script and region.
        return ([language] + parts.dropFirst().map(String.init)).joined(separator: "-")
    }

    @MainActor
    static func request(item: AVPlayerItem, group: AVMediaSelectionGroup, option: AVMediaSelectionOption,
                        sourceURL: URL) -> Request? {
        func supportsText(_ option: AVMediaSelectionOption) -> Bool {
            option.mediaType == .subtitle && option.mediaSubTypes.map(\.uint32Value) == [kCMTextFormatType_3GText]
        }
        guard let url = (item.asset as? AVURLAsset)?.url, url.isFileURL, url == sourceURL,
              ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()),
              supportsText(option), group.options.count <= maximumTracks * 2 else { return nil }
        // AVFoundation may expose a synthetic forced choice for the same
        // track. Ignore these projections, not other full-language choices.
        let regular = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        guard regular.contains(option), regular.count <= maximumTracks else { return nil }
        if regular.count == 1 { return Request(fileURL: url, selection: .onlyTrack) }
        let keys = regular.compactMap { supportsText($0) ? languageKey($0.extendedLanguageTag) : nil }
        guard keys.count == regular.count, let selected = languageKey(option.extendedLanguageTag),
              keys.filter({ $0 == selected }).count == 1 else { return nil }
        return Request(fileURL: url, selection: .language(selected, inventory: keys.sorted()))
    }

    @concurrent
    static func selectTrack(in asset: AVURLAsset, for selection: Selection) async throws -> AVAssetTrack {
        let legible = try await asset.loadTracks(withMediaCharacteristic: .legible)
        let unsupported = NativeISOSampleCatalog.Failure.unsupported
        guard !legible.isEmpty, legible.count <= 32 else { throw unsupported }
        let tracks = legible.filter { $0.mediaType == .subtitle }
        guard !tracks.isEmpty, tracks.count <= maximumTracks else { throw unsupported }
        if tracks.count != legible.count {
            // AVFoundation includes chapter text in the legible track list
            // even though the viewer cannot select it as a subtitle.
            let chapterIDs = try await NativeISOSampleCatalog.chapterListTrackIDs(in: asset.load(.tracks))
            for track in legible where track.mediaType != .subtitle {
                try Task.checkCancellation()
                guard track.mediaType == .text, chapterIDs.contains(track.trackID),
                      try await track.load(.isEnabled) == false,
                      try await track.load(.formatDescriptions).map({
                          CMFormatDescriptionGetMediaSubType($0)
                      }) == [kCMTextFormatType_QTText] else { throw unsupported }
            }
        }
        switch selection {
        case .onlyTrack:
            guard tracks.count == 1, let track = tracks.first else { throw unsupported }
            return track
        case .language(let selected, let inventory):
            // Compare the entire regular inventory of the pinned file. Neither
            // the first matching locale nor an enabled AVPlayerItemTrack proves
            // which authored track the media selection option represents.
            var regular: [(key: String, track: AVAssetTrack)] = []
            for track in tracks {
                try Task.checkCancellation()
                let (tag, legacyCode, formats) = try await track.load(.extendedLanguageTag, .languageCode, .formatDescriptions)
                guard !formats.isEmpty, formats.count <= 32 else { throw unsupported }
                let roles = Set(try formats.map { try NativeTX3GSample.isEntireTrackForced($0) })
                guard roles.count == 1, let forced = roles.first else { throw unsupported }
                if forced { continue }
                guard let key = languageKey(tag ?? legacyCode) else { throw unsupported }
                regular.append((key, track))
            }
            let matches = regular.filter { $0.key == selected }
            guard regular.map(\.key).sorted() == inventory,
                  matches.count == 1, let match = matches.first else { throw unsupported }
            return match.track
        }
    }

    @concurrent
    static func prepare(_ request: Request) async throws -> SubtitleCueTimeline {
        try Task.checkCancellation()
        let pin = NativeMediaFileReader.RepresentationPin()
        let source = try NativeISOAssetSource(reader: NativeMediaFileReader(url: request.fileURL, representationPin: pin),
                                             maximumDeliveryBytes: 8 * 1_024 * 1_024)
        let catalog = try await source.readCatalog(maximumSamples: SubtitleTranslationPolicy.maximumCues * 3,
                                                   localSubtitle: request.selection)
        try Task.checkCancellation()
        guard catalog.tracks.count == 1, let track = catalog.tracks.first else {
            throw NativeISOSubtitleTrack.Failure.unsupported
        }
        let text = try NativeISOSubtitleTrack(catalog: catalog, trackID: track.id, nativeTrackIndex: 0)
        let reader = try NativeMediaFileReader(url: request.fileURL, representationPin: pin)
        return try text.textCopy(from: reader)
    }
}
