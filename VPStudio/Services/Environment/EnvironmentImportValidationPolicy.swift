import Foundation

/// Pure policy describing which files VPStudio accepts as importable immersive
/// environments, and how each extension routes (HDRI skybox vs. RealityKit model).
///
/// No I/O, no RealityKit — just classification + thresholds. `EnvironmentCatalogManager`
/// routes its `validateExtension` / `immersiveSpaceID` / `hdriExtensions` decisions
/// through here so the accepted-format list lives in one place.
enum EnvironmentImportValidationPolicy {

    /// How an accepted file is treated by the environment pipeline.
    enum Classification: Equatable, Sendable {
        /// 360° equirectangular skybox (HDR/EXR high-dynamic-range, or PNG/JPG LDR).
        /// Routes to the `hdriSkybox` immersive space.
        case hdri(isHDR: Bool)
        /// RealityKit model/scene (.usdz / .reality). Routes to `customEnvironment`.
        case model
        /// Not an importable environment file.
        case unsupported
    }

    /// High-dynamic-range panorama formats.
    static let hdrPanoramaExtensions: Set<String> = ["hdr", "exr"]

    /// Low-dynamic-range equirectangular image formats accepted as skyboxes.
    static let ldrPanoramaExtensions: Set<String> = ["png", "jpg", "jpeg"]

    /// RealityKit model/scene formats.
    static let modelExtensions: Set<String> = ["usdz", "reality"]

    /// Stable order for picker filters and reader-facing copy.
    static let supportedExtensionOrder = ["hdr", "exr", "png", "jpg", "jpeg", "usdz", "reality"]

    /// All extensions that route to the HDRI skybox space (HDR + LDR panoramas).
    static let hdriExtensions: Set<String> = hdrPanoramaExtensions.union(ldrPanoramaExtensions)

    /// Every accepted extension.
    static let supportedExtensions: Set<String> = Set(supportedExtensionOrder)

    /// Stable, reader-facing list for errors, prompts, and tests.
    static let supportedExtensionDisplayList = ".hdr, .exr, .png, .jpg, .jpeg, .usdz, or .reality"

    /// Hard cap on imported environment file size (bytes). Decoded panorama work
    /// is governed separately below; this disk-oriented cap primarily leaves room
    /// for sizeable, valid USDZ/Reality scenes while rejecting accidental huge files.
    static let maxFileSizeBytes: Int = 512 * 1024 * 1024

    /// Equirectangular 360° panoramas should be approximately 2:1. Keep a little
    /// tolerance for encoder rounding/cropping, but reject regular photos that
    /// would visibly stretch across the immersive skybox.
    static let panoramaAspectRatioRange: ClosedRange<Double> = 1.75...2.25

    /// Minimum decoded panorama dimensions for immersive use. Smaller images can
    /// pass format validation but look visibly pixelated when wrapped around the
    /// viewer in a skybox.
    static let minimumPanoramaWidth = 2_048
    static let minimumPanoramaHeight = 1_024

    /// Lowercases and trims a raw extension (handles leading dots and whitespace).
    static func normalizedExtension(for raw: String) -> String {
        var ext = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while ext.hasPrefix(".") {
            ext.removeFirst()
        }
        return ext
    }

    /// Whether an extension (any case) is an importable environment format.
    static func isSupportedExtension(_ raw: String) -> Bool {
        supportedExtensions.contains(normalizedExtension(for: raw))
    }

    /// Classifies an extension into hdri / model / unsupported.
    static func classify(extension raw: String) -> Classification {
        let ext = normalizedExtension(for: raw)
        if hdrPanoramaExtensions.contains(ext) {
            return .hdri(isHDR: true)
        }
        if ldrPanoramaExtensions.contains(ext) {
            return .hdri(isHDR: false)
        }
        if modelExtensions.contains(ext) {
            return .model
        }
        return .unsupported
    }

    /// Whether an extension routes to the `hdriSkybox` immersive space.
    static func routesToHDRISkybox(extension raw: String) -> Bool {
        if case .hdri = classify(extension: raw) { return true }
        return false
    }

    /// Whether a file of the given byte size is within the import cap. Sizes <= 0 are
    /// treated as acceptable (size unknown / validated elsewhere).
    static func isWithinSizeLimit(_ byteCount: Int) -> Bool {
        guard byteCount > 0 else { return true }
        return byteCount <= maxFileSizeBytes
    }

    /// Whether decoded image dimensions look like a usable equirectangular panorama.
    static func hasPanoramaAspectRatio(width: Int, height: Int) -> Bool {
        guard width > 0, height > 0 else { return false }
        let ratio = Double(width) / Double(height)
        return panoramaAspectRatioRange.contains(ratio)
    }

    /// Whether decoded image dimensions are both equirectangular and high enough
    /// resolution for a presentable immersive environment.
    static func hasUsablePanoramaDimensions(width: Int, height: Int) -> Bool {
        hasPanoramaAspectRatio(width: width, height: height)
            && width >= minimumPanoramaWidth
            && height >= minimumPanoramaHeight
    }
}

/// Resource limits shared by import validation, immersive decoding, and card
/// previews. The limits are expressed in decoded work rather than compressed
/// file bytes so a compact, high-bit-depth image cannot expand into an
/// effectively unbounded CPU/GPU allocation.
enum EnvironmentPanoramaResourcePolicy {
    /// HDR/EXR images may decode to four 32-bit floating-point channels. A 4K
    /// equirectangular image therefore has a conservative 128 MiB upper bound.
    static let maximumHDRSourceDimension = 4_096
    static let maximumHDRSourcePixelCount = 4_096 * 2_048

    /// LDR decodes are forced to non-float output, allowing an 8K panorama under
    /// the same 128 MiB decoded-image ceiling.
    static let maximumLDRSourceDimension = 8_192
    static let maximumLDRSourcePixelCount = 8_192 * 4_096

    static let maximumDecodedByteCount = 128 * 1_024 * 1_024

    /// Image-based lighting does not need the sky texture's full angular
    /// resolution. Keeping it at 1K prevents a second full-size GPU resource.
    static let maximumIBLDimension = 1_024
    static let maximumIBLDecodedByteCount = 16 * 1_024 * 1_024

    /// Browse-time previews are always non-float and must remain small even when
    /// ImageIO has to inspect the complete source to produce the thumbnail.
    static let maximumPreviewSourceDimension = maximumHDRSourceDimension
    static let maximumPreviewSourcePixelCount = maximumHDRSourcePixelCount
    static let maximumPreviewDimension = 512
    static let maximumPreviewDecodedByteCount = 4 * 1_024 * 1_024

    static func maximumImmersiveDimension(isHDR: Bool) -> Int {
        isHDR ? maximumHDRSourceDimension : maximumLDRSourceDimension
    }

    static func permitsPanoramaSource(width: Int, height: Int, isHDR: Bool) -> Bool {
        let maximumDimension = maximumImmersiveDimension(isHDR: isHDR)
        let maximumPixelCount = isHDR
            ? maximumHDRSourcePixelCount
            : maximumLDRSourcePixelCount
        return permitsDimensions(
            width: width,
            height: height,
            maximumDimension: maximumDimension,
            maximumPixelCount: maximumPixelCount
        )
    }

    static func permitsPreviewSource(width: Int, height: Int) -> Bool {
        permitsDimensions(
            width: width,
            height: height,
            maximumDimension: maximumPreviewSourceDimension,
            maximumPixelCount: maximumPreviewSourcePixelCount
        )
    }

    static func permitsDecodedImage(
        width: Int,
        height: Int,
        bytesPerRow: Int,
        maximumDimension: Int,
        maximumByteCount: Int
    ) -> Bool {
        guard width > 0,
              height > 0,
              bytesPerRow > 0,
              maximumDimension > 0,
              maximumByteCount > 0,
              width <= maximumDimension,
              height <= maximumDimension,
              bytesPerRow <= maximumByteCount / height else {
            return false
        }
        return bytesPerRow * height <= maximumByteCount
    }

    private static func permitsDimensions(
        width: Int,
        height: Int,
        maximumDimension: Int,
        maximumPixelCount: Int
    ) -> Bool {
        guard width > 0,
              height > 0,
              width <= maximumDimension,
              height <= maximumDimension,
              width <= maximumPixelCount / height else {
            return false
        }
        return width * height <= maximumPixelCount
    }
}
