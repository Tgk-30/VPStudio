import AVFoundation
import CoreMedia
import Foundation

/// A self-contained tx3g track for native composition. The source movie
/// remains separate: there is no full-file copy, video encode, or network read.
struct NativeLoadedTextTrack: Sendable {
    enum Failure: Error, Equatable {
        case invalidClock, empty, tooLarge, format(OSStatus), sample(OSStatus), writer, stalled
    }

    struct Sample: Equatable, Sendable {
        let start: Int64
        var end: Int64
        let text: String
        var dialogue: [NativeWindowCaptionContent.Run]? = nil
        var positioned: [NativeWindowCaptionContent.PositionedCue] = []
    }

    static let timescale: CMTimeScale = 60_000
    private static let fontID: UInt16 = 1
    private static let fontSize: UInt8 = 16
    private static let maximumDuration: TimeInterval = 7 * 24 * 60 * 60
    private static let maximumPayloadBytes = 8 * 1_024 * 1_024
    let samples: [Sample]
    let duration: Int64

    init(cues: [SubtitleParser.SubtitleCue], duration: TimeInterval, offset: TimeInterval,
         styles: [Int: NativeWindowCaptionContent.StyledCue] = [:], mediaInterval: Range<TimeInterval>? = nil) throws {
        guard duration.isFinite, duration > 0, duration <= Self.maximumDuration,
              offset.isFinite, abs(offset) <= 60 else { throw Failure.invalidClock }
        guard !cues.isEmpty else { throw Failure.empty }
        guard cues.count <= SubtitleParser.maximumCueCount else { throw Failure.tooLarge }
        let movieEnd = Self.ticks(duration)
        guard movieEnd > 0 else { throw Failure.invalidClock }
        let clipStart: Int64
        let clipEnd: Int64
        if let mediaInterval {
            guard mediaInterval.lowerBound.isFinite, mediaInterval.upperBound.isFinite,
                  mediaInterval.lowerBound >= 0, !mediaInterval.isEmpty else { throw Failure.invalidClock }
            let scale = Double(Self.timescale)
            clipStart = min(movieEnd, Int64((min(duration, mediaInterval.lowerBound) * scale).rounded(.up)))
            clipEnd = min(movieEnd, Int64((min(duration, mediaInterval.upperBound) * scale).rounded(.down)))
        } else {
            clipStart = 0
            clipEnd = movieEnd
        }
        self.duration = movieEnd
        var edges: Set<Int64> = [0, movieEnd]
        var containsAuthoredText = false
        let adjusted = try cues.compactMap { cue -> SubtitleParser.SubtitleCue? in
            try Task.checkCancellation()
            guard cue.startTime.isFinite, cue.endTime.isFinite,
                  cue.startTime < cue.endTime, !cue.text.isEmpty else { return nil }
            containsAuthoredText = true
            // The window looks up media time + offset. The native track uses
            // the inverse: move the cue boundaries by -offset.
            let start = max(clipStart, Self.ticks(min(duration, max(0, cue.startTime - offset))))
            let end = min(clipEnd, Self.ticks(min(duration, max(0, cue.endTime - offset))))
            guard start < end else { return nil }
            edges.insert(start); edges.insert(end)
            // An integer clock represented as Double is exact within this
            // bound. Reuse the window's half-open, file-ordered overlap policy.
            return .init(id: cue.id, startTime: Double(start), endTime: Double(end), text: cue.text)
        }
        // A timing correction can move every otherwise valid cue outside
        // this episode. Keep that selected track silent, not unavailable.
        let canBeSilent = mediaInterval != nil && containsAuthoredText
        guard !adjusted.isEmpty || canBeSilent else { throw Failure.empty }
        let timeline = SubtitleCueTimeline(cues: adjusted, styles: styles)
        let boundaries = edges.sorted()
        var samples: [Sample] = []
        var payloadBytes = 0
        var containsText = false
        for (start, end) in zip(boundaries, boundaries.dropFirst()) {
            try Task.checkCancellation()
            let frame = timeline.frame(at: Double(start))
            let text = frame?.text ?? ""
            let dialogue = frame?.formatted?.dialogue
            let positioned = frame?.formatted?.positioned ?? []
            if samples.last?.text == text, samples.last?.dialogue == dialogue, samples.last?.positioned == positioned {
                samples[samples.count - 1].end = end
            } else {
                let count = text.utf8.count
                func runCost(_ runs: [NativeWindowCaptionContent.Run]) -> Int {
                    runs.reduce(0) { $0 + $1.text.utf8.count + ($1.rubyReading?.utf8.count ?? 0) + 64 }
                }
                let styleCost = runCost(dialogue ?? []) + positioned.reduce(0) { $0 + 96 + runCost($1.runs) }
                guard count <= Int(UInt16.max), payloadBytes <= Self.maximumPayloadBytes - count - styleCost - 2 else {
                    throw Failure.tooLarge
                }
                payloadBytes += count + styleCost + 2
                samples.append(Sample(start: start, end: end, text: text, dialogue: dialogue, positioned: positioned))
            }
            containsText = containsText || !text.isEmpty
        }
        guard containsText || canBeSilent else { throw Failure.empty }
        self.samples = samples
    }

    private static func ticks(_ seconds: TimeInterval) -> Int64 {
        Int64((seconds * Double(timescale)).rounded())
    }

    /// The returned owner keeps the subtitle asset alive until the consuming
    /// AVPlayerItem is retired. Its only file lives in a new private directory.
    @concurrent
    func write(in scratch: URL, languageTag: String? = nil) async throws -> File {
        try Task.checkCancellation()
        let file = try File(in: scratch)
        let format = try Self.formatDescription()
        let writer = try AVAssetWriter(outputURL: file.url, fileType: .mp4)
        // The movie header bounds the track AVFoundation exposes. Use the
        // same clock there so a fractional movie end isn't rounded to 600 Hz.
        writer.movieTimeScale = Self.timescale
        let input = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: format)
        input.mediaTimeScale = Self.timescale
        if let languageTag, !languageTag.isEmpty, languageTag.utf8.count <= 35,
           languageTag.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
               || (48...57).contains($0) || $0 == 45 }) {
            input.extendedLanguageTag = languageTag
        }
        guard writer.canAdd(input) else { throw Failure.writer }
        writer.add(input)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        guard writer.startWriting() else { throw Failure.writer }
        writer.startSession(atSourceTime: .zero)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        for sample in samples {
            while !input.isReadyForMoreMediaData {
                try Task.checkCancellation()
                guard writer.status == .writing else { throw Failure.writer }
                guard clock.now < deadline else { throw Failure.stalled }
                try await Task.sleep(for: .milliseconds(5))
            }
            try Task.checkCancellation()
            guard input.append(try Self.sampleBuffer(sample, format: format)) else { throw Failure.writer }
        }
        input.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw Failure.writer }
        return file
    }

    final class File: Sendable {
        let url: URL
        private let directory: URL

        fileprivate init(in scratch: URL) throws {
            directory = scratch.appendingPathComponent("native-text-\(UUID())", isDirectory: true)
            url = directory.appendingPathComponent("captions.mp4")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        deinit { try? FileManager.default.removeItem(at: directory) }
    }

    private static func sampleBuffer(_ sample: Sample, format: CMFormatDescription) throws -> CMSampleBuffer {
        let text = sample.text.utf8
        var bytes = Data([UInt8(text.count >> 8), UInt8(truncatingIfNeeded: text.count)])
        bytes.append(contentsOf: text)
        try appendEmphasis(for: sample, to: &bytes)
        let count = bytes.count
        var storage: CMBlockBuffer?
        let allocated = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
            blockLength: count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: count, flags: 0, blockBufferOut: &storage)
        guard allocated == noErr, let storage else { throw Failure.sample(allocated) }
        let copied = bytes.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: storage,
                                          offsetIntoDestination: 0, dataLength: count)
        }
        guard copied == noErr else { throw Failure.sample(copied) }
        var timing = CMSampleTimingInfo(duration: CMTime(value: sample.end - sample.start, timescale: timescale),
            presentationTimeStamp: CMTime(value: sample.start, timescale: timescale), decodeTimeStamp: .invalid)
        var size = count
        var buffer: CMSampleBuffer?
        let status = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: storage,
            formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &buffer)
        guard status == noErr, let buffer else { throw Failure.sample(status) }
        return buffer
    }

    private static func appendEmphasis(for sample: Sample, to bytes: inout Data) throws {
        // This single-box fallback always writes the full file-order text.
        // Do not apply dialogue-only style ranges to text containing signs.
        guard sample.positioned.isEmpty, let dialogue = sample.dialogue,
              dialogue.contains(where: { !$0.emphasis.isEmpty }) else { return }
        // Style spans must index the exact written text, not an equivalent
        // normalization or a dialogue lane with positioned text omitted.
        guard dialogue.lazy.flatMap({ $0.text.utf8 }).elementsEqual(sample.text.utf8) else {
            throw Failure.writer
        }
        var ranges: [(start: UInt16, end: UInt16, flags: UInt8)] = []
        var start: UInt16 = 0
        for run in dialogue {
            // UTF-8 payload length is bytes; tx3g style offsets count
            // Unicode scalars, including unstyled spaces and line breaks.
            let end = start + UInt16(run.text.unicodeScalars.count)
            let flags = run.emphasis.rawValue & 7
            if flags != 0, start < end { ranges.append((start, end, flags)) }
            start = end
        }
        guard !ranges.isEmpty else { return }
        guard ranges.count <= 1_024 else { throw Failure.tooLarge }
        func appendWord(_ value: UInt16) {
            bytes.append(UInt8(value >> 8))
            bytes.append(UInt8(truncatingIfNeeded: value))
        }
        appendWord(0)
        appendWord(UInt16(10 + 12 * ranges.count))
        bytes.append(contentsOf: "styl".utf8)
        appendWord(UInt16(ranges.count))
        for range in ranges {
            appendWord(range.start)
            appendWord(range.end)
            appendWord(fontID)
            bytes.append(contentsOf: [range.flags, fontSize, 255, 255, 255, 255])
        }
    }

    private static func formatDescription() throws -> CMFormatDescription {
        func color(_ value: Int8) -> [String: Int8] {
            [kCMTextFormatDescriptionColor_Red as String: value, kCMTextFormatDescriptionColor_Green as String: value,
             kCMTextFormatDescriptionColor_Blue as String: value, kCMTextFormatDescriptionColor_Alpha as String: -1]
        }
        let extensions: [String: Any] = [
            kCMTextFormatDescriptionExtension_DisplayFlags as String: Int32(0),
            kCMTextFormatDescriptionExtension_BackgroundColor as String: color(0),
            kCMTextFormatDescriptionExtension_DefaultTextBox as String: [
                kCMTextFormatDescriptionRect_Top as String: Int16(0), kCMTextFormatDescriptionRect_Left as String: Int16(0),
                kCMTextFormatDescriptionRect_Bottom as String: Int16(0), kCMTextFormatDescriptionRect_Right as String: Int16(0)
            ],
            kCMTextFormatDescriptionExtension_DefaultStyle as String: [
                kCMTextFormatDescriptionStyle_StartChar as String: Int16(0),
                kCMTextFormatDescriptionStyle_EndChar as String: Int16(0),
                kCMTextFormatDescriptionStyle_Font as String: Int16(fontID),
                kCMTextFormatDescriptionStyle_FontFace as String: Int8(0),
                kCMTextFormatDescriptionStyle_FontSize as String: Int8(fontSize),
                kCMTextFormatDescriptionStyle_ForegroundColor as String: color(-1)
            ],
            kCMTextFormatDescriptionExtension_FontTable as String: [String(fontID): "Arial"],
            kCMTextFormatDescriptionExtension_HorizontalJustification as String: Int8(1),
            kCMTextFormatDescriptionExtension_VerticalJustification as String: Int8(-1)
        ]
        var result: CMFormatDescription?
        let status = CMFormatDescriptionCreate(allocator: kCFAllocatorDefault, mediaType: kCMMediaType_Subtitle,
            mediaSubType: kCMTextFormatType_3GText, extensions: extensions as CFDictionary, formatDescriptionOut: &result)
        guard status == noErr, let result else { throw Failure.format(status) }
        return result
    }
}
