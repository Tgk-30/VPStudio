import Foundation
import Libavcodec
import Libavformat
import Libavutil
import simd

/// Independent of eye packing. A 360° movie can be mono or packed in
/// either direction; a 2:1 frame on its own is not evidence of a sphere.
enum PictureProjection: String, CaseIterable, Sendable {
    case flat = "Flat", half = "180°", full = "360°", fisheye = "180° Fisheye"

    static func container(_ stream: UnsafeMutablePointer<AVStream>) -> Self? {
        guard let parameters = stream.pointee.codecpar,
              let side = av_packet_side_data_get(parameters.pointee.coded_side_data,
                  parameters.pointee.nb_coded_side_data, AV_PKT_DATA_SPHERICAL),
              side.pointee.size >= MemoryLayout<AVSphericalMapping>.size,
              let bytes = side.pointee.data else { return nil }
        let info = UnsafeRawPointer(bytes).loadUnaligned(as: AVSphericalMapping.self)
        return declared(info)
    }

    static func declared(_ info: AVSphericalMapping) -> Self? {
        switch info.projection {
        case AV_SPHERICAL_EQUIRECTANGULAR: return .full
        case AV_SPHERICAL_EQUIRECTANGULAR_TILE:
            // Only a centred hemisphere is a supported tile. Bounds are
            // fractions of the original sphere in unsigned 0.32 format.
            let quarter = UInt32.max / 4
            guard info.bound_top == 0, info.bound_bottom == 0,
                  info.bound_left > quarter - 65536, info.bound_left < quarter + 65536,
                  info.bound_right > quarter - 65536, info.bound_right < quarter + 65536 else { return nil }
            return .half
        default: return nil
        }
    }

    /// Only a fused format tag can select a dome without the viewer's
    /// confirmation. Numbers on their own are commonly titles or quality.
    static func hint(in name: String) -> (mode: Self, automatic: Bool)? {
        let tags = name.lowercased().split { !$0.isLetter && !$0.isNumber }
        let half = tags.contains { ["vr180", "180vr", "180sbs", "180ou", "180tb", "180lr"].contains($0) }
        let full = tags.contains { ["vr360", "360vr", "360sbs", "360ou", "360tb", "360lr"].contains($0) }
        if half && full { return nil }
        if tags.contains("fisheye180") || tags.contains("180fisheye") { return (.fisheye, true) }
        if tags.contains("fisheye") || tags.contains(["fish", "eye"]) { return (.fisheye, half) }
        if half { return (.half, true) }
        if full { return (.full, true) }

        let markers: Set<Substring> = ["vr", "sbs", "ou", "tb", "lr", "3d", "equirectangular"]
        for (a, b) in zip(tags, tags.dropFirst()) {
            let degrees = markers.contains(a) ? b : markers.contains(b) ? a : ""
            if degrees == "180" { return (.half, false) }
            if degrees == "360" { return (.full, false) }
        }
        if tags.contains(["half", "equirectangular"]) { return (.half, false) }
        if tags.contains("equirectangular") { return (.full, false) }
        return nil
    }

    /// Coordinates are top-left-origin fractions of *one eye*. The front
    /// meridian looks down −Z. Duplicate the 360° seam, never interpolate
    /// from the last column to the first across a face.
    func direction(_ point: SIMD2<Float>) -> SIMD3<Float> {
        let longitude = (point.x - 0.5) * (self == .full ? 2 : 1) * Float.pi
        let latitude = (0.5 - point.y) * Float.pi
        let horizontal = cos(latitude)
        return [sin(longitude) * horizontal, sin(latitude), -cos(longitude) * horizontal]
    }

    func textureCoordinate(_ point: SIMD2<Float>) -> SIMD2<Float> {
        guard self == .fisheye else { return [point.x, 1 - point.y] }
        let ray = direction(point)
        let xy = SIMD2(ray.x, ray.y)
        let length = simd_length(xy)
        guard length > 0.00001 else { return [0.5, 0.5] }
        let radius = atan2(length, -ray.z) / Float.pi
        return SIMD2(repeating: 0.5) + xy * (radius / length)
    }
}

#if os(visionOS)
struct PlayerPictureFormat: Equatable {
    /// The eye-layout choices, in the order Video Format lists them (J53).
    enum Eyes: String, CaseIterable {
        /// One eye's picture filling the screen. For a packed file the left
        /// eye alone, de-squeezed; for a flat file the picture as it is.
        case twoD = "2D"
        case sideBySide = "Side by Side", overUnder = "Over Under"
        /// The whole frame as it is: "Not 3D", for a file wrongly taken for
        /// 3D. Before J53 this was the "Mono" choice, with the same pixels.
        case mono = "Mono"

        /// What the viewer reads.
        var title: String { self == .mono ? "Not 3D" : rawValue }
        /// "Auto · …": a flat file was detected as an ordinary 2D picture.
        var detectedTitle: String { self == .mono ? "2D" : title }

        /// The stereo mode of a layout that is itself packed or not. `twoD`
        /// depends on the file: use `PlayerPictureFormat.stereoMode`.
        var mode: VPPlayerEngine.StereoMode {
            switch self {
            case .mono, .twoD: .mono
            case .sideBySide: .sideBySide
            case .overUnder: .overUnder
            }
        }

        var isPacked: Bool { self == .sideBySide || self == .overUnder }
    }

    let detected: PictureProjection
    let suggestion: PictureProjection?
    let detectedEyes: Eyes
    let rightEyeFirst: Bool
    private let fullResolutionPerEye: Bool
    let baseView: Bool
    var projectionChoice: PictureProjection?
    var eyeChoice: Eyes? {
        didSet { if let eyeChoice, eyeChoice.isPacked { lastPackedEyes = eyeChoice } }
    }
    /// The last packed layout chosen (by the viewer or the 3D guess), so 2D
    /// still knows where the left eye is after it replaced that choice.
    private(set) var lastPackedEyes: Eyes?

    var projection: PictureProjection { projectionChoice ?? detected }
    var eyes: Eyes { baseView ? .mono : (eyeChoice ?? detectedEyes) }

    /// How the file is packed, as far as known: the last packed choice, else
    /// what was detected; nil for a flat file.
    var packedEyes: Eyes? { lastPackedEyes ?? (detectedEyes.isPacked ? detectedEyes : nil) }

    /// The engine's stereo mode: 2D of a packed file still splits the frame.
    var stereoMode: VPPlayerEngine.StereoMode {
        guard !baseView else { return .mono }
        return eyes == .twoD ? (packedEyes?.mode ?? .mono) : eyes.mode
    }

    init(name: String, container: PictureProjection?, stereo: NativeStereoLayout?, baseView: Bool) {
        self.baseView = baseView
        fullResolutionPerEye = stereo?.fullResolutionPerEye == true
        let hint = PictureProjection.hint(in: name)
        detected = container ?? (hint?.automatic == true ? hint?.mode : nil) ?? .flat
        suggestion = container == nil && hint?.automatic == false ? hint?.mode : nil
        let hasProjectionHint = detected != .flat || suggestion != nil
        let tags = name.lowercased().split { !$0.isLetter && !$0.isNumber }
        let reversed = tags.contains("rl") || tags.contains("bt")
        rightEyeFirst = stereo?.rightEyeFirst ?? (hasProjectionHint && reversed)
        switch stereo?.mode ?? SpatialVideoTitleDetector.stereoMode(fromTitle: name) {
        case .sideBySide: detectedEyes = .sideBySide
        case .overUnder: detectedEyes = .overUnder
        default:
            if stereo == nil, hasProjectionHint,
               tags.contains(where: { ["sbs","lr","rl","180sbs","360sbs","180lr","360lr"].contains($0) }) {
                detectedEyes = .sideBySide
            } else if stereo == nil, hasProjectionHint,
                      tags.contains(where: { ["ou","tb","bt","tab","180ou","360ou","180tb","360tb"].contains($0) }) {
                detectedEyes = .overUnder
            } else {
                detectedEyes = .mono
            }
        }
    }

    func packing(name: String, frame: CGSize? = nil) -> StereoFramePacking? {
        guard !baseView else { return nil }
        // 2D of a packed file: that packing, showing one eye to both eyes.
        let layout = eyes == .twoD ? packedEyes : eyes
        guard let layout, var packing = StereoFramePacking(mode: layout.mode, title: name) else { return nil }
        packing.singleEye = eyes == .twoD
        // A full SBS hemisphere is 2:1, which would look like squeezed
        // widescreen material to the flat-movie preview heuristic.
        if projection == .half || projection == .fisheye,
           packing.isHalf == nil, let frame, frame.width > 0, frame.height > 0 {
            let ratio = frame.width / frame.height
            packing.isHalf = packing.arrangement == .sideBySide ? ratio < 1.5 : ratio > 0.75
        }
        if layout == detectedEyes && fullResolutionPerEye { packing.isHalf = false }
        packing.rightEyeFirst = layout == detectedEyes && rightEyeFirst
        return packing
    }
}
#endif
