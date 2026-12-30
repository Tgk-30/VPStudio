import AVFoundation

/// AVKit keeps this very item through embedded/expanded experiences. Its owned
/// endpoint must live as long as that item, not a transient SwiftUI surface.
final class NativeMediaVODPlayerItem: AVPlayerItem, @unchecked Sendable {
    let nativeMediaSession: NativeMediaVODSession
    private let loadedSubtitleEndpoint: NativeMediaLoopbackServer?

    /// Frame-packed 3D the source container declares (lost in the remux).
    var containerStereo: NativeStereoLayout? { nativeMediaSession.containerStereo }

    var authoredChapters: [VPPlayerEngine.ChapterInfo]? {
        nativeMediaSession.authoredChapters?.map(\.playerChapter)
    }

    func authoredCaptionTrack(for option: AVMediaSelectionOption) -> Int32? {
        let metadata = option.commonMetadata.prefix(16)
        let names = metadata.filter { $0.identifier?.rawValue == "m3u8/NAME" }
        if !names.isEmpty {
            guard names.count == 1, let name = names.first?.stringValue else { return nil }
            // A loaded caption belongs to the alternate item, not the source
            // catalog. Never fall back to a language match for a known NAME.
            return nativeMediaSession.authoredCaption(named: name)?.track
        }
        return nativeMediaSession.authoredCaptionTrack(
            names: [option.displayName] + metadata.prefix(8).compactMap {
                $0.identifier == .commonIdentifierTitle ? $0.stringValue : nil
            },
            language: option.extendedLanguageTag ?? option.locale?.identifier)
    }

    func authoredCaptionTitle(for option: AVMediaSelectionOption) -> String? {
        let names = option.commonMetadata.prefix(16).filter { $0.identifier?.rawValue == "m3u8/NAME" }
        guard names.count == 1, let name = names.first?.stringValue else { return nil }
        return nativeMediaSession.authoredCaption(named: name)?.title
    }

    func authoredAudio(for option: AVMediaSelectionOption) -> NativeMediaVODPlan.AuthoredAudio? {
        guard option.mediaType == .audio else { return nil }
        // displayName can collapse an exact rendition name to just its
        // language. Bind to this item's authored NAME, never to row order
        // or a language match among different versions of the soundtrack.
        let names = option.commonMetadata.prefix(16).filter { $0.identifier?.rawValue == "m3u8/NAME" }
        guard names.count == 1, let name = names.first?.stringValue else { return nil }
        return nativeMediaSession.authoredAudio(rendition: name)
    }

    convenience init(url: URL, session: NativeMediaVODSession, loadedSubtitleEndpoint: NativeMediaLoopbackServer? = nil) {
        self.init(asset: AVURLAsset(url: url), session: session, loadedSubtitleEndpoint: loadedSubtitleEndpoint)
    }

    init(asset: AVURLAsset, session: NativeMediaVODSession, loadedSubtitleEndpoint: NativeMediaLoopbackServer? = nil) {
        nativeMediaSession = session
        self.loadedSubtitleEndpoint = loadedSubtitleEndpoint
        super.init(asset: asset, automaticallyLoadedAssetKeys: nil)
    }

    deinit {
        if let loadedSubtitleEndpoint { loadedSubtitleEndpoint.stop() }
        else { nativeMediaSession.stop() }
    }
}
