import AVFoundation
import CoreMedia
import CryptoKit
import Foundation
import Testing
@testable import VPStudio

@Suite("Native ISO sample catalog")
struct NativeISOSampleCatalogTests {
    @MainActor @Test func silentProgressiveResumeKeepsTheAuthoredCaptionAndChapterClock() async throws {
        let source = progressiveFixture("NativeLocalChapteredCaption")
        let asset = AVURLAsset(url: source)
        try #require(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        let position = 30.125
        let stream = Fixtures.stream(url: source.absoluteString, codec: .h264, fileName: source.lastPathComponent)
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: false,
            sourceTime: position, adaptsProgressiveCaptionResume: true)
        defer { (prepared.avPlayer?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession.stop() }
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        #expect(master.contains("TIME-OFFSET=30.125000,PRECISE=YES"))
        #expect(master.contains("TYPE=SUBTITLES") && !master.contains("TYPE=AUDIO"))
        #expect(!master.contains("mp4a") && !master.contains("ac-3"))
        #expect(owner.authoredRenditionCounts?.audio == 0 && owner.authoredRenditionCounts?.text == 1)
        #expect(PlayerNativeTrackInventory.authoredAudioAvailability(for: item) == .videoOnly)
        let legible = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        #expect(legible.options.map(\.extendedLanguageTag) == ["en"])
        #expect(item.authoredChapters?.map(\.startTime) == [0, 30.125, 54.125])
        #expect(item.authoredChapters?.map(\.title) == ["Opening Titles", "Weather Watch", "Closing Credits"])
        let window = try #require(owner.captionWindow(track: 1, at: position))
        let captions = try await owner.resource(.subtitle(track: 1, sequence: window.sequence))
        let text = String(decoding: captions, as: UTF8.self)
        #expect(text.contains("The lighthouse is clear tonight."))
        // Both authored cues can share this segment. Only the later cue is
        // active at the requested checkpoint.
        #expect(owner.captionPresentation(track: 1, at: position)?.text == "The lighthouse is clear tonight.")
        #expect(owner.captionPresentation(track: 1, at: 22)?.text == "The harbor lights guide the watch.")
        let initialization = try await owner.resource(.initialization(track: 0))
        let media = try await owner.resource(.segment(track: 0, sequence: window.sequence))
        let timing = try NativeFragmentTiming(fragment: media)
        #expect(timing.sampleCount > 0)
        #expect(player.rate == 0 && owner.snapshot.videoEncodingAttempts == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_PROGRESSIVE_OUTPUT"] {
            let directory = URL(fileURLWithPath: output)
            try (initialization + media).write(to: directory.appendingPathComponent("resumed-video.mp4"))
            try captions.write(to: directory.appendingPathComponent("resumed-caption.vtt"))
            try Data(master.utf8).write(to: directory.appendingPathComponent("master.m3u8"))
        }
        await AVPlayerEngine.discardPreparedSession(prepared)
        #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
    }

    @MainActor @Test func silentProgressiveMovieWithoutCaptionsStaysDirect() async throws {
        let source = progressiveFixture("ForegroundResumeSilent")
        let stream = Fixtures.stream(url: source.absoluteString, codec: .h264, fileName: source.lastPathComponent)
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: false,
            sourceTime: 16.25, adaptsProgressiveCaptionResume: true)
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem)
        #expect(!(item is NativeMediaVODPlayerItem))
        #expect((item.asset as? AVURLAsset)?.url == source)
        #expect(PlayerNativeTrackInventory.authoredAudioAvailability(for: item) == nil)
        #expect(player.rate == 0)
        await AVPlayerEngine.discardPreparedSession(prepared)
    }

    private func progressiveFixture(_ name: String) -> URL {
        Bundle(for: NativeISOCatalogBundleMarker.self).url(forResource: name, withExtension: "mp4")
            ?? TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/NativeMedia/\(name).mp4")
    }

    @MainActor @Test(arguments: [false, true])
    func progressiveHEAACResumeKeepsTheOriginalSoundtracksAndCaptionCue(_ usesParametricStereo: Bool) async throws {
        let name = usesParametricStereo ? "NativeMediaHEAACv2CaptionResume" : "NativeMediaHEAACCaptionResume"
        let url = try #require(Bundle(for: NativeISOCatalogBundleMarker.self)
            .url(forResource: name, withExtension: "mp4"))
        let stream = Fixtures.stream(url: url.absoluteString, codec: .h264, fileName: url.lastPathComponent)
        let prepared = try await AVPlayerEngine().prepare(stream: stream, remuxMatroska: false,
            sourceTime: 16.25, makePlayer: silentFixturePlayer, adaptsProgressiveCaptionResume: true)
        defer { (prepared.avPlayer?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession.stop() }
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        let master = String(decoding: try await owner.resource(.master), as: UTF8.self)
        #expect(master.contains("TIME-OFFSET=16.250000,PRECISE=YES"))
        #expect(master.contains(usesParametricStereo ? ",mp4a.40.2,mp4a.40.29,wvtt" : ",mp4a.40.2,mp4a.40.5,wvtt"))
        let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let captions = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        #expect(Set(audio.options.compactMap(\.extendedLanguageTag)) == Set(["en", "ja"]))
        #expect(captions.options.map(\.extendedLanguageTag) == ["en"])
        let window = try #require(owner.captionWindow(track: 3, at: 16.25))
        let response = try await owner.resource(.subtitle(track: 3, sequence: window.sequence))
        let text = String(decoding: response, as: UTF8.self)
        #expect(text.contains("SAVED PLACE CUE") && !text.contains("OPENING CUE"))
        #expect(player.rate == 0 && owner.snapshot.videoEncodingAttempts == 0)
        await AVPlayerEngine.discardPreparedSession(prepared)
        #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
    }

    @Test func nativeMP4AACCookieSeparatesConfigurationFromOtherDescriptors() throws {
        let header: [UInt8] = [3, 0x80, 0x80, 0x80, 37, 0, 3, 0, 4, 0x80, 0x80, 0x80, 23,
            0x40, 0x15, 0, 0, 0, 0, 0, 0xed, 0x87, 0, 0, 0xed, 0x86, 5, 0x80, 0x80, 0x80, 5]
        let asc: [UInt8] = [0x13, 0x10, 0x56, 0xe5, 0x98]
        let cookie = Data(header + asc + [6, 0x80, 0x80, 0x80, 1, 2])
        #expect(NativeISOUntrimmedAAC.audioSpecificConfig(in: cookie) == Data(asc))
        #expect(NativeISOUntrimmedAAC.audioSpecificConfig(in: Data(cookie.dropLast())) == nil)
        var changed = cookie
        changed[13] = 0x20 // Non-AAC decoder object.
        #expect(NativeISOUntrimmedAAC.audioSpecificConfig(in: changed) == nil)
        changed = cookie
        changed[4] = 0x80 // Unterminated descriptor length.
        #expect(NativeISOUntrimmedAAC.audioSpecificConfig(in: changed) == nil)
    }

    @MainActor @Test func nativeResumePublishesDolbyAudioAndTheAuthoredCheckpointCue() async throws {
        let source = try #require(Bundle(for: NativeISOCatalogBundleMarker.self)
            .url(forResource: "NativeMediaDolbyCaptionResume", withExtension: "mp4"))
        let stream = Fixtures.stream(url: source.absoluteString, codec: .h264, fileName: source.lastPathComponent)
        let position = 16.25
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream, remuxMatroska: false,
            sourceTime: position, makePlayer: silentFixturePlayer, adaptsProgressiveCaptionResume: true)
        defer { (prepared.avPlayer?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession.stop() }
        let player = try #require(prepared.avPlayer)
        let item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let owner = item.nativeMediaSession
        let origin = try #require((item.asset as? AVURLAsset)?.url)
        let master = try await contents(of: origin)
        #expect(master.contains("TIME-OFFSET=16.250000,PRECISE=YES"))
        #expect(master.contains(",ac-3,wvtt") && master.contains(",ec-3,wvtt"))
        let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let captions = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        #expect(Set(audio.options.compactMap(\.extendedLanguageTag)) == Set(["en", "ja"]))
        #expect(captions.options.map(\.extendedLanguageTag) == ["en"])
        let window = try #require(owner.captionWindow(track: 3, at: position))
        let captionURL = try #require(URL(string: "t3/s\(window.sequence).vtt", relativeTo: origin)?.absoluteURL)
        let text = try await contents(of: captionURL)
        #expect(text.contains("SAVED PLACE CUE") && !text.contains("OPENING CUE"))
        #expect(player.rate == 0 && owner.snapshot.videoEncodingAttempts == 0)
        await AVPlayerEngine.discardPreparedSession(prepared)
        #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0)
    }

    @Test func onlyPlainDolbyConfigurationsCanBeUsedForProgressiveCaptionResume() {
        let ac3 = Data([0x10, 0x3d, 0xe0])
        let ec3 = Data([0x0e, 0, 0x20, 0x0f, 0])
        #expect(NativeISODolbyConfiguration.plainConfiguration(ac3, atom: "dac3") == ac3)
        #expect(NativeISODolbyConfiguration.plainConfiguration(ec3, atom: "dec3") == ec3)
        #expect(NativeISODolbyConfiguration.plainConfiguration(ec3 + Data([0]), atom: "dec3") == ec3)
        let rejected = [
            Data(ec3.dropLast()),
            Data([0x0e, 1, 0x20, 0x0f, 0]), // More than one independent substream
            Data([0x0e, 0, 0x20, 0x0f, 2]), // Dependent substream
            ec3 + Data([1, 16]), // Atmos/JOC extension and complexity
            ec3 + Data([1]), // Truncated extension
        ]
        for data in rejected {
            #expect(NativeISODolbyConfiguration.plainConfiguration(data, atom: "dec3") == nil)
        }
        #expect(NativeISODolbyConfiguration.plainConfiguration(ac3, atom: "dec3") == nil)
        #expect(NativeISODolbyConfiguration.plainConfiguration(ec3, atom: "dac3") == nil)
    }

    @Test func formatEqualityRetainsDistinctConfigurationsWithTheSameCodec() throws {
        func description(width: Int32) throws -> CMFormatDescription {
            var result: CMVideoFormatDescription?
            let status = CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault,
                codecType: kCMVideoCodecType_HEVC, width: width, height: 1_080,
                extensions: nil, formatDescriptionOut: &result)
            #expect(status == noErr)
            return try #require(result)
        }
        let first = NativeISOSampleCatalog.Format(description: try description(width: 1_920))
        let equivalent = NativeISOSampleCatalog.Format(description: try description(width: 1_920))
        let changed = NativeISOSampleCatalog.Format(description: try description(width: 3_840))
        #expect(first.mediaSubtype == changed.mediaSubtype)
        #expect(first == equivalent)
        #expect(first != changed)
    }

    @Test func readsAuthoredSamplesAndEditsWithoutChangingPayloadsOrPresentationTimes() async throws {
        let (url, data) = try fixture()
        let catalog = try await NativeISOSampleCatalog.read(asset: asset(url), sourceLength: Int64(data.count))
        let recordsURL = try #require(Bundle(for: NativeISOCatalogBundleMarker.self)
            .url(forResource: "NativeMediaRangeMP4Packets", withExtension: "json"))
        let expected = try JSONDecoder().decode([NativeISOExpectedPacket].self, from: Data(contentsOf: recordsURL))
        // Authored mdhd scales from the independent fixture packet records.
        let scales: [CMPersistentTrackID: CMTimeScale] = [1: 16_000, 2: 48_000, 3: 48_000, 4: 1_000_000, 5: 1_000_000]
        #expect(catalog.tracks.count == 5)
        #expect(catalog.duration > .zero)
        #expect(MemoryLayout<NativeISOSampleCatalog.Sample>.stride <= 64)
        var matched = Set<Int>()
        for track in catalog.tracks {
            let edits = track.edits.filter { $0.source != nil }
            #expect(edits.count == 1)
            let edit = try #require(edits.first)
            let source = try #require(edit.source)
            let referenceScale = try #require(scales[track.id])
            #expect(!track.samples.isEmpty && !track.formats.isEmpty)
            for format in track.formats {
                #expect(format.mediaType == CMFormatDescriptionGetMediaType(format.description))
                #expect(format.mediaSubtype == CMFormatDescriptionGetMediaSubType(format.description))
                #expect(format == format)
            }
            for sample in track.samples {
                let range = Int(sample.byteOffset)..<(Int(sample.byteOffset) + Int(sample.byteCount))
                #expect(range.lowerBound >= 0 && range.upperBound <= data.count)
                let payload = data.subdata(in: range)
                let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
                let mediaTime = CMTime(value: sample.presentation, timescale: track.timeScale)
                let mapped = CMTimeAdd(CMTimeSubtract(mediaTime, source.start), edit.target.start)
                let candidates = expected.indices.filter { index in
                    let record = expected[index]
                    guard record.streamIndex == track.id - 1, record.payloadSHA256 == hash,
                          let pts = record.presentation else { return false }
                    return CMTimeCompare(mapped, CMTime(value: pts, timescale: referenceScale)) == 0
                }
                if let index = candidates.first {
                    #expect(matched.insert(index).inserted)
                } else {
                    // AVFoundation exposes the authored empty EOF text sample
                    // that some demuxers omit. Never discard a real active cue.
                    #expect(track.mediaType == AVMediaType.subtitle.rawValue)
                    #expect(payload == Data([0, 0]) && sample.cursorDuration == 0)
                    #expect(mapped >= CMTimeRangeGetEnd(edit.target))
                }
                #expect(Int(sample.formatIndex) < track.formats.count)
            }
        }
        #expect(matched.count == expected.count)
    }

    @Test func requiresExternalReferenceRestrictionsBeforeLoadingTheAsset() async throws {
        let (url, data) = try fixture()
        do {
            _ = try await NativeISOSampleCatalog.read(asset: AVURLAsset(url: url), sourceLength: Int64(data.count))
            Issue.record("Unrestricted asset unexpectedly accepted")
        } catch NativeISOSampleCatalog.Failure.unsupported {}
    }

    @Test func neverReturnsAPartialCatalogWhenTheSampleBudgetIsExhausted() async throws {
        let (url, data) = try fixture()
        do {
            _ = try await NativeISOSampleCatalog.read(asset: asset(url), sourceLength: Int64(data.count), maximumSamples: 1)
            Issue.record("Partial catalog unexpectedly returned")
        } catch NativeISOSampleCatalog.Failure.limitExceeded {}
    }

    @Test(arguments: [0, -1, 1_000_001])
    func rejectsInvalidSampleBudgetsBeforeLoading(_ budget: Int) async throws {
        let (url, data) = try fixture()
        do {
            _ = try await NativeISOSampleCatalog.read(asset: asset(url), sourceLength: Int64(data.count), maximumSamples: budget)
            Issue.record("Invalid sample budget accepted")
        } catch NativeISOSampleCatalog.Failure.limitExceeded {}
    }

    @Test(arguments: [Int64(0), -1])
    func rejectsInvalidSourceLengths(_ length: Int64) async throws {
        let (url, _) = try fixture()
        do {
            _ = try await NativeISOSampleCatalog.read(asset: asset(url), sourceLength: length)
            Issue.record("Invalid source length accepted")
        } catch NativeISOSampleCatalog.Failure.limitExceeded {}
    }

    @Test func rejectsSampleRangesOutsideTheActualSourceLength() async throws {
        let (url, _) = try fixture()
        do {
            _ = try await NativeISOSampleCatalog.read(asset: asset(url), sourceLength: 1)
            Issue.record("Out-of-source sample accepted")
        } catch NativeISOSampleCatalog.Failure.unsupported {}
    }

    @Test @MainActor func observesCancellationBeforeIndexing() async throws {
        let (url, data) = try fixture()
        let asset = asset(url)
        let task = Task { @MainActor in
            try await NativeISOSampleCatalog.read(asset: asset, sourceLength: Int64(data.count))
        }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Canceled catalog read returned")
        } catch is CancellationError {}
    }

    private func fixture() throws -> (URL, Data) {
        let url = try #require(Bundle(for: NativeISOCatalogBundleMarker.self)
            .url(forResource: "NativeMediaRange", withExtension: "mp4"))
        return (url, try Data(contentsOf: url))
    }

    private func contents(of url: URL) async throws -> String {
        let (bytes, response) = try await URLSession.shared.data(from: url)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        return String(decoding: bytes, as: UTF8.self)
    }

    private func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true,
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
    }
}

private final class NativeISOCatalogBundleMarker: NSObject {}
private struct NativeISOExpectedPacket: Decodable {
    let streamIndex: Int32
    let presentation: Int64?
    let payloadSHA256: String
}
