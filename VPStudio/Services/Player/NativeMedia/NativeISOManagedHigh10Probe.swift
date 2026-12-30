import Foundation

/// Nominate an untagged managed MP4/M4V/MOV from its actual configuration.
/// Ordinary progressive playback must not do a second network read for this.
enum NativeISOManagedHigh10Probe {
    static let maximumMetadataBytes = 2 * 1_024 * 1_024

    static func canInspect(_ stream: StreamInfo) -> Bool {
        guard stream.streamURL.isFileURL, stream.localCheckpointFingerprint != nil,
              stream.hdr == .sdr, [.h264, .unknown].contains(stream.codec),
              ["mp4", "m4v", "mov"].contains((stream.fileName as NSString).pathExtension.lowercased()),
              SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName, codecHint: stream.codec.rawValue) == .mono
        else { return false }
        return PlayerStreamURLPolicy.isLaunchable(stream)
    }

    @concurrent
    static func inspect(_ stream: StreamInfo) async throws -> NativeMediaFileReader.RepresentationPin? {
        try Task.checkCancellation()
        guard canInspect(stream) else { return nil }
        let pin = NativeMediaFileReader.RepresentationPin()
        do {
            let reader = try NativeMediaFileReader(url: stream.streamURL, representationPin: pin)
            let source = try NativeISOAssetSource(reader: reader, maximumDeliveryBytes: maximumMetadataBytes)
            let confirmed = try await source.hasAVCHigh10Video()
            try Task.checkCancellation()
            return confirmed ? pin : nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // This opt-in probe is advisory. An ordinary, unreadable, or
            // over-budget header still gets the existing direct AVPlayer path.
            try Task.checkCancellation()
            return nil
        }
    }
}
