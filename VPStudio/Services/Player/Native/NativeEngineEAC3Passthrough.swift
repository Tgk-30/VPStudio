import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil

/// Sends E-AC-3 to the system audio renderer still compressed, so Dolby Atmos
/// (JOC) objects reach visionOS spatial audio instead of being folded into the
/// 5.1/7.1 bed a software decoder produces.
///
/// Only beds up to 5.1 go compressed. Dolby Atmos in E-AC-3 (JOC) rides on a
/// 5.1 bed, so it keeps its objects. A 7.1 stream (a dependent substream
/// adds the rear pair) would reach the renderer as 8 channels, which Apple
/// Vision Pro plays silent, so it is decoded and folded to 5.1 instead.
///
/// Container packets can hold several syncframes. Each access unit handed to
/// the renderer is one independent substream frame plus any dependent
/// substream frames that follow it, with its own timestamp.
final class NativeEngineEAC3Passthrough: NativeEngineAudioSource {
    enum Failure: Error, Equatable { case unsupported, status(OSStatus) }

    let streamIndex: Int32
    let timeBase: AVRational
    private let sampleRate: Int32
    private let description: CMAudioFormatDescription
    /// Drop audio that ends before this time; trim the frame that straddles it.
    var discardBefore: Double?
    private var nextTime: Double?

    init(stream: UnsafeMutablePointer<AVStream>) throws {
        guard let parameters = stream.pointee.codecpar, parameters.pointee.codec_id == AV_CODEC_ID_EAC3,
              parameters.pointee.sample_rate > 0,
              parameters.pointee.ch_layout.nb_channels <= NativeEngineAudioDecoder.maximumChannels else { throw Failure.unsupported }
        streamIndex = stream.pointee.index
        timeBase = stream.pointee.time_base
        sampleRate = parameters.pointee.sample_rate
        let channels = max(1, parameters.pointee.ch_layout.nb_channels)
        var asbd = AudioStreamBasicDescription(mSampleRate: Float64(sampleRate), mFormatID: kAudioFormatEnhancedAC3,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1_536, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        let mask = parameters.pointee.ch_layout.order == AV_CHANNEL_ORDER_NATIVE ? parameters.pointee.ch_layout.u.mask : 0
        guard let tag = Self.layoutTag(channels: channels, mask: mask) else { throw Failure.unsupported }
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = tag
        var created: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd,
            layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout, magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &created)
        guard status == noErr, let created else { throw Failure.status(status) }
        description = created
    }

    /// The speakers in the order the stream and Apple's decoder hold them: the centre second, the low
    /// frequencies last. FFmpeg's masks name the same speakers in another order (the order of decoded
    /// sound, `NativeEngineAudioDecoder.pcmChannelLayout`), which called the centre "right".
    /// Every row is what AudioToolbox reads from such a stream (NativeEAC3ChannelOrderTests).
    /// nil for any other set: that track is decoded instead.
    static func layoutTag(channels: Int32, mask: UInt64) -> AudioChannelLayoutTag? {
        switch (channels, mask) {
        case (1, 0x4), (1, 0): return kAudioChannelLayoutTag_Mono
        case (2, 0x3), (2, 0): return kAudioChannelLayoutTag_Stereo
        case (2, 0xC): return kAudioChannelLayoutTag_AC3_1_0_1           // C LFE
        case (3, 0x7): return kAudioChannelLayoutTag_AC3_3_0             // L C R
        case (3, 0x103): return kAudioChannelLayoutTag_ITU_2_1           // L R Cs
        case (3, 0xB): return kAudioChannelLayoutTag_DVD_4               // L R LFE
        case (4, 0x107): return kAudioChannelLayoutTag_AC3_3_1           // L C R Cs
        case (4, 0x603), (4, 0x33): return kAudioChannelLayoutTag_ITU_2_2 // L R Ls Rs
        case (4, 0xF): return kAudioChannelLayoutTag_AC3_3_0_1           // L C R LFE
        case (5, 0x607), (5, 0x37): return kAudioChannelLayoutTag_MPEG_5_0_C // L C R Ls Rs
        case (5, 0x10F): return kAudioChannelLayoutTag_AC3_3_1_1         // L C R Cs LFE
        // Six channels can only be 5.1 in this format, named or not.
        case (6, 0x60F), (6, 0x3F), (6, 0): return kAudioChannelLayoutTag_MPEG_5_1_C // L C R Ls Rs LFE
        default: return nil
        }
    }

    func flush() { nextTime = nil }

    func decode(_ packet: UnsafeMutablePointer<AVPacket>?) throws -> [CMSampleBuffer] {
        guard let packet, let data = packet.pointee.data, packet.pointee.size > 0 else { return [] }
        let bytes = UnsafeBufferPointer(start: data, count: Int(packet.pointee.size))
        var start: Double
        if packet.pointee.pts != Int64.min {
            start = Double(packet.pointee.pts) * Double(timeBase.num) / Double(timeBase.den)
            // Keep syncframes contiguous across coarse container clocks
            // (44.1 kHz frames don't land on Matroska's milliseconds).
            if let nextTime, abs(start - nextTime) <= NativeEngineAudioDecoder.continuityTolerance { start = nextTime }
        } else if let nextTime {
            start = nextTime
        } else {
            return []
        }
        var output: [CMSampleBuffer] = []
        for unit in Self.accessUnits(bytes) {
            let duration = Double(unit.samples) / Double(sampleRate)
            defer { start += duration }
            var trim = 0.0
            if let discard = discardBefore {
                if start + duration <= discard { continue }
                if start < discard { trim = discard - start }
                discardBefore = nil
            }
            if let sample = try makeSample(bytes, unit: unit, start: start, trim: trim) { output.append(sample) }
        }
        nextTime = start
        return output
    }

    struct AccessUnit: Equatable { let offset: Int; let length: Int; let samples: Int }

    /// Groups syncframes: an independent frame (stream type 0 or 2) starts a
    /// unit; dependent frames (type 1) join the current one.
    static func accessUnits(_ bytes: UnsafeBufferPointer<UInt8>) -> [AccessUnit] {
        var units: [AccessUnit] = []
        var index = 0
        while index + 6 <= bytes.count {
            guard bytes[index] == 0x0B, bytes[index + 1] == 0x77 else { index += 1; continue }
            let streamType = bytes[index + 2] >> 6
            let frameWords = (Int(bytes[index + 2] & 0x07) << 8) | Int(bytes[index + 3])
            let length = (frameWords + 1) * 2
            guard length >= 6, index + length <= bytes.count else { break }
            let sampleRateCode = bytes[index + 4] >> 6
            let blocks = sampleRateCode == 3 ? 6 : [1, 2, 3, 6][Int((bytes[index + 4] >> 4) & 0x03)]
            if streamType == 1, let last = units.popLast() {
                units.append(AccessUnit(offset: last.offset, length: last.length + length, samples: last.samples))
            } else {
                units.append(AccessUnit(offset: index, length: length, samples: blocks * 256))
            }
            index += length
        }
        return units
    }

    private func makeSample(_ bytes: UnsafeBufferPointer<UInt8>, unit: AccessUnit, start: Double, trim: Double) throws -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: unit.length,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0, dataLength: unit.length,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        guard status == noErr, let block, let base = bytes.baseAddress else { throw Failure.status(status) }
        status = CMBlockBufferReplaceDataBytes(with: base + unit.offset, blockBuffer: block, offsetIntoDestination: 0, dataLength: unit.length)
        guard status == noErr else { throw Failure.status(status) }
        var packet = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: UInt32(unit.samples),
                                                  mDataByteSize: UInt32(unit.length))
        var sample: CMSampleBuffer?
        let time = CMTime(value: CMTimeValue((start * Double(sampleRate)).rounded()), timescale: CMTimeScale(sampleRate))
        status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: kCFAllocatorDefault, dataBuffer: block,
            formatDescription: description, sampleCount: 1, presentationTimeStamp: time, packetDescriptions: &packet,
            sampleBufferOut: &sample)
        guard status == noErr, let sample else { throw Failure.status(status) }
        if trim > 0 {
            let trimTime = CMTime(seconds: trim, preferredTimescale: CMTimeScale(sampleRate))
            CMSetAttachment(sample, key: kCMSampleBufferAttachmentKey_TrimDurationAtStart,
                            value: CMTimeCopyAsDictionary(trimTime, allocator: kCFAllocatorDefault), attachmentMode: kCMAttachmentMode_ShouldPropagate)
        }
        return sample
    }
}

/// Anything that turns one audio stream's packets into renderer buffers.
protocol NativeEngineAudioSource: AnyObject {
    var streamIndex: Int32 { get }
    var discardBefore: Double? { get set }
    func flush()
    func decode(_ packet: UnsafeMutablePointer<AVPacket>?) throws -> [CMSampleBuffer]
}

extension NativeEngineAudioDecoder: NativeEngineAudioSource {}
