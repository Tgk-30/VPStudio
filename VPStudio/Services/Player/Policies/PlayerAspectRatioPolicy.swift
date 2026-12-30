import AVFoundation
import CoreGraphics
import Foundation

// MARK: - Aspect Ratio Selection

/// User-selectable aspect ratio presets for the player window.
///
/// - ``auto``: Locks the window to the video's native aspect ratio (detected
///   from the video track). Falls back to 16:9 until the ratio is detected.
/// - Fixed presets (``sixteenByNine``, ``twentyOneByNine``, ``fourByThree``):
///   Lock the window to the specified ratio.
/// - ``freeform``: Unlocks the window aspect ratio completely. The user can
///   drag the window to any shape.
///
/// Every current preset preserves the complete decoded frame with
/// `.resizeAspect`. A future crop/fill option must be explicit rather than
/// changing the meaning of Auto or one of the window-ratio presets.
enum AspectRatioSelection: String, CaseIterable, Sendable, Identifiable {
    case auto = "Auto (Native)"
    case sixteenByNine = "16:9"
    case twentyOneByNine = "21:9"
    case fourByThree = "4:3"
    case freeform = "Freeform"

    var id: String { rawValue }

    /// Human-readable label for display in menus.
    var label: String { rawValue }

    /// SF Symbol icon for each selection.
    var icon: String {
        switch self {
        case .auto: return "rectangle.arrowtriangle.2.inward"
        case .sixteenByNine: return "rectangle"
        case .twentyOneByNine: return "aspectratio"
        case .fourByThree: return "rectangle.portrait"
        case .freeform: return "rectangle.dashed"
        }
    }

    /// Whether this selection locks the window to a fixed aspect ratio.
    /// Only ``freeform`` allows arbitrary window shapes.
    var locksWindowRatio: Bool {
        self != .freeform
    }

    /// Parses QA/runtime override values (case-insensitive), supporting both
    /// human labels and compact tokens.
    init?(qaValue: String) {
        let normalized = qaValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalized {
        case "auto", "native", "auto-native", "auto (native)":
            self = .auto
        case "16:9", "16x9", "sixteenbynine", "widescreen":
            self = .sixteenByNine
        case "21:9", "21x9", "twentyonebynine", "cinemascope":
            self = .twentyOneByNine
        case "4:3", "4x3", "fourbythree", "classic":
            self = .fourByThree
        case "freeform", "freeflow", "unlocked", "unlock":
            self = .freeform
        default:
            return nil
        }
    }
}

// MARK: - Aspect Ratio Policy

/// Pure, testable logic for resolving aspect ratio values from user selection
/// and detected video dimensions.
enum PlayerAspectRatioPolicy {

    /// The canonical 16:9 fallback used when no video dimensions are detected.
    static let defaultRatio: CGFloat = 16.0 / 9.0

    /// Bounds for a usable window aspect ratio (width / height). A detected ratio
    /// outside this range — or a non-finite one — would produce a degenerate
    /// window geometry (e.g. a near-zero or near-infinite height when the ratio
    /// drives an explicit `GeometryPreferences` size), so it is rejected in favor
    /// of ``defaultRatio``. `0.2` covers extreme portrait content; `5.0` covers
    /// wider-than-CinemaScope ultra-wide without allowing pathological values.
    static let minimumRatio: CGFloat = 0.2
    static let maximumRatio: CGFloat = 5.0

    /// Whether a raw ratio is finite and within the usable window bounds.
    static func isUsableRatio(_ ratio: CGFloat) -> Bool {
        ratio.isFinite && ratio >= minimumRatio && ratio <= maximumRatio
    }

    /// Auto and Free Resize share the same usable area. In particular, switching
    /// a 640 × 360 window back to Auto must not force a 400-point minimum height.
    static func windowBounds(for ratio: CGFloat) -> (minimum: CGSize, maximum: CGSize) {
        let aspect = isUsableRatio(ratio) ? ratio : defaultRatio
        let low = PlayerCinematicChromePolicy.appleEnvironmentWindowMinimumSize
        let high = PlayerCinematicChromePolicy.appleEnvironmentWindowMaximumSize
        return (
            CGSize(width: max(low.width, low.height * aspect), height: max(low.height, low.width / aspect)),
            CGSize(width: min(high.width, high.height * aspect), height: min(high.height, high.width / aspect))
        )
    }

    /// Keep the viewer's width whenever the complete picture fits at that width.
    static func fittedWindow(width: CGFloat, ratio: CGFloat) -> CGSize {
        let aspect = isUsableRatio(ratio) ? ratio : defaultRatio
        let preferred = width.isFinite && width > 0 ? width : 1400
        let bounds = windowBounds(for: aspect)
        if preferred <= bounds.minimum.width { return bounds.minimum }
        if preferred >= bounds.maximum.width { return bounds.maximum }
        return CGSize(width: preferred, height: preferred / aspect)
    }

    /// KSPlayer's display layer uses the clean aperture and pixel spacing.
    /// Its Metal path instead scales the coded height by the reciprocal spacing.
    static func frameSize(image: CVPixelBuffer?, pixels: CGSize, pixelAspect: @autoclosure () -> CGSize) -> CGSize? {
        if let image { return CVImageBufferGetDisplaySize(image) }
        guard let spacing = ratio(from: pixelAspect()), spacing > 0 else { return nil }
        return CGSize(width: pixels.width, height: pixels.height / spacing)
    }

    /// Track metadata can seed the window, never reset a known picture during
    /// a seek, buffer flush, or adaptive rendition change.
    static func presentationChange(
        _ displayed: CGSize?, previous: CGFloat?, trackSize: @autoclosure () -> CGSize? = nil
    ) -> (size: CGSize, ratio: CGFloat)? {
        if let displayed, let value = changedPresentationRatio(displayed, previous: previous) {
            return (displayed, value)
        }
        guard previous == nil, let track = trackSize(),
              let value = changedPresentationRatio(track, previous: nil) else { return nil }
        return (track, value)
    }

    static func changedPresentationRatio(_ size: CGSize, previous: CGFloat?) -> CGFloat? {
        guard let value = ratio(from: size), isUsableRatio(value) else { return nil }
        // Ignore pixel rounding and adaptive bitrate changes with the same shape.
        if let previous, abs(value - previous) <= previous * 0.003 { return nil }
        return value
    }

    /// Resolves a concrete aspect ratio (width / height) for the given selection.
    ///
    /// - Parameters:
    ///   - selection: The user's chosen aspect ratio preset.
    ///   - detectedRatio: The native video aspect ratio detected from the player,
    ///     expressed as width / height. Pass `nil` if not yet detected.
    /// - Returns: A positive `CGFloat` when the window should be locked to
    ///   that ratio, or `nil` when the window aspect ratio should be unlocked
    ///   (freeform mode).
    static func resolvedRatio(
        for selection: AspectRatioSelection,
        detectedRatio: CGFloat?
    ) -> CGFloat? {
        switch selection {
        case .auto:
            // Only trust a detected ratio that is finite and within usable
            // window bounds; an extreme or non-finite value falls back to the
            // default so the window never locks to a degenerate shape.
            if let detectedRatio, isUsableRatio(detectedRatio) {
                return detectedRatio
            }
            return defaultRatio
        case .sixteenByNine:
            return 16.0 / 9.0
        case .twentyOneByNine:
            return 21.0 / 9.0
        case .fourByThree:
            return 4.0 / 3.0
        case .freeform:
            return nil
        }
    }

    /// Returns the appropriate `AVLayerVideoGravity` for the given selection.
    ///
    /// All current selections use `.resizeAspect` so the complete decoded
    /// frame remains visible. `.resizeAspectFill` is reserved for a future
    /// explicitly named crop/fill selection; none of the current window-ratio
    /// presets imply cropping.
    static func videoGravity(for selection: AspectRatioSelection) -> AVLayerVideoGravity {
        .resizeAspect
    }

    /// Converts a `CGSize` (video track natural size) into a width/height ratio.
    /// Returns `nil` if the size is zero or degenerate.
    static func ratio(from size: CGSize) -> CGFloat? {
        guard size.width > 0, size.height > 0 else { return nil }
        let ratio = size.width / size.height
        // Reject a non-finite result (e.g. an infinite dimension slipping
        // through the positive-width/height guard) so it can never be stored as
        // the detected video ratio and drive a degenerate window geometry.
        guard ratio.isFinite else { return nil }
        return ratio
    }

    /// Produces an `NSSize`-compatible (width, height) pair suitable for
    /// `NSWindow.contentAspectRatio`. The pair preserves the ratio at a
    /// convenient integer scale. Returns `nil` when the ratio is `nil`
    /// (freeform mode), meaning the window aspect ratio should be unlocked.
    static func windowAspectSize(for ratio: CGFloat?) -> (width: CGFloat, height: CGFloat)? {
        guard let ratio else { return nil }
        // Use a denominator of 9 as the base to get clean integer values
        // for common ratios (16:9, 21:9, etc.)
        let height: CGFloat = 9
        let width = ratio * height
        return (width: width, height: height)
    }

    /// Whether a window-geometry update should be requested *now* for an engine's
    /// callback path (notably KSPlayer, whose state callbacks are weaker than
    /// AVPlayer's periodic observer).
    ///
    /// A geometry request needs two things to be useful: a usable, finite,
    /// positive detected ratio, and a live window scene to apply it to. When
    /// either is missing the caller should defer (and schedule a bounded retry)
    /// rather than fire a request that would be ignored or resize to a degenerate
    /// shape.
    ///
    /// - Parameters:
    ///   - detectedRatio: The native video ratio (width / height) detected so
    ///     far, or `nil` if not yet known.
    ///   - sceneAvailable: Whether a window scene has been captured and can
    ///     receive a geometry update.
    static func shouldRequestGeometry(
        detectedRatio: CGFloat?,
        sceneAvailable: Bool
    ) -> Bool {
        guard sceneAvailable else { return false }
        guard let detectedRatio, detectedRatio.isFinite, detectedRatio > 0 else { return false }
        return true
    }
}

#if os(visionOS)
extension PlayerAspectRatioPolicy {
    /// One eye's display size of a frame-packed 3D picture (the packed frame's
    /// display size otherwise). Moved from PlayerView.stereoShaped, which forwards here.
    static func stereoShaped(_ size: CGSize?, packing: StereoFramePacking?, pixelAspect: Double = 1) -> CGSize? {
        guard let size, size.width > 0, size.height > 0, let packing else { return size }
        return packing.eyeDisplaySize(width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                                      pixelAspect: pixelAspect)
    }
}
#endif
