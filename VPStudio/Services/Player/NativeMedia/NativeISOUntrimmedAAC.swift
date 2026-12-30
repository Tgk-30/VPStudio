import AudioToolbox
import CoreMedia
import Foundation

/// Corroborate demuxer profile signaling with the authored ISO description
/// and clock. ISO HE-AAC can expose only the AAC-LC core in the ASBD.
struct NativeISOUntrimmedAAC: Equatable, Sendable {
    let profile: NativeAACAudioConfiguration.Profile
    private let decoderConfiguration: Data
    private let sampleRate: Int
    private let channels: Int

    private init?(format: CMFormatDescription) {
        guard CMFormatDescriptionGetMediaType(format) == kCMMediaType_Audio,
              Self.supportedSubtypes.contains(CMFormatDescriptionGetMediaSubType(format)),
              let asbd = format.audioStreamBasicDescription,
              asbd.mSampleRate.isFinite, (8_000...192_000).contains(asbd.mSampleRate),
              asbd.mSampleRate.rounded() == asbd.mSampleRate, (1...8).contains(asbd.mChannelsPerFrame),
              let cookie = format.magicCookie, let bytes = Self.audioSpecificConfig(in: cookie),
              let configuration = NativeAACAudioConfiguration(bytes) else { return nil }
        let rate = Int(asbd.mSampleRate)
        let reportedChannels = Int(asbd.mChannelsPerFrame)
        switch configuration {
        case .lowComplexity:
            guard asbd.mFramesPerPacket == 1_024 else { return nil }
            profile = .lowComplexity
            sampleRate = rate
            channels = reportedChannels
        case .highEfficiency(let outputRate):
            guard configuration.profile(sampleRate: outputRate, channels: Int(asbd.mChannelsPerFrame)) == .highEfficiency,
                  (rate == outputRate && asbd.mFramesPerPacket == 2_048)
                    || (2 * rate == outputRate && asbd.mFramesPerPacket == 1_024) else { return nil }
            profile = .highEfficiency
            sampleRate = outputRate
            channels = reportedChannels
        case .highEfficiencyV2(let outputRate):
            // A real PS description can report only its 24 kHz mono core,
            // even though decoding presents 48 kHz stereo.
            guard configuration.profile(sampleRate: outputRate, channels: 2) == .highEfficiencyV2,
                  (rate == outputRate && asbd.mFramesPerPacket == 2_048 && reportedChannels == 2)
                    || (2 * rate == outputRate && asbd.mFramesPerPacket == 1_024 && reportedChannels == 1) else { return nil }
            profile = .highEfficiencyV2
            sampleRate = outputRate
            channels = 2
        }
        decoderConfiguration = bytes
    }

    private static let supportedSubtypes = [kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2]

    /// Do not remove a source's priming, trim, gaps or rate edits. In a
    /// mixed AAC group this must be true for the LC track as well.
    static func qualifiedTracks(_ tracks: [Int32: NativeISOSampleCatalog.Track]) throws -> [Int32: Self] {
        let audio = tracks.filter { _, track in
            track.formats.first.map {
                $0.mediaType == kCMMediaType_Audio && Self.supportedSubtypes.contains($0.mediaSubtype)
            } ?? false
        }
        let receipts = audio.compactMapValues { $0.formats.first.flatMap { Self(format: $0.description) } }
        guard receipts.values.contains(where: { $0.profile != .lowComplexity }) else { return [:] }
        for (index, track) in audio {
            guard let receipt = receipts[index], track.timeScale > 0,
                  track.edits.count == 1, let edit = track.edits.first, let source = edit.source,
                  source.start == .zero, edit.target.start == .zero, source.duration == edit.target.duration,
                  let first = track.samples.first, first.decode == 0, !track.samples.isEmpty else {
                throw NativeMediaVODPlan.Failure.unsupportedCodec
            }
            let scaled = Int64(track.timeScale) * Int64(receipt.profile.samplesPerPacket)
            let rate = Int64(receipt.sampleRate)
            guard scaled % rate == 0 else { throw NativeMediaVODPlan.Failure.invalidTiming }
            let ticks = scaled / rate
            var next: Int64 = 0
            for sample in track.samples {
                let end = next.addingReportingOverflow(ticks)
                guard !end.overflow, sample.presentation == next, sample.decode == next,
                      sample.cursorDuration == ticks else { throw NativeMediaVODPlan.Failure.invalidTiming }
                next = end.partialValue
            }
            guard CMTime(value: next, timescale: track.timeScale) == source.duration
            else { throw NativeMediaVODPlan.Failure.invalidTiming }
        }
        return receipts
    }

    func matches(initialization: Data, track: NativeMediaRemuxProducer.Track) throws -> Bool {
        guard track.codec == .aac, track.aacProfile == profile, track.channels == channels,
              track.sampleRate == sampleRate else { return false }
        return try Self.servedDescription(in: initialization) == self
    }

    static func validatesParametricStereoInitialization(_ initialization: Data, sourceConfiguration: Data,
                                                        track: NativeMediaRemuxProducer.Track) throws -> Bool {
        guard track.codec == .aac, track.aacProfile == .highEfficiencyV2,
              let served = try servedDescription(in: initialization) else { return false }
        return served.profile == .highEfficiencyV2 && served.channels == track.channels
            && served.sampleRate == track.sampleRate && served.decoderConfiguration == sourceConfiguration
    }

    private static func servedDescription(in initialization: Data) throws -> Self? {
        let reader = NativeMediaInitializationReader(data: initialization)
        let entry = try reader.singleSampleEntry()
        guard entry.type == "mp4a" else { return nil }
        var served: CMAudioFormatDescription?
        let status = reader.bytes(entry.extent).withUnsafeBytes { bytes in
            CMAudioFormatDescriptionCreateFromBigEndianSoundDescriptionData(allocator: nil,
                bigEndianSoundDescriptionData: bytes.bindMemory(to: UInt8.self).baseAddress!,
                size: bytes.count, flavor: .isoFamily, formatDescriptionOut: &served)
        }
        return status == noErr ? served.flatMap(Self.init(format:)) : nil
    }

    /// CoreMedia's MP4 AAC cookie is an ES_Descriptor, not bare ASC.
    static func audioSpecificConfig(in cookie: Data) -> Data? {
        guard (22...256).contains(cookie.count) else { return nil }
        let bytes = Array(cookie)
        func descriptor(_ tag: UInt8, at start: Int, in end: Int) -> Range<Int>? {
            guard start < end, bytes[start] == tag else { return nil }
            var cursor = start + 1, length = 0
            for _ in 0..<4 {
                guard cursor < end else { return nil }
                let byte = bytes[cursor]
                cursor += 1
                length = (length << 7) | Int(byte & 127)
                if byte & 128 == 0 { return length <= end - cursor ? cursor..<(cursor + length) : nil }
            }
            return nil
        }
        guard let es = descriptor(3, at: 0, in: bytes.count), es.count >= 3,
              es.upperBound == bytes.count, bytes[es.lowerBound + 2] == 0,
              let decoder = descriptor(4, at: es.lowerBound + 3, in: es.upperBound), decoder.count >= 15,
              bytes[decoder.lowerBound] == 0x40, bytes[decoder.lowerBound + 1] == 0x15,
              let asc = descriptor(5, at: decoder.lowerBound + 13, in: decoder.upperBound),
              (2...64).contains(asc.count), asc.upperBound == decoder.upperBound,
              let sl = descriptor(6, at: decoder.upperBound, in: es.upperBound),
              sl.count == 1, sl.upperBound == es.upperBound, bytes[sl.lowerBound] == 2 else { return nil }
        return Data(bytes[asc])
    }
}
