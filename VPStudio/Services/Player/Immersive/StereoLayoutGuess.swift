#if os(visionOS)
import CoreVideo
import Foundation

/// Reads a frame-packed layout from the picture, for a chosen release that
/// says "3D" in a file that names none (`StreamInfo.releaseClaims3D`). Run by
/// VPStudio Player only, never for any other file.
///
/// Conservative by design: a wrong 3D split of a 2D picture is worse than a
/// flat 3D picture. Two eye views of one scene match each other closely
/// (small horizontal disparity); a 2D picture's halves don't. Each half pair
/// is compared after removing the structure that runs across the pair (row
/// means for side by side, column means for over-under), so a horizon or a
/// sky over ground doesn't look like two eyes.
enum StereoLayoutGuess {
    enum Verdict: Equatable, Sendable { case sideBySide, overUnder, flat }
    enum Decision: Equatable, Sendable { case undecided, sideBySide, overUnder, declined }

    /// Grid the picture is reduced to (luma), and the largest eye disparity
    /// tried, in grid cells (about 4% of the width).
    static let gridWidth = 96, gridHeight = 54, maximumShift = 3
    /// A clear absolute match, and a clear margin over the other half pair.
    static let minimumMatch = 0.80, minimumMargin = 0.30
    /// Votes a layout needs, with none for the other one.
    static let framesToAgree = 3
    /// Judged frames after which neither layout having enough votes declines.
    static let judgedFramesLimit = 8
    /// Mean absolute grid difference (0–255) below which a sample is the same
    /// picture as the last counted one (paused, a still card).
    static let minimumChange = 1.0

    /// One frame's verdict; nil when the frame can't be judged (near black,
    /// near flat, or a pixel format this doesn't read).
    static func verdict(for buffer: CVPixelBuffer) -> Verdict? {
        guard let grid = lumaGrid(buffer) else { return nil }
        return verdict(grid: grid, width: gridWidth, height: gridHeight)
    }

    static func verdict(grid: [Double], width: Int, height: Int) -> Verdict? {
        guard grid.count == width * height, width >= 8, height >= 8 else { return nil }
        let mean = grid.reduce(0, +) / Double(grid.count)
        let deviation = (grid.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(grid.count)).squareRoot()
        guard mean >= 10, deviation >= 4 else { return nil }
        let sideBySide = halfMatch(grid, width: width, height: height, sideBySide: true)
        let overUnder = halfMatch(grid, width: width, height: height, sideBySide: false)
        if sideBySide >= minimumMatch, sideBySide - overUnder >= minimumMargin { return .sideBySide }
        if overUnder >= minimumMatch, overUnder - sideBySide >= minimumMargin { return .overUnder }
        return .flat
    }

    /// Counts votes. A layout needs `framesToAgree` frames and none for the
    /// other layout; a vote for both declines at once. A weak (flat) frame in
    /// a 3D film doesn't veto; `judgedFramesLimit` judged frames without a
    /// winner decline, and so does the end of the window (`timedOut`).
    static func settle(_ verdicts: [Verdict], timedOut: Bool = false) -> Decision {
        let sideBySide = verdicts.filter { $0 == .sideBySide }.count
        let overUnder = verdicts.filter { $0 == .overUnder }.count
        if sideBySide > 0 && overUnder > 0 { return .declined }
        if sideBySide >= framesToAgree { return .sideBySide }
        if overUnder >= framesToAgree { return .overUnder }
        if verdicts.count >= judgedFramesLimit || timedOut { return .declined }
        return .undecided
    }

    /// The frames seen so far. A frame that can't be judged (black, flat) is
    /// skipped without using up anything; a picture that hasn't changed since
    /// the last counted one (paused, a still) counts once.
    struct Tally: Sendable {
        private(set) var verdicts: [Verdict] = []
        private var lastCounted: [Double]?

        var decision: Decision { StereoLayoutGuess.settle(verdicts) }

        @discardableResult
        mutating func add(grid: [Double]) -> Decision {
            guard let verdict = StereoLayoutGuess.verdict(grid: grid, width: gridWidth, height: gridHeight) else {
                return decision
            }
            if let lastCounted, StereoLayoutGuess.difference(grid, lastCounted) < minimumChange { return decision }
            lastCounted = grid
            verdicts.append(verdict)
            return decision
        }

        func finish() -> Decision { StereoLayoutGuess.settle(verdicts, timedOut: true) }
    }

    static func difference(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(a.count)
    }

    /// Best normalised correlation of the two halves over small horizontal
    /// shifts, after removing each half's row (side by side) or column
    /// (over-under) means.
    static func halfMatch(_ grid: [Double], width: Int, height: Int, sideBySide: Bool) -> Double {
        let halfWidth = sideBySide ? width / 2 : width
        let halfHeight = sideBySide ? height : height / 2
        func half(_ second: Bool) -> [Double] {
            var values = [Double](repeating: 0, count: halfWidth * halfHeight)
            for y in 0..<halfHeight {
                for x in 0..<halfWidth {
                    let sx = sideBySide && second ? x + halfWidth : x
                    let sy = !sideBySide && second ? y + halfHeight : y
                    values[y * halfWidth + x] = grid[sy * width + sx]
                }
            }
            if sideBySide {
                for y in 0..<halfHeight {
                    let row = values[(y * halfWidth)..<((y + 1) * halfWidth)]
                    let rowMean = row.reduce(0, +) / Double(halfWidth)
                    for x in 0..<halfWidth { values[y * halfWidth + x] -= rowMean }
                }
            } else {
                for x in 0..<halfWidth {
                    var columnMean = 0.0
                    for y in 0..<halfHeight { columnMean += values[y * halfWidth + x] }
                    columnMean /= Double(halfHeight)
                    for y in 0..<halfHeight { values[y * halfWidth + x] -= columnMean }
                }
            }
            return values
        }
        let a = half(false), b = half(true)
        var best = -1.0
        for shift in -maximumShift...maximumShift {
            var sumAB = 0.0, sumAA = 0.0, sumBB = 0.0
            for y in 0..<halfHeight {
                for x in max(0, -shift)..<min(halfWidth, halfWidth - shift) {
                    let va = a[y * halfWidth + x], vb = b[y * halfWidth + x + shift]
                    sumAB += va * vb; sumAA += va * va; sumBB += vb * vb
                }
            }
            // Detail too faint to compare is no evidence for either layout.
            guard sumAA > 1e-6, sumBB > 1e-6 else { continue }
            best = max(best, sumAB / (sumAA * sumBB).squareRoot())
        }
        return best
    }

    /// The picture's luma averaged into `gridWidth` × `gridHeight` cells
    /// (0–255), or nil for a pixel format this doesn't read.
    static func lumaGrid(_ buffer: CVPixelBuffer) -> [Double]? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let biplanar8: Set<OSType> = [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                                      kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        let biplanar16: Set<OSType> = [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                                       kCVPixelFormatType_420YpCbCr10BiPlanarFullRange]
        guard format == kCVPixelFormatType_32BGRA || biplanar8.contains(format) || biplanar16.contains(format)
        else { return nil }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let planar = format != kCVPixelFormatType_32BGRA
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, 0) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, 0) : CVPixelBufferGetHeight(buffer)
        guard width >= gridWidth, height >= gridHeight,
              let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer)
        else { return nil }
        let rowBytes = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        func luma(_ x: Int, _ y: Int) -> Double {
            let row = base.advanced(by: y * rowBytes)
            if biplanar8.contains(format) { return Double(row.load(fromByteOffset: x, as: UInt8.self)) }
            if biplanar16.contains(format) { return Double(row.load(fromByteOffset: x * 2, as: UInt16.self) >> 8) }
            let b = Double(row.load(fromByteOffset: x * 4, as: UInt8.self))
            let g = Double(row.load(fromByteOffset: x * 4 + 1, as: UInt8.self))
            let r = Double(row.load(fromByteOffset: x * 4 + 2, as: UInt8.self))
            return 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        var grid = [Double](repeating: 0, count: gridWidth * gridHeight)
        // Four samples per cell keep this cheap on a 4K frame.
        for cy in 0..<gridHeight {
            for cx in 0..<gridWidth {
                var total = 0.0
                for (fx, fy) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
                    let x = min(width - 1, Int((Double(cx) + fx) * Double(width) / Double(gridWidth)))
                    let y = min(height - 1, Int((Double(cy) + fy) * Double(height) / Double(gridHeight)))
                    total += luma(x, y)
                }
                grid[cy * gridWidth + cx] = total / 4
            }
        }
        return grid
    }
}
#endif
