import Foundation

enum PlayerCapabilityEvaluator {
    static func warnings(for stream: StreamInfo) -> [String] {
        var warnings: [String] = []

        if stream.quality == .uhd4k {
            warnings.append("4K source detected. Output quality depends on display, network, and decoder limits.")
        }

        if stream.hdr != .sdr {
            warnings.append("\(PlayerSourceFormat.hdrName(stream.hdr)) source. The picture depends on your display and player.")
        }

        if stream.audio.spatialAudioHint {
            warnings.append("\(PlayerSourceFormat.audioName(stream.audio)) source. Spatial audio depends on your player and listening device.")
        }

        return warnings
    }
}
