import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// F44: in rooms the film's sound seemed to come from the right. E-AC-3 goes to the renderer undecoded, with a list
/// saying which channel is which speaker. The list was in FFmpeg's order, the stream is in Dolby's, so the second
/// channel, the centre with the voices, was called "right".
///
/// Memory only: no player, no renderer, no sound device. Each stream holds one quiet tone for each speaker
/// (NativeAudioEAC3Orders.md). Apple is the judge twice: its stream reader names the order, and its decoder shows
/// in which channel a speaker's tone really arrives.
@Suite("E-AC-3 channel order", .serialized)
struct NativeEAC3ChannelOrderTests {
    struct Streams: Decodable { let tones: [String: Int]; let streams: [Stream] }
    struct Stream: Decodable, Sendable { let name: String; let mask: UInt64; let speakers: [String]; let units: [Data] }

    private static func streams() throws -> Streams {
        try JSONDecoder().decode(Streams.self, from: Data(contentsOf: NativeEngineFixtures.url("NativeAudioEAC3Orders.json")))
    }

    /// A status is taken before the check: the macro gets no call that writes through an address.
    private static func succeeded(_ status: Int32) throws { try #require(status == 0, "status \(status)") }

    /// What the app hands the renderer for a stream: its description and its sound, packet by packet.
    private static func passedThrough(channels: Int, mask: UInt64, units: [Data]) throws -> (CMAudioFormatDescription?, [Data]) {
        let context = try #require(avformat_alloc_context())
        defer { avformat_free_context(context) }
        let stream = try #require(avformat_new_stream(context, nil))
        stream.pointee.time_base = AVRational(num: 1, den: 48_000)
        let parameters = try #require(stream.pointee.codecpar)
        parameters.pointee.codec_type = AVMEDIA_TYPE_AUDIO
        parameters.pointee.codec_id = AV_CODEC_ID_EAC3
        parameters.pointee.sample_rate = 48_000
        try succeeded(av_channel_layout_from_mask(&parameters.pointee.ch_layout, mask))
        try #require(parameters.pointee.ch_layout.nb_channels == Int32(channels))
        let source = try NativeEngineEAC3Passthrough(stream: stream)
        var description: CMAudioFormatDescription?
        var sound: [Data] = []
        for (index, unit) in units.enumerated() {
            var allocated = av_packet_alloc()
            defer { av_packet_free(&allocated) }
            let packet = try #require(allocated)
            try succeeded(av_new_packet(packet, Int32(unit.count)))
            let target = try #require(packet.pointee.data)
            unit.copyBytes(to: target, count: unit.count)
            packet.pointee.pts = Int64(index * 1_536)
            for sample in try source.decode(packet) {
                description = CMSampleBufferGetFormatDescription(sample)
                let block = try #require(CMSampleBufferGetDataBuffer(sample))
                var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
                try succeeded(CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes))
                sound.append(Data(bytes))
            }
        }
        return (description, sound)
    }

    private static func layout(_ description: CMAudioFormatDescription?) throws -> AudioChannelLayout {
        let description = try #require(description)
        var size = 0
        let layout = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size)
        return try #require(layout).pointee
    }

    /// The order Apple's stream reader finds in these bytes. It answers from the second packet on.
    private static func readersTag(_ units: [Data]) throws -> AudioChannelLayoutTag {
        var opened: AudioFileStreamID?
        let kind: AudioFileTypeID = 0x6563_2D33 // 'ec-3'
        try succeeded(AudioFileStreamOpen(nil, { _, _, _, _ in }, { _, _, _, _, _ in }, kind, &opened))
        let reader = try #require(opened)
        defer { AudioFileStreamClose(reader) }
        for unit in units {
            try succeeded(unit.withUnsafeBytes { AudioFileStreamParseBytes(reader, UInt32($0.count), $0.baseAddress, []) })
        }
        var size: UInt32 = 0
        try succeeded(AudioFileStreamGetPropertyInfo(reader, kAudioFileStreamProperty_ChannelLayout, &size, nil))
        try #require(size >= 12)
        var bytes = [UInt8](repeating: 0, count: Int(size))
        try succeeded(AudioFileStreamGetProperty(reader, kAudioFileStreamProperty_ChannelLayout, &size, &bytes))
        return bytes.withUnsafeBytes { $0.loadUnaligned(as: AudioChannelLayoutTag.self) }
    }

    @Test func everySpeakerSetIsNamedInTheOrderApplesReaderFinds() throws {
        let all = try Self.streams().streams
        try #require(all.count == 12)
        for stream in all {
            let (description, sound) = try Self.passedThrough(channels: stream.speakers.count, mask: stream.mask, units: stream.units)
            #expect(sound == stream.units, "\(stream.name): the sound itself is sent on as it is")
            let ours = try Self.layout(description).mChannelLayoutTag, apples = try Self.readersTag(stream.units)
            #expect(ours == apples, "\(stream.name): tag \(ours >> 16) for \(ours & 0xFFFF) channels, Apple's reader says \(apples >> 16)")
        }
    }

    /// One speaker, one tone: the channel in which Apple's decoder delivers the tone must carry that speaker's name.
    /// These four sets the decoder hands over in the stream's order without being told more than their channel count.
    @Test(arguments: ["3.0", "4.0", "5.0(side)", "5.1(side)"])
    func aSpeakersToneArrivesUnderItsOwnName(_ name: String) throws {
        let fixture = try Self.streams()
        let stream = try #require(fixture.streams.first { $0.name == name })
        let channels = stream.speakers.count
        let (description, sound) = try Self.passedThrough(channels: channels, mask: stream.mask, units: stream.units)
        let names = try Self.labels(Self.layout(description))
        try #require(names.count == channels)
        let samples = try Self.decoded(sound, channels: channels)
        try #require(samples.count / channels >= 6_144)
        let labels: [String: AudioChannelLabel] = [
            "FL": kAudioChannelLabel_Left, "FR": kAudioChannelLabel_Right, "FC": kAudioChannelLabel_Center,
            "LFE": kAudioChannelLabel_LFEScreen, "SL": kAudioChannelLabel_LeftSurround,
            "SR": kAudioChannelLabel_RightSurround, "BC": kAudioChannelLabel_CenterSurround,
        ]
        for channel in 0..<channels {
            let heard = stream.speakers.map { speaker -> (String, Double) in
                (speaker, Self.power(samples, channels: channels, channel: channel, frequency: fixture.tones[speaker] ?? 0))
            }.sorted { $0.1 > $1.1 }
            try #require(heard[0].1 > 100 * heard[1].1, "channel \(channel + 1) holds one tone: \(heard)")
            #expect(names[channel] == labels[heard[0].0],
                    "\(name), channel \(channel + 1): the tone of \(heard[0].0) is sent out as speaker \(names[channel])")
        }
    }

    /// A set the table does not know is decoded instead of being sent on under a guessed name.
    @Test func anUnknownSpeakerSetIsNotSentOn() throws {
        #expect(throws: NativeEngineEAC3Passthrough.Failure.unsupported) {
            _ = try Self.passedThrough(channels: 6, mask: 0x707, units: []) // 6.0: L R C Cs SL SR
        }
    }

    // MARK: Apple's names and Apple's decoder

    private static func labels(_ layout: AudioChannelLayout) throws -> [AudioChannelLabel] {
        let bitmap = layout.mChannelLayoutTag == kAudioChannelLayoutTag_UseChannelBitmap
        var value = bitmap ? layout.mChannelBitmap.rawValue : layout.mChannelLayoutTag
        let property = bitmap ? kAudioFormatProperty_ChannelLayoutForBitmap : kAudioFormatProperty_ChannelLayoutForTag
        var size: UInt32 = 0
        try succeeded(AudioFormatGetPropertyInfo(property, 4, &value, &size))
        var bytes = [UInt8](repeating: 0, count: Int(size))
        try succeeded(AudioFormatGetProperty(property, 4, &value, &size, &bytes))
        // AudioChannelLayout: tag, bitmap and count, then 20 bytes for each channel, its name first.
        return bytes.withUnsafeBytes { raw in
            (0..<Int(raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self))).map {
                raw.loadUnaligned(fromByteOffset: 12 + 20 * $0, as: AudioChannelLabel.self)
            }
        }
    }

    private final class Feed {
        let packets: [Data], channels: UInt32
        var next = 0
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: 8_192, alignment: 16)
        let description = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
        init(_ packets: [Data], channels: Int) { self.packets = packets; self.channels = UInt32(channels) }
        deinit { bytes.deallocate(); description.deallocate() }
    }

    /// Apple's decoder into memory.
    private static func decoded(_ packets: [Data], channels: Int) throws -> [Float] {
        try #require(packets.allSatisfy { $0.count <= 8_192 })
        var from = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatEnhancedAC3, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1_536, mBytesPerFrame: 0, mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 0, mReserved: 0)
        var to = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: UInt32(channels * 4),
            mFramesPerPacket: 1, mBytesPerFrame: UInt32(channels * 4), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32, mReserved: 0)
        var made: AudioConverterRef?
        try succeeded(AudioConverterNew(&from, &to, &made))
        let converter = try #require(made)
        defer { AudioConverterDispose(converter) }
        let feed = Feed(packets, channels: channels)
        var samples: [Float] = []
        while samples.count < packets.count * 1_536 * channels {
            var chunk = [Float](repeating: 0, count: 1_536 * channels)
            var frames: UInt32 = 1_536
            let status = chunk.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: UInt32(channels),
                    mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return AudioConverterFillComplexBuffer(converter, { _, count, list, descriptions, context in
                    let feed = Unmanaged<Feed>.fromOpaque(context!).takeUnretainedValue()
                    guard feed.next < feed.packets.count else { count.pointee = 0; return noErr }
                    let packet = feed.packets[feed.next]
                    feed.next += 1
                    packet.copyBytes(to: feed.bytes.assumingMemoryBound(to: UInt8.self), count: packet.count)
                    feed.description.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                                            mDataByteSize: UInt32(packet.count))
                    list.pointee.mBuffers = AudioBuffer(mNumberChannels: feed.channels, mDataByteSize: UInt32(packet.count),
                                                        mData: feed.bytes)
                    descriptions?.pointee = feed.description
                    count.pointee = 1
                    return noErr
                }, Unmanaged.passUnretained(feed).toOpaque(), &frames, &list, nil)
            }
            try succeeded(status)
            if frames == 0 { break }
            samples += chunk.prefix(Int(frames) * channels)
        }
        return withExtendedLifetime(feed) { samples }
    }

    private static func power(_ samples: [Float], channels: Int, channel: Int, frequency: Int) -> Double {
        var real = 0.0, imaginary = 0.0
        for frame in 0..<(samples.count / channels) {
            let angle = 2 * Double.pi * Double(frequency) * Double(frame) / 48_000
            let value = Double(samples[frame * channels + channel])
            real += value * cos(angle)
            imaginary += value * sin(angle)
        }
        return real * real + imaginary * imaginary
    }
}
