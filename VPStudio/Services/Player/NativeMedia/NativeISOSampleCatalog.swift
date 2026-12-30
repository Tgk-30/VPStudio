import AVFoundation
import CoreMedia
import Foundation

enum NativeISOAudioName {
    /// Only an authored track name is proof. A localized option display
    /// name, handler name, or synthesized language label isn't one.
    static func read(from metadata: [AVMetadataItem]) async -> String? {
        let items = metadata.filter {
            $0.identifier == .quickTimeUserDataTrackName || $0.identifier?.rawValue == "uiso/tnam"
        }
        guard !items.isEmpty, items.count <= 8 else { return nil }
        var result: String?
        for item in items {
            guard let raw = try? await item.load(.stringValue),
                  raw.utf8.count <= 240,
                  !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, result == nil || result == name else { return nil }
            result = name
        }
        return result
    }
}

/// Authored sample metadata, not decoded movie data. The owner supplies a
/// validated, representation-pinned asset; this does not authorize a new URL.
/// Keep media clocks and edit mappings separate: cursor DTS is not necessarily
/// the decode epoch selected by another demuxer.
struct NativeISOSampleCatalog: Sendable {
    enum Failure: Error, Equatable {
        case invalidExecutor, malformed, unsupported, limitExceeded, noProgressiveCaptionTrack
    }

    struct Sample: Sendable, Equatable {
        let presentation: Int64
        let decode: Int64
        /// The cursor's reported duration, not a promised raw STTS decode
        /// duration. Reordered video and container tail clipping can differ.
        let cursorDuration: Int64
        let byteOffset: Int64
        let byteCount: Int32
        let formatIndex: UInt16
        let syncFlags: UInt8

        var isFullSync: Bool { syncFlags & 1 != 0 }
        var isPartialSync: Bool { syncFlags & 2 != 0 }
        var isDroppable: Bool { syncFlags & 4 != 0 }
    }

    struct Edit: Sendable {
        let source: CMTimeRange?
        let target: CMTimeRange
    }

    struct Format: Sendable, Equatable {
        let description: CMFormatDescription

        var mediaType: FourCharCode { CMFormatDescriptionGetMediaType(description) }
        var mediaSubtype: FourCharCode { CMFormatDescriptionGetMediaSubType(description) }

        var avcHigh10Configuration: NativeAVCHigh10Configuration? {
            guard mediaType == kCMMediaType_Video, mediaSubtype == 0x61766331,
                  let atoms = CMFormatDescriptionGetExtension(description,
                    extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
                  let bytes = atoms["avcC"] as? Data else { return nil }
            return try? NativeAVCHigh10Configuration(bytes)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            CMFormatDescriptionEqual(lhs.description, otherFormatDescription: rhs.description)
        }
    }

    struct Track: Sendable {
        let id: CMPersistentTrackID
        let mediaType: String
        let timeScale: CMTimeScale
        let edits: [Edit]
        let formats: [Format]
        let samples: [Sample]
        let isAudioDescription: Bool
        let authoredAudioName: String?
        let canPreserveFlatHEVC: Bool

        init(id: CMPersistentTrackID, mediaType: String, timeScale: CMTimeScale, edits: [Edit],
             formats: [Format], samples: [Sample], isAudioDescription: Bool = false, authoredAudioName: String? = nil,
             canPreserveFlatHEVC: Bool = false) {
            self.id = id; self.mediaType = mediaType; self.timeScale = timeScale
            self.edits = edits; self.formats = formats; self.samples = samples
            self.isAudioDescription = isAudioDescription
            self.authoredAudioName = authoredAudioName
            self.canPreserveFlatHEVC = canPreserveFlatHEVC
        }
    }

    let sourceLength: Int64
    let duration: CMTime
    let tracks: [Track]
    let chapterTrackIDs: Set<CMPersistentTrackID>

    init(sourceLength: Int64, duration: CMTime, tracks: [Track], chapterTrackIDs: Set<CMPersistentTrackID> = []) {
        self.sourceLength = sourceLength; self.duration = duration; self.tracks = tracks
        self.chapterTrackIDs = chapterTrackIDs
    }

    @concurrent
    static func chapterListTrackIDs(in tracks: [AVAssetTrack]) async throws -> Set<CMPersistentTrackID> {
        guard tracks.count <= 32 else { throw Failure.limitExceeded }
        guard tracks.contains(where: { $0.mediaType == .text }) else { return [] }
        var ids = Set<CMPersistentTrackID>()
        // A source-declared chapterList association is the proof, not a
        // disabled track, handler name, or legacy 'text' codec by itself.
        for video in tracks where video.mediaType == .video {
            let associated = try await video.loadAssociatedTracks(ofType: .chapterList)
            guard associated.count <= 32 else { throw Failure.limitExceeded }
            ids.formUnion(associated.lazy.filter { $0.mediaType == .text }.map(\.trackID))
        }
        return ids
    }

    @concurrent
    static func read(asset: AVURLAsset, sourceLength: Int64,
                     maximumSamples: Int = 1_000_000, localSubtitle: NativeLocalEmbeddedTextCopy.Selection? = nil,
                     requiresProgressiveCaptionTrack: Bool = false) async throws -> Self {
        guard sourceLength > 0, maximumSamples > 0, maximumSamples <= 1_000_000 else { throw Failure.limitExceeded }
        guard asset.referenceRestrictions == .forbidAll else { throw Failure.unsupported }
        try Task.checkCancellation()
        guard try await asset.load(.providesPreciseDurationAndTiming) else { throw Failure.unsupported }
        let duration = try await asset.load(.duration)
        guard numeric(duration), duration > .zero else { throw Failure.malformed }
        let sourceTracks: [AVAssetTrack]
        if let localSubtitle {
            sourceTracks = [try await NativeLocalEmbeddedTextCopy.selectTrack(in: asset, for: localSubtitle)]
        } else {
            sourceTracks = try await asset.load(.tracks)
        }
        guard !sourceTracks.isEmpty, sourceTracks.count <= 32 else { throw Failure.limitExceeded }
        let chapterTrackIDs = localSubtitle == nil ? try await chapterListTrackIDs(in: sourceTracks) : []
        // This optional Resume bridge cannot help a source with only audio,
        // video and chapter tracks. Leave other track types for the full
        // catalog validator rather than inferring caption support here.
        if requiresProgressiveCaptionTrack, sourceTracks.allSatisfy({
            $0.mediaType == .audio || $0.mediaType == .video || chapterTrackIDs.contains($0.trackID)
        }) {
            try Task.checkCancellation()
            throw Failure.noProgressiveCaptionTrack
        }
        var result: [Track] = [], identifiers = Set<CMPersistentTrackID>(), totalSamples = 0
        for track in sourceTracks {
            try Task.checkCancellation()
            guard track.trackID != kCMPersistentTrackID_Invalid,
                  identifiers.insert(track.trackID).inserted else { throw Failure.malformed }
            guard try await track.load(.canProvideSampleCursors) else { throw Failure.unsupported }
            let scale = try await track.load(.naturalTimeScale)
            guard scale > 0 else { throw Failure.malformed }
            let segments = try await track.load(.segments)
            guard !segments.isEmpty, segments.count <= 128 else { throw Failure.limitExceeded }
            let edits = try segments.map { segment -> Edit in
                let mapping = segment.timeMapping
                guard valid(mapping.target), mapping.target.start >= .zero else { throw Failure.malformed }
                if segment.isEmpty { return Edit(source: nil, target: mapping.target) }
                guard valid(mapping.source) else { throw Failure.malformed }
                return Edit(source: mapping.source, target: mapping.target)
            }
            let (samples, formats) = try scan(track: track, assetURL: asset.url, scale: scale,
                                              sourceLength: sourceLength, maximumSamples: maximumSamples,
                                              totalSamples: &totalSamples)
            if chapterTrackIDs.contains(track.trackID) {
                guard track.mediaType == .text, try await track.load(.isEnabled) == false,
                      formats.count == 1, formats[0].mediaSubtype == kCMTextFormatType_QTText,
                      samples.count <= NativeMediaChapter.maximumCount else { throw Failure.unsupported }
                continue
            }
            // Query the original AVFoundation track, not a filename, display
            // label, or disposition inferred by a different demuxer.
            let isAudioDescription = track.mediaType == .audio
                ? try await track.load(.mediaCharacteristics).contains(.describesVideoForAccessibility)
                : false
            let name = if track.mediaType == .audio, let metadata = try? await track.load(.metadata) {
                await NativeISOAudioName.read(from: metadata)
            } else { nil as String? }
            let canPreserveFlatHEVC = if track.mediaType == .video, formats.count == 1,
                formats.first?.mediaSubtype == kCMVideoCodecType_HEVC {
                (try? await hasFlatHEVCLayout(asset: asset, track: track)) == true
            } else { false }
            result.append(Track(id: track.trackID, mediaType: track.mediaType.rawValue,
                                timeScale: scale, edits: edits, formats: formats, samples: samples,
                                isAudioDescription: isAudioDescription, authoredAudioName: name,
                                canPreserveFlatHEVC: canPreserveFlatHEVC))
        }
        try Task.checkCancellation()
        guard !result.isEmpty, chapterTrackIDs.isSubset(of: identifiers) else { throw Failure.unsupported }
        return Self(sourceLength: sourceLength, duration: duration, tracks: result, chapterTrackIDs: chapterTrackIDs)
    }

    private static func hasFlatHEVCLayout(asset: AVAsset, track: AVAssetTrack) async throws -> Bool {
        let (transformation, characteristics) = try await track.load(.preferredTransform, .mediaCharacteristics)
        let incompatible: Set<AVMediaCharacteristic> = [
            .containsStereoMultiviewVideo, .carriesVideoStereoMetadata, .indicatesHorizontalFieldOfView,
            .indicatesNonRectilinearProjection, .containsAlphaChannel,
        ]
        guard transformation.isIdentity, incompatible.isDisjoint(with: characteristics) else { return false }
        let (protected, chapters) = try await asset.load(.hasProtectedContent, .availableChapterLocales)
        return !protected && chapters.isEmpty
    }

    private static func scan(track: AVAssetTrack, assetURL: URL, scale: CMTimeScale,
                             sourceLength: Int64, maximumSamples: Int,
                             totalSamples: inout Int) throws -> ([Sample], [Format]) {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        guard let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder(),
              let last = track.makeSampleCursorAtLastSampleInDecodeOrder() else { throw Failure.unsupported }
        var samples: [Sample] = [], formats: [Format] = []
        while true {
            if totalSamples % 64 == 0 { try Task.checkCancellation() }
            guard totalSamples < maximumSamples else { throw Failure.limitExceeded }
            let storage = cursor.currentSampleStorageRange
            let storageURL = cursor.currentChunkStorageURL
            guard storageURL == nil || storageURL == assetURL,
                  storage.offset >= 0, storage.length > 0, storage.length <= Int64(Int32.max),
                  storage.offset <= sourceLength, storage.length <= sourceLength - storage.offset else { throw Failure.unsupported }
            let description = cursor.copyCurrentSampleFormatDescription()
            let index: Int
            if let existing = formats.firstIndex(where: { CMFormatDescriptionEqual($0.description, otherFormatDescription: description) }) {
                index = existing
            } else {
                guard formats.count < 32 else { throw Failure.limitExceeded }
                index = formats.count
                formats.append(Format(description: description))
            }
            let sync = cursor.currentSampleSyncInfo
            let flags: UInt8 = (sync.sampleIsFullSync.boolValue ? 1 : 0)
                | (sync.sampleIsPartialSync.boolValue ? 2 : 0) | (sync.sampleIsDroppable.boolValue ? 4 : 0)
            let sample = Sample(presentation: try ticks(cursor.presentationTimeStamp, scale: scale),
                                decode: try ticks(cursor.decodeTimeStamp, scale: scale),
                                cursorDuration: try ticks(cursor.currentSampleDuration, scale: scale),
                                byteOffset: storage.offset, byteCount: Int32(storage.length),
                                formatIndex: UInt16(index), syncFlags: flags)
            guard sample.cursorDuration >= 0, samples.last.map({ sample.decode >= $0.decode }) ?? true else { throw Failure.malformed }
            samples.append(sample)
            totalSamples += 1
            let stepped = cursor.stepInDecodeOrder(byCount: 1)
            if stepped == 0 {
                guard cursor.comparePositionInDecodeOrder(withPositionOf: last) == .orderedSame else { throw Failure.malformed }
                break
            }
            guard stepped == 1 else { throw Failure.malformed }
        }
        return (samples, formats)
    }

    private static func numeric(_ time: CMTime) -> Bool {
        time.isNumeric && time.timescale > 0 && time.epoch == 0 && !time.flags.contains(.hasBeenRounded)
    }

    private static func valid(_ range: CMTimeRange) -> Bool {
        numeric(range.start) && numeric(range.duration) && range.duration > .zero
    }

    private static func ticks(_ time: CMTime, scale: CMTimeScale) throws -> Int64 {
        guard numeric(time) else { throw Failure.malformed }
        let converted = CMTimeConvertScale(time, timescale: scale, method: .roundTowardZero)
        guard numeric(converted), CMTimeCompare(time, converted) == 0 else { throw Failure.unsupported }
        return converted.value
    }
}
