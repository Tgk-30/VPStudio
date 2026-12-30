import AVFoundation

/// Prepared privately while the original movie continues to play. The player
/// still owns the exact original item and soundtrack choice at commit time.
@MainActor
struct NativeBitmapExpandedRendition {
    let item: NativeMediaVODPlayerItem
    let audio: NativeLoadedSubtitleRendition.TrackMapping?

    static func prepare(original: NativeMediaVODPlayerItem, track: Int32,
                        sourceTime: TimeInterval) async throws -> Self {
        let source = original.nativeMediaSession
        let alternate = try source.makeBitmapVideoRendition(track: track)
        do {
            let url = try await alternate.start(preparingSourceTime: sourceTime)
            try Task.checkCancellation()
            guard alternate.compositedBitmapTrack == track,
                  let originalCounts = source.authoredRenditionCounts,
                  let alternateCounts = alternate.authoredRenditionCounts,
                  originalCounts.audio == alternateCounts.audio, alternateCounts.text == 0,
                  source.audioRenditionNames == alternate.audioRenditionNames else {
                throw NativeMediaVODSession.Failure.unsupported
            }
            let item = try await AVPlayerItemPreparation.makeBridge(url: url, session: alternate)
            let mapping: NativeLoadedSubtitleRendition.TrackMapping?
            if originalCounts.audio == 0 {
                // AVFoundation may still synthesize advisory groups.
                mapping = nil
            } else {
                guard let a = try await original.asset.loadMediaSelectionGroup(for: .audible),
                      let b = try await item.asset.loadMediaSelectionGroup(for: .audible),
                      a.options.count == originalCounts.audio, b.options.count == alternateCounts.audio
                else { throw NativeMediaVODSession.Failure.unsupported }
                mapping = try await .init(indexedHLSAudio: a, alternate: b, renditionNames: source.audioRenditionNames)
            }
            try Task.checkCancellation()
            return .init(item: item, audio: mapping)
        } catch {
            await alternate.shutdown()
            throw error
        }
    }
}
