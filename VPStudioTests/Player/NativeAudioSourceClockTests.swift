import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

@Suite("Actual decoded audio source clocks", .serialized)
struct NativeAudioSourceClockTests {
    @Test(arguments: ["NativeAudioDTS", "NativeAudioFLAC", "NativeAudioTrueHD"], [0, 2, 4])
    func inspectActualDecodedClockAcrossSourceAccessPoints(resource: String, second: Int) async throws {
        try await Task.detached {
            let url = try #require(Bundle(for: AudioClockBundle.self).url(forResource: resource, withExtension: "mkv"))
            let origin = try NativeMediaRangeFixtureServer(media: Data(contentsOf: url))
            defer { origin.stop() }
            let address = try origin.start()
            let stream = Fixtures.stream(url: address.absoluteString, codec: .h264, fileName: resource + ".mkv").markingTrustedConfiguredServerURL()
            let input = try NativeMediaInput(reader: NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 4_096))
            defer { input.cancel() }
            try input.withContext { context in
                let source = try #require(context.pointee.streams[0]), parameters = source.pointee.codecpar!
                let implementation = try #require(avcodec_find_decoder(parameters.pointee.codec_id))
                var codec = avcodec_alloc_context3(implementation), coded = av_packet_alloc(), decoded = av_frame_alloc()
                defer { avcodec_free_context(&codec); av_packet_free(&coded); av_frame_free(&decoded) }
                let decoder = try #require(codec), packet = try #require(coded), frame = try #require(decoded)
                try #require(avcodec_parameters_to_context(decoder, parameters) >= 0)
                decoder.pointee.pkt_timebase = source.pointee.time_base
                try #require(avcodec_open2(decoder, implementation, nil) >= 0)
                if second > 0 {
                    let target = av_rescale_q(Int64(second), AVRational(num: 1, den: 1), source.pointee.time_base)
                    try #require(avformat_seek_file(context, source.pointee.index, Int64.min, target, target, 0) >= 0)
                }
                var samples: [[String: Any]] = [], reads = 0
                while samples.count < 12, av_read_frame(context, packet) >= 0 {
                    defer { av_packet_unref(packet) }
                    reads += 1
                    try #require(reads < 10_000)
                    let prefix = packet.pointee.data.map { Data(bytes: $0, count: min(16, Int(packet.pointee.size))) } ?? Data()
                    let packetTime = packet.pointee.pts
                    try #require(avcodec_send_packet(decoder, packet) >= 0)
                    while avcodec_receive_frame(decoder, frame) >= 0 {
                        defer { av_frame_unref(frame) }
                        let value = frame.pointee
                        let seconds = Double(value.best_effort_timestamp) * Double(source.pointee.time_base.num) / Double(source.pointee.time_base.den)
                        guard seconds >= Double(second) - 0.05, samples.count < 12 else { continue }
                        #expect(value.nb_samples > 0 && value.sample_rate > 0)
                        #expect(value.best_effort_timestamp != Int64.min)
                        samples.append([
                            "packetPTS": packetTime, "packetPrefix": prefix.map { String(format: "%02x", $0) }.joined(),
                            "pts": value.pts, "bestEffortPTS": value.best_effort_timestamp,
                            "frameTimeBaseNum": value.time_base.num, "frameTimeBaseDen": value.time_base.den,
                            "samples": value.nb_samples, "rate": value.sample_rate,
                            "decoderFrameSize": decoder.pointee.frame_size
                        ])
                    }
                }
                #expect(samples.count == 12)
                let record: [String: Any] = ["resource": resource, "requestedSecond": second,
                    "ffmpegVersion": String(cString: av_version_info()), "sourceFrameSize": parameters.pointee.frame_size,
                    "sourceStart": source.pointee.start_time, "sourceTimeBaseNum": source.pointee.time_base.num,
                    "sourceTimeBaseDen": source.pointee.time_base.den, "samples": samples]
                let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("NativeAudioGridQA")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .prettyPrinted])
                    .write(to: directory.appendingPathComponent("\(resource)-\(second).json"), options: .atomic)
                print("NATIVE_AUDIO_SOURCE_CLOCK resource=\(resource) second=\(second) count=\(samples.count) first=\(String(describing: samples.first))")
            }
        }.value
    }
}

private final class AudioClockBundle {}
