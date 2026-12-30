import Foundation

/// E-AC-3 packs a programme as an independent substream (a complete mix of
/// up to 5.1) followed, for 7.1 and wider, by dependent substream frames that
/// add or replace channels. The engine hands at most 5.1 to the renderer
/// (`NativeEngineAudioDecoder.maximumChannels`), so it decodes the independent
/// substream alone: that is the programme's own 5.1, with the rear pair
/// already folded into the surrounds by its encoder.
///
/// It also avoids a fault in FFmpeg 6.1's full decode. When a dependent frame
/// only adds the rear pair (chanmap Lrs/Rrs), the merged 7.1 layout re-points
/// the rear pair to the dependent buffers but leaves the side pair reading
/// unused buffers, so the core's own surrounds are never output
/// (`ac3dec.c`, `extended_channel_map`). Measured on
/// `NativeAudioEAC371Tones.mkv`: Ls and Rs silent at full decode, both tones
/// present with the independent substream only.
enum NativeEAC3Substreams {
    /// The packet's frames from independent substream 0 (or AC-3 core frames)
    /// only, or nil when nothing needs removing or the bytes don't parse as
    /// whole AC-3/E-AC-3 frames (then the packet is left as it is).
    static func independentOnly(_ bytes: UnsafeRawBufferPointer) -> [UInt8]? {
        let count = bytes.count
        var kept: [UInt8] = []
        var removed = false
        var index = 0
        while index < count {
            guard count - index >= 6, bytes[index] == 0x0B, bytes[index + 1] == 0x77 else { return nil }
            // bsid sits at the same bit position (40) in AC-3 and E-AC-3 headers.
            let bsid = (bytes[index + 5] >> 3) & 0x1F
            let size: Int
            let keep: Bool
            if bsid <= 10 {
                // An AC-3 frame: the core of the programme.
                let sampleRateCode = Int(bytes[index + 4] >> 6), frameSizeCode = Int(bytes[index + 4] & 0x3F)
                guard sampleRateCode < 3, frameSizeCode < ac3FrameWords.count else { return nil }
                size = ac3FrameWords[frameSizeCode][sampleRateCode] * 2
                keep = true
            } else if bsid <= 16 {
                let streamType = bytes[index + 2] >> 6, substream = (bytes[index + 2] >> 3) & 0x07
                size = ((Int(bytes[index + 2] & 0x07) << 8 | Int(bytes[index + 3])) + 1) * 2
                // 0: independent, 2: AC-3 converted to E-AC-3; 1: dependent.
                keep = (streamType == 0 || streamType == 2) && substream == 0
            } else {
                return nil
            }
            guard size >= 6, size <= count - index else { return nil }
            if keep { kept.append(contentsOf: bytes[index..<(index + size)]) } else { removed = true }
            index += size
        }
        return removed ? kept : nil
    }

    /// AC-3 frame sizes in 16-bit words by frame-size code and sample-rate
    /// code (48, 44.1, 32 kHz): FFmpeg's `ff_ac3_frame_size_tab`.
    private static let ac3FrameWords: [[Int]] = [
        [64, 69, 96], [64, 70, 96], [80, 87, 120], [80, 88, 120], [96, 104, 144], [96, 105, 144],
        [112, 121, 168], [112, 122, 168], [128, 139, 192], [128, 140, 192], [160, 174, 240], [160, 175, 240],
        [192, 208, 288], [192, 209, 288], [224, 243, 336], [224, 244, 336], [256, 278, 384], [256, 279, 384],
        [320, 348, 480], [320, 349, 480], [384, 417, 576], [384, 418, 576], [448, 487, 672], [448, 488, 672],
        [512, 557, 768], [512, 558, 768], [640, 696, 960], [640, 697, 960], [768, 835, 1152], [768, 836, 1152],
        [896, 975, 1344], [896, 976, 1344], [1024, 1114, 1536], [1024, 1115, 1536], [1152, 1253, 1728],
        [1152, 1254, 1728], [1280, 1393, 1920], [1280, 1394, 1920],
    ]
}
