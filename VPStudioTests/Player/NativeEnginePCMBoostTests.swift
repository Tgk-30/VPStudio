import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import SwiftUI
import Testing
@testable import VPStudio

/// Decode and inspect memory only. No player, output device or renderer.
@Suite("Decoded PCM boost", .serialized)
struct NativeEnginePCMBoostTests {
    private func chunks(_ file: String, passthrough: Bool = false) async throws -> [CMSampleBuffer] {
        let input = try await NativeEngineFixtures.input(file)
        return try input.withContext { context in
            let stream = try #require((0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO })
            let decoder: any NativeEngineAudioSource
            if passthrough { decoder = try NativeEngineEAC3Passthrough(stream: stream) }
            else { decoder = try NativeEngineAudioDecoder(stream: stream) }
            var allocated = av_packet_alloc()
            defer { av_packet_free(&allocated) }
            let packet = try #require(allocated)
            var result: [CMSampleBuffer] = []
            while result.count < 4, av_read_frame(context, packet) >= 0 {
                defer { av_packet_unref(packet) }
                if packet.pointee.stream_index == stream.pointee.index {
                    result += try decoder.decode(packet)
                }
            }
            try #require(result.count >= 2)
            return result
        }
    }

    private func bytes(_ sample: CMSampleBuffer) throws -> Data {
        let block = try #require(CMSampleBufferGetDataBuffer(sample))
        let count = CMBlockBufferGetDataLength(block)
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!)
        }
        try #require(status == noErr)
        return data
    }

    private func pcm(_ sample: CMSampleBuffer) throws -> [Float] {
        let raw = try bytes(sample)
        var samples = [Float](repeating: 0, count: raw.count / 4)
        _ = samples.withUnsafeMutableBytes { raw.copyBytes(to: $0) }
        return samples
    }

    @Test func unityIsTheExactOriginalDecoderBufferEvenAfterReset() async throws {
        let boost = await PlayerPCMBoost()
        for name in ["NativeAudioFLAC71Tones.mkv", "NativeAudioDTS.mkv"] {
            let decoded = try await chunks(name)
            for original in decoded {
                let baseline = try bytes(original)
                let description = CMSampleBufferGetFormatDescription(original)
                let count = CMSampleBufferGetNumSamples(original)
                let pts = CMSampleBufferGetPresentationTimeStamp(original)
                let duration = CMSampleBufferGetDuration(original)
                let off = boost.apply(to: original)
                #expect(off === original)
                await boost.set(1.75, route: .decoded)
                let on = boost.apply(to: original)
                #expect(on !== original)
                await boost.reset()
                let reset = boost.apply(to: original)
                #expect(reset === original)
                for sample in [off, reset, on] {
                    #expect(CMSampleBufferGetFormatDescription(sample) === description)
                    #expect(CMSampleBufferGetNumSamples(sample) == count)
                    #expect(CMSampleBufferGetPresentationTimeStamp(sample) == pts)
                    #expect(CMSampleBufferGetDuration(sample) == duration)
                    let identical = try bytes(sample).elementsEqual(baseline)
                    if sample === original { #expect(identical) }
                }
            }
        }
    }

    @Test func foldedSevenOneKeepsAllSixOutputsAndLimitsFullScale() async throws {
        let boost = await PlayerPCMBoost()
        await boost.set(2, route: .decoded)
        for name in ["NativeAudioFLAC71Tones.mkv", "NativeAudioFLAC71FullScale.mkv"] {
            let decoded = try await chunks(name)
            let sample = try #require(decoded.last)
            let description = try #require(CMSampleBufferGetFormatDescription(sample))
            var size = 0
            let layout = try #require(CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size))
            #expect(layout.pointee.mChannelLayoutTag == kAudioChannelLayoutTag_MPEG_5_1_A)
            let input = try pcm(sample)
            let output = try pcm(boost.apply(to: sample))
            #expect(output.count == 6 * CMSampleBufferGetNumSamples(sample))
            let peak = output.map(abs).max() ?? 0
            #expect(peak <= 0.98001 && peak > 0)
            for channel in 0..<6 {
                let indices = stride(from: channel, to: output.count, by: 6)
                let signal = indices.contains { abs(output[$0]) > 0.0001 }
                #expect(signal, "channel \(channel) must not be silent")
                if name.contains("Tones") {
                    let louder = indices.contains { abs(output[$0]) > abs(input[$0]) * 1.5 && abs(input[$0]) > 0.0001 }
                    #expect(louder)
                }
            }
        }
    }

    private func stereo(_ samples: [Float], start: Int64) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        let created = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        try #require(created == noErr)
        let description = try #require(format)
        let count = samples.count * 4
        var block: CMBlockBuffer?
        let allocated = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: count,
            flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        try #require(allocated == noErr)
        let data = try #require(block)
        let filled = samples.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: data, offsetIntoDestination: 0, dataLength: count)
        }
        try #require(filled == noErr)
        var sample: CMSampleBuffer?
        let ready = CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: data,
            formatDescription: description, sampleCount: samples.count / 2,
            presentationTimeStamp: CMTime(value: start, timescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sample)
        try #require(ready == noErr)
        return try #require(sample)
    }

    @MainActor @Test func bothOffActionsRampAcrossBuffersThenReturnTheOriginalObject() throws {
        let boost = PlayerPCMBoost()
        // Constant input below the limiter knee isolates commanded gain changes.
        let amplitude: Float = 0.125
        let step = Float(1 / (0.080 * 48_000))
        func chunk(_ start: Int64, frames: Int) throws -> CMSampleBuffer {
            try stereo(Array(repeating: amplitude, count: frames * 2), start: start)
        }
        for useSlider in [false, true] {
            boost.set(2, route: .decoded)
            let warm = try chunk(0, frames: 4_800)
            let boosted = try pcm(boost.apply(to: warm))
            var previous = try #require(boosted.last) / amplitude
            try #require(previous == 2)
            if useSlider { boost.set(1, route: .decoded) } else { boost.reset() }
            #expect(boost.level == 1)

            var largest: Float = 0
            var monotone = true
            // Each half of the release crosses a sample-buffer boundary.
            for start in [Int64(4_800), 6_720] {
                let source = try chunk(start, frames: 1_920)
                let output = boost.apply(to: source)
                #expect(output !== source)
                let samples = try pcm(output)
                for i in stride(from: 0, to: samples.count, by: 2) {
                    let gain = samples[i] / amplitude
                    largest = max(largest, abs(gain - previous))
                    if gain > previous || gain < 1 || samples[i] != samples[i + 1] { monotone = false }
                    previous = gain
                }
                if start == 4_800 { #expect(abs(previous - 1.5) < 0.001) }
            }
            #expect(monotone && previous == 1)
            // At unity and above, Float32 rounding costs up to one gain ULP.
            #expect(largest > 0 && largest <= step + Float.ulpOfOne)
            let after = try chunk(8_640, frames: 64)
            let untouched = boost.apply(to: after)
            #expect(untouched === after)
        }
    }

    @MainActor @Test func interruptingATrackCannotCarryBoostToTheSameTimeInANewTitle() throws {
        let boost = PlayerPCMBoost()
        boost.set(2, route: .decoded)
        let warm = try stereo(Array(repeating: 0.1, count: 9_600), start: 0)
        _ = boost.apply(to: warm)
        boost.reset(interrupted: true)
        let next = try stereo([0.1, -0.1], start: 4_800)
        let output = boost.apply(to: next)
        #expect(boost.level == 1 && output === next)
    }

    @MainActor @Test func peakIsLinkedReleaseSpansJoinsAndEpisodeTrimSurvives() throws {
        let boost = PlayerPCMBoost()
        boost.set(2, route: .decoded)
        let warm = try stereo(Array(repeating: 0.1, count: 9_600), start: 0)
        let first = try pcm(boost.apply(to: warm))
        #expect(first.last == 0.2)
        let peak = try stereo([0.1, 0.1, -1, 0.5], start: 4_800)
        let trim = CMTime(value: 1, timescale: 48_000)
        CMSetAttachment(peak, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd,
                        value: CMTimeCopyAsDictionary(trim, allocator: nil), attachmentMode: kCMAttachmentMode_ShouldPropagate)
        let output = boost.apply(to: peak)
        let result = try pcm(output)
        #expect(result[0] == 0.2 && abs(result[2] + 0.98) < 0.00001 && abs(result[3] - 0.49) < 0.00001)
        let preserved = CMGetAttachment(output, key: kCMSampleBufferAttachmentKey_TrimDurationAtEnd, attachmentModeOut: nil)
        #expect(preserved != nil)
        let next = try stereo([0.1, -0.1, 0, 0, .nan, .infinity], start: 4_802)
        let released = try pcm(boost.apply(to: next))
        #expect(released[0] > 0.098 && released[0] < 0.099 && released[1] == -released[0])
        #expect(released.suffix(4).allSatisfy { $0 == 0 })
        let sought = try pcm(boost.apply(to: warm))
        #expect(sought.first == first.first)
    }

    @Test func compressedPacketsBypassEvenAnAlreadyEnabledProcessor() async throws {
        let boost = await PlayerPCMBoost()
        await boost.set(2, route: .decoded)
        let packets = try await chunks("NativeMediaEAC3.mkv", passthrough: true)
        for packet in packets {
            let result = boost.apply(to: packet)
            #expect(result === packet)
        }
    }

    @MainActor @Test func unavailableRoutesNeverOptInAndTargetsGrowWithText() throws {
        let boost = PlayerPCMBoost()
        for route in [PlayerPCMBoost.Route.system, .waiting, .noAudio, .passthrough] {
            boost.set(1.5, route: route)
            #expect(route.reason != nil && boost.level == 1)
        }
        for value in [Float.nan, .infinity, 0, 2.01] {
            boost.set(value, route: .decoded)
            #expect(boost.level == 1)
        }
        boost.set(1.75, route: .decoded)
        #expect(boost.level == 1.75)
        let fresh = PlayerPCMBoost()
        #expect(fresh.level == 1)
        var height: CGFloat = 0
        for size in [DynamicTypeSize.large, .accessibility5] {
            let view = VStack {
                PlayerPCMBoostControls(session: nil)
                PlayerPCMBoostSlider(level: boost.level) { boost.set($0, route: .decoded) }
            }.frame(width: 260).environment(\.dynamicTypeSize, size)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.height > height && image.size.height >= 120 && image.size.width == 260)
            height = image.size.height
        }
        boost.reset()
        #expect(boost.level == 1)
    }
}
