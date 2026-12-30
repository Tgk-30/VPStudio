import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// Batch 47: VPStudio Player decodes an E-AC-3 programme's independent
/// substream only (its own 5.1). Decode only under the silent rule: the tone
/// fixtures are never opened by a player, given to a renderer or sent to an
/// output device.
///
/// NativeAudioEAC3ReplacedSurrounds.mkv is NativeAudioEAC371Tones.mkv with each
/// dependent frame's channel map changed from Lrs/Rrs (0x0200) to Ls/Rs
/// replacement (0x1800) and its CRC resealed (review/fixes/batch47/probe; FFmpeg's
/// CRC check passes on every frame, and a full FFmpeg decode reads it as 5.1
/// with the silent replacements in Ls and Rs).
@Suite("E-AC-3 independent substream, decode only")
struct NativeEAC3SubstreamTests {
    /// Every audio packet's bytes, in order.
    private static func packets(_ name: String) async throws -> [[UInt8]] {
        let input = try await NativeEngineFixtures.input(name)
        return try await Task.detached {
            try input.withContext { context -> [[UInt8]] in
                let stream = try #require((0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                    .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO })
                var allocated = av_packet_alloc()
                defer { av_packet_free(&allocated) }
                let packet = try #require(allocated)
                var result: [[UInt8]] = []
                while av_read_frame(context, packet) >= 0 {
                    defer { av_packet_unref(packet) }
                    guard packet.pointee.stream_index == stream.pointee.index, let data = packet.pointee.data else { continue }
                    result.append(Array(UnsafeBufferPointer(start: data, count: Int(packet.pointee.size))))
                }
                return result
            }
        }.value
    }

    private static func trimmed(_ bytes: [UInt8]) -> [UInt8]? {
        bytes.withUnsafeBytes { NativeEAC3Substreams.independentOnly($0) }
    }

    /// (stream type, substream id) of each syncframe.
    private static func frames(_ bytes: [UInt8]) -> [(type: UInt8, id: UInt8)] {
        var index = 0, result: [(UInt8, UInt8)] = []
        while index + 6 <= bytes.count, bytes[index] == 0x0B, bytes[index + 1] == 0x77 {
            result.append((bytes[index + 2] >> 6, (bytes[index + 2] >> 3) & 7))
            index += ((Int(bytes[index + 2] & 7) << 8 | Int(bytes[index + 3])) + 1) * 2
        }
        return result
    }

    @Test func aSevenOnePacketKeepsOnlyItsIndependentFrame() async throws {
        let packets = try await Self.packets("NativeAudioEAC371Tones.mkv")
        try #require(!packets.isEmpty)
        for packet in packets.prefix(8) {
            #expect(Self.frames(packet).map(\.type) == [0, 1], "fixture packet: \(Self.frames(packet))")
            let kept = try #require(Self.trimmed(packet))
            #expect(Self.frames(kept).map(\.type) == [0])
            #expect(Array(packet.prefix(kept.count)) == kept, "the independent frame is kept byte for byte")
            #expect(Self.trimmed(kept) == nil, "nothing left to remove")
        }
    }

    @Test func fiveOneAndUnparseablePacketsAreLeftAsTheyAre() async throws {
        // Atmos (JOC) rides a 5.1 bed with no dependent frames: unchanged.
        for packet in try await Self.packets("NativeMediaEAC3.mkv").prefix(8) {
            #expect(Self.trimmed(packet) == nil)
        }
        #expect(Self.trimmed([0x0B, 0x77, 0x00]) == nil)
        #expect(Self.trimmed([UInt8](repeating: 0x42, count: 64)) == nil)
    }

    @Test func anAC3CoreKeepsItsFrameAndDropsTheDependentOne() async throws {
        let core = try #require(try await Self.packets("NativeMediaAC3.mkv").first)
        let dependent = try #require(try await Self.packets("NativeAudioEAC371Tones.mkv").first)
        let independentSize = ((Int(dependent[2] & 7) << 8 | Int(dependent[3])) + 1) * 2
        let dependentFrame = Array(dependent[independentSize...])
        try #require(Self.frames(dependentFrame).map(\.type) == [1])
        #expect(Self.trimmed(core + dependentFrame) == core)
    }

    /// A dependent substream that replaces Ls and Rs: the programme's own 5.1
    /// (the core) is what reaches the renderer, every channel with its tone.
    @Test func replacementSurroundsStillDecodeAsTheProgrammesFiveOne() async throws {
        let input = try await NativeEngineFixtures.input("NativeAudioEAC3ReplacedSurrounds.mkv")
        let (channels, samples) = try await Task.detached { () throws -> (Int, [Float]) in
            try input.withContext { context in
                let stream = try #require((0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                    .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO })
                let decoder = try NativeEngineAudioDecoder(stream: stream)
                var allocated = av_packet_alloc()
                defer { av_packet_free(&allocated) }
                let packet = try #require(allocated)
                var channels = 0, samples: [Float] = []
                func take(_ buffers: [CMSampleBuffer]) throws {
                    for buffer in buffers {
                        let description = try #require(CMSampleBufferGetFormatDescription(buffer))
                        channels = Int(try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee.mChannelsPerFrame)
                        let block = try #require(CMSampleBufferGetDataBuffer(buffer))
                        let length = CMBlockBufferGetDataLength(block)
                        var chunk = [Float](repeating: 0, count: length / 4)
                        let status = chunk.withUnsafeMutableBytes {
                            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
                        }
                        try #require(status == noErr)
                        samples += chunk
                    }
                }
                while av_read_frame(context, packet) >= 0 {
                    defer { av_packet_unref(packet) }
                    guard packet.pointee.stream_index == stream.pointee.index else { continue }
                    try take(try decoder.decode(packet))
                }
                try take(try decoder.decode(nil))
                return (channels, samples)
            }
        }.value
        try #require(channels == 6 && samples.count / 6 >= 40_000, "\(channels) channels, \(samples.count / 6) frames")
        // MPEG 5.1 A order: L, R, C, LFE, Ls, Rs; the tones of NativeEngineEAC371ToneTests.
        for (channel, tone) in [220, 330, 440, 55, 770, 880].enumerated() {
            let own = NativeAudioTranscoderTests.power(samples, channels: 6, channel: channel, rate: 48_000, frequency: tone)
            #expect(own > 100, "channel \(channel) has no \(tone) Hz tone (power \(own))")
        }
    }
}
