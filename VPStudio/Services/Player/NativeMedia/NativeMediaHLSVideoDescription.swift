import CoreMedia
import Foundation

/// Describe the published sample entry, not a release filename or a guessed
/// profile. This reads initialization metadata only; it is not a decoder or
/// proof of full HLS conformance.
struct NativeMediaHLSVideoDescription: Sendable, Equatable {
    enum Failure: Error { case invalidInitialization, unsupported }
    private typealias Reader = NativeMediaInitializationReader

    /// Compare the original and served native descriptions. A matching
    /// VIDEO-RANGE string alone can't prove that HDR, geometry or the
    /// coded parameter sets survived the alternate's remux.
    struct HEVCSignal: Sendable, Equatable {
        let videoRange: String?
        private let configuration: Data
        private let transfer: String?
        private let primaries: String?
        private let matrix: String?
        private let fullRange: Bool
        private let mastering: Data?
        private let light: Data?
        private let ambient: Data?
        private let dimensions: CGSize
        private let aperture: CGRect
        private let presentation: CGSize

        init?(format: CMFormatDescription) {
            guard CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_HEVC else { return nil }
            func value(_ key: CFString) -> CFPropertyList? {
                CMFormatDescriptionGetExtension(format, extensionKey: key)
            }
            transfer = value(kCMFormatDescriptionExtension_TransferFunction) as? String
            primaries = value(kCMFormatDescriptionExtension_ColorPrimaries) as? String
            matrix = value(kCMFormatDescriptionExtension_YCbCrMatrix) as? String
            if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { videoRange = "PQ" }
            else if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { videoRange = "HLG" }
            else { videoRange = nil }
            guard value(kCMFormatDescriptionExtension_ContentColorVolume) == nil,
                  value(kCMFormatDescriptionExtension_AlternativeTransferCharacteristics) == nil,
                  let atoms = value(kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
                  ["dvcC", "dvvC", "dvwC"].allSatisfy({ atoms[$0] == nil }),
                  let configuration = atoms["hvcC"] as? Data, (23...1_048_576).contains(configuration.count)
            else { return nil }
            let hvc = Array(configuration.prefix(23))
            let profile = hvc[1] & 0xdf // Ignore tier, not profile space.
            guard hvc[0] == 1, hvc[16] & 3 == 1,
                  profile == 1 && hvc[17] & 7 == 0 && hvc[18] & 7 == 0
                    || profile == 2 && hvc[17] & 7 == 2 && hvc[18] & 7 == 2 else { return nil }
            let rawMastering = value(kCMFormatDescriptionExtension_MasteringDisplayColorVolume)
            let rawLight = value(kCMFormatDescriptionExtension_ContentLightLevelInfo)
            let rawAmbient = value(kCMFormatDescriptionExtension_AmbientViewingEnvironment)
            mastering = rawMastering as? Data
            light = rawLight as? Data
            ambient = rawAmbient as? Data
            guard rawMastering == nil || mastering?.count == 24,
                  rawLight == nil || light?.count == 4,
                  rawAmbient == nil || ambient?.count == 8 else { return nil }
            let widePrimaries = primaries == kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String
            let wideMatrix = matrix == kCMFormatDescriptionYCbCrMatrix_ITU_R_2020 as String
            if videoRange != nil {
                guard profile == 2, widePrimaries, wideMatrix else { return nil }
            } else {
                guard !widePrimaries, !wideMatrix, mastering == nil, light == nil, ambient == nil else { return nil }
            }
            self.configuration = configuration
            fullRange = (value(kCMFormatDescriptionExtension_FullRangeVideo) as? Bool) ?? false
            let size = CMVideoFormatDescriptionGetDimensions(format)
            dimensions = CGSize(width: Int(size.width), height: Int(size.height))
            aperture = CMVideoFormatDescriptionGetCleanAperture(format, originIsAtTopLeft: true)
            presentation = CMVideoFormatDescriptionGetPresentationDimensions(format,
                usePixelAspectRatio: true, useCleanAperture: true)
        }
    }
    let codec: String
    let width: Int
    let height: Int
    let videoRange: String?
    let dolbyVision: NativeDolbyVisionProfile8?
    let bitDepth: Int?
    let av1Configuration: NativeAV1Configuration?
    let vp9Configuration: NativeVP9Configuration?
    let legacyConfiguration: Data?
    let avcHigh10Configuration: NativeAVCHigh10Configuration?
    private let colourSignal: ColourSignal?
    private let picture: PictureGeometry
    var resolution: String { "\(width)x\(height)" }

    /// The encoder reports stored samples; HLS advertises the display raster.
    /// Compare both without losing subpixel aperture or aspect differences
    /// to rounding of the manifest's integer RESOLUTION.
    func preservesPictureGeometry(of source: Self, codedWidth: Int32, codedHeight: Int32) -> Bool {
        picture == source.picture
            && picture.codedWidth == Int(codedWidth) && picture.codedHeight == Int(codedHeight)
    }

    func preservesColourSignal(of source: Self) -> Bool {
        colourSignal == source.colourSignal
    }

    func preservesVP8Signal(_ source: NativeVideoRendition.VP8SourceSignal) -> Bool {
        let signal = ColourSignal(primaries: source.primaries, transfer: source.transfer, matrix: source.matrix, fullRange: false)
        return (colourSignal ?? .unspecified) == signal
            && picture == PictureGeometry(codedWidth: Int(source.width), codedHeight: Int(source.height),
                apertureWidth: Fraction(Int(source.width), 1), apertureHeight: Fraction(Int(source.height), 1),
                offsetX: Fraction(0, 1), offsetY: Fraction(0, 1),
                aspectRatio: Fraction(Int(source.sampleAspect.numerator), Int(source.sampleAspect.denominator)))
    }

    static func hevcSignal(in initialization: Data) throws -> HEVCSignal? {
        let reader = Reader(data: initialization)
        let entry = try reader.singleSampleEntry()
        guard entry.type == "hvc1", entry.payload.count >= 78 else { return nil }
        // Parse the exact served entry with the same public CoreMedia metadata
        // rules as the original. This handles static metadata carried in either
        // HEVC configuration SEI or sample-entry boxes.
        let bytes = reader.bytes(entry.extent)
        var description: CMVideoFormatDescription?
        let status = bytes.withUnsafeBytes { buffer in
            CMVideoFormatDescriptionCreateFromBigEndianImageDescriptionData(allocator: nil,
                bigEndianImageDescriptionData: buffer.bindMemory(to: UInt8.self).baseAddress!, size: buffer.count,
                stringEncoding: CFStringGetSystemEncoding(), flavor: .isoFamily, formatDescriptionOut: &description)
        }
        return status == noErr ? description.flatMap(HEVCSignal.init(format:)) : nil
    }

    init(initialization: Data, legacySource: NativeLegacyVideoFormat? = nil, avcHigh10Source: Bool = false) throws {
        let reader = Reader(data: initialization)
        let entry = try reader.singleSampleEntry()
        let permittedEntries = legacySource != nil ? ["mp4v"] : ["avc1", "hvc1", "av01", "vp09"]
        guard permittedEntries.contains(entry.type),
              entry.payload.count >= 78 else { throw Failure.unsupported }
        let children = (entry.payload.lowerBound + 78)..<entry.payload.upperBound
        let configurationType: String
        switch entry.type {
        case "vp09": configurationType = "vpcC"
        case "av01": configurationType = "av1C"
        case "avc1": configurationType = "avcC"
        case "mp4v": configurationType = "esds"
        default: configurationType = "hvcC"
        }
        let configuration = try reader.unique(configurationType, in: children).payload
        let coded = reader.bytes(configuration)
        guard !avcHigh10Source || entry.type == "avc1" else { throw Failure.unsupported }
        avcHigh10Configuration = avcHigh10Source ? try NativeAVCHigh10Configuration(coded) : nil
        av1Configuration = entry.type == "av01" ? try NativeAV1Configuration(coded) : nil
        vp9Configuration = entry.type == "vp09" ? try NativeVP9Configuration(coded) : nil
        legacyConfiguration = try legacySource.map { try Self.privateLegacyConfiguration(coded, format: $0) }
        var codecName = try legacySource?.privateCodecName ?? Self.codec(sampleEntry: entry.type, configuration: coded)
        if let vp9Configuration { bitDepth = vp9Configuration.bitDepth }
        else if let av1Configuration { bitDepth = av1Configuration.bitDepth }
        else if avcHigh10Configuration != nil { bitDepth = 10 }
        else if legacyConfiguration != nil { bitDepth = 8 }
        else if entry.type == "hvc1" {
            bitDepth = coded[coded.startIndex + 17] & 7 == coded[coded.startIndex + 18] & 7
                ? 8 + Int(coded[coded.startIndex + 17] & 7) : nil
        } else {
            guard [66, 77, 88, 100].contains(coded[coded.startIndex + 1]) else { throw Failure.unsupported }
            bitDepth = 8
        }
        if let colour = try reader.optional("colr", in: children) {
            guard colour.payload.count >= 4 else { throw Failure.invalidInitialization }
            let type = String(decoding: reader.bytes(colour.payload.lowerBound..<(colour.payload.lowerBound + 4)), as: UTF8.self)
            guard (type == "nclx" && colour.payload.count == 11) || (type == "nclc" && colour.payload.count == 10) else { throw Failure.unsupported }
            let primaries = try reader.integer(at: colour.payload.lowerBound + 4, width: 2, in: colour.payload)
            let transfer = try reader.integer(at: colour.payload.lowerBound + 6, width: 2, in: colour.payload)
            let matrix = try reader.integer(at: colour.payload.lowerBound + 8, width: 2, in: colour.payload)
            let range = type == "nclx" ? try reader.integer(at: colour.payload.lowerBound + 10, width: 1, in: colour.payload) : 0
            let signal = ColourSignal(primaries: primaries, transfer: transfer, matrix: matrix, fullRange: range & 128 != 0)
            colourSignal = signal == .unspecified ? nil : signal
            if legacySource != nil {
                guard type == "nclx", range == 0 else { throw Failure.unsupported }
            }
            if let vp9Configuration {
                guard type == "nclx",
                      try reader.integer(at: colour.payload.lowerBound + 4, width: 2, in: colour.payload) == vp9Configuration.primaries,
                      transfer == vp9Configuration.transfer,
                      try reader.integer(at: colour.payload.lowerBound + 8, width: 2, in: colour.payload) == vp9Configuration.matrix,
                      try reader.integer(at: colour.payload.lowerBound + 10, width: 1, in: colour.payload) == 0 else { throw Failure.unsupported }
            }
            if let av1Configuration {
                guard type == "nclx" else { throw Failure.unsupported }
                let range = try reader.integer(at: colour.payload.lowerBound + 10, width: 1, in: colour.payload)
                guard range & 127 == 0 else { throw Failure.invalidInitialization }
                codecName = av1Configuration.codec(
                    primaries: try reader.integer(at: colour.payload.lowerBound + 4, width: 2, in: colour.payload),
                    transfer: transfer,
                    matrix: try reader.integer(at: colour.payload.lowerBound + 8, width: 2, in: colour.payload),
                    fullRange: range & 128 != 0)
            }
            if transfer == 16 || transfer == 18 {
                let nativeMain10 = entry.type == "hvc1" && coded.count >= 23
                    && coded[coded.startIndex + 1] & 31 == 2 && bitDepth == 10
                guard nativeMain10 || av1Configuration?.bitDepth == 10 || vp9Configuration?.bitDepth == 10,
                      try reader.integer(at: colour.payload.lowerBound + 4, width: 2, in: colour.payload) == 9,
                      try reader.integer(at: colour.payload.lowerBound + 8, width: 2, in: colour.payload) == 9 else { throw Failure.unsupported }
                videoRange = transfer == 16 ? "PQ" : "HLG"
            } else { videoRange = nil }
        } else {
            guard av1Configuration == nil && vp9Configuration == nil && legacySource == nil else { throw Failure.unsupported }
            colourSignal = nil
            videoRange = nil
        }
        let dolbyRecord = try reader.optional("dvvC", in: children)
        guard try reader.optional("dvcC", in: children) == nil,
              try reader.optional("dvwC", in: children) == nil else { throw Failure.unsupported }
        if let dolbyRecord {
            let record = try NativeDolbyVisionProfile8(boxPayload: reader.bytes(dolbyRecord.payload))
            guard entry.type == "hvc1", codecName.hasPrefix("hvc1.2."), bitDepth == 10,
                  videoRange == record.compatibility.videoRange,
                  colourSignal?.fullRange == false else { throw Failure.unsupported }
            if record.compatibility == .hlg {
                let ambient = try reader.unique("amve", in: children)
                let environment = try NativeHEVCParameterSets(configuration: coded, checksAmbientEnvironment: true)
                let authored = reader.bytes(ambient.payload)
                guard NativeHEVCParameterSets.isValidAmbientEnvironment(authored),
                      environment.ambientEnvironment == nil || environment.ambientEnvironment == authored else { throw Failure.unsupported }
            }
            dolbyVision = record
        } else {
            dolbyVision = nil
        }
        codec = codecName
        let codedWidth = Int(try reader.integer(at: entry.payload.lowerBound + 24, width: 2, in: entry.payload))
        let codedHeight = Int(try reader.integer(at: entry.payload.lowerBound + 26, width: 2, in: entry.payload))
        guard codedWidth > 0, codedHeight > 0 else { throw Failure.invalidInitialization }
        var apertureWidth = Fraction(codedWidth, 1), apertureHeight = Fraction(codedHeight, 1)
        var offsetX = Fraction(0, 1), offsetY = Fraction(0, 1), aspectRatio = Fraction(1, 1)
        if let aperture = try reader.optional("clap", in: children) {
            guard aperture.payload.count == 32 else { throw Failure.invalidInitialization }
            func readFraction(_ offset: Int, signedNumerator: Bool = false) throws -> Fraction {
                let start = aperture.payload.lowerBound + offset
                let numerator = try reader.integer(at: start, width: 4, in: aperture.payload)
                let denominator = try reader.integer(at: start + 4, width: 4, in: aperture.payload)
                guard denominator > 0 else { throw Failure.invalidInitialization }
                return Fraction(signedNumerator ? Int(Int32(bitPattern: UInt32(numerator))) : Int(numerator), Int(denominator))
            }
            apertureWidth = try readFraction(0); apertureHeight = try readFraction(8)
            offsetX = try readFraction(16, signedNumerator: true); offsetY = try readFraction(24, signedNumerator: true)
            guard apertureWidth.value > 0, apertureWidth.value <= Double(codedWidth),
                  apertureHeight.value > 0, apertureHeight.value <= Double(codedHeight) else { throw Failure.invalidInitialization }
        }
        if let aspect = try reader.optional("pasp", in: children) {
            guard aspect.payload.count == 8 else { throw Failure.invalidInitialization }
            let horizontal = try reader.integer(at: aspect.payload.lowerBound, width: 4, in: aspect.payload)
            let vertical = try reader.integer(at: aspect.payload.lowerBound + 4, width: 4, in: aspect.payload)
            guard horizontal > 0, vertical > 0 else { throw Failure.invalidInitialization }
            aspectRatio = Fraction(Int(horizontal), Int(vertical))
        }
        let displayWidth = apertureWidth.value * aspectRatio.value
        let displayHeight = apertureHeight.value
        guard displayWidth >= 1, displayWidth <= 65_535, displayHeight >= 1, displayHeight <= 65_535 else { throw Failure.unsupported }
        picture = PictureGeometry(codedWidth: codedWidth, codedHeight: codedHeight, apertureWidth: apertureWidth,
                                  apertureHeight: apertureHeight, offsetX: offsetX, offsetY: offsetY, aspectRatio: aspectRatio)
        width = Int(displayWidth.rounded()); height = Int(displayHeight.rounded())
    }

    private struct ColourSignal: Equatable, Sendable {
        let primaries, transfer, matrix: UInt64
        let fullRange: Bool
        static let unspecified = Self(primaries: 2, transfer: 2, matrix: 2, fullRange: false)
    }

    /// FFmpeg's private legacy sample entry is only a source identity
    /// receipt. It must never be accepted as a published HLS rendition.
    private static func privateLegacyConfiguration(_ data: Data, format: NativeLegacyVideoFormat) throws -> Data {
        guard (5...65_536).contains(data.count) else { throw Failure.invalidInitialization }
        let bytes = [UInt8](data)
        guard bytes.prefix(4).allSatisfy({ $0 == 0 }) else { throw Failure.invalidInitialization }
        func descriptor(_ tag: UInt8, at index: Int, before limit: Int) throws -> Range<Int> {
            guard index < limit, bytes[index] == tag else { throw Failure.invalidInitialization }
            var cursor = index + 1, length = 0
            for _ in 0..<4 {
                guard cursor < limit else { throw Failure.invalidInitialization }
                let byte = bytes[cursor]
                cursor += 1
                length = (length << 7) | Int(byte & 127)
                if byte & 128 == 0 {
                    guard length <= limit - cursor else { throw Failure.invalidInitialization }
                    return cursor..<(cursor + length)
                }
            }
            throw Failure.invalidInitialization
        }
        let es = try descriptor(3, at: 4, before: bytes.count)
        guard es.count >= 3, es.upperBound == bytes.count, bytes[es.lowerBound + 2] == 0 else {
            throw Failure.invalidInitialization
        }
        let decoder = try descriptor(4, at: es.lowerBound + 3, before: es.upperBound)
        guard decoder.count > 13, bytes[decoder.lowerBound] == format.objectType, bytes[decoder.lowerBound + 1] == 0x11 else {
            throw Failure.unsupported
        }
        let sequence = try descriptor(5, at: decoder.lowerBound + 13, before: decoder.upperBound)
        guard sequence.upperBound == decoder.upperBound, format.validatesConfiguration(bytes[sequence]) else {
            throw Failure.invalidInitialization
        }
        return Data(bytes[sequence])
    }

    private struct Fraction: Sendable, Equatable {
        let numerator: Int
        let denominator: Int
        var value: Double { Double(numerator) / Double(denominator) }

        init(_ numerator: Int, _ denominator: Int) {
            var divisor = abs(numerator), remainder = denominator
            while remainder != 0 { (divisor, remainder) = (remainder, divisor % remainder) }
            self.numerator = numerator / divisor
            self.denominator = denominator / divisor
        }
    }

    private struct PictureGeometry: Sendable, Equatable {
        let codedWidth: Int
        let codedHeight: Int
        let apertureWidth: Fraction
        let apertureHeight: Fraction
        let offsetX: Fraction
        let offsetY: Fraction
        let aspectRatio: Fraction
    }

    private static func codec(sampleEntry: String, configuration: Data) throws -> String {
        if sampleEntry == "vp09" { return try NativeVP9Configuration(configuration).codec }
        if sampleEntry == "av01" { return try NativeAV1Configuration(configuration).codecPrefix }
        let bytes = [UInt8](configuration)
        guard bytes.count >= (sampleEntry == "avc1" ? 7 : 23), bytes[0] == 1 else { throw Failure.invalidInitialization }
        if sampleEntry == "avc1" {
            return "avc1." + bytes[1...3].map { String(format: "%02x", $0) }.joined()
        }
        let profileSpace = ["", "A", "B", "C"][Int(bytes[1] >> 6)]
        let profile = bytes[1] & 31, tier = bytes[1] & 32 == 0 ? "L" : "H"
        let flags = bytes[2...5].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        let compatibility = (0..<32).reduce(UInt32(0)) { ($0 << 1) | ((flags >> $1) & 1) }
        var constraints = Array(bytes[6...11])
        while constraints.count > 1, constraints.last == 0 { constraints.removeLast() }
        return "hvc1.\(profileSpace)\(profile).\(String(compatibility, radix: 16, uppercase: true)).\(tier)\(bytes[12])."
            + constraints.map { String(format: "%02X", $0) }.joined(separator: ".")
    }
}

/// Bounded box reader for single-track initializations from NativeFragmentMuxer.
struct NativeMediaInitializationReader {
    private typealias Failure = NativeMediaHLSVideoDescription.Failure
    struct Box { let type: String; let payload: Range<Int>; let extent: Range<Int> }
    let data: Data

    func singleSampleEntry() throws -> Box {
        try sampleEntryPath().last!
    }

    private func sampleEntryPath() throws -> [Box] {
        guard data.count <= 4 * 1_024 * 1_024 else { throw Failure.invalidInitialization }
        var range = 0..<data.count
        var path: [Box] = []
        for type in ["moov", "trak", "mdia", "minf", "stbl", "stsd"] {
            let box = try unique(type, in: range)
            path.append(box)
            range = box.payload
        }
        guard try integer(at: range.lowerBound, width: 4, in: range) == 0,
              try integer(at: range.lowerBound + 4, width: 4, in: range) == 1 else { throw Failure.unsupported }
        let entries = try boxes(in: (range.lowerBound + 8)..<range.upperBound)
        guard entries.count == 1, let entry = entries.first else { throw Failure.unsupported }
        return path + [entry]
    }

    /// movenc preserves HEVC SEI in hvcC, but does not emit the equivalent
    /// sample-entry box. Only amend an empty fragmented initialization.
    func addingAmbientEnvironment(_ ambient: Data) throws -> Data {
        let path = try sampleEntryPath()
        let entry = path[6]
        guard NativeHEVCParameterSets.isValidAmbientEnvironment(ambient),
              entry.type == "hvc1", entry.payload.count >= 78 else { throw Failure.unsupported }
        let sampleChildren = (entry.payload.lowerBound + 78)..<entry.payload.upperBound
        if let existing = try optional("amve", in: sampleChildren) {
            guard bytes(existing.payload) == ambient else { throw Failure.unsupported }
            return data
        }
        let top = try boxes(in: 0..<data.count)
        let offsets = try unique("stco", in: path[4].payload)
        guard top.map(\.type) == ["ftyp", "moov"],
              try optional("co64", in: path[4].payload) == nil,
              offsets.payload.count == 8, try integer(at: offsets.payload.lowerBound, width: 8, in: offsets.payload) == 0,
              path.allSatisfy({ $0.payload.lowerBound == $0.extent.lowerBound + 8 })
        else { throw Failure.invalidInitialization }
        var rewritten = Data(data)
        var box = Data([0, 0, 0, 16]) + Data("amve".utf8)
        box.append(ambient)
        let insertion = entry.extent.upperBound
        rewritten.insert(contentsOf: box, at: rewritten.startIndex + insertion)
        for ancestor in path {
            let start = rewritten.startIndex + ancestor.extent.lowerBound
            let size = UInt32(ancestor.extent.count + box.count)
            rewritten.replaceSubrange(start..<(start + 4), with: [
                UInt8(size >> 24), UInt8(truncatingIfNeeded: size >> 16),
                UInt8(truncatingIfNeeded: size >> 8), UInt8(truncatingIfNeeded: size)
            ])
        }
        return rewritten
    }

    func bytes(_ range: Range<Int>) -> Data {
        data.subdata(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound))
    }

    func integer(at offset: Int, width: Int, in range: Range<Int>) throws -> UInt64 {
        guard offset >= range.lowerBound, offset <= range.upperBound,
              (1...8).contains(width), width <= range.upperBound - offset else { throw Failure.invalidInitialization }
        return (offset..<(offset + width)).reduce(0) { ($0 << 8) | UInt64(data[data.startIndex + $1]) }
    }

    func optional(_ type: String, in range: Range<Int>) throws -> Box? {
        let matches = try boxes(in: range).filter { $0.type == type }
        guard matches.count <= 1 else { throw Failure.invalidInitialization }
        return matches.first
    }

    func unique(_ type: String, in range: Range<Int>) throws -> Box {
        guard let box = try optional(type, in: range) else { throw Failure.invalidInitialization }
        return box
    }

    func boxes(in range: Range<Int>) throws -> [Box] {
        var cursor = range.lowerBound, result: [Box] = []
        while cursor < range.upperBound {
            let shortSize = try integer(at: cursor, width: 4, in: range)
            let header = shortSize == 1 ? 16 : 8
            let size = shortSize == 1 ? try integer(at: cursor + 8, width: 8, in: range) : shortSize
            guard result.count < 256, size >= UInt64(header), size <= UInt64(range.upperBound - cursor) else { throw Failure.invalidInitialization }
            let type = String(decoding: bytes((cursor + 4)..<(cursor + 8)), as: UTF8.self)
            let end = cursor + Int(size)
            result.append(Box(type: type, payload: (cursor + header)..<end, extent: cursor..<end))
            cursor += Int(size)
        }
        return result
    }
}
