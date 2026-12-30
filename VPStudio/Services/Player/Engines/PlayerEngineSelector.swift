import Foundation

/// Explicit visionOS preference, separate from legacy automatic routing values.
/// An old default of `compatibility` must not silently opt viewers into Direct.
enum PlayerPlaybackMode: String, CaseIterable, Sendable, Identifiable {
    case apple
    case ksPlayerDirect

    var id: String { rawValue }
    static func resolved(_ raw: String?) -> Self { Self(rawValue: raw ?? "") ?? .ksPlayerDirect }
    /// The names a person reads (journey J47); the stored raw values are unchanged.
    var title: String { self == .apple ? "Apple's player" : "VPStudio Player" }
    var summary: String {
        self == .apple
            ? "Uses Apple's player for Apple expanded view. If Apple's player can’t open a file, VPStudio Player plays it in a window instead. You can turn that off in Playback Settings."
            : "Advanced compatibility playback without the Apple bridge. Apple expanded view is unavailable."
    }
    static let directWarning = "VPStudio Player does not support Apple expanded view or theater docking in Apple Environments. Choose Apple's player to use those features. 180° and 360° video still require Apple's player."
}

enum PlayerEngineStrategy: String, CaseIterable, Sendable, Identifiable {
    case adaptive
    case performance
    case compatibility

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .adaptive:
            return "Adaptive"
        case .performance:
            return "Performance"
        case .compatibility:
            return "Compatibility"
        }
    }

    var summary: String {
        switch self {
        case .adaptive:
            return "Prefers Apple's player, with VPStudio Player first for clearly incompatible stream profiles."
        case .performance:
            return "Tries Apple's player first for low memory use, falling back to VPStudio Player when a stream can't open."
        case .compatibility:
            #if os(visionOS)
            return "Uses Apple's player first on visionOS except for edge formats, where VPStudio Player takes over."
            #else
            return "Always uses VPStudio Player first for maximum container and codec compatibility. Recommended for most users."
            #endif
        }
    }
}

struct PlayerEngineSelector {
    /// Try the original file only, never the bridge URL or a remote playlist.
    /// A delivery failure or an expansion request must not change decoders.
    func canTryCompatibility(_ issue: NativePlaybackStartupIssue?, stream: StreamInfo,
                             scope: PlaybackSessionScope, requiresNative: Bool) -> Bool {
        guard !requiresNative, !stream.requiresVerifiedNative3D, !isMvHevc(stream),
              !requiresCustomStereoSurface(for: stream), stream.savedResumeFileIsUnchanged,
              PlayerSourceChoicePolicy.route(for: stream, mode: .ksPlayerDirect, scope: scope) == .ksPlayer
        else { return false }
        switch issue {
        case .bridge(let failure): return failure != .busy && failure != .sourceReadFailed
        case .itemFormat:
            // Only known single-file video types. AVI/DivX can reach the
            // native item through the checked bridge, not direct AVPlayer.
            return DownloadedMediaTypePolicy.allows(fileName: stream.fileName)
                && (!requiresFFmpegContainer(stream) || AVIContainerName.matches(fileName: stream.fileName))
        default: return false
        }
    }

    /// 180°/360° video, which VPStudio Player can't present (frame-packed 3D it can).
    func requiresProjectedSurface(for stream: StreamInfo) -> Bool {
        guard !stream.requiresVerifiedNative3D else { return false }
        let mode = SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName, codecHint: stream.codec.rawValue)
        return mode == .sphere180 || mode == .sphere360
    }

    func requiresCustomStereoSurface(for stream: StreamInfo) -> Bool {
        !stream.requiresVerifiedNative3D && SpatialVideoTitleDetector.stereoMode(
            fromTitle: stream.fileName, codecHint: stream.codec.rawValue
        ).requiresCustomSurface
    }

    /// Metadata preflight, not a promise that AVKit will decode or dock the item.
    func admitsAppleExpanded(_ stream: StreamInfo) -> Bool {
        !requiresCustomStereoSurface(for: stream)
            && engineOrder(for: stream, playbackMode: .apple).contains(.avPlayer)
    }

    func supportsNativeBridge(for stream: StreamInfo) -> Bool {
        stream.sourceInput == nil && !stream.requiresVerifiedNative3D && NativeMediaVODSession.canAttempt(stream)
            && SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName, codecHint: stream.codec.rawValue) == .mono
    }

    /// AVPlayer stays the choice. This is only whether the same file may play
    /// in KSPlayer once AVPlayer has refused it or stopped making progress.
    func fallsBackToWindow(_ stream: StreamInfo, playbackMode: PlayerPlaybackMode,
                           fallback: PlayerWindowFallback = .saved()) -> Bool {
        playbackMode == .apple && fallback == .allowKSPlayer && !stream.requiresVerifiedNative3D
            && (!stream.streamURL.isFileURL || FileManager.default.isReadableFile(atPath: stream.streamURL.path))
            && !isMvHevc(stream) && !requiresProjectedSurface(for: stream)
            && engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer]
    }

    func canOpenInWindow(_ stream: StreamInfo, playbackMode: PlayerPlaybackMode,
                         fallback: PlayerWindowFallback = .saved()) -> Bool {
        !engineOrder(for: stream, playbackMode: playbackMode).isEmpty
            || fallsBackToWindow(stream, playbackMode: playbackMode, fallback: fallback)
    }

    /// Admission only; the selected engine still has to load and decode the file.
    func engineOrder(for stream: StreamInfo, playbackMode: PlayerPlaybackMode) -> [PlayerEngineKind] {
        engineOrder(for: stream, playbackMode: playbackMode, nativeBridgeSupported: supportsNativeBridge(for: stream))
    }

    func engineOrder(for stream: StreamInfo, playbackMode: PlayerPlaybackMode,
                     nativeBridgeSupported: Bool) -> [PlayerEngineKind] {
        if stream.sourceInput != nil { return [.ksPlayer] }
        if isMvHevc(stream) {
            // VPStudio Player decodes both views of an MP4/MOV MV-HEVC track
            // (NativeMVHEVCDecoder). The viewer's default player goes first and
            // the other is the fallback, so a copy one can't open still plays.
            guard multiviewContainerIsReadable(stream) else { return [.avPlayer] }
            return playbackMode == .ksPlayerDirect ? [.ksPlayer, .avPlayer] : [.avPlayer, .ksPlayer]
        }
        if playbackMode == .ksPlayerDirect { return [.ksPlayer] }
        // A chosen release that says 3D, in a file that names no layout:
        // VPStudio Player can learn the layout from the picture and present it.
        if stream.releaseClaims3D, !stream.requiresVerifiedNative3D,
           SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName, codecHint: stream.codec.rawValue) == .mono {
            return [.ksPlayer]
        }
        // Never feed unsupported Matroska directly to AVFoundation. The native
        // source owner must validate/remux it before the AVPlayer can open it.
        if nativeBridgeSupported { return [.avPlayer] }
        // Frame-packed 3D (side-by-side, over-under) plays in VPStudio Player,
        // whose stereo screen works the same in the window and in rooms. On the
        // headset a Half-SBS MP4 on AVPlayer stalled once a room took the
        // picture (FigVideoTarget errors, failed start watchdog). MV-HEVC is
        // routed above; 180°/360° video stays with AVPlayer. Expanded View can't present
        // frame-packed 3D either way.
        let packed = SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName, codecHint: stream.codec.rawValue)
        if !stream.requiresVerifiedNative3D, packed == .sideBySide || packed == .overUnder { return [.ksPlayer] }
        // AVPlayer is an explicit choice, not an automatic-engine preference.
        // Unsupported direct containers need the bridge or an actionable error,
        // never a silent switch to KSPlayer that disables the Expand button.
        return engineOrder(for: stream, strategy: .performance).first == .avPlayer ? [.avPlayer] : []
    }

    func engineOrder(
        for stream: StreamInfo,
        strategy: PlayerEngineStrategy = .compatibility
    ) -> [PlayerEngineKind] {
        if stream.sourceInput != nil { return [.ksPlayer] }
        // MV-HEVC (native stereoscopic): AVPlayer first in this automatic
        // order, with VPStudio Player (which decodes both views of an MP4/MOV
        // track) as the fallback. Matroska keeps AVPlayer alone: its second
        // layer's configuration can't be read there.
        if isMvHevc(stream) {
            return multiviewContainerIsReadable(stream) ? [.avPlayer, .ksPlayer] : [.avPlayer]
        }

        // TorBox streams are deliberately NOT forced to a single engine here.
        // They fall through to the normal content-based routing below: confidently
        // native H.264 MP4/MKV gets [.avPlayer, .ksPlayer] (native first), while
        // HEVC/AV1/HDR/unknown Matroska gets [.ksPlayer, .avPlayer].
        //
        // An earlier blanket `if isTorBoxStream(stream) { return [.ksPlayer] }`
        // routed 100% of TorBox content (most users' only debrid service) to
        // KSPlayer with no AVPlayer and no fallback. That caused three regressions:
        // plain H.264 lost the native hardware pipeline (playback lag); Apple
        // immersive-environment expansion became impossible (it requires an active
        // AVPlayer); and a slow KS startup had no engine to fail over to, so the
        // watchdog dead-ended at 0:00 ("post-start watchdog failed engine=ksPlayer"
        // reproduced on a plain H.264 1080p TorBox stream).
        //
        // The original concern behind that rule still holds and is preserved
        // structurally rather than by engine restriction: TorBox `/dld/` CDN links
        // are token-scoped, and a second concurrent connection to the same link can
        // starve the token's single playback slot. Two mechanisms keep TorBox to
        // one real connection at a time:
        //   1. Failover opens engines SEQUENTIALLY. `PlayerView.preparePlayback`
        //      iterates `orderedEngines` one entry at a time and only builds the
        //      next engine after the previous one has failed and been torn down, so
        //      AVPlayer and KSPlayer never hold the token concurrently.
        //   2. `PlaybackStreamURLResolver` skips its Range-preflight probe for
        //      TorBox direct URLs (`TorBoxPlaybackPolicy.canBypassNetworkPreflight`),
        //      so choosing AVPlayer does not add the extra preflight connection that
        //      previously consumed the token's only slot.
        // MV-HEVC already returned its own order above.

        #if os(visionOS)
        // AVFoundation's Matroska (.mkv/.webm) support on visionOS is unofficial
        // and unreliable for HEVC / HDR / Dolby-Vision video: AVPlayer opens the
        // container and plays the AUDIO track, exposes a video track with a
        // non-zero presentationSize, but never presents a decoded video frame —
        // the user gets audio over a black screen. The readiness gate mistakes
        // the non-zero presentationSize for a successful start, so it never fails
        // over. Route these to KSPlayer (FFmpeg) first, which decodes MKV+HEVC
        // reliably. Debrid CDN URLs are extensionless, so the container/codec are
        // detected from stream.fileName (which carries e.g. "…h265-evelyn.mkv").
        // Deliberately narrow: H.264-in-MKV (which AVPlayer plays fine) and
        // HDR/DV in MP4/MOV (the native AVPlayer path) stay AVPlayer-first.
        if prefersCompatibilityEngineOnVisionOS(stream) {
            return [.ksPlayer, .avPlayer]
        }
        #endif

        // Hard FFmpeg-only containers bypass AVPlayer before the user strategy
        // is considered. On visionOS, Matroska/WebM are handled by the narrower
        // codec-aware rule above so confidently H.264 media keeps the native path.
        if requiresFFmpegContainer(stream) {
            return [.ksPlayer, .avPlayer]
        }

        switch strategy {
        case .compatibility:
            #if os(visionOS)
            // Keep AVPlayer first on visionOS for stability and power efficiency.
            // KSPlayer remains the fallback when AVPlayer cannot open the stream.
            return [.avPlayer, .ksPlayer]
            #else
            // Always KSPlayer first for maximum codec/container compatibility.
            return [.ksPlayer, .avPlayer]
            #endif
        case .performance:
            return [.avPlayer, .ksPlayer]
        case .adaptive:
            if shouldPreferNativePipeline(stream) {
                return [.avPlayer, .ksPlayer]
            }
            #if os(visionOS)
            return [.avPlayer, .ksPlayer]
            #else
            if streamNeedsCompatibilityDecodeAdaptive(stream) {
                return [.ksPlayer, .avPlayer]
            }
            return [.avPlayer, .ksPlayer]
            #endif
        }
    }

    #if os(visionOS)
    /// AVFoundation cannot reliably present HEVC / HDR / Dolby-Vision video muxed
    /// into a Matroska (.mkv/.webm) container on visionOS — it plays the audio
    /// track over a black screen and reports a non-zero presentationSize, so the
    /// readiness gate never fails over. Such streams must use KSPlayer (FFmpeg,
    /// confirmed decoding 4K HDR on device) first. Detection reads `stream.fileName`
    /// because debrid CDN URLs are extensionless; a filename HEVC token is OR-ed in
    /// so a mis-parsed `stream.codec` can't hide a true HEVC stream. Plain
    /// H.264 / SDR MKV (which AVPlayer plays correctly) is deliberately excluded so
    /// it keeps the native, power-efficient pipeline.
    private func prefersCompatibilityEngineOnVisionOS(_ stream: StreamInfo) -> Bool {
        let name = stream.fileName.lowercased()
        let fileExt = (name as NSString).pathExtension
        let isMatroska = ["mkv", "webm"].contains(fileExt)
        guard isMatroska else { return false }

        // AVFoundation reliably presents only H.264/AVC video from a Matroska
        // container on visionOS. HEVC, AV1, HDR/Dolby-Vision and codec-unknown
        // payloads open, play their audio track, but leave the video black — so
        // anything that isn't confidently H.264 must use KSPlayer (FFmpeg) first.
        // Keying on `codec != .h264` (rather than an HEVC/HDR allow-list) also
        // covers AV1 and metadata-poor (unknown-codec) MKV, which would otherwise
        // slip back onto the broken AVPlayer path. A filename HEVC/AV1 token still
        // forces KS in case stream.codec was mis-parsed from the release name.
        let hasNonH264VideoToken = name.contains("hevc")
            || name.contains("x265")
            || name.contains("h265")
            || name.contains("av1")
            || Self.highRiskNonH264Tokens.contains { name.contains($0) }
        // Frame-packed stereo (side-by-side / over-under) that is NOT native
        // MV-HEVC — isMvHevc already routed true MV-HEVC to AVPlayer-only before
        // this branch, so any stereo Matroska reaching here is a compatibility
        // case AVFoundation cannot present reliably.
        let isStereoMatroska = SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName) != .mono
        let hasHDR = stream.hdr != .sdr
        return hasHDR || stream.codec != .h264 || hasNonH264VideoToken || isStereoMatroska
    }
    #endif

    /// Non-H.264 video codecs AVFoundation cannot decode from a Matroska (or,
    /// off-visionOS, any) container. Detected from the release-name filename
    /// because debrid CDN URLs are extensionless and `StreamInfo.codec` can be
    /// mis-parsed as H.264 when metadata is absent.
    private static let highRiskNonH264Tokens = ["vc1", "vc-1", "xvid", "divx", "realvideo", "rmvb", "mpeg2", "wmv3"]

    #if !os(visionOS)
    private func streamNeedsCompatibilityDecodeAdaptive(_ stream: StreamInfo) -> Bool {
        let ext = (stream.fileName as NSString).pathExtension.lowercased()
        let compatibilityExtensions: Set<String> = ["wmv", "flv", "ts", "m2ts", "mpeg", "mpg"]
        if AVIContainerName.matches(extension: ext) || compatibilityExtensions.contains(ext) {
            return true
        }

        if stream.codec == .unknown {
            return true
        }

        let lower = stream.fileName.lowercased()
        return Self.highRiskNonH264Tokens.contains(where: { lower.contains($0) })
    }
    #endif

    /// Containers AVFoundation cannot demux — these must go to KSPlayer (FFmpeg)
    /// first. The release filename is authoritative because debrid CDN URLs are
    /// opaque delivery locations, not reliable media metadata.
    func requiresFFmpegContainer(_ stream: StreamInfo) -> Bool {
        #if os(visionOS)
        let ffmpegOnly: Set<String> = ["wmv", "flv", "ts", "m2ts", "ogm", "rmvb", "vob"]
        #else
        let ffmpegOnly: Set<String> = ["mkv", "webm", "wmv", "flv", "ts", "m2ts", "ogm", "rmvb", "vob"]
        #endif
        let nameExt = (stream.fileName as NSString).pathExtension.lowercased()
        return AVIContainerName.matches(extension: nameExt) || ffmpegOnly.contains(nameExt)
    }

    private func shouldPreferNativePipeline(_ stream: StreamInfo) -> Bool {
        if stream.hdr == .dolbyVision || stream.hdr == .hdr10Plus {
            return true
        }
        return isLikelySpatial(stream)
    }

    private func isLikelySpatial(_ stream: StreamInfo) -> Bool {
        SpatialVideoTitleDetector.stereoMode(fromTitle: stream.fileName) != .mono
    }

    /// VPStudio Player reads the second layer's configuration (`lhvC`) and the
    /// stereo view boxes from an MP4/MOV sample entry only. Debrid links are
    /// extensionless, so the container comes from the file name; no name
    /// (or an unknown one) is treated as not readable.
    private func multiviewContainerIsReadable(_ stream: StreamInfo) -> Bool {
        if stream.requiresVerifiedNative3D { return true }
        let ext = (stream.fileName as NSString).pathExtension.lowercased()
        return ["mov", "mp4", "m4v", "qt"].contains(ext)
    }

    private func isMvHevc(_ stream: StreamInfo) -> Bool {
        stream.requiresVerifiedNative3D || SpatialVideoTitleDetector.stereoMode(
            fromTitle: stream.fileName,
            codecHint: stream.codec.rawValue
        ) == .mvHevc
    }
}

struct PlayerStreamFailoverPlanner {
    static func nextStream(after current: StreamInfo, in queue: [StreamInfo]) -> StreamInfo? {
        guard let currentIndex = queue.firstIndex(where: { $0.id == current.id }) else {
            return nil
        }
        let nextIndex = currentIndex + 1
        guard queue.indices.contains(nextIndex) else {
            return nil
        }
        return queue[nextIndex]
    }
}
