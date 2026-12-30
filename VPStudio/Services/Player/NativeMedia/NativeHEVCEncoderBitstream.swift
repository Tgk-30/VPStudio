import CoreMedia
import Foundation

/// The pinned VideoToolbox encoder emits four-byte Annex B prefixes. Convert
/// only that encoder framing; the Matroska muxer's strict hvcC policy is intact.
enum NativeHEVCEncoderBitstream {
    enum Failure: Error { case invalidBytes, invalidConfiguration, tooLarge, format(OSStatus), unexpectedPrefix(Int), invalidNAL(offset: Int, length: Int, header: UInt16) }

    static func configuration(_ bytes: Data) throws -> Data {
        guard bytes.count <= 65_536 else { throw Failure.tooLarge }
        return try bytes.withUnsafeBytes { raw in
            let ranges = try units(raw)
            guard ranges.count >= 3, ranges.count <= 64,
                  ranges.allSatisfy({ [32, 33, 34, 39, 40].contains(Int(raw[$0.lowerBound] >> 1 & 63)) }),
                  [32, 33, 34].allSatisfy({ type in ranges.contains { Int(raw[$0.lowerBound] >> 1 & 63) == type } }),
                  let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { throw Failure.invalidConfiguration }
            let pointers = ranges.map { base.advanced(by: $0.lowerBound) }, sizes = ranges.map(\.count)
            var description: CMFormatDescription?
            let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault,
                parameterSetCount: ranges.count, parameterSetPointers: pointers, parameterSetSizes: sizes,
                nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &description)
            guard status == noErr, let description else { throw Failure.format(status) }
            guard let atoms = CMFormatDescriptionGetExtension(description,
                extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
                  let configuration = atoms["hvcC"] as? Data, configuration.count <= 65_536 else { throw Failure.invalidConfiguration }
            _ = try NativeHEVCParameterSets(configuration: configuration)
            return configuration
        }
    }

    static func configurationFromSample(_ bytes: Data) throws -> Data {
        guard bytes.count <= 16 * 1_024 * 1_024 else { throw Failure.tooLarge }
        let sets = try bytes.withUnsafeBytes { raw in
            var result = Data()
            for range in try units(raw) where [32, 33, 34].contains(Int(raw[range.lowerBound] >> 1 & 63)) {
                guard range.count <= 65_536 - 4 - result.count else { throw Failure.tooLarge }
                result.append(contentsOf: [0, 0, 0, 1]); result.append(contentsOf: raw[range])
            }
            return result
        }
        return try configuration(sets)
    }

    static func sample(_ bytes: Data) throws -> Data {
        try framed(bytes, keepingEncoderMetadata: true)
    }

    /// Inspect coded pictures without broadening the source classifier. The
    /// encoder's HLG output also contains type 62 metadata; retain every such
    /// byte in playback, but it cannot turn a non-IDR picture into an IDR.
    static func accessPoint(_ bytes: Data, format: NativeVideoAccessPoint.Format) throws -> NativeVideoAccessPoint {
        let picture = try framed(bytes, keepingEncoderMetadata: false)
        return picture.withUnsafeBytes { format.classify($0) }
    }

    private static func framed(_ bytes: Data, keepingEncoderMetadata: Bool) throws -> Data {
        guard bytes.count <= 16 * 1_024 * 1_024 else { throw Failure.tooLarge }
        return try bytes.withUnsafeBytes { raw in
            let ranges = try units(raw)
            var result = Data()
            result.reserveCapacity(bytes.count)
            for range in ranges {
                if !keepingEncoderMetadata, raw[range.lowerBound] >> 1 & 63 == 62 { continue }
                guard range.count <= 16 * 1_024 * 1_024 - 4 - result.count else { throw Failure.tooLarge }
                let size = UInt32(range.count)
                for shift in [24, 16, 8, 0] { result.append(UInt8(truncatingIfNeeded: size >> shift)) }
                result.append(contentsOf: raw[range])
            }
            return result
        }
    }

    private static func units(_ bytes: UnsafeRawBufferPointer) throws -> [Range<Int>] {
        func prefix(_ index: Int) -> Bool {
            index <= bytes.count - 4 && bytes[index] == 0 && bytes[index + 1] == 0
                && bytes[index + 2] == 0 && bytes[index + 3] == 1
        }
        guard bytes.count >= 7, prefix(0) else { throw Failure.invalidBytes }
        var ranges: [Range<Int>] = [], start = 4, cursor = 4
        while cursor <= bytes.count {
            if cursor == bytes.count || prefix(cursor) {
                guard ranges.count < 1_024, cursor - start >= 3 else { throw Failure.invalidBytes }
                guard bytes[start] & 0x81 == 0, bytes[start + 1] >> 3 == 0,
                      bytes[start + 1] & 7 > 0,
                      (bytes[start] >> 1 & 63 <= 40 || bytes[start] >> 1 & 63 == 62) else {
                    throw Failure.invalidNAL(offset: start, length: cursor - start,
                        header: UInt16(bytes[start]) << 8 | UInt16(bytes[start + 1]))
                }
                ranges.append(start..<cursor)
                if cursor == bytes.count { break }
                start = cursor + 4; cursor = start
            } else {
                if cursor <= bytes.count - 3, bytes[cursor] == 0, bytes[cursor + 1] == 0,
                   bytes[cursor + 2] == 1 { throw Failure.unexpectedPrefix(cursor) }
                cursor += 1
            }
        }
        guard !ranges.isEmpty else { throw Failure.invalidBytes }
        return ranges
    }
}
