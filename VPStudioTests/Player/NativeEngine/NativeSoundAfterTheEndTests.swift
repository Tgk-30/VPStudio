import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// A film's end is read long before it is shown, and then the viewer jumps back. FFmpeg's wrapper around Apple's sound decoders
/// (6.1, `audiotoolboxdec.c`) keeps its mark of the end through a reset and stays silent. This build holds the wrapper too, but
/// FFmpeg's own decoders stand before it. Decoders only: no player and no sound device.
@Suite("Native engine sound after the end", .serialized)
struct NativeSoundAfterTheEndTests {
    private typealias Packets = [UnsafeMutablePointer<AVPacket>]

    private static func withSound<T: Sendable>(_ name: String, _ body: @escaping @Sendable (UnsafeMutablePointer<AVStream>, [UnsafeMutablePointer<AVPacket>]) throws -> T) async throws -> T {
        let input = try await NativeEngineFixtures.input(name)
        return try await Task.detached {
            defer { input.close() }
            return try input.withContext { context in
                let index = av_find_best_stream(context, AVMEDIA_TYPE_AUDIO, -1, -1, nil, 0)
                try #require(index >= 0)
                let stream = try #require(context.pointee.streams[Int(index)])
                var packets: Packets = [], packet = av_packet_alloc()
                defer {
                    av_packet_free(&packet)
                    for held in packets { var held: UnsafeMutablePointer<AVPacket>? = held; av_packet_free(&held) }
                }
                while av_read_frame(context, packet) >= 0 {
                    if packet?.pointee.stream_index == index, let copy = av_packet_clone(packet) { packets.append(copy) }
                    av_packet_unref(packet)
                }
                return try body(stream, packets)
            }
        }.value
    }

    @Test(arguments: ["NativeMediaTwoEpisodes.mkv", "NativeMediaAC3.mkv", "NativeMediaEAC3.mkv", "NativeHEAACMovie.mkv"])
    func aDecoderThatWasToldTheEndDecodesAgain(film: String) async throws {
        let (name, seconds) = try await Self.withSound(film) { stream, packets in
            let decoder = try NativeEngineAudioDecoder(stream: stream)
            func decodeAll() throws -> Double {
                var seconds = 0.0
                for packet in packets { for sample in try decoder.decode(packet) { seconds += CMSampleBufferGetDuration(sample).seconds } }
                for sample in try decoder.decode(nil) { seconds += CMSampleBufferGetDuration(sample).seconds }
                return seconds
            }
            var seconds = [try decodeAll()]
            for _ in 0..<2 {
                decoder.flush()
                seconds.append(try decodeAll())
            }
            let codec = try #require(avcodec_find_decoder(stream.pointee.codecpar.pointee.codec_id))
            return (String(cString: codec.pointee.name), seconds)
        }
        print("[sound after the end] \(film): \(name), \(seconds) s")
        try #require(seconds[0] > 0.5)
        #expect(seconds.allSatisfy { abs($0 - seconds[0]) < 0.1 }, "\(name) after its end: \(seconds)")
    }

    /// The check of the check: the same steps make Apple's wrapper silent, and FFmpeg's own decoder not. Should the wrapper
    /// ever be heard here, FFmpeg has mended it, and this test has done its work.
    @Test(arguments: [("aac", false), ("aac_at", true)])
    func theFaultIsSeenWhereItIs(decoder: String, fallsSilent: Bool) async throws {
        let samples = try await Self.withSound("NativeMediaTwoEpisodes.mkv") { stream, packets in
            let codec = try #require(avcodec_find_decoder_by_name(decoder), "\(decoder) is not in this build")
            try #require(codec.pointee.id == stream.pointee.codecpar.pointee.codec_id)
            var context = avcodec_alloc_context3(codec), frame = av_frame_alloc()
            defer { avcodec_free_context(&context); av_frame_free(&frame) }
            try #require(avcodec_parameters_to_context(context, stream.pointee.codecpar) >= 0)
            context?.pointee.pkt_timebase = stream.pointee.time_base
            try #require(avcodec_open2(context, codec, nil) >= 0)
            func receive() -> Int {
                var samples = 0
                while avcodec_receive_frame(context, frame) >= 0 {
                    samples += Int(frame?.pointee.nb_samples ?? 0)
                    av_frame_unref(frame)
                }
                return samples
            }
            func decodeAll() -> Int {
                var samples = 0
                for packet in packets { _ = avcodec_send_packet(context, packet); samples += receive() }
                _ = avcodec_send_packet(context, nil)
                return samples + receive()
            }
            let first = decodeAll()
            avcodec_flush_buffers(context)
            return [first, decodeAll()]
        }
        print("[sound after the end] \(decoder): \(samples) samples")
        try #require(samples[0] > 10_000)
        if fallsSilent { #expect(samples[1] == 0) } else { #expect(abs(samples[1] - samples[0]) < 5_000) }
    }
}
