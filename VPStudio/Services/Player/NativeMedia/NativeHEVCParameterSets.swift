import Foundation

/// hvc1 keeps parameter sets in its configuration. Remove only exact repeats;
/// a changed set cannot silently reuse a playlist's fixed initialization.
struct NativeHEVCParameterSets {
    enum Failure: Error { case invalidConfiguration, invalidPacket, changedConfiguration }
    private let lengthBytes: Int
    private let sets: [Int: Set<Data>]
    private let staticMetadata: Set<Data>
    private let checksAmbientEnvironment: Bool
    let ambientEnvironment: Data?

    init(configuration: Data, checksAmbientEnvironment: Bool = false, expectedAmbientEnvironment: Data? = nil) throws {
        guard configuration.count >= 23, configuration.count <= 1_024 * 1_024,
              configuration[configuration.startIndex] == 1 else { throw Failure.invalidConfiguration }
        let bytes = Array(configuration)
        lengthBytes = Int(bytes[21] & 3) + 1
        guard [1, 2, 4].contains(lengthBytes), bytes[22] <= 64 else { throw Failure.invalidConfiguration }
        self.checksAmbientEnvironment = checksAmbientEnvironment
        var offset = 23, sets: [Int: Set<Data>] = [:], metadata = Set<Data>(), units = 0
        var ambient: Data?
        for _ in 0..<Int(bytes[22]) {
            guard bytes.count - offset >= 3 else { throw Failure.invalidConfiguration }
            let type = Int(bytes[offset] & 63), count = Int(bytes[offset + 1]) * 256 + Int(bytes[offset + 2])
            offset += 3
            guard count > 0, count <= 1_024 - units else { throw Failure.invalidConfiguration }
            units += count
            for _ in 0..<count {
                guard bytes.count - offset >= 2 else { throw Failure.invalidConfiguration }
                let length = Int(bytes[offset]) * 256 + Int(bytes[offset + 1]); offset += 2
                guard length >= 2, length <= bytes.count - offset,
                      Int(bytes[offset] >> 1 & 63) == type,
                      bytes[offset] & 0x81 == 0, bytes[offset + 1] >> 3 == 0,
                      bytes[offset + 1] & 7 > 0 else { throw Failure.invalidConfiguration }
                let nal = Data(bytes[offset..<(offset + length)])
                if [32, 33, 34].contains(type) { sets[type, default: []].insert(nal) }
                if type == 39 {
                    if Self.isStaticMetadata(nal) { metadata.insert(nal) }
                    if checksAmbientEnvironment, let value = try Self.readAmbientEnvironment(fromPrefixSEI: nal) {
                        guard ambient == nil || ambient == value else { throw Failure.invalidConfiguration }
                        ambient = value
                    }
                }
                offset += length
            }
        }
        guard offset == bytes.count, [32, 33, 34].allSatisfy({ sets[$0]?.isEmpty == false }) else { throw Failure.invalidConfiguration }
        if let expectedAmbientEnvironment {
            guard checksAmbientEnvironment, Self.isValidAmbientEnvironment(expectedAmbientEnvironment),
                  ambient == nil || ambient == expectedAmbientEnvironment else { throw Failure.changedConfiguration }
        }
        self.sets = sets; staticMetadata = metadata; ambientEnvironment = ambient ?? expectedAmbientEnvironment
    }

    /// Only prefix SEI before the first slice can describe the opening picture.
    func openingAmbientEnvironment(in packet: UnsafeRawBufferPointer) throws -> Data? {
        var ambient: Data?, reachedPicture = false
        try visitUnits(in: packet) { type, _, payload in
            if type < 32 { reachedPicture = true }
            guard type == 39, let value = try Self.packetAmbientEnvironment(packet, payload: payload) else { return }
            guard !reachedPicture, ambient == nil || ambient == value else { throw Failure.changedConfiguration }
            ambient = value
        }
        return ambient
    }

    func openingHDR10Plus(in packet: UnsafeRawBufferPointer) throws -> Bool {
        try hdr10PlusData(in: packet) != nil
    }

    func hdr10PlusData(in packet: UnsafeRawBufferPointer) throws -> Data? {
        var found: Data?, reachedPicture = false
        try visitUnits(in: packet) { type, _, payload in
            if type < 32 { reachedPicture = true }
            guard type == 39 || type == 40,
                  let data = try NativeHDR10PlusHEVC.registeredData(in: packet, payload: payload) else { return }
            guard type == 39, !reachedPicture, found == nil, packet[payload.lowerBound] & 1 == 0,
                  packet[payload.lowerBound + 1] >> 3 == 0 else { throw Failure.changedConfiguration }
            found = data
        }
        guard found == nil || reachedPicture else { throw Failure.invalidPacket }
        return found
    }

    /// Nil means unchanged, avoiding a payload allocation for ordinary pictures.
    /// Retain user/dynamic SEI and every coded picture byte; no video re-encode.
    func normalized(_ packet: UnsafeRawBufferPointer, requiresDolbyVisionRPU: Bool = false,
                    hdr10Plus: Bool? = nil, startsFragment: Bool = false) throws -> Data? {
        var kept: [Range<Int>] = [], removed = false, rpuCount = 0
        var sawPicture = false, sawHDR10Plus = false
        try visitUnits(in: packet) { type, extent, payload in
            let offset = payload.lowerBound
            if let hdr10Plus {
                if type < 32 { sawPicture = true }
                if type == 39 || type == 40,
                   try NativeHDR10PlusHEVC.containsMetadata(in: packet, payload: payload) {
                    guard hdr10Plus, type == 39, !sawPicture, !sawHDR10Plus,
                          packet[offset] & 1 == 0, packet[offset + 1] >> 3 == 0
                    else { throw Failure.changedConfiguration }
                    sawHDR10Plus = true
                }
            }
            if requiresDolbyVisionRPU {
                guard packet[offset] & 1 == 0, packet[offset + 1] >> 3 == 0, type != 63 else {
                    throw Failure.changedConfiguration
                }
                if type == 62 {
                    guard payload.count >= 9, packet[offset + 2] == 0x19 else { throw Failure.invalidPacket }
                    rpuCount += 1
                }
            }
            var omit = false
            if [32, 33, 34].contains(type) {
                let nal = Data(packet[payload])
                guard sets[type]?.contains(nal) == true else { throw Failure.changedConfiguration }
                omit = true
            } else if type == 39, checksAmbientEnvironment || !staticMetadata.isEmpty {
                if checksAmbientEnvironment, let value = try Self.packetAmbientEnvironment(packet, payload: payload),
                   value != ambientEnvironment { throw Failure.changedConfiguration }
                omit = !staticMetadata.isEmpty && staticMetadata.contains(Data(packet[payload]))
            }
            if omit { removed = true } else { kept.append(extent) }
        }
        guard !sawHDR10Plus || sawPicture,
              hdr10Plus != true || !startsFragment || sawHDR10Plus else { throw Failure.changedConfiguration }
        guard !requiresDolbyVisionRPU || rpuCount == 1 else { throw Failure.changedConfiguration }
        guard removed else { return nil }
        guard !kept.isEmpty else { throw Failure.invalidPacket }
        var result = Data()
        result.reserveCapacity(kept.reduce(0) { $0 + $1.count })
        for range in kept { result.append(contentsOf: packet[range]) }
        return result
    }

    private func visitUnits(in packet: UnsafeRawBufferPointer, _ body: (Int, Range<Int>, Range<Int>) throws -> Void) throws {
        guard !packet.isEmpty, packet.count <= 64 * 1_024 * 1_024 else { throw Failure.invalidPacket }
        var offset = 0, units = 0
        while offset < packet.count {
            let start = offset
            guard lengthBytes <= packet.count - offset, units < 1_024 else { throw Failure.invalidPacket }
            var length = 0
            for index in 0..<lengthBytes { length = length * 256 + Int(packet[offset + index]) }
            offset += lengthBytes
            guard length >= 2, length <= packet.count - offset,
                  packet[offset] & 0x80 == 0, packet[offset + 1] & 7 > 0 else { throw Failure.invalidPacket }
            let end = offset + length
            try body(Int(packet[offset] >> 1 & 63), start..<end, offset..<end)
            offset = end; units += 1
        }
    }

    private static func packetAmbientEnvironment(_ packet: UnsafeRawBufferPointer, payload: Range<Int>) throws -> Data? {
        let offset = payload.lowerBound
        guard payload.count <= 1_048_576, packet[offset] & 1 == 0, packet[offset + 1] >> 3 == 0 else {
            throw Failure.invalidPacket
        }
        return try readAmbientEnvironment(fromPrefixSEI: Data(packet[payload]))
    }

    static func isValidAmbientEnvironment(_ payload: Data) -> Bool {
        let bytes = Array(payload.prefix(9))
        guard bytes.count == 8, bytes.prefix(4).contains(where: { $0 != 0 }) else { return false }
        return UInt16(bytes[4]) << 8 | UInt16(bytes[5]) <= 50_000
            && UInt16(bytes[6]) << 8 | UInt16(bytes[7]) <= 50_000
    }

    /// HEVC prefix SEI type 148 uses the same eight bytes as the ISO amve box.
    private static func readAmbientEnvironment(fromPrefixSEI nal: Data) throws -> Data? {
        var rbsp: [UInt8] = [], zeros = 0
        var bytes = nal.dropFirst(2).makeIterator()
        while let byte = bytes.next() {
            if zeros == 2 && byte <= 3 {
                guard byte == 3, let escaped = bytes.next(), escaped <= 3 else { throw Failure.invalidConfiguration }
                rbsp.append(escaped); zeros = escaped == 0 ? 1 : 0
            } else {
                rbsp.append(byte); zeros = byte == 0 ? zeros + 1 : 0
            }
        }
        var offset = 0, ambient: Data?
        func readExtendedValue() throws -> Int {
            var value = 0
            while offset < rbsp.count {
                let byte = rbsp[offset]; offset += 1
                value += Int(byte)
                if byte != 255 { return value }
            }
            throw Failure.invalidConfiguration
        }
        while offset < rbsp.count {
            if rbsp[offset] == 128, rbsp[(offset + 1)...].allSatisfy({ $0 == 0 }) { return ambient }
            let type = try readExtendedValue(), size = try readExtendedValue()
            guard size <= rbsp.count - offset else { throw Failure.invalidConfiguration }
            if type == 148 {
                guard size == 8 else { throw Failure.invalidConfiguration }
                let value = Data(rbsp[offset..<(offset + size)])
                guard isValidAmbientEnvironment(value), ambient == nil || ambient == value else { throw Failure.invalidConfiguration }
                ambient = value
            }
            offset += size
        }
        throw Failure.invalidConfiguration
    }

    private static func isStaticMetadata(_ nal: Data) -> Bool {
        var bytes: [UInt8] = [], zeros = 0
        for byte in nal.dropFirst(2) {
            if byte == 3, zeros >= 2 { zeros = 0; continue }
            bytes.append(byte); zeros = byte == 0 ? zeros + 1 : 0
        }
        var offset = 0, count = 0
        while offset < bytes.count {
            if bytes[offset] == 128, bytes[(offset + 1)...].allSatisfy({ $0 == 0 }) { return count > 0 }
            var type = 0, size = 0
            while offset < bytes.count, bytes[offset] == 255 { type += 255; offset += 1 }
            guard offset < bytes.count else { return false }
            type += Int(bytes[offset]); offset += 1
            while offset < bytes.count, bytes[offset] == 255 { size += 255; offset += 1 }
            guard offset < bytes.count else { return false }
            size += Int(bytes[offset]); offset += 1
            guard (type == 137 && size == 24) || (type == 144 && size == 4), size <= bytes.count - offset else { return false }
            offset += size; count += 1
        }
        return false
    }
}
