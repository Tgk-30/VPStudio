import AVFoundation
import CoreMedia
import Foundation

/// A fixed, source-global VOD index from authored seek metadata or verified
/// local block headers. No growing EVENT playlist or guessed GOP clock.
struct NativeMediaVODPlan: Sendable {
    typealias Producer = NativeMediaRemuxProducer
    enum Failure: Error, Equatable { case unsupported, unsupportedInventory, unsupportedClock, unsupportedCodec, invalidTiming, resourceUnavailable, tooLarge }
    enum Catalog: Sendable {
        case matroska(NativeMatroskaCueCatalog), iso(NativeISOPlaybackIndex), avi(NativeAVICueCatalog)
    }
    let catalog: Catalog
    private let precision: Double
    let manifest: Producer.Manifest
    let boundaries: [TimeInterval]
    let authoredChapters: [NativeMediaChapter]
    let frameDuration: TimeInterval
    let initializations: [Int32: Data]
    private let packetCopyAACEdits: [Int32: NativeAACPriming.PacketCopyEdit]
    private let editedAudioInitializations: [Int32: Data]
    private(set) var playlists: [NativeMediaLoopbackResource: Data]
    let videoIndex: Int32
    let audioConversions: [Int32: NativeAudioRendition.Configuration]
    let maximumFrameRate: Double?
    let supportsBufferedScrubPreview: Bool
    struct VideoConversion: Sendable {
        let configuration: NativeVideoRendition.Configuration
        let sourceTrack: Producer.Track
        let sourceInitialization: Data
        let bitmap: NativeBitmapVideoCompositor.Source?
    }
    let videoConversion: VideoConversion?
    let allowsVideoConversion: Bool
    let bitmapTimeline: NativeMatroskaCueCatalog.PGSTimeline?
    let supportsBitmapVideoRendition: Bool

    var bitmapSubtitleTracks: [Producer.Track] {
        manifest.tracks.filter { $0.codec == .pgs }
    }

    func bitmapWindow(track: Int32, at time: TimeInterval) -> NativeMatroskaCueCatalog.PGSTimeline.Window? {
        guard let bitmapTimeline, let matroskaCatalog, matroskaCatalog.tracks.indices.contains(Int(track)),
              matroskaCatalog.tracks[Int(track)].isPGS else { return nil }
        return bitmapTimeline.displayWindow(trackNumber: matroskaCatalog.tracks[Int(track)].number, at: time)
    }

    var matroskaCatalog: NativeMatroskaCueCatalog? {
        if case .matroska(let value) = catalog { return value }
        return nil
    }

    var inputContainer: NativeMediaInput.Container {
        switch catalog {
        case .iso: .isoBaseMedia
        case .matroska: .matroska
        case .avi: .avi
        }
    }

    var indexedTimedText: [Int32: NativeISOSubtitleTrack] {
        if case .iso(let index) = catalog { return index.timedText }
        return [:]
    }

    var indexedChapterTracks: [Int32: CMPersistentTrackID] {
        if case .iso(let index) = catalog { return index.chapterTracks }
        return [:]
    }

    var indexedAudioDescriptions: [Int32: CMPersistentTrackID] {
        if case .iso(let index) = catalog { return index.describedAudioTracks }
        return [:]
    }

    var indexedAACProfiles: [Int32: NativeAACAudioConfiguration.Profile] {
        if case .iso(let index) = catalog { return index.untrimmedAAC.mapValues(\.profile) }
        return [:]
    }

    struct LocalAudioName: Sendable {
        let authored: String?
        let rendition: String
        let isManualAlternate: Bool
    }

    let localAudioNames: [LocalAudioName]
    let audioRenditionNames: Set<String>
    /// The soundtrack each group starts with. An opening is only good if these can be made.
    let defaultAudioTracks: Set<Int32>
    struct AuthoredAudio: Sendable {
        let title: String?
        let channels: Int?
    }
    let audioRenditions: [String: AuthoredAudio]
    struct AuthoredCaption: Sendable {
        let track: Int32
        let title: String?
    }
    let subtitleRenditions: [String: AuthoredCaption]
    private let forcedCaptionPartners: [Int32: Producer.Track]

    func preservesCaptionStyling(for track: Producer.Track) -> Bool {
        func hasPortableStyling(_ codec: Producer.Codec) -> Bool { codec == .ass || codec == .subRip || codec == .webVTT }
        return hasPortableStyling(track.codec)
            || forcedCaptionPartners[track.index].map { hasPortableStyling($0.codec) } == true
    }

    func videoTimeline(interval: Range<TimeInterval>) throws -> NativeVideoRendition.Timeline? {
        switch catalog {
        case .iso(let index): return try index.videoTimeline(track: videoIndex, interval: interval)
        case .avi(let index): return try index.videoTimeline(interval: interval)
        case .matroska: return nil
        }
    }

    func sourceReadAheadBytes(sequence: Int) -> Int {
        if case .avi(let index) = catalog, let bytes = index.intervalReadAheadBytes(sequence: sequence) {
            return bytes
        }
        if case .iso(let index) = catalog, sequence >= 0, sequence < boundaries.count - 1 {
            return Self.isoReadAheadBytes(index, interval: boundaries[sequence]..<boundaries[sequence + 1])
        }
        return 1_024 * 1_024
    }

    static func isoReadAheadBytes(_ index: NativeISOPlaybackIndex, interval: Range<TimeInterval>) -> Int {
        let maximum = 1_024 * 1_024
        guard index.duration > 0, index.catalog.sourceLength > 0 else { return maximum }
        // Use the same bounded budget for the cold entry and later reads.
        // A fixed megabyte can fetch to EOF on a short progressive movie.
        let estimate = 2 * (Double(index.catalog.sourceLength) / index.duration) * (interval.upperBound - interval.lowerBound)
        guard estimate.isFinite else { return maximum }
        return Int(min(Double(maximum), max(32 * 1_024, estimate.rounded(.up))))
    }

    init(iso index: NativeISOPlaybackIndex, manifest: Producer.Manifest, initializations: [Int32: Data],
         frameDuration: TimeInterval, videoConversion: VideoConversion? = nil, allowsVideoConversion: Bool = false,
         authoredChapters: [NativeMediaChapter] = []) throws {
        guard index.tracks.count == manifest.tracks.count,
              Set(index.tracks.keys) == Set(manifest.tracks.map(\.index)),
              manifest.requestedSourceTime == 0, manifest.decodeAnchorSourceTime == 0,
              let measured = manifest.sourceDuration, abs(measured - index.duration) <= max(index.precision, 0.000001),
              let video = manifest.tracks.first(where: { $0.codec == .h264 || $0.codec == .hevc }),
              let start = manifest.trackDecodeStarts[video.index],
              Double(start) * Double(video.timeBase.numerator) / Double(video.timeBase.denominator) <= 0 else { throw Failure.invalidTiming }
        for track in manifest.tracks {
            guard let source = index.tracks[track.index], source.formats.count == 1 else { throw Failure.unsupportedInventory }
            let format = source.formats[0]
            if let conversion = videoConversion, track.index == conversion.sourceTrack.index {
                let authoredAVC = conversion.sourceTrack.codec == .h264 ? format.avcHigh10Configuration : nil
                let sourceIsHEVC = conversion.sourceTrack.codec == .hevc
                    && [0x68766331, 0x68657631].contains(format.mediaSubtype)
                guard track.index == video.index, sourceIsHEVC || authoredAVC != nil, conversion.bitmap == nil,
                      conversion.configuration.index == track.index,
                      track.codec == conversion.configuration.codec, track.timeBase == .init(numerator: 1, denominator: 90_000),
                      manifest.trackDecodeStarts[track.index] == 0, let output = initializations[track.index] else { throw Failure.unsupportedCodec }
                let before = try NativeMediaHLSVideoDescription(initialization: conversion.sourceInitialization,
                    avcHigh10Source: authoredAVC != nil)
                let after = try NativeMediaHLSVideoDescription(initialization: output)
                let configuration = conversion.configuration
                let main10 = configuration.codec == .hevc && configuration.bitDepth == 10 && after.codec.hasPrefix("hvc1.2.")
                let preservesAVC = authoredAVC.map {
                    before.avcHigh10Configuration == $0 && after.preservesColourSignal(of: before)
                } ?? false
                let validSDR = ((sourceIsHEVC && configuration.codec == .h264 && configuration.bitDepth == 8
                    && before.codec.hasPrefix("hvc1.1.") && after.codec.hasPrefix("avc1."))
                    || (main10 && (before.codec.hasPrefix("hvc1.2.") || preservesAVC)))
                    && configuration.videoRange == nil && configuration.hdrMetadata.mastering == nil && configuration.hdrMetadata.light == nil
                let validHDR = sourceIsHEVC && main10
                    && ["PQ", "HLG"].contains(configuration.videoRange ?? "")
                guard validSDR || validHDR, before.videoRange == after.videoRange,
                      before.bitDepth == configuration.bitDepth, after.bitDepth == configuration.bitDepth,
                      after.preservesPictureGeometry(of: before, codedWidth: configuration.width, codedHeight: configuration.height),
                      after.videoRange == conversion.configuration.videoRange else { throw Failure.unsupportedCodec }
                continue
            }
            let supported: Bool
            switch track.codec {
            case .h264: supported = format.mediaType == kCMMediaType_Video && format.mediaSubtype == 0x61766331
            case .hevc: supported = format.mediaType == kCMMediaType_Video && [0x68766331, 0x68657631].contains(format.mediaSubtype)
            case .aac:
                if let receipt = index.untrimmedAAC[track.index] {
                    guard manifest.timestampShiftMicroseconds == 0,
                          manifest.trackDecodeStarts[track.index] == 0,
                          let initialization = initializations[track.index] else { throw Failure.invalidTiming }
                    supported = try receipt.matches(initialization: initialization, track: track)
                } else {
                    supported = track.aacProfile == .lowComplexity
                        && format.mediaType == kCMMediaType_Audio && format.mediaSubtype == 0x61616320
                }
            case .ac3: supported = format.mediaType == kCMMediaType_Audio && format.mediaSubtype == 0x61632d33
            case .eac3: supported = format.mediaType == kCMMediaType_Audio && format.mediaSubtype == 0x65632d33
            case .tx3g: supported = format.mediaSubtype == kCMTextFormatType_3GText && index.timedText[track.index] != nil
            case .subRip, .webVTT, .ass, .pgs, .av1, .vp8, .vp9, .mpeg2, .mpeg4Visual: supported = false
            }
            guard supported else { throw Failure.unsupportedCodec }
            if !track.codec.isSubtitle, initializations[track.index] == nil { throw Failure.unsupported }
            if track.codec.isAudio {
                guard let initial = manifest.trackDecodeStarts[track.index], let cadence = track.audioFrameDuration,
                      initial <= 0, Double(initial) * Double(track.timeBase.numerator) / Double(track.timeBase.denominator) >= -cadence - index.precision else { throw Failure.invalidTiming }
            }
        }
        try self.init(catalog: .iso(index), manifest: manifest, boundaries: index.videoBoundaries(track: video.index),
                      frameDuration: frameDuration, initializations: initializations, videoIndex: video.index,
                      audioConversions: [:], videoConversion: videoConversion, allowsVideoConversion: allowsVideoConversion,
                      precision: index.precision, authoredChapters: authoredChapters,
                      cadence: index.maximumFrameRate(track: video.index))
    }

    init(avi: NativeAVICueCatalog, manifest: Producer.Manifest, initializations: [Int32: Data],
         audioConversions: [Int32: NativeAudioRendition.Configuration], videoConversion: VideoConversion?) throws {
        guard let conversion = videoConversion, conversion.sourceTrack.index == avi.videoIndex,
              conversion.sourceTrack.codec == .mpeg4Visual, conversion.configuration.codec == .h264,
              conversion.configuration.bitDepth == 8, conversion.configuration.videoRange == nil,
              case let .video(_, width, height, authoredConfiguration) = avi.tracks[Int(avi.videoIndex)].format,
              conversion.configuration.width == width, conversion.configuration.height == height,
              manifest.tracks.count == avi.tracks.count,
              manifest.requestedSourceTime == 0, manifest.decodeAnchorSourceTime == 0,
              manifest.timestampShiftMicroseconds == 0,
              let duration = manifest.sourceDuration, abs(avi.duration - duration) <= 0.000001,
              let initialization = initializations[avi.videoIndex] else { throw Failure.unsupportedInventory }
        let source = try NativeMediaHLSVideoDescription(initialization: conversion.sourceInitialization, legacySource: .mpeg4Visual)
        let output = try NativeMediaHLSVideoDescription(initialization: initialization)
        guard source.legacyConfiguration != nil,
              authoredConfiguration == nil || source.legacyConfiguration == authoredConfiguration,
              source.videoRange == nil, output.videoRange == nil,
              output.codec.hasPrefix("avc1."), output.bitDepth == 8, output.preservesColourSignal(of: source),
              output.preservesPictureGeometry(of: source, codedWidth: width, codedHeight: height)
        else { throw Failure.unsupportedCodec }
        for (index, track) in manifest.tracks.enumerated() {
            guard track.index == Int32(index), initializations[track.index] != nil else { throw Failure.unsupportedInventory }
            switch avi.tracks[index].format {
            case .video:
                guard track.codec == .h264, track.timeBase == .init(numerator: 1, denominator: 90_000),
                      manifest.trackDecodeStarts[track.index] == 0 else { throw Failure.invalidTiming }
            case let .pcm(channels, blockAlign, _):
                let sourceRate = avi.tracks[index].rate
                let deliveryRate = sourceRate == 44_100 ? 48_000 : sourceRate
                guard track.codec == .aac, let audio = audioConversions[track.index],
                      audio.sourceChannels == channels, track.channels == Int(audio.channels),
                      audio.sampleRate == deliveryRate, track.sampleRate == Int(audio.sampleRate),
                      audio.clock.kind == .pcmLittleEndian, audio.clock.sourceSample == 0,
                      audio.clock.sampleRate == sourceRate,
                      audio.clock.pcmBytesPerFrame == Int(blockAlign) else { throw Failure.unsupportedCodec }
            case let .mp3(channels, sourceRate, _, _):
                let deliveryRate = sourceRate == 44_100 ? 48_000 : sourceRate
                guard track.codec == .aac, let audio = audioConversions[track.index],
                      audio.sourceChannels == channels, track.channels == Int(audio.channels),
                      audio.sampleRate == deliveryRate, track.sampleRate == Int(deliveryRate),
                      audio.clock.kind == .mp3, audio.clock.sourceSample == 0,
                      audio.clock.sampleRate == sourceRate, audio.clock.codedSample == nil,
                      audio.clock.frameSamples == NativeMPEGAudioSourceFormat.fullFrameSamples else { throw Failure.unsupportedCodec }
            }
        }
        guard audioConversions.count == avi.tracks.count - 1 else { throw Failure.unsupportedInventory }
        try self.init(catalog: .avi(avi), manifest: manifest, boundaries: avi.boundaries,
                      frameDuration: avi.frameDuration, initializations: initializations, videoIndex: avi.videoIndex,
                      audioConversions: audioConversions, videoConversion: conversion, allowsVideoConversion: false,
                      precision: 0.000001, authoredChapters: [], cadence: 1 / avi.frameDuration)
    }

    func subtitleInterval(track: Int32, interval: Range<TimeInterval>, timing: NativeIndexedSubtitleTiming? = nil,
                          from reader: any NativeMediaByteReader) throws -> NativeSubtitleInterval {
        guard manifest.tracks.contains(where: { $0.index == track && $0.codec.isTextSubtitle }) else {
            throw Failure.resourceUnavailable
        }
        switch catalog {
        case .matroska(let source):
            guard track >= 0, Int(track) < source.tracks.count else { throw Failure.resourceUnavailable }
            let scale = Double(source.timestampScaleNanoseconds) / 1_000_000_000
            let start = Int64((interval.lowerBound / scale).rounded(.down))
            let end = Int64((interval.upperBound / scale).rounded(.up))
            func read(_ index: Int32) throws -> NativeSubtitleInterval {
                try source.subtitleInterval(trackNumber: source.tracks[Int(index)].number,
                    sourceStart: start, sourceEnd: end,
                    timestampShiftMicroseconds: manifest.timestampShiftMicroseconds, timing: timing, from: reader)
            }
            let regular = try read(track)
            guard let partner = forcedCaptionPartners[track] else { return regular }
            return try regular.addingForcedCues(from: read(partner.index))
        case .iso(let source):
            guard let text = source.timedText[track], interval.upperBound <= source.duration else { throw Failure.resourceUnavailable }
            return try text.interval(sourceRange: source.sourceRange(track: videoIndex, interval: interval),
                timestampShiftMicroseconds: manifest.timestampShiftMicroseconds, timing: timing, from: reader)
        case .avi: throw Failure.resourceUnavailable
        }
    }

    init(catalog: NativeMatroskaCueCatalog, manifest: Producer.Manifest, initializations: [Int32: Data],
         frameDuration: TimeInterval, audioConversions: [Int32: NativeAudioRendition.Configuration] = [:],
         videoConversion: VideoConversion? = nil, allowsVideoConversion: Bool = false,
         authoredChapters: [NativeMediaChapter] = [],
         bitmapTimeline: NativeMatroskaCueCatalog.PGSTimeline? = nil,
         supportsBitmapVideoRendition: Bool = false) throws {
        guard catalog.tracks.count == manifest.tracks.count, catalog.tracks.count <= 32,
              let video = manifest.tracks.first(where: { $0.codec == .h264 || $0.codec == .hevc }) else { throw Failure.unsupportedInventory }
        let bitmapNumbers = Set(catalog.tracks.lazy.filter(\.isPGS).map(\.number))
        guard bitmapNumbers.isEmpty == (bitmapTimeline == nil),
              bitmapTimeline.map(catalog.ownsPGSTimeline) ?? true else { throw Failure.unsupportedInventory }
        if let bitmap = videoConversion?.bitmap {
            guard catalog.ownsPGSTimeline(bitmap.timeline), bitmapNumbers.contains(bitmap.trackNumber) else {
                throw Failure.unsupportedInventory
            }
        }
        guard frameDuration.isFinite, frameDuration >= 1.0 / 120, frameDuration <= 1,
              manifest.requestedSourceTime == 0, manifest.decodeAnchorSourceTime == 0 else { throw Failure.unsupportedClock }
        let scale = Double(catalog.timestampScaleNanoseconds) / 1_000_000_000
        let duration = catalog.durationTicks * scale
        guard scale > 0, scale <= 0.001, duration.isFinite, duration > 0,
              let measured = manifest.sourceDuration, abs(duration - measured) <= scale,
              let videoStart = manifest.trackDecodeStarts[video.index],
              Double(videoStart) * Double(video.timeBase.numerator) / Double(video.timeBase.denominator) <= 0 else { throw Failure.invalidTiming }
        let includesParametricStereo = manifest.tracks.contains { $0.codec == .aac && $0.aacProfile == .highEfficiencyV2 }
        var packetCopyAACEdits: [Int32: NativeAACPriming.PacketCopyEdit] = [:]
        for (ordinal, track) in manifest.tracks.enumerated() {
            guard track.index == Int32(ordinal) else { throw Failure.unsupported }
            let coded = catalog.tracks[ordinal]
            if let conversion = videoConversion, track.index == conversion.sourceTrack.index {
                let isAVCHigh10 = conversion.sourceTrack.codec == .h264 && conversion.bitmap == nil
                let sourceCodecMatches = (conversion.sourceTrack.codec == .hevc && coded.codecID == "V_MPEGH/ISO/HEVC"
                    && coded.codecPrivate.count >= 23) || (conversion.sourceTrack.codec == .av1 && coded.codecID == "V_AV1")
                    || (conversion.sourceTrack.codec == .vp8 && coded.codecID == "V_VP8" && coded.codecPrivate.isEmpty)
                    || (conversion.sourceTrack.codec == .vp9 && coded.codecID == "V_VP9")
                    || (conversion.sourceTrack.codec == .h264 && coded.codecID == "V_MPEG4/ISO/AVC")
                    // Legacy source identity is checked below against its
                    // separately staged configuration and coded geometry.
                    || conversion.sourceTrack.codec.legacyFormat != nil
                guard track.index == video.index, track.codec == conversion.configuration.codec, sourceCodecMatches,
                      coded.type == 1,
                      conversion.configuration.index == track.index,
                      track.timeBase == .init(numerator: 1, denominator: 90_000),
                      manifest.trackDecodeStarts[track.index] == 0,
                      let initialization = initializations[track.index] else { throw Failure.unsupportedCodec }
                let output = try NativeMediaHLSVideoDescription(initialization: initialization)
                if conversion.sourceTrack.codec == .vp8 {
                    guard conversion.sourceInitialization.isEmpty, let signal = conversion.sourceTrack.vp8Signal,
                          conversion.configuration.width == signal.width, conversion.configuration.height == signal.height,
                          track.codec == .h264, conversion.configuration.bitDepth == 8,
                          conversion.configuration.videoRange == nil, output.codec.hasPrefix("avc1."),
                          output.bitDepth == 8, output.videoRange == nil, output.preservesVP8Signal(signal)
                    else { throw Failure.unsupportedCodec }
                    continue
                }
                let source = try NativeMediaHLSVideoDescription(initialization: conversion.sourceInitialization,
                    legacySource: conversion.sourceTrack.codec.legacyFormat, avcHigh10Source: isAVCHigh10)
                if conversion.sourceTrack.codec == .av1 {
                    guard source.av1Configuration == (try NativeAV1Configuration(coded.codecPrivate)) else { throw Failure.unsupportedCodec }
                }
                if conversion.sourceTrack.codec == .vp9 {
                    guard let configuration = source.vp9Configuration else { throw Failure.unsupportedCodec }
                    try configuration.validateMatroska(coded.codecPrivate)
                }
                let configuration = conversion.configuration
                if isAVCHigh10 {
                    let authored = try NativeAVCHigh10Configuration(coded.codecPrivate)
                    guard source.avcHigh10Configuration == authored, output.preservesColourSignal(of: source),
                          configuration.codec == .hevc, configuration.bitDepth == 10,
                          configuration.videoRange == nil else { throw Failure.unsupportedCodec }
                }
                if conversion.bitmap != nil {
                    guard conversion.sourceTrack.codec == .h264, configuration.codec == .h264,
                          configuration.bitDepth == 8, configuration.videoRange == nil,
                          output.preservesColourSignal(of: source) else { throw Failure.unsupportedCodec }
                }
                if let legacy = conversion.sourceTrack.codec.legacyFormat {
                    guard let sequence = source.legacyConfiguration,
                          legacy.describesMatroskaSequence(coded, sequence: sequence,
                              width: configuration.width, height: configuration.height),
                          output.preservesColourSignal(of: source),
                          configuration.codec == .h264, configuration.bitDepth == 8 else { throw Failure.unsupportedCodec }
                }
                let validSDR = ((configuration.codec == .h264 && configuration.bitDepth == 8
                    && output.codec.hasPrefix("avc1."))
                    || (configuration.codec == .hevc && configuration.bitDepth == 10
                        && output.codec.hasPrefix("hvc1.2.")))
                    && configuration.videoRange == nil
                    && configuration.hdrMetadata.mastering == nil && configuration.hdrMetadata.light == nil
                let validHDR = configuration.codec == .hevc && configuration.bitDepth == 10
                    && ["PQ", "HLG"].contains(configuration.videoRange ?? "") && output.codec.hasPrefix("hvc1.2.")
                guard validSDR || validHDR, output.videoRange == configuration.videoRange,
                      source.bitDepth == configuration.bitDepth, output.bitDepth == configuration.bitDepth,
                      source.videoRange == output.videoRange,
                      output.preservesPictureGeometry(of: source, codedWidth: configuration.width,
                                                     codedHeight: configuration.height) else { throw Failure.unsupportedCodec }
                continue
            }
            if let conversion = audioConversions[track.index] {
                let sourceID: String
                switch conversion.clock.kind {
                case .dts: sourceID = "A_DTS"
                case .trueHD: sourceID = "A_TRUEHD"
                case .flac: sourceID = "A_FLAC"
                case .alac:
                    sourceID = "A_ALAC"
                    let header = try NativeALACConfiguration(coded.codecPrivate)
                    try header.validateMatroska(coded, sampleRate: conversion.clock.sampleRate, channels: conversion.sourceChannels)
                    guard conversion.clock.frameSamples == header.frameSamples,
                          conversion.clock.codedSample == nil, conversion.sampleRate == 48_000 else { throw Failure.unsupportedCodec }
                case .mp1, .mp2, .mp3:
                    guard let mpeg = conversion.clock.kind.mpegAudio else { throw Failure.unsupportedCodec }
                    sourceID = mpeg.matroskaID
                    let delay = try mpeg.validateMatroska(coded, sampleRate: conversion.clock.sampleRate, channels: conversion.sourceChannels)
                    guard let frameSamples = mpeg.samplesPerFrame(at: conversion.clock.sampleRate),
                          conversion.clock.frameSamples == frameSamples,
                          conversion.clock.codedSample == (delay == 0 ? nil : Int64(delay)) else { throw Failure.unsupportedCodec }
                case .pcmLittleEndian, .pcmBigEndian, .pcmFloatLittleEndian:
                    guard let pcmID = NativePCMSourceFormat.matroskaID(for: conversion.clock.kind) else { throw Failure.unsupportedCodec }
                    sourceID = pcmID
                    try NativePCMSourceFormat.validateMatroska(coded, kind: conversion.clock.kind,
                        sampleRate: conversion.clock.sampleRate, channels: Int(conversion.sourceChannels),
                        frameBytes: conversion.clock.pcmBytesPerFrame)
                case .vorbis:
                    sourceID = "A_VORBIS"
                    try NativeVorbisPacketClock.validateMatroska(coded.codecPrivate, sampleRate: conversion.clock.sampleRate,
                        channels: conversion.sourceChannels, delayNanoseconds: coded.codecDelayNanoseconds,
                        prerollNanoseconds: coded.seekPreRollNanoseconds, authoredChannels: coded.audioChannels)
                    _ = try NativeVorbisPacketClock(codecPrivate: coded.codecPrivate, sampleRate: conversion.clock.sampleRate,
                        channels: conversion.sourceChannels, timestampTolerance: Int64(ceil(scale * Double(conversion.clock.sampleRate))) + 1,
                        anchor: conversion.clock)
                case .opus:
                    sourceID = "A_OPUS"
                    let header = try NativeOpusConfiguration(coded.codecPrivate)
                    try header.validateMatroska(delayNanoseconds: coded.codecDelayNanoseconds,
                        prerollNanoseconds: coded.seekPreRollNanoseconds, channels: coded.audioChannels)
                    guard conversion.clock.sampleRate == 48_000, conversion.clock.codedSample == Int64(header.preSkip),
                          conversion.clock.frameSamples == 120 else { throw Failure.unsupportedCodec }
                }
                guard track.codec == .aac, conversion.index == track.index, coded.type == 2, coded.codecID == sourceID,
                      track.sampleRate == Int(conversion.sampleRate), track.channels == Int(conversion.channels),
                      conversion.codecPrivate.count >= 2, conversion.codecPrivate.first! >> 3 == 2,
                      conversion.encoderDelay > 0, let start = manifest.trackDecodeStarts[track.index],
                      start >= -Int64(conversion.encoderDelay), start <= 0,
                      initializations[track.index] != nil else { throw Failure.unsupportedCodec }
                continue
            }
            switch track.codec {
            case .h264:
                guard coded.codecID == "V_MPEG4/ISO/AVC", coded.codecPrivate.count >= 7, coded.codecPrivate.first == 1 else { throw Failure.unsupportedCodec }
            case .hevc:
                guard coded.codecID == "V_MPEGH/ISO/HEVC", coded.codecPrivate.count >= 23, coded.codecPrivate.first == 1 else { throw Failure.unsupportedCodec }
            case .aac:
                guard coded.codecID == "A_AAC" || coded.codecID.hasPrefix("A_AAC/"),
                      NativeAACAudioConfiguration(coded.codecPrivate)?.profile(sampleRate: track.sampleRate, channels: track.channels) == track.aacProfile,
                      let audioFrameDuration = track.audioFrameDuration,
                      let start = manifest.trackDecodeStarts[track.index], start <= 0,
                      Double(start) * Double(track.timeBase.numerator) / Double(track.timeBase.denominator) >= -audioFrameDuration - scale else { throw Failure.unsupportedCodec }
                if coded.codecDelayNanoseconds != 0, track.aacProfile == .lowComplexity,
                   track.timeBase == .init(numerator: 1, denominator: 1_000),
                   catalog.timestampScaleNanoseconds == 1_000_000, track.sampleRate == 48_000,
                   // An ordinary 48 kHz AAC-LC GA configuration, not the
                   // legacy LC parser's 960-sample or program-config cases.
                   let channels = track.channels, [1, 2].contains(channels),
                   coded.codecPrivate.starts(with: [0x11, UInt8(0x80 | channels << 3)]),
                   coded.defaultDurationNanoseconds.map({ abs(Double($0) - audioFrameDuration * 1e9) <= 1 }) ?? false,
                   coded.seekPreRollNanoseconds == 0, let offset = manifest.trackOffsets[track.index],
                   let edit = NativeAACPriming.PacketCopyEdit(sourceDecodeStart: start, sourceShift: offset,
                                                             delayNanoseconds: coded.codecDelayNanoseconds) {
                    packetCopyAACEdits[track.index] = edit
                } else if includesParametricStereo || track.aacProfile != .lowComplexity {
                    // Admit the whole PS group only if all authored delay
                    // and preroll contracts can be represented.
                    guard coded.codecDelayNanoseconds == 0, coded.seekPreRollNanoseconds == 0 else { throw Failure.unsupportedCodec }
                }
                if track.aacProfile == .highEfficiencyV2 {
                    guard let sampleRate = track.sampleRate, track.channels == 2, coded.audioChannels == 2,
                          coded.audioSampleRate == Double(sampleRate) / 2, coded.audioOutputSampleRate == Double(sampleRate),
                          coded.defaultDurationNanoseconds.map({ abs(Double($0) - audioFrameDuration * 1e9) <= 1 }) ?? true,
                          let initialization = initializations[track.index],
                          try NativeISOUntrimmedAAC.validatesParametricStereoInitialization(
                            initialization, sourceConfiguration: coded.codecPrivate, track: track)
                    else { throw Failure.unsupportedCodec }
                }
            case .ac3, .eac3:
                guard coded.codecID == (track.codec == .ac3 ? "A_AC3" : "A_EAC3"),
                      let channels = track.channels, channels > 0, channels <= 6,
                      let audioFrameDuration = track.audioFrameDuration,
                      let start = manifest.trackDecodeStarts[track.index], start <= 0,
                      Double(start) * Double(track.timeBase.numerator) / Double(track.timeBase.denominator) >= -audioFrameDuration - scale else { throw Failure.unsupportedCodec }
            case .subRip: guard coded.codecID == "S_TEXT/UTF8" else { throw Failure.unsupportedCodec }
            case .webVTT: guard coded.isWebVTT else { throw Failure.unsupportedCodec }
            case .ass: guard coded.isASS else { throw Failure.unsupportedCodec }
            case .pgs:
                guard coded.isPGS, bitmapTimeline?.trackNumbers.contains(coded.number) == true,
                      initializations[track.index] == nil else { throw Failure.unsupportedCodec }
            case .tx3g, .av1, .vp8, .vp9, .mpeg2, .mpeg4Visual: throw Failure.unsupportedCodec
            }
            if !track.codec.isSubtitle, initializations[track.index] == nil { throw Failure.unsupported }
        }
        guard Set(audioConversions.keys).isSubset(of: Set(manifest.tracks.map(\.index))) else { throw Failure.unsupportedInventory }
        let videoCues = catalog.cues.filter { $0.trackNumber == catalog.tracks[Int(video.index)].number }
        let starts = videoCues.map { Double($0.start) * scale }
        guard !starts.isEmpty, starts.count <= 20_000, starts.first == 0,
              Set(starts).count == starts.count, starts.last! < duration,
              zip(starts, starts.dropFirst()).allSatisfy({ $0.0 < $0.1 }) else { throw Failure.invalidTiming }
        let boundaries = starts + [duration]
        let durations = zip(boundaries, boundaries.dropFirst()).map { $0.1 - $0.0 }
        guard durations.allSatisfy({ $0 > 0 && $0 <= 30 }), let shortest = durations.min(), shortest >= frameDuration else { throw Failure.unsupported }
        try self.init(catalog: .matroska(catalog), manifest: manifest, boundaries: boundaries,
                      frameDuration: frameDuration, initializations: initializations, videoIndex: video.index,
                      audioConversions: audioConversions, videoConversion: videoConversion,
                      allowsVideoConversion: allowsVideoConversion, precision: scale, authoredChapters: authoredChapters,
                      cadence: Self.verifiedMaximumFrameRate(defaultDurationNanoseconds: catalog.tracks[Int(video.index)].defaultDurationNanoseconds,
                                                            frameDuration: frameDuration),
                      packetCopyAACEdits: packetCopyAACEdits, bitmapTimeline: bitmapTimeline,
                      supportsBitmapVideoRendition: supportsBitmapVideoRendition)
    }

    private init(catalog: Catalog, manifest: Producer.Manifest, boundaries: [TimeInterval], frameDuration: TimeInterval,
                 initializations: [Int32: Data], videoIndex: Int32,
                 audioConversions: [Int32: NativeAudioRendition.Configuration], videoConversion: VideoConversion?,
                 allowsVideoConversion: Bool, precision: Double, authoredChapters: [NativeMediaChapter],
                 cadence: Double?, packetCopyAACEdits: [Int32: NativeAACPriming.PacketCopyEdit] = [:],
                 bitmapTimeline: NativeMatroskaCueCatalog.PGSTimeline? = nil,
                 supportsBitmapVideoRendition: Bool = false) throws {
        guard frameDuration.isFinite, frameDuration >= 1.0 / 120, frameDuration <= 1,
              boundaries.count >= 2, boundaries.count <= 20_001, boundaries.first == 0,
              boundaries.allSatisfy({ $0.isFinite && $0 >= 0 }), precision > 0, precision <= 0.001,
              let video = manifest.tracks.first(where: { $0.index == videoIndex }) else { throw Failure.invalidTiming }
        let durations = zip(boundaries, boundaries.dropFirst()).map { $0.1 - $0.0 }
        guard durations.allSatisfy({ $0 > 0 && $0 <= 30 }), let shortest = durations.min(), shortest >= frameDuration else { throw Failure.unsupported }
        self.catalog = catalog; self.manifest = manifest; self.boundaries = boundaries
        self.authoredChapters = authoredChapters
        self.frameDuration = frameDuration; self.initializations = initializations; self.videoIndex = videoIndex
        self.audioConversions = audioConversions; self.precision = precision
        self.packetCopyAACEdits = packetCopyAACEdits
        self.bitmapTimeline = bitmapTimeline
        self.supportsBitmapVideoRendition = supportsBitmapVideoRendition && bitmapTimeline != nil && videoConversion == nil
        editedAudioInitializations = try packetCopyAACEdits.reduce(into: [:]) { edited, entry in
            guard let original = initializations[entry.key] else { throw Failure.invalidTiming }
            edited[entry.key] = try NativeAACPriming.preservingPacketCopyLead(original, edit: entry.value)
        }
        var playlists: [NativeMediaLoopbackResource: Data] = [:]
        var master = video.hasHDR10Plus ? "#EXTM3U\n#EXT-X-VERSION:10\n" : "#EXTM3U\n#EXT-X-VERSION:7\n"
        let audio = manifest.tracks.filter { $0.codec.isAudio }
        // The selected image is already in the pixels. Do not offer text
        // concurrently in AVKit; Return restores the original track picker.
        let subtitles = videoConversion?.bitmap == nil ? manifest.tracks.filter { $0.codec.isTextSubtitle } : []
        if case .matroska = catalog {
            forcedCaptionPartners = Self.matroskaForcedCaptionPartners(subtitles)
        } else {
            forcedCaptionPartners = [:]
        }
        let codecs: [Producer.Codec] = [.aac, .ac3, .eac3]
        let audioGroups: [(String, [Producer.Track])] = codecs.compactMap { codec in
            let tracks = audio.filter { $0.codec == codec }
            return tracks.isEmpty ? nil : ("AUDIO-\(codec.rawValue)", tracks)
        }
        let indexedISOTracks: [Int32: NativeISOSampleCatalog.Track]
        if case .iso(let index) = catalog { indexedISOTracks = index.tracks }
        else { indexedISOTracks = [:] }
        var localAudioNames: [LocalAudioName] = []
        var audioRenditionNames: Set<String> = []
        var defaultAudioTracks: Set<Int32> = []
        var audioRenditions: [String: AuthoredAudio] = [:]
        var subtitleRenditions: [String: AuthoredCaption] = [:]
        for (group, tracks) in audioGroups + [("SUBTITLES", subtitles)] {
            let isSubtitle = group == "SUBTITLES"
            // A forced-only selection is an automatic fallback, not a
            // default for full dialogue or a reason to promote another language.
            // For an unmarked audio group, don't make narration the default
            // just because its track precedes the main soundtrack.
            func name(_ track: Producer.Track) -> String? {
                indexedISOTracks[track.index]?.authoredAudioName ?? track.title
            }
            func audioRole(_ track: Producer.Track) -> PlayerTitlePreferences.Track.Role {
                PlayerTitlePreferences.Track(name: name(track) ?? "", language: track.language).role
            }
            // A language preference is for movie dialogue, not a director's
            // alternative. Keep a named commentary selectable even when it
            // authored DEFAULT or is the only track with its language tag.
            let hasMainAudio = !isSubtitle && tracks.contains { !$0.isAudioDescription && audioRole($0) == .main }
            let commentaryOnlyByChoice = Set(hasMainAudio
                ? tracks.filter { !$0.isAudioDescription && audioRole($0) == .commentary }.map(\.index) : [])
            let defaults = tracks.filter { !(isSubtitle && $0.isForced) && !commentaryOnlyByChoice.contains($0.index) }
            let ordinaryAudioByLanguage = isSubtitle ? [:] : Dictionary(grouping: defaults.filter { !$0.isAudioDescription }) {
                Self.language($0.language)?.lowercased()
            }
            func primaryAudio(in choices: [Producer.Track]) -> Producer.Track? {
                choices.first(where: \.isDefault) ?? choices.first { audioRole($0) == .main } ?? choices.first
            }
            var fallback = defaults.first { !$0.isAudioDescription } ?? defaults.first
            if !isSubtitle, let first = fallback, !first.isAudioDescription,
               let peers = ordinaryAudioByLanguage[Self.language(first.language)?.lowercased()],
               peers.count > 1, peers.contains(where: { name($0) != nil }) {
                fallback = primaryAudio(in: peers)
            }
            let defaultIndex = defaults.first(where: \.isDefault)?.index
                ?? ((!isSubtitle || defaults.count == tracks.count) ? fallback?.index : nil)
            if !isSubtitle, let defaultIndex { defaultAudioTracks.insert(defaultIndex) }
            var manualAudioIndices = commentaryOnlyByChoice
            for choices in ordinaryAudioByLanguage.values where choices.count > 1 && choices.contains(where: { name($0) != nil }) {
                // Keep one ordinary automatic choice per language, not just
                // per playlist default. Description has a separate role.
                let primary = choices.first { $0.index == defaultIndex } ?? primaryAudio(in: choices)
                for track in choices where track.index != primary?.index { manualAudioIndices.insert(track.index) }
            }
            for track in tracks {
                let language = Self.language(track.language)
                let indexedName = indexedISOTracks[track.index]?.authoredAudioName
                let manuallySelectedAlternate = manualAudioIndices.contains(track.index)
                let name = Self.renditionName(for: track, indexedName: indexedName)
                if isSubtitle {
                    subtitleRenditions[name] = .init(track: track.index, title: track.title)
                } else {
                    audioRenditionNames.insert(name)
                    let title = Self.attribute(indexedName ?? track.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    // A converted 7.1 bed is delivered as 5.1; the picker names the source.
                    let channels = audioConversions[track.index].map { Int($0.sourceChannels) } ?? track.channels
                    audioRenditions[name] = .init(title: title.isEmpty ? nil : title, channels: channels)
                }
                if !isSubtitle, indexedISOTracks[track.index] != nil {
                    localAudioNames.append(.init(authored: indexedName, rendition: name, isManualAlternate: manuallySelectedAlternate))
                }
                // Track suffix makes equal-language/equal-title entries distinct.
                master += "#EXT-X-MEDIA:TYPE=\(isSubtitle ? "SUBTITLES" : "AUDIO"),GROUP-ID=\"\(group)\",NAME=\"\(name)\",DEFAULT=\(track.index == defaultIndex ? "YES" : "NO"),AUTOSELECT=\(manuallySelectedAlternate ? "NO" : "YES")"
                if let language { master += ",LANGUAGE=\"\(language)\"" }
                if isSubtitle { master += ",FORCED=\(track.isForced ? "YES" : "NO")" }
                if track.isAudioDescription { master += ",CHARACTERISTICS=\"public.accessibility.describes-video\"" }
                if track.isAccessibilityCaption {
                    master += ",CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound\""
                }
                if !isSubtitle, let channels = track.channels, channels > 0 { master += ",CHANNELS=\"\(channels)\"" }
                master += ",URI=\"t\(track.index)/index.m3u8\"\n"
            }
        }
        self.localAudioNames = localAudioNames
        self.audioRenditionNames = audioRenditionNames
        self.defaultAudioTracks = defaultAudioTracks
        self.audioRenditions = audioRenditions
        self.subtitleRenditions = subtitleRenditions
        // One video with codec-specific audio groups, not an invented ABR
        // ladder. Do not mix AAC/Dolby codecs inside one rendition group.
        // The transport caps each
        // video/audio fragment at 16 MiB; this is a conservative peak ceiling.
        let bandwidth = Int(ceil(Double(16 * 1_024 * 1_024 * 8 * (audio.isEmpty ? 1 : 2)) / shortest))
        let videoDescription = try NativeMediaHLSVideoDescription(initialization: initializations[video.index]!)
        guard videoDescription.dolbyVision == video.dolbyVision else { throw Failure.unsupportedCodec }
        guard !video.hasHDR10Plus || (video.codec == .hevc && videoDescription.codec.hasPrefix("hvc1.2.")
            && videoDescription.videoRange == "PQ" && videoDescription.bitDepth == 10
            && videoDescription.dolbyVision == nil && videoConversion == nil) else { throw Failure.unsupportedCodec }
        if videoDescription.videoRange != nil, cadence == nil { throw Failure.unsupportedClock }
        if videoConversion != nil, cadence == nil { throw Failure.unsupportedClock }
        self.videoConversion = videoConversion
        self.allowsVideoConversion = allowsVideoConversion && cadence != nil && videoConversion == nil && !video.hasHDR10Plus
        maximumFrameRate = videoDescription.videoRange == nil && videoConversion == nil ? nil : cadence
        // The thumbnail decoder can represent SDR 4:2:0 in sRGB.
        // Don't hand it a known HDR fragment just to reject the frame later.
        supportsBufferedScrubPreview = videoDescription.videoRange == nil && videoDescription.dolbyVision == nil
            && (video.codec == .h264 || (video.codec == .hevc && [8, 10].contains(videoDescription.bitDepth ?? 0)))
        for group in audioGroups.isEmpty ? [nil] : audioGroups.map({ Optional($0.0) }) {
            var formats = [videoDescription.codec]
            if let group {
                guard let renditions = audioGroups.first(where: { $0.0 == group })?.1,
                      let codec = renditions.first?.codec else { throw Failure.unsupportedInventory }
                switch codec {
                case .aac: formats += Set(renditions.map { $0.aacProfile.hlsCodec }).sorted()
                case .ac3: formats.append("ac-3")
                case .eac3: formats.append("ec-3")
                default: throw Failure.unsupportedCodec
                }
            }
            if !subtitles.isEmpty { formats.append("wvtt") }
            master += "#EXT-X-STREAM-INF:BANDWIDTH=\(bandwidth),CODECS=\"\(formats.joined(separator: ","))\",RESOLUTION=\(videoDescription.resolution)"
            if let dolbyVision = videoDescription.dolbyVision {
                master += ",SUPPLEMENTAL-CODECS=\"\(dolbyVision.supplementalCodec)\""
            } else if video.hasHDR10Plus {
                master += ",SUPPLEMENTAL-CODECS=\"\(videoDescription.codec)/cdm4\""
            }
            if let maximumFrameRate { master += String(format: ",FRAME-RATE=%.3f", locale: Locale(identifier: "en_US_POSIX"), maximumFrameRate) }
            if let range = videoDescription.videoRange { master += ",VIDEO-RANGE=\(range)" }
            if let group { master += ",AUDIO=\"\(group)\"" }
            if !subtitles.isEmpty { master += ",SUBTITLES=\"SUBTITLES\"" }
            master += "\nt\(video.index)/index.m3u8\n"
        }
        playlists[.master] = Data(master.utf8)
        for track in manifest.tracks where track.codec != .pgs {
            let isSubtitle = track.codec.isSubtitle
            var text = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-TARGETDURATION:\(Int(ceil(durations.max()!)))\n#EXT-X-MEDIA-SEQUENCE:0\n"
            // validate(_:sequence:) accepts only IDR-started video fragments.
            // Declare that property so AVPlayer can seek to this segment,
            // rather than prerolling earlier on-demand conversions.
            if track.index == video.index { text += "#EXT-X-INDEPENDENT-SEGMENTS\n" }
            if !isSubtitle { text += "#EXT-X-MAP:URI=\"init.mp4\"\n" }
            for (index, duration) in durations.enumerated() {
                let priming = track.codec.isAudio && index == 0
                    ? Double(manifest.trackDecodeStarts[track.index]!) * Double(track.timeBase.numerator) / Double(track.timeBase.denominator) : 0
                // An explicitly edited track keeps its coded primer, but
                // that primer doesn't extend the first presented interval.
                let trim = index == 0 && packetCopyAACEdits[track.index] != nil
                    ? Double(NativeAACPriming.PacketCopyEdit.skip) / Double(NativeAACPriming.PacketCopyEdit.sampleRate) : 0
                var presentedDuration = duration - priming - trim
                if index == durations.count - 1, case .avi(let avi) = catalog,
                   let audioEnd = avi.authoredMP3End(track: track.index) {
                    // RIFF's final picture hold can outlast the soundtrack.
                    // Advertise the actual tail instead of padding the AAC.
                    presentedDuration -= max(0, self.boundaries[index + 1] - audioEnd)
                }
                guard presentedDuration > 0 else { throw Failure.invalidTiming }
                text += String(format: "#EXTINF:%.6f,\ns%d.%@\n", locale: Locale(identifier: "en_US_POSIX"), presentedDuration, index, isSubtitle ? "vtt" : "m4s")
            }
            text += "#EXT-X-ENDLIST\n"
            guard text.utf8.count <= 1_024 * 1_024 else { throw Failure.tooLarge }
            playlists[.playlist(track: track.index)] = Data(text.utf8)
        }
        self.playlists = playlists
        guard playlists.values.reduce(0, { $0 + $1.count }) <= 8 * 1_024 * 1_024 else { throw Failure.tooLarge }
    }

    func deliveryInitialization(track: Int32) -> Data? {
        editedAudioInitializations[track] ?? initializations[track]
    }

    func deliveryFragment(_ fragment: Producer.Fragment, sequence: Int, maximumBytes: Int) throws -> Data {
        guard let edit = packetCopyAACEdits[fragment.trackIndex] else { return fragment.bytes }
        let start = Int64(edit.originalDecodeStart)
        guard fragment.timeBase == .init(numerator: 1, denominator: Int32(NativeAACPriming.PacketCopyEdit.sampleRate)),
              sequence == 0 ? fragment.timing.decodeTime == start : fragment.timing.decodeTime > start,
              sequence != 0 || fragment.timing.sampleCount > 1 else { throw Failure.invalidTiming }
        return try NativeAACPriming.preservingPacketCopyLead(fragment.bytes, edit: edit, maximumBytes: min(16 * 1_024 * 1_024, maximumBytes))
    }

    func subtitleTrackIndex(names: [String], language: String?) -> Int32? {
        let named = Set(names.compactMap { subtitleRenditions[$0]?.track })
        if named.count == 1 { return named.first }
        guard named.isEmpty, let language = Self.language(language)?.lowercased() else { return nil }
        // AVKit can localize displayName to just "English", dropping NAME's
        // suffix. A unique exact HLS language remains safe; never guess among
        // several same-language renditions or use another track's captions.
        let localized = manifest.tracks.filter { $0.codec.isTextSubtitle && Self.language($0.language)?.lowercased() == language }
        return localized.count == 1 ? localized.first?.index : nil
    }

    private static func renditionName(for track: Producer.Track, indexedName: String? = nil) -> String {
        let language = Self.language(track.language)
        let label = Self.attribute(indexedName ?? track.title
            ?? language.flatMap { Locale(identifier: "en").localizedString(forLanguageCode: $0) } ?? "Track \(track.index + 1)")
        let detail = track.isAudioDescription && !label.localizedCaseInsensitiveContains("Audio Description") ? " · Audio Description" : ""
        let format = track.codec == .ass ? ", adapted ASS" : ""
        return "\(label)\(detail) (\(track.index + 1)\(format))"
    }

    func interval(sequence: Int) throws -> Range<TimeInterval> {
        guard sequence >= 0, sequence < boundaries.count - 1 else { throw Failure.resourceUnavailable }
        return boundaries[sequence]..<boundaries[sequence + 1]
    }

    static func captionSequence(at sourceTime: TimeInterval, boundaries: [TimeInterval]) -> Int? {
        guard sourceTime.isFinite, boundaries.count >= 2,
              sourceTime >= boundaries[0], sourceTime < boundaries[boundaries.count - 1] else { return nil }
        var lower = 0, upper = boundaries.count - 1
        while lower + 1 < upper {
            let middle = lower + (upper - lower) / 2
            if sourceTime < boundaries[middle] { upper = middle }
            else { lower = middle }
        }
        return lower
    }

    func startupSequences(at sourceTime: TimeInterval, includingLookahead: Bool = true) throws -> [Int] {
        guard sourceTime.isFinite, sourceTime >= 0, let duration = boundaries.last,
              sourceTime <= duration else { throw Failure.invalidTiming }
        let last = boundaries.count - 2
        let current = min(last, boundaries.lastIndex(where: { $0 <= sourceTime }) ?? 0)
        // Validate the requested entry, not an unrequested opening GOP. Its
        // source-global epoch already comes from the bounded demux bootstrap.
        // Packet copy also checks the next access point; converted lookahead
        // remains demand-driven rather than delaying the first resumed frame.
        guard includingLookahead else { return [current] }
        return Set([current, min(current + 1, last)]).sorted()
    }

    /// Guide the client's first requests to the saved position. The player's
    /// exact seek remains authoritative; this avoids buffering page zero first.
    mutating func preferStartup(at sourceTime: TimeInterval) throws {
        _ = try startupSequences(at: sourceTime, includingLookahead: false)
        let tag = sourceTime > 0
            ? String(format: "#EXT-X-START:TIME-OFFSET=%.6f,PRECISE=YES", locale: Locale(identifier: "en_US_POSIX"), sourceTime)
            : nil
        var updated = playlists
        for (resource, bytes) in playlists {
            guard let text = String(data: bytes, encoding: .utf8), text.hasPrefix("#EXTM3U\n") else { throw Failure.unsupported }
            var lines = text.components(separatedBy: "\n").filter { !$0.hasPrefix("#EXT-X-START:") }
            if let tag { lines.insert(tag, at: 1) }
            let value = Data(lines.joined(separator: "\n").utf8)
            guard value.count <= 1_024 * 1_024 else { throw Failure.tooLarge }
            updated[resource] = value
        }
        playlists = updated
    }

    /// Authored per-frame duration must agree with the actual stream clock.
    /// An average alone cannot establish an HDR variant's maximum cadence.
    static func verifiedMaximumFrameRate(defaultDurationNanoseconds: Int64?, frameDuration: TimeInterval) -> Double? {
        guard let nanoseconds = defaultDurationNanoseconds, nanoseconds > 0,
              frameDuration.isFinite, frameDuration > 0 else { return nil }
        let duration = Double(nanoseconds) / 1_000_000_000
        let rate = 1 / duration
        guard rate >= 1, rate <= 120.001, abs(duration - frameDuration) <= 2e-9 else { return nil }
        return min(120, rate)
    }

    /// HEVC allows at most fifteen reordered pictures; real encoders use far
    /// fewer. Anything beyond this is a gap, not reordering.
    static let maximumLeadingPictures = 8

    /// Whether the file's own index says that this soundtrack lasts through a piece. Nil without such an index.
    /// In the last piece sound may stop early, so there any of it counts.
    func indexedSound(track: Int32, sequence: Int) throws -> Bool? {
        guard case .iso(let index) = catalog, let source = index.tracks[track] else { return nil }
        let interval = try interval(sequence: sequence)
        let allowance = 2 * (manifest.tracks.first { $0.index == track }?.audioFrameDuration ?? 0)
        let sound = source.edits.filter { $0.source != nil }.map(\.target)
        if sequence == boundaries.count - 2 {
            return sound.contains { $0.start.seconds < interval.upperBound && $0.end.seconds > interval.lowerBound }
        }
        return sound.contains { $0.start.seconds <= interval.lowerBound + allowance && $0.end.seconds >= interval.upperBound - allowance }
    }

    /// The film's one soundtrack, where silence may be written in its place once it has ended. Not sound that is converted
    /// for the player. For AC-3 and E-AC-3 the producer has the last word (`silentUnit(for:)`): it sees their packets.
    var soundThatMayEnd: Producer.Track? {
        let sound = manifest.tracks.filter(\.codec.isAudio)
        guard sound.count == 1, let only = sound.first, audioConversions[only.index] == nil else { return nil }
        switch only.codec {
        case .aac: return only.aacProfile == .lowComplexity && NativeAACSilence.unit(channels: only.channels) != nil ? only : nil
        case .ac3, .eac3: return only
        default: return nil
        }
    }

    /// How far a picture piece's edge may lie from its key picture. Matroska keeps whole milliseconds. The end
    /// of a piece is a rounded decode time plus a picture length cut to a whole millisecond (41 for 41.7), held
    /// against a rounded key picture: at 23.976, 47.952 and 59.94 pictures a second that is up to two short,
    /// never three. A missing picture is several times that.
    static let edgeAllowance: TimeInterval = 0.002

    /// Compared in whole units of the piece (1/90000 s for picture). As fractions of a second, an honest piece
    /// exactly two milliseconds short passed or was refused by the last binary digit, every time it was asked for.
    static func edge(_ edge: Int64, meets time: TimeInterval, base: Producer.TimeBase,
                     early: TimeInterval, late: TimeInterval) -> Bool {
        let perSecond = Double(base.denominator) / Double(base.numerator)
        func units(_ seconds: TimeInterval) -> Int64 { Int64(min(max((seconds * perSecond).rounded(), -0x1p62), 0x1p62)) }
        return (-units(early)...units(late)).contains(edge - units(time))
    }

    /// Check the muxer's actual decode clock before publishing bytes. Duration
    /// error is bounded at *both global endpoints*, not accumulated per segment.
    func validate(_ fragment: Producer.Fragment, sequence: Int, copiesOpenGOPs: Bool = true) throws {
        let interval = try interval(sequence: sequence)
        guard fragment.sequence == 0, fragment.timing.sequenceNumber == UInt32(sequence + 1),
              fragment.bytes.count <= 16 * 1_024 * 1_024,
              let track = manifest.tracks.first(where: { $0.index == fragment.trackIndex && !$0.codec.isSubtitle }) else { throw Failure.invalidTiming }
        let base = Double(fragment.timeBase.numerator) / Double(fragment.timeBase.denominator)
        let start = Double(fragment.timing.decodeTime) * base, end = start + Double(fragment.timing.duration) * base
        let shift = Double(manifest.timestampShiftMicroseconds) / 1_000_000
        if track.index == videoIndex {
            // x265 writes open GOPs by default: a later segment can start at a
            // CRA whose leading pictures are shown before it. Those pictures
            // stay in decode order, so both edges sit a few frames early on
            // the decode clock while consecutive segments remain contiguous.
            let copiesHEVC = copiesOpenGOPs && track.codec == .hevc && videoConversion == nil
            let startsAtCRA = copiesHEVC && sequence > 0 && fragment.videoAccessPoint == .cra
            guard fragment.videoAccessPoint == .idr || startsAtCRA,
                  let original = manifest.trackDecodeStarts[videoIndex] else { throw Failure.unsupported }
            let leadingPictures = Double(Self.maximumLeadingPictures) * frameDuration + 2 * precision
            if let maximumFrameRate {
                let tick = precision
                guard Double(fragment.timing.minimumSampleDuration) * base + tick + base >= 1 / maximumFrameRate else { throw Failure.invalidTiming }
            }
            let origin = Double(original) * Double(track.timeBase.numerator) / Double(track.timeBase.denominator) + shift
            // Container duration may include the tail of its last audio frame.
            let tail = max(frameDuration, manifest.tracks.compactMap(\.audioFrameDuration).max() ?? 0)
            let isFinal = sequence == boundaries.count - 2
            let endTolerance = isFinal ? tail + 2 * precision : Self.edgeAllowance
            var earlyEndTolerance = endTolerance
            if isFinal, let mpegTail = audioConversions.values
                .filter({ $0.clock.kind.mpegAudio != nil })
                .compactMap({ conversion in
                    conversion.clock.frameSamples.map { Double($0) / Double(conversion.clock.sampleRate) }
                }).max() {
                // AAC delivery frame size does not bound the original MPEG audio
                // tail. Allow the two original clocks' bounded difference
                // only at EOF and only when the last picture ends earlier.
                earlyEndTolerance = max(earlyEndTolerance, frameDuration + mpegTail + 2 * precision)
            }
            if copiesHEVC, !isFinal { earlyEndTolerance = max(earlyEndTolerance, leadingPictures) }
            // The file's duration belongs to its longest track. Audio or
            // subtitles often outlast the picture, and refusing this fragment
            // froze the movie just before its end. It was read to the end of
            // the file and still has to start on time.
            if isFinal, videoConversion == nil, fragment.timing.duration > 0 { earlyEndTolerance = .greatestFiniteMagnitude }
            guard Self.edge(fragment.timing.decodeTime, meets: interval.lowerBound + origin, base: fragment.timeBase,
                            early: startsAtCRA ? leadingPictures : Self.edgeAllowance, late: Self.edgeAllowance),
                  Self.edge(fragment.timing.decodeTime + fragment.timing.duration, meets: interval.upperBound + origin,
                            base: fragment.timeBase, early: earlyEndTolerance, late: endTolerance)
            else { throw Failure.invalidTiming }
        } else {
            // A 32ms Dolby frame can span two 60fps video frames. Bound audio
            // alignment by its own encoded cadence, not the picture cadence.
            guard let audioFrameDuration = track.audioFrameDuration else { throw Failure.invalidTiming }
            let tolerance = audioFrameDuration + 2 * precision
            let encoderLead = audioConversions[track.index].map { Double($0.encoderDelay) / Double($0.sampleRate) } ?? 0
            let priming = sequence == 0 ? Double(manifest.trackDecodeStarts[track.index]!) * Double(track.timeBase.numerator) / Double(track.timeBase.denominator) : 0
            var earlyEndTolerance = tolerance
            if inputContainer == .matroska, sequence == boundaries.count - 2, audioConversions[track.index] == nil {
                // The Matroska duration can include the longest rendition's
                // last whole packet. A copied track that starts with a
                // negative decode primer can also end that much earlier
                // when the muxer's cut keeps only whole access units.
                // Bound that allowance by the proven opening clock, one
                // packet of this track, and one picture frame, at EOF only.
                let copyTail = manifest.tracks.filter { audioConversions[$0.index] == nil }
                    .compactMap(\.audioFrameDuration).max() ?? audioFrameDuration
                let firstDecode = Double(manifest.trackDecodeStarts[track.index]!) *
                    Double(track.timeBase.numerator) / Double(track.timeBase.denominator)
                let leadingPrimer = min(audioFrameDuration, max(0, -firstDecode))
                earlyEndTolerance = max(tolerance, min(copyTail + leadingPrimer, frameDuration) + 2 * precision)
            }
            if sequence == boundaries.count - 2, inputContainer != .avi, audioConversions[track.index] == nil,
               fragment.timing.duration > 0 {
                earlyEndTolerance = .greatestFiniteMagnitude // Sound can stop before the picture does, too.
            }
            let authoredEnd: Double
            if sequence == boundaries.count - 2, case .avi(let avi) = catalog,
               let audioEnd = avi.authoredMP3End(track: track.index) {
                authoredEnd = min(interval.upperBound, audioEnd)
            } else { authoredEnd = interval.upperBound }
            let endDifference = end - authoredEnd - shift - encoderLead
            guard start >= interval.lowerBound + shift + encoderLead + priming - 0.002,
                  abs(start - interval.lowerBound - shift - encoderLead - priming) <= tolerance,
                  (-earlyEndTolerance...tolerance).contains(endDifference) else { throw Failure.invalidTiming }
        }
    }

    static func language(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 64 else { return nil }
        let common = ["eng": "en", "fra": "fr", "fre": "fr", "deu": "de", "ger": "de", "spa": "es", "jpn": "ja", "ita": "it", "por": "pt", "zho": "zh", "chi": "zh", "kor": "ko"]
        let value = common[raw.lowercased()] ?? raw.replacingOccurrences(of: "_", with: "-")
        return value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || (48...57).contains($0) } ? value : nil
    }

    private static func matroskaForcedCaptionPartners(_ subtitles: [Producer.Track]) -> [Int32: Producer.Track] {
        func tag(_ track: Producer.Track) -> String? {
            Self.knownCaptionLanguage(track.language)
        }
        let forced = Dictionary(grouping: subtitles.filter(\.isForced), by: tag)
        return subtitles.reduce(into: [:]) { pairs, track in
            guard !track.isForced, let language = tag(track), let matches = forced[language], matches.count == 1
            else { return } // Never guess between alternative cuts or mix unidentified languages.
            pairs[track.index] = matches[0]
        }
    }

    func forcedTrack(forLoadedLanguage language: String) throws -> Int32? {
        try Self.forcedTrack(forLoadedLanguage: language, in: manifest.tracks)
    }

    static func forcedTrack(forLoadedLanguage language: String, in tracks: [Producer.Track]) throws -> Int32? {
        guard let tag = knownCaptionLanguage(language) else { return nil }
        let candidates = tracks.compactMap { track -> (tag: String, track: Int32)? in
            guard track.codec.isTextSubtitle, track.isForced, let tag = knownCaptionLanguage(track.language) else { return nil }
            return (tag, track.index)
        }
        let exact = candidates.filter { $0.tag == tag }
        // A generic authored English track can serve an English (US)
        // import. Two different regional variants do not prove a match.
        let choices = exact.isEmpty
            ? candidates.filter { $0.tag.hasPrefix(tag + "-") || tag.hasPrefix($0.tag + "-") }
            : exact
        guard choices.count <= 1 else { throw NativeLoadedSubtitleComposition.Failure.invalidComposition }
        return choices.first?.track
    }

    private static func knownCaptionLanguage(_ raw: String?) -> String? {
        guard let value = language(raw)?.lowercased() else { return nil }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard let primary = parts.first, (2...3).contains(primary.count),
              primary.utf8.allSatisfy({ (97...122).contains($0) }),
              !["und", "unk", "zxx", "mis", "mul"].contains(primary),
              parts.dropFirst().allSatisfy({ (1...8).contains($0.count) }) else { return nil }
        let base = Locale.LanguageCode(String(primary))
        return ([base.identifier(.alpha2) ?? String(primary)] + parts.dropFirst().map(String.init)).joined(separator: "-")
    }

    private static func attribute(_ value: String) -> String {
        String(value.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 && $0 != "\"" && $0 != "\\" }.prefix(160))
    }
}
