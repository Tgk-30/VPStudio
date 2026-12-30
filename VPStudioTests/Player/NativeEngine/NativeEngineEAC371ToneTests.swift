import AudioToolbox
import CoreMedia
import Foundation
import Libavcodec
import Libavformat
import Libavutil
import Testing
@testable import VPStudio

/// Owner item 5: E-AC-3 7.1 is never silent. Decode only under the silent rule: the fixture
/// holds quiet tones, so it is never opened by a player, never given to a renderer and never
/// sent to an output device. This suite runs in tranche C only.
///
/// NativeAudioEAC371Tones.mkv (2.016 s, audio only, made in review/tests-3/U25): a 5.1 E-AC-3
/// core encoded by FFmpeg with one tone per channel (L 220, R 330, C 440, LFE 55, Ls 770,
/// Rs 880 Hz, amplitude 0.01), each access unit followed byte for byte by the dependent frame
/// of NativeMediaEAC371Silent.mkv. Which substream owns which channel, read from the bytes:
/// the core (acmod 3/2, LFE on) owns L, C, R, Ls, Rs and LFE; the dependent substream (acmod
/// 2/0, chanmape 1, chanmap 0x0200) owns only Lrs/Rrs, the added rear pair, and replaces none
/// of the core's channels. Its frames are digital silence, so a correct full decode gives the
/// six core tones and a silent rear pair. Checked before saving with ffprobe (eac3, 8 channels,
/// 7.1) and AudioToolbox, which returns exactly that. FFmpeg 9.0.2 instead silences Ls and Rs
/// too (review/tests-3/U25/FINDING-eac3-71-side-surrounds.md); this test shows what the app's
/// decoder does.
///
/// What stays unproven: signal on all eight channels. That needs a real 7.1 E-AC-3 encoder,
/// which this project does not have; "never silent" is proven here as "the programme is never
/// silent and the core's channels arrive", and the rear pair is a headset check.
@Suite("E-AC-3 7.1 tones, decode only")
struct NativeEngineEAC371ToneTests {
    private struct PCM { var channels = 0; var layoutTag: AudioChannelLayoutTag = 0; var samples: [Float] = [] }

    private static func decode(_ input: NativeMediaInput) throws -> (sourceChannels: Int32, pcm: PCM) {
        try input.withContext { context in
            let stream = try #require((0..<Int(context.pointee.nb_streams)).compactMap { context.pointee.streams[$0] }
                .first { $0.pointee.codecpar.pointee.codec_type == AVMEDIA_TYPE_AUDIO })
            let source = stream.pointee.codecpar.pointee.ch_layout.nb_channels
            let decoder = try NativeEngineAudioDecoder(stream: stream)
            var allocated = av_packet_alloc()
            defer { av_packet_free(&allocated) }
            let packet = try #require(allocated)
            var pcm = PCM()
            func take(_ buffers: [CMSampleBuffer]) throws {
                for buffer in buffers {
                    let description = try #require(CMSampleBufferGetFormatDescription(buffer))
                    let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)).pointee
                    try #require(asbd.mFormatID == kAudioFormatLinearPCM && asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0)
                    pcm.channels = Int(asbd.mChannelsPerFrame)
                    var size = 0
                    pcm.layoutTag = try #require(CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &size)).pointee.mChannelLayoutTag
                    let block = try #require(CMSampleBufferGetDataBuffer(buffer))
                    let length = CMBlockBufferGetDataLength(block)
                    var chunk = [Float](repeating: 0, count: length / 4)
                    let status = chunk.withUnsafeMutableBytes {
                        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!)
                    }
                    try #require(status == noErr)
                    pcm.samples += chunk
                }
            }
            while av_read_frame(context, packet) >= 0 {
                defer { av_packet_unref(packet) }
                guard packet.pointee.stream_index == stream.pointee.index else { continue }
                try take(try decoder.decode(packet))
            }
            try take(try decoder.decode(nil))
            return (source, pcm)
        }
    }

    /// The 7.1 source decodes to the standard 5.1 the renderer takes. The engine folds the rear
    /// pair into Ls and Rs; the rear pair is silent here, so each folded channel must still carry
    /// the core's own tone, 1000 times above every other tone there. A silent Ls or Rs means the
    /// decoder dropped channels the dependent substream does not own. The stereo downmix
    /// (L + C + Ls, R + C + Rs) is not silent.
    @Test func everyBedChannelOfTheSevenOneStreamCarriesItsOwnTone() async throws {
        let input = try await NativeEngineFixtures.input("NativeAudioEAC371Tones.mkv")
        let (source, pcm) = try await Task.detached { try Self.decode(input) }.value
        #expect(source == 8, "the fixture is 7.1: \(source) channels")
        try #require(pcm.channels == 6, "7.1 must reach the renderer as 5.1, got \(pcm.channels) channels")
        #expect(pcm.layoutTag == kAudioChannelLayoutTag_MPEG_5_1_A, "layout \(pcm.layoutTag)")
        try #require(pcm.samples.count / 6 >= 40_000, "only \(pcm.samples.count / 6) frames decoded")
        func power(_ channel: Int, _ frequency: Int) -> Double {
            NativeAudioTranscoderTests.power(pcm.samples, channels: 6, channel: channel, rate: 48_000, frequency: frequency)
        }
        // MPEG 5.1 A order: L, R, C, LFE, Ls, Rs.
        let expected: [(name: String, tone: Int)] = [("L", 220), ("R", 330), ("C", 440), ("LFE", 55), ("Ls", 770), ("Rs", 880)]
        let all = expected.map(\.tone)
        // Evidence for a red run: every output channel's power at each of the six tones, and the
        // layout the decoder reported (MPEG 5.1 A is \(kAudioChannelLayoutTag_MPEG_5_1_A)).
        let table = (["layout \(pcm.layoutTag); channel: " + all.map { "\($0) Hz" }.joined(separator: " ")]
            + expected.enumerated().map { channel, slot in
                "\(channel) (\(slot.name)): " + all.map { String(format: "%.3g", power(channel, $0)) }.joined(separator: " ")
            }).joined(separator: " | ")
        print("EAC371_TONE_TABLE \(table)")
        let silent = expected.enumerated().filter { power($0.offset, $0.element.tone) <= 100 }.map(\.element.name)
        #expect(silent.isEmpty, "output channels without their tone: \(silent); table: \(table)")
        for (channel, slot) in expected.enumerated() {
            let own = power(channel, slot.tone)
            // An 0.01 tone over these 24,576 frames scores about 15,000; 100 is a 12-fold drop in level.
            #expect(own > 100, "\(slot.name) carries no \(slot.tone) Hz tone (power \(own))")
            for other in all where other != slot.tone {
                #expect(own > 1_000 * max(power(channel, other), 1e-12),
                        "\(slot.name): \(other) Hz (\(power(channel, other))) rivals its own \(slot.tone) Hz (\(own))")
            }
        }
        var left = 0.0, right = 0.0
        var frame = 0
        while frame + 5 < pcm.samples.count {
            let s = pcm.samples
            left += Double(s[frame] + s[frame + 2] + s[frame + 4]).magnitude
            right += Double(s[frame + 1] + s[frame + 2] + s[frame + 5]).magnitude
            frame += 6
        }
        let frames = Double(pcm.samples.count / 6)
        #expect(left / frames > 1e-3 && right / frames > 1e-3, "stereo downmix level L \(left / frames), R \(right / frames)")
    }
}
