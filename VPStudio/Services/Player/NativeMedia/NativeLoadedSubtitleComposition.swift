import AVFoundation
import CoreMedia
import Foundation

/// A playback-only composition. The source picture and audio are referenced,
/// not exported. The only scratch asset is the selected text track.
struct NativeLoadedSubtitleComposition {
    enum Failure: Error { case unsupportedSource, invalidComposition }

    let asset: AVComposition
    let group: AVMediaSelectionGroup
    let option: AVMediaSelectionOption
    private let textFile: NativeLoadedTextTrack.File

    struct Chapters: Sendable {
        struct Marker: Sendable {
            let title: String
            let start: TimeInterval
            let end: TimeInterval
        }
        let trackIDs: Set<CMPersistentTrackID>
        let markers: [Marker]

        var requiresIndex: Bool { !trackIDs.isEmpty || !markers.isEmpty }

        func matches(trackIDs indexedIDs: Set<CMPersistentTrackID>, markers indexed: [NativeMediaChapter]) -> Bool {
            guard trackIDs == indexedIDs, !requiresIndex || !indexed.isEmpty else { return false }
            // AVFoundation may not advertise an inline chapter table. Do not
            // reject additional chapters recovered by the validated index.
            guard !markers.isEmpty else { return true }
            return markers.count == indexed.count && zip(markers, indexed).allSatisfy { source, chapter in
                source.title == chapter.title && abs(source.start - chapter.startTime) < 0.000_001
                    && abs(source.end - chapter.endTime) < 0.000_001
            }
        }
    }

    typealias Inventory = (url: URL, tracks: [AVAssetTrack], duration: CMTime, forcedByTextID: [CMPersistentTrackID: Bool],
                           videoCodec: NativeMediaRemuxProducer.Codec, hdr: NativeMediaHLSVideoDescription.HEVCSignal?,
                           chapters: Chapters)

    @concurrent
    static func inspect(source: AVAsset, allowsEmbeddedText: Bool = false,
                        allowsMultipleAudio: Bool = false, allowsPacketCopiedHEVC: Bool = false,
                        allowsIndexedChapters: Bool = false) async throws -> Inventory {
        // The reference composition is file-only. Remote packet-copy
        // inspection is a separate admission and never exports a movie.
        guard let source = source as? AVURLAsset, source.url.isFileURL,
              ["mp4", "m4v", "mov"].contains(source.url.pathExtension.lowercased()),
              try await source.load(.isComposable)
        else { throw Failure.unsupportedSource }
        return try await inspectInventory(source, allowsEmbeddedText: allowsEmbeddedText, allowsMultipleAudio: allowsMultipleAudio,
            allowsPacketCopiedHEVC: allowsPacketCopiedHEVC, allowsIndexedChapters: allowsIndexedChapters)
    }

    @concurrent
    static func inspectRemoteProgressive(source: AVAsset, stream: StreamInfo) async throws -> Inventory {
        guard let source = source as? AVURLAsset, source.url == stream.streamURL,
              NativeMediaVODSession.canAttemptRemoteProgressiveCaptions(stream),
              try await source.load(.isPlayable) else { throw Failure.unsupportedSource }
        let inventory = try await inspectInventory(source, allowsEmbeddedText: true, allowsMultipleAudio: true,
            allowsPacketCopiedHEVC: true, allowsIndexedChapters: true)
        guard let video = inventory.tracks.first(where: { $0.mediaType == .video }),
              try await video.load(.preferredTransform).isIdentity else { throw Failure.unsupportedSource }
        return inventory
    }

    @concurrent
    private static func inspectInventory(_ source: AVURLAsset, allowsEmbeddedText: Bool, allowsMultipleAudio: Bool,
                                         allowsPacketCopiedHEVC: Bool, allowsIndexedChapters: Bool) async throws -> Inventory {
        guard try await !source.load(.hasProtectedContent) else { throw Failure.unsupportedSource }
        let (tracks, duration) = try await source.load(.tracks, .duration)
        guard tracks.count < 32 else { throw Failure.unsupportedSource } // Leave an index for loaded text.
        let chapters = try await readChapters(source, tracks: tracks, allowsIndexedChapters: allowsIndexedChapters)
        let playableTracks = tracks.filter { !chapters.trackIDs.contains($0.trackID) }
        let videoTracks = playableTracks.filter { $0.mediaType == .video }
        let audioTracks = playableTracks.filter { $0.mediaType == .audio }
        let textTracks = playableTracks.filter { $0.mediaType == .subtitle || $0.mediaType == .text }
        let legible = try await source.loadMediaSelectionGroup(for: .legible)
        guard videoTracks.count == 1, (allowsMultipleAudio || audioTracks.count <= 1),
              playableTracks.count == videoTracks.count + audioTracks.count + textTracks.count,
              textTracks.isEmpty == (legible == nil),
              textTracks.isEmpty || (allowsEmbeddedText && textTracks.count <= 8),
              let video = videoTracks.first else { throw Failure.unsupportedSource }
        let formats = try await video.load(.formatDescriptions)
        guard duration.isNumeric, duration > .zero, !formats.isEmpty else { throw Failure.unsupportedSource }
        let videoCodec: NativeMediaRemuxProducer.Codec
        let hdr: NativeMediaHLSVideoDescription.HEVCSignal?
        if formats.allSatisfy({ isSDR($0, codec: kCMVideoCodecType_H264) }) {
            videoCodec = .h264
            hdr = nil
        } else if allowsPacketCopiedHEVC, formats.count == 1, let format = formats.first,
                  CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC,
                  try await video.load(.preferredTransform).isIdentity {
            let characteristics = try await video.load(.mediaCharacteristics)
            // The packet-copy plan is for ordinary flat video. Do not trade
            // spatial, projected or alpha media for a flat alternate.
            let incompatible: Set<AVMediaCharacteristic> = [
                .containsStereoMultiviewVideo, .carriesVideoStereoMetadata, .indicatesHorizontalFieldOfView,
                .indicatesNonRectilinearProjection, .containsAlphaChannel,
            ]
            guard incompatible.isDisjoint(with: characteristics) else { throw Failure.unsupportedSource }
            let signal = NativeMediaHLSVideoDescription.HEVCSignal(format: format)
            hdr = signal?.videoRange == nil ? nil : signal
            if hdr == nil {
                guard isSDR(format, codec: kCMVideoCodecType_HEVC),
                      !characteristics.contains(.containsHDRVideo), !characteristics.contains(.usesWideGamutColorSpace)
                else { throw Failure.unsupportedSource }
            }
            videoCodec = .hevc
        } else {
            throw Failure.unsupportedSource
        }
        var forcedByTextID: [CMPersistentTrackID: Bool] = [:]
        for track in textTracks {
            let descriptions = try await track.load(.formatDescriptions)
            guard descriptions.count == 1, let description = descriptions.first,
                  let isForced = try? NativeTX3GSample.isEntireTrackForced(description),
                  forcedByTextID.updateValue(isForced, forKey: track.trackID) == nil
            else { throw Failure.unsupportedSource }
        }
        return (source.url, playableTracks, duration, forcedByTextID, videoCodec, hdr, chapters)
    }

    @concurrent
    private static func readChapters(_ asset: AVURLAsset, tracks: [AVAssetTrack],
                                     allowsIndexedChapters: Bool) async throws -> Chapters {
        let locales = try await asset.load(.availableChapterLocales)
        let ids = try await NativeISOSampleCatalog.chapterListTrackIDs(in: tracks)
        if locales.isEmpty, ids.isEmpty { return .init(trackIDs: [], markers: []) }
        // A reference composition cannot carry chapter identity. Also
        // decline multiple chapter languages or artwork we cannot map.
        guard allowsIndexedChapters, locales.count <= 1 else { throw Failure.unsupportedSource }
        guard let locale = locales.first else { return .init(trackIDs: ids, markers: []) }
        let groups = try await asset.loadChapterMetadataGroups(
            withTitleLocale: locale, containingItemsWithCommonKeys: [.commonKeyArtwork])
        guard !groups.isEmpty, groups.count <= NativeMediaChapter.maximumCount else { throw Failure.unsupportedSource }
        var markers: [Chapters.Marker] = []
        for group in groups {
            try Task.checkCancellation()
            let start = group.timeRange.start.seconds, end = group.timeRange.end.seconds
            guard start.isFinite, end.isFinite, start >= 0, end > start,
                  markers.last.map({ $0.start < start }) ?? true,
                  group.items.count == 1, let item = group.items.first,
                  let title = try await item.load(.stringValue),
                  title.utf8.count <= NativeMediaChapter.maximumTitleBytes
            else { throw Failure.unsupportedSource }
            markers.append(.init(title: title, start: start, end: end))
        }
        return .init(trackIDs: ids, markers: markers)
    }

    @concurrent
    static func prepare(source: AVAsset, cues: [SubtitleParser.SubtitleCue],
                        styles: [Int: NativeWindowCaptionContent.StyledCue] = [:],
                        offset: TimeInterval, language: String, scratch: URL,
                        mediaInterval: Range<TimeInterval>? = nil) async throws -> Self {
        let (_, tracks, duration, _, _, _, _) = try await inspect(source: source)
        let composition = AVMutableComposition()
        for track in tracks {
            let (range, scale, languageTag) = try await track.load(.timeRange, .naturalTimeScale, .extendedLanguageTag)
            guard range.isValid, !range.isEmpty, range.start >= .zero, range.end <= duration,
                  let target = composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: track.trackID)
            else { throw Failure.invalidComposition }
            target.naturalTimeScale = scale
            target.extendedLanguageTag = languageTag
            target.languageCode = try await track.load(.languageCode)
            target.preferredTransform = try await track.load(.preferredTransform)
            try target.insertTimeRange(range, of: track, at: range.start)
        }
        let file = try await NativeLoadedTextTrack(cues: cues, duration: duration.seconds, offset: offset,
                                                   styles: styles, mediaInterval: mediaInterval)
            .write(in: scratch, languageTag: language)
        let sidecar = AVURLAsset(url: file.url)
        guard let subtitle = try await sidecar.loadTracks(withMediaType: .subtitle).first,
              let caption = composition.addMutableTrack(withMediaType: .subtitle, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw Failure.invalidComposition }
        let range = try await subtitle.load(.timeRange)
        guard abs((range.end - duration).seconds) <= 1 / Double(NativeLoadedTextTrack.timescale)
        else { throw Failure.invalidComposition }
        // Rounding the authored clock may make its final clear one tick longer
        // than the source. Never extend the film to match the caption.
        try caption.insertTimeRange(CMTimeRange(start: range.start, end: min(range.end, duration)), of: subtitle, at: range.start)
        caption.extendedLanguageTag = try await subtitle.load(.extendedLanguageTag)
        guard let asset = composition.copy() as? AVComposition,
              try await asset.load(.isPlayable), try await asset.load(.duration) == duration,
              let group = try await asset.loadMediaSelectionGroup(for: .legible) else { throw Failure.invalidComposition }
        let options = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        guard options.count == 1, let option = options.first else { throw Failure.invalidComposition }
        try Task.checkCancellation()
        return Self(asset: asset, group: group, option: option, textFile: file)
    }

    private static func isSDR(_ format: CMFormatDescription, codec: FourCharCode) -> Bool {
        guard CMFormatDescriptionGetMediaSubType(format) == codec else { return false }
        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        let primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
        return transfer != (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
            && transfer != (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            && primaries != (kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
    }
}
