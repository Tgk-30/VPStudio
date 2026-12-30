import AVFoundation
import CoreMedia
import Foundation

enum AssetSpatialVideoFormat: Equatable, Sendable {
    enum Projection: Equatable, Sendable {
        case halfEquirectangular, equirectangular, parametric, appleImmersive

        var label: String {
            switch self {
            case .halfEquirectangular: "180° Video"
            case .equirectangular: "360° Video"
            case .parametric: "Projected Video"
            case .appleImmersive: "Apple Immersive Video"
            }
        }
    }

    case projected(Projection)
    case multiviewHEVC
    case sideBySide
    case overUnder
}

enum SpatialVideoTitleDetector {
    /// Infers the stereo/spatial mode from a media title or filename.
    static func stereoMode(fromTitle title: String) -> VPPlayerEngine.StereoMode {
        stereoMode(fromTitle: title, codecHint: nil)
    }

    /// Infers stereo/spatial mode using title/filename and optional codec metadata.
    /// A valid MV-HEVC codec hint always takes priority over title heuristics.
    static func stereoMode(fromTitle title: String, codecHint: String?) -> VPPlayerEngine.StereoMode {
        let lower = title.lowercased()

        if codecIndicatesMvHevc(codecHint) {
            return .mvHevc
        }

        let words = lower.split { !$0.isLetter && !$0.isNumber }
        let explicit3D = words.contains("3d")
        // A dotted or bracketed tag is a format. A hyphen can instead
        // introduce a release group (x264-SBS) or language (English-SBS).
        func hasFormat(_ tag: Substring) -> Bool {
            words.indices.contains { index in
                let word = words[index]
                guard word == tag else { return false }
                if explicit3D || word.startIndex == lower.startIndex
                    || lower[lower.index(before: word.startIndex)] != "-" { return true }
                return index > 0 && ["h", "half", "f", "full"].contains(words[index - 1])
            }
        }
        if hasFormat("sbs") || words.contains("hsbs") || words.contains("fsbs")
            || words.contains("sidebyside") || words.contains(["side", "by", "side"]) {
            return .sideBySide
        }
        if hasFormat("ou") || hasFormat("tab") || words.contains("hou") || words.contains("fou")
            || words.contains("htab") || words.contains("ftab") || words.contains(["over", "under"]) {
            return .overUnder
        }

        // Apple MV-HEVC / visionOS spatial video. "Spatial" alone is not
        // sufficient: ordinary releases routinely contain "Spatial Audio" and
        // routing those as MV-HEVC forces an AVPlayer-only black-screen path for
        // MKV/WebM files. Ambiguous spatial media stays mono until the asset-level
        // format-description detector can confirm both eye views.
        if lower.contains("mv-hevc")
            || lower.contains("mvhevc")
            || lower.contains("multi-view hevc")
            || lower.contains("multiview hevc")
            || lower.contains("spatial.video")
            || lower.contains("spatial-video")
            || lower.contains("spatial video") {
            return .mvHevc
        }

        // 180° VR
        if lower.containsStandaloneToken("180"),
           lower.contains("vr") || lower.containsStandaloneToken("3d") {
            return .sphere180
        }

        // 360° VR
        if is360VideoTitle(lower) {
            return .sphere360
        }

        return .mono
    }

    private static func codecIndicatesMvHevc(_ codecHint: String?) -> Bool {
        guard let normalizedCodec = codecHint?.lowercased().replacingOccurrences(of: "_", with: "-") else {
            return false
        }
        let compacted = normalizedCodec.replacingOccurrences(of: "-", with: "")
        return compacted.contains("mv") && compacted.contains("hevc")
    }

    private static func is360VideoTitle(_ loweredTitle: String) -> Bool {
        if loweredTitle.contains("360vr")
            || loweredTitle.contains("360 video")
            || loweredTitle.contains("360-video")
            || loweredTitle.contains("360°") {
            return true
        }

        guard loweredTitle.containsStandaloneToken("360") else { return false }
        return !loweredTitle.containsStandaloneToken("360p")
    }

    static func detectAssetFormat(from asset: AVAsset) async -> AssetSpatialVideoFormat? {
        try? await loadAssetFormat(from: asset)
    }

    static func loadAssetFormat(from asset: AVAsset) async throws -> AssetSpatialVideoFormat? {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        try Task.checkCancellation()
        let descriptions = try await track.load(.formatDescriptions)
        try Task.checkCancellation()
        return descriptions.lazy.compactMap(assetFormat(from:)).first
    }

    static func detectMVHEVC(from asset: AVAsset) async -> Bool {
        await detectAssetFormat(from: asset) == .multiviewHEVC
    }

    static func assetFormat(from description: CMFormatDescription) -> AssetSpatialVideoFormat? {
        guard CMFormatDescriptionGetMediaType(description) == kCMMediaType_Video else { return nil }
        let projection = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_ProjectionKind) as? String
        if projection == (kCMFormatDescriptionProjectionKind_HalfEquirectangular as String) {
            return .projected(.halfEquirectangular)
        }
        if projection == (kCMFormatDescriptionProjectionKind_Equirectangular as String) {
            return .projected(.equirectangular)
        }
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, visionOS 26.0, *) {
            if projection == (kCMFormatDescriptionProjectionKind_ParametricImmersive as String) {
                return .projected(.parametric)
            }
            if projection == (kCMFormatDescriptionProjectionKind_AppleImmersiveVideo as String) {
                return .projected(.appleImmersive)
            }
        }
        // Unknown projections aren't flat stereo, and two eye flags can
        // describe a single packed image rather than two HEVC layers.
        guard projection == nil || projection == (kCMFormatDescriptionProjectionKind_Rectilinear as String) else { return nil }
        if let packing = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_ViewPackingKind) {
            let name = packing as? String
            if name == (kCMFormatDescriptionViewPackingKind_SideBySide as String) { return .sideBySide }
            if name == (kCMFormatDescriptionViewPackingKind_OverUnder as String) { return .overUnder }
            return nil
        }
        guard CMFormatDescriptionGetMediaSubType(description) == kCMVideoCodecType_HEVC,
              CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_HasLeftStereoEyeView) as? Bool == true,
              CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_HasRightStereoEyeView) as? Bool == true else { return nil }
        return .multiviewHEVC
    }
}
