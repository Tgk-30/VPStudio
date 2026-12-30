#if os(visionOS)
import CoreMedia
import CoreVideo

/// How a frame-packed 3D picture holds its two eye views, and the tags that
/// make visionOS present it in stereo. Decoders give us one ordinary picture
/// with both eyes in it; tagging each frame's format description with the
/// packing lets RealityKit (`VideoMaterial`, `VideoPlayerComponent`) split it
/// into a left and a right view, the way AVPlayer's APMP path does.
struct StereoFramePacking: Equatable, Hashable, Sendable {
    enum Arrangement: Equatable, Hashable, Sendable { case sideBySide, overUnder }

    let arrangement: Arrangement
    /// Whether each eye was squeezed to half the frame (Half-SBS / Half-OU),
    /// or nil to judge from the frame shape.
    var isHalf: Bool?
    /// The file stores the right eye's view first (left or top half).
    var rightEyeFirst = false
    /// 2D of a packed file (J53): the left eye's view is shown to both eyes,
    /// so the screen shows one whole picture at the film's shape.
    var singleEye = false

    init(_ arrangement: Arrangement, isHalf: Bool? = nil, rightEyeFirst: Bool = false) {
        self.arrangement = arrangement
        self.isHalf = isHalf
        self.rightEyeFirst = rightEyeFirst
    }

    init?(mode: VPPlayerEngine.StereoMode, title: String? = nil) {
        switch mode {
        case .sideBySide: self.init(.sideBySide, isHalf: title.flatMap(Self.halfHint))
        case .overUnder: self.init(.overUnder, isHalf: title.flatMap(Self.halfHint))
        default: return nil
        }
    }

    var apmpMode: APMPInjector.Mode { arrangement == .sideBySide ? .sideBySide : .overUnder }

    /// Release names say "Half-SBS"/"HSBS"/"H-OU" or "Full-SBS"/"FSBS"/"Full-OU".
    static func halfHint(_ title: String) -> Bool? {
        // Whole words only: "English-SBS" must not read as "h-sbs".
        let words = title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        func says(_ phrase: [String]) -> Bool {
            guard words.count >= phrase.count else { return false }
            return (0...(words.count - phrase.count)).contains { Array(words[$0..<$0 + phrase.count]) == phrase }
        }
        let half = [["hsbs"], ["hou"], ["htab"], ["half", "sbs"], ["half", "ou"], ["half", "tab"], ["h", "sbs"], ["h", "ou"]]
        let full = [["fsbs"], ["fou"], ["full", "sbs"], ["full", "ou"], ["full", "tab"], ["f", "sbs"], ["f", "ou"]]
        if half.contains(where: says) { return true }
        if full.contains(where: says) { return false }
        return nil
    }

    /// Whether a frame of this size holds squeezed (half) eye views. Full
    /// side-by-side frames are very wide (3840×1080 is 3.6:1) and full
    /// over-under frames are near square or taller (1920×2160); a half-packed
    /// frame keeps an ordinary movie shape.
    ///
    /// `pixelAspect` is the one already applied to `width` and `height`. A
    /// flag that stretches the packed axis (2:1 for side by side, 1:2 for
    /// over-under) has restored each eye already: the eyes are then not
    /// squeezed, whatever the name says, and the packed axis is halved.
    func eyesAreSqueezed(width: Int, height: Int, pixelAspect: Double = 1) -> Bool {
        if pixelAspect.isFinite, pixelAspect > 0 {
            switch arrangement {
            case .sideBySide where pixelAspect >= 1.5: return false
            case .overUnder where pixelAspect <= 1 / 1.5: return false
            default: break
            }
        }
        if let isHalf { return isHalf }
        guard width > 0, height > 0 else { return true }
        let ratio = Double(width) / Double(height)
        switch arrangement {
        case .sideBySide: return ratio < 3.0
        case .overUnder: return ratio > 1.25
        }
    }

    /// The width and height of one eye's picture as it should be displayed.
    /// `width` and `height` are the packed frame's display size, after
    /// `pixelAspect`.
    func eyeDisplaySize(width: Int, height: Int, pixelAspect: Double = 1) -> CGSize {
        let squeezed = eyesAreSqueezed(width: width, height: height, pixelAspect: pixelAspect)
        switch arrangement {
        case .sideBySide: return CGSize(width: squeezed ? width : width / 2, height: height)
        case .overUnder: return CGSize(width: width, height: squeezed ? height : height / 2)
        }
    }

    /// The buffer's own attachments plus the APMP stereo keys. The pixel
    /// aspect is deliberately left as the buffer has it: CoreMedia refuses a
    /// sample whose description disagrees with its image buffer on keys they
    /// share, so squeezed eyes are restored by sizing the screen instead
    /// (`eyeDisplaySize`, `StereoVideoSurface.scale`).
    func extensions(propagating source: [String: Any] = [:], width: Int = 0, height: Int = 0) -> [String: Any] {
        var extensions = source
        // This belongs to one sample, never the reusable format description.
        extensions.removeValue(forKey: kCMSampleAttachmentKey_HDR10PlusPerFrameData as String)
        extensions.merge(APMPInjector.stereoMetadataExtensions(for: apmpMode)) { _, stereo in stereo }
        return extensions
    }

    /// A format description for `pixelBuffer` carrying the stereo tags, with
    /// the buffer's own colour and HDR attachments preserved.
    func formatDescription(for pixelBuffer: CVPixelBuffer) -> CMVideoFormatDescription? {
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let source = CVBufferCopyAttachments(pixelBuffer, .shouldPropagate) as? [String: Any] ?? [:]
        var description: CMVideoFormatDescription?
        guard width > 0, height > 0, CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, codecType: CVPixelBufferGetPixelFormatType(pixelBuffer),
            width: Int32(width), height: Int32(height),
            extensions: extensions(propagating: source, width: width, height: height) as CFDictionary,
            formatDescriptionOut: &description) == noErr else { return nil }
        return description
    }

    /// Reads the packing a format description was tagged with, if any.
    static func tagged(in description: CMFormatDescription) -> Arrangement? {
        let extensions = CMFormatDescriptionGetExtensions(description) as? [String: Any] ?? [:]
        let kind = extensions[kCMFormatDescriptionExtension_ViewPackingKind as String] as? String
        if kind == kCMFormatDescriptionViewPackingKind_SideBySide as String { return .sideBySide }
        if kind == kCMFormatDescriptionViewPackingKind_OverUnder as String { return .overUnder }
        return nil
    }
}
#endif
