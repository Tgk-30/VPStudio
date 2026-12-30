import Accelerate
import CoreMedia
import CoreVideo
import Foundation

struct PlayerPictureLevels: Equatable, Sendable {
    var brightness = 0.0
    var contrast = 1.0
    var saturation = 1.0

    var isNeutral: Bool { self == Self() }
    var isValid: Bool {
        (-0.3...0.3).contains(brightness) && (0.5...1.5).contains(contrast) && (0...2).contains(saturation)
    }
}

/// A snapshot per slider change. The two chroma components use the same
/// curve, so interleaved CbCr can be transformed as one byte plane.
struct PlayerSDRTransform: Sendable {
    private let format: OSType
    private let luma: [UInt8]
    private let chroma: [UInt8]
    private let matrix: [Int16]
    private let bias: [Int32]

    static func explicitSDR(_ buffer: CVPixelBuffer) -> Bool {
        guard let transfer = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String,
              [kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_sRGB,
               kCVImageBufferTransferFunction_SMPTE_240M_1995].contains(where: { $0 as String == transfer }),
              !CVBufferHasAttachment(buffer, kCVImageBufferMasteringDisplayColorVolumeKey),
              !CVBufferHasAttachment(buffer, kCVImageBufferContentLightLevelInfoKey),
              !CVBufferHasAttachment(buffer, kCMSampleAttachmentKey_HDR10PlusPerFrameData) else { return false }
        return true
    }

    init?(_ levels: PlayerPictureLevels, format: OSType) {
        guard levels.isValid, !levels.isNeutral,
              [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
               kCVPixelFormatType_32BGRA].contains(format) else { return nil }
        self.format = format
        let limited = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let black = limited ? 16.0 : 0
        let white = limited ? 235.0 : 255
        let mid = (white + black) / 2
        luma = (0...255).map { code in
            let value = (Double(code) - mid) * levels.contrast + mid + levels.brightness * (white - black)
            return UInt8(max(black, min(white, value.rounded())))
        }
        chroma = (0...255).map { code in
            let value = 128 + Double(code - 128) * levels.contrast * levels.saturation
            return UInt8(max(black, min(limited ? 240 : 255, value.rounded())))
        }

        // vImage multiplies each BGRA pixel as a row vector. Keep alpha exact.
        let weights = [0.0722, 0.7152, 0.2126]
        var values = [Int16](repeating: 0, count: 16)
        for input in 0..<3 {
            for output in 0..<3 {
                let grey = weights[input] * (1 - levels.saturation)
                let mix = grey + (input == output ? levels.saturation : 0)
                values[input * 4 + output] = Int16((mix * levels.contrast * 4096).rounded())
            }
        }
        values[15] = 4096
        matrix = values
        let offset = 255 * (levels.brightness + 0.5 * (1 - levels.contrast))
        bias = Array(repeating: Int32((4096 * offset).rounded()) + 2048, count: 3) + [2048]
    }

    /// Neither a decoder-owned surface nor a partial write is published.
    func render(_ source: CVPixelBuffer, into output: CVPixelBuffer) -> Bool {
        guard source !== output, Self.explicitSDR(source),
              CVPixelBufferGetPixelFormatType(source) == format, CVPixelBufferGetPixelFormatType(output) == format,
              CVPixelBufferGetWidth(source) == CVPixelBufferGetWidth(output),
              CVPixelBufferGetHeight(source) == CVPixelBufferGetHeight(output),
              CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(output, []) }

        if format == kCVPixelFormatType_32BGRA {
            guard var src = Self.plane(source, index: nil), var dst = Self.plane(output, index: nil) else { return false }
            return vImageMatrixMultiply_ARGB8888(&src, &dst, matrix, 4096, nil, bias, 0) == kvImageNoError
        }
        for plane in 0...1 {
            guard var src = Self.plane(source, index: plane), var dst = Self.plane(output, index: plane),
                  vImageTableLookUp_Planar8(&src, &dst, plane == 0 ? luma : chroma, 0) == kvImageNoError else { return false }
        }
        return true
    }

    private static func plane(_ buffer: CVPixelBuffer, index: Int?) -> vImage_Buffer? {
        if let index {
            guard index < CVPixelBufferGetPlaneCount(buffer),
                  let address = CVPixelBufferGetBaseAddressOfPlane(buffer, index) else { return nil }
            let bytes = CVPixelBufferGetWidthOfPlane(buffer, index) * (index == 1 ? 2 : 1)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, index)
            guard bytes <= stride else { return nil }
            return .init(data: address, height: vImagePixelCount(CVPixelBufferGetHeightOfPlane(buffer, index)),
                         width: vImagePixelCount(bytes), rowBytes: stride)
        }
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        return .init(data: address, height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
                     width: vImagePixelCount(CVPixelBufferGetWidth(buffer)), rowBytes: CVPixelBufferGetBytesPerRow(buffer))
    }
}
