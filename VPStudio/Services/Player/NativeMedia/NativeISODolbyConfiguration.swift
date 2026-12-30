import AudioToolbox
import CoreMedia
import Foundation

/// Proof for the optional ISO caption-resume repackaging path. Don't advertise
/// dependent substreams or Atmos as plain EC-3, or flatten authored audio edits.
struct NativeISODolbyConfiguration: Equatable {
    private let sampleEntry: String
    private let configuration: Data
    private let channels: UInt32
    private let sampleRate: Double
    private let channelLayout: Data?

    init?(track: NativeISOSampleCatalog.Track) {
        guard track.formats.count == 1, let format = track.formats.first,
              track.edits.count == 1, let edit = track.edits.first, let source = edit.source,
              source.start == .zero, edit.target.start == .zero, source.duration == edit.target.duration,
              let first = track.samples.first, first.presentation == 0, first.decode == 0,
              let last = track.samples.last else { return nil }
        let end = last.presentation.addingReportingOverflow(last.cursorDuration)
        guard !end.overflow, CMTime(value: end.partialValue, timescale: track.timeScale) == source.duration else { return nil }
        self.init(format: format.description)
    }

    init?(format: CMFormatDescription) {
        guard CMFormatDescriptionGetMediaType(format) == kCMMediaType_Audio,
              let audio = format.audioStreamBasicDescription,
              (1...6).contains(audio.mChannelsPerFrame), audio.mSampleRate.isFinite, audio.mSampleRate > 0,
              let cookie = format.magicCookie, (11...14).contains(cookie.count) else { return nil }
        let atom: String
        switch CMFormatDescriptionGetMediaSubType(format) {
        case kAudioFormatAC3: sampleEntry = "ac-3"; atom = "dac3"
        case kAudioFormatEnhancedAC3: sampleEntry = "ec-3"; atom = "dec3"
        default: return nil
        }
        let reader = NativeMediaInitializationReader(data: cookie)
        guard let boxes = try? reader.boxes(in: 0..<cookie.count),
              boxes.count == 1, let box = boxes.first, box.type == atom,
              let validated = Self.plainConfiguration(reader.bytes(box.payload), atom: atom) else { return nil }
        configuration = validated
        channels = audio.mChannelsPerFrame
        sampleRate = audio.mSampleRate
        var size = 0
        let layout = CMAudioFormatDescriptionGetChannelLayout(format, sizeOut: &size)
        guard (0...1_024).contains(size) else { return nil }
        channelLayout = layout.map { Data(bytes: $0, count: size) }
    }

    func matches(initialization: Data, track: NativeMediaRemuxProducer.Track) throws -> Bool {
        guard track.codec == (sampleEntry == "ac-3" ? .ac3 : .eac3),
              track.channels == Int(channels), let rate = track.sampleRate, Double(rate) == sampleRate else { return false }
        let reader = NativeMediaInitializationReader(data: initialization)
        let entry = try reader.singleSampleEntry()
        guard entry.type == sampleEntry else { return false }
        // Apply the same CoreMedia interpretation to the planned and authored
        // sample entries, including decoder configuration and channel layout.
        var served: CMAudioFormatDescription?
        let status = reader.bytes(entry.extent).withUnsafeBytes { bytes in
            CMAudioFormatDescriptionCreateFromBigEndianSoundDescriptionData(allocator: nil,
                bigEndianSoundDescriptionData: bytes.bindMemory(to: UInt8.self).baseAddress!,
                size: bytes.count, flavor: .isoFamily, formatDescriptionOut: &served)
        }
        return status == noErr && served.flatMap(Self.init(format:)) == self
    }

    static func plainConfiguration(_ payload: Data, atom: String) -> Data? {
        if atom == "dac3" { return payload.count == 3 ? payload : nil }
        guard atom == "dec3", (5...6).contains(payload.count) else { return nil }
        let bytes = Array(payload)
        // One independent substream, no dependent substream and no extension.
        // movenc can append a zero extension flag where the source omits it.
        guard bytes[1] & 7 == 0, bytes[4] & 0x1e == 0,
              bytes.count == 5 || bytes[5] == 0 else { return nil }
        return Data(bytes.prefix(5))
    }
}
