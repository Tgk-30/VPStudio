import Libavcodec

/// Matroska PCM carries interleaved samples without a codec header.
/// Keep the source width and endianness separate from the AAC delivery codec.
struct NativePCMSourceFormat {
    let kind: NativeAudioSourceClock.Kind
    let bits: Int

    static func format(for codec: AVCodecID) -> Self? {
        switch codec {
        case AV_CODEC_ID_PCM_U8: .init(kind: .pcmLittleEndian, bits: 8)
        case AV_CODEC_ID_PCM_S16LE: .init(kind: .pcmLittleEndian, bits: 16)
        case AV_CODEC_ID_PCM_S24LE: .init(kind: .pcmLittleEndian, bits: 24)
        case AV_CODEC_ID_PCM_S32LE: .init(kind: .pcmLittleEndian, bits: 32)
        case AV_CODEC_ID_PCM_S16BE: .init(kind: .pcmBigEndian, bits: 16)
        case AV_CODEC_ID_PCM_S24BE: .init(kind: .pcmBigEndian, bits: 24)
        case AV_CODEC_ID_PCM_S32BE: .init(kind: .pcmBigEndian, bits: 32)
        case AV_CODEC_ID_PCM_F32LE: .init(kind: .pcmFloatLittleEndian, bits: 32)
        case AV_CODEC_ID_PCM_F64LE: .init(kind: .pcmFloatLittleEndian, bits: 64)
        default: nil
        }
    }

    func frameBytes(for parameters: AVCodecParameters) throws -> Int {
        let channels = Int(parameters.ch_layout.nb_channels)
        guard parameters.codec_type == AVMEDIA_TYPE_AUDIO, (1...8).contains(channels),
              parameters.bits_per_coded_sample == Int32(bits),
              parameters.extradata_size == 0, parameters.initial_padding == 0, parameters.trailing_padding == 0,
              parameters.seek_preroll == 0 else {
            throw NativeAudioSourceClock.Failure.unsupported
        }
        return channels * bits / 8
    }

    private static func descriptor(for kind: NativeAudioSourceClock.Kind) -> (id: String, depths: [Int])? {
        switch kind {
        case .pcmLittleEndian: ("A_PCM/INT/LIT", [8, 16, 24, 32])
        case .pcmBigEndian: ("A_PCM/INT/BIG", [16, 24, 32])
        case .pcmFloatLittleEndian: ("A_PCM/FLOAT/IEEE", [32, 64])
        default: nil
        }
    }

    static func matroskaID(for kind: NativeAudioSourceClock.Kind) -> String? {
        descriptor(for: kind)?.id
    }

    static func bitDepths(forMatroskaID id: String) -> [Int]? {
        let kinds: [NativeAudioSourceClock.Kind] = [.pcmLittleEndian, .pcmBigEndian, .pcmFloatLittleEndian]
        return kinds.lazy.compactMap { descriptor(for: $0) }.first(where: { $0.id == id })?.depths
    }

    static func supportsFrameBytes(_ bytes: Int, kind: NativeAudioSourceClock.Kind) -> Bool {
        descriptor(for: kind)?.depths.contains { bits in
            let width = bits / 8
            return bytes.isMultiple(of: width) && (1...8).contains(bytes / width)
        } ?? false
    }

    static func validateMatroska(
        _ track: NativeMatroskaCueCatalog.Track,
        kind: NativeAudioSourceClock.Kind,
        sampleRate: Int32,
        channels: Int,
        frameBytes: Int?
    ) throws {
        guard track.type == 2, let format = descriptor(for: kind), track.codecID == format.id,
              let bits = track.audioBitDepth, format.depths.contains(bits),
              (1...8).contains(channels), track.audioChannels == channels,
              track.audioSampleRate == Double(sampleRate), frameBytes == channels * bits / 8,
              track.codecPrivate.isEmpty, track.codecDelayNanoseconds == 0, track.seekPreRollNanoseconds == 0 else {
            throw NativeAudioSourceClock.Failure.unsupported
        }
    }

    func validateFloatSamples(_ packet: UnsafeRawBufferPointer) throws {
        guard kind == .pcmFloatLittleEndian else { return }
        let stride = bits / 8
        guard [4, 8].contains(stride), !packet.isEmpty, packet.count.isMultiple(of: stride) else {
            throw NativeAudioSourceClock.Failure.invalidTiming
        }
        // Reject nonfinite IEEE samples before handing them to the resampler.
        // Float64 must also fit the Float32 AAC worker's intermediate format.
        if bits == 32 {
            for offset in Swift.stride(from: 0, to: packet.count, by: stride) {
                let sample = UInt32(littleEndian: packet.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                guard sample & 0x7F80_0000 != 0x7F80_0000 else { throw NativeAudioSourceClock.Failure.unsupported }
            }
        } else {
            let limit = Double(Float.greatestFiniteMagnitude).bitPattern
            for offset in Swift.stride(from: 0, to: packet.count, by: stride) {
                let sample = UInt64(littleEndian: packet.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                guard sample & 0x7FFF_FFFF_FFFF_FFFF <= limit else { throw NativeAudioSourceClock.Failure.unsupported }
            }
        }
    }
}
