import Foundation

/// Read-only 2048-byte UDF volume, physical and metadata partition maps.
/// ECMA-167 parts 3/4, UDF 2.60 §2.2.10. No mounting, volume writes,
/// symbolic links, alternate streams, device files or external references.
final class NativeUDFVolume {
    private static let sector: Int64 = 2_048
    private typealias Failure = NativeDiscSource.Failure
    private struct Address: Hashable {
        let partition: Int
        let block: Int64
        init(partition: Int, block: Int64) { self.partition = partition; self.block = block }
        init(_ bytes: [UInt8], at p: Int) {
            partition = bytes.udf16(p + 8)
            block = Int64(bytes.udf32(p + 4))
        }
    }

    private let image: NativeDiscFile
    private var maps = [Int: NativeDiscFile]()
    private var root = Address(partition: 0, block: 0)
    private var entries = [Address: [String: Address]]()
    private var remaining = 48 * 1_024 * 1_024

    init(image: NativeDiscFile) throws {
        self.image = image
        let sector = Self.sector
        let anchor = try image.read(at: 256 * sector, count: Int(sector))
        guard anchor.udfTag(2) else { throw Failure.unrecognized }
        let sequence = Int64(anchor.udf32(20))
        let count = anchor.udf32(16) / Int(sector)
        guard (1...256).contains(count) else { throw Failure.unrecognized }
        var physical = [Int: NativeDiscFile](), logical: [UInt8]?
        for i in 0..<count {
            let b = try image.read(at: (sequence + Int64(i)) * sector, count: Int(sector))
            if b.udfTag(8) { break }
            if b.udfTag(5) {
                let offset = Int64(b.udf32(188)) * sector
                let length = Int64(b.udf32(192)) * sector
                physical[b.udf16(22)] = try NativeDiscFile(image: image, length: length, extents: [.init(start: offset, length: length)])
            } else if b.udfTag(6) { logical = b }
        }
        guard let b = logical, b.udf32(212) == sector, (1...8).contains(b.udf32(268)),
              (1...1_608).contains(b.udf32(264)) else { throw Failure.unrecognized }
        var p = 440
        let limit = p + b.udf32(264)
        var metadata = [(map: Int, partition: Int, block: Int64, mirror: Int64)]()
        var numbers = [Int: Int]()
        for index in 0..<b.udf32(268) {
            guard p + 2 <= limit else { throw Failure.unrecognized }
            let n = Int(b[p + 1])
            guard p + n <= limit else { throw Failure.unrecognized }
            if b[p] == 1, n == 6, let file = physical[b.udf16(p + 4)] {
                numbers[b.udf16(p + 4)] = index
                maps[index] = file
            } else if b[p] == 2, n == 64, b[(p + 5)..<(p + 28)].starts(with: "*UDF Metadata Partition".utf8) {
                metadata.append((index, b.udf16(p + 38), Int64(b.udf32(p + 40)), Int64(b.udf32(p + 44))))
            } else { throw Failure.unrecognized }
            p += n
        }
        guard p == limit else { throw Failure.unrecognized }
        for entry in metadata {
            guard let index = numbers[entry.partition] else { throw Failure.unrecognized }
            do {
                maps[entry.map] = try file(at: Address(partition: index, block: entry.block), kind: 250)
            } catch Failure.unrecognized {
                maps[entry.map] = try file(at: Address(partition: index, block: entry.mirror), kind: 251)
            }
        }
        let set = try block(Address(b, at: 248))
        guard set.udfTag(256) else { throw Failure.unrecognized }
        root = Address(set, at: 400)
    }

    private func block(_ address: Address) throws -> [UInt8] {
        guard let file = maps[address.partition], remaining >= 2_048 else { throw Failure.unrecognized }
        remaining -= 2_048
        return try file.read(at: address.block * Self.sector, count: 2_048)
    }

    private func file(at address: Address, kind: UInt8) throws -> NativeDiscFile {
        let b = try block(address)
        let header = b.udfTag(266) ? 216 : 176
        guard header == 216 || b.udfTag(261), b[27] == kind else { throw Failure.unrecognized }
        let logical = Int64(b.udf32(56)) | Int64(b.udf32(60)) << 32
        guard logical >= 0, logical <= image.length else { throw Failure.unrecognized }
        let format = b.udf16(34) & 7
        let begin = header + b.udf32(header - 8)
        let count = b.udf32(header - 4)
        guard begin + count <= b.count else { throw Failure.unrecognized }
        var extents = [NativeDiscFile.Extent]()
        func append(partition: Int, offset: Int64, length: Int64) throws {
            guard let file = maps[partition], offset >= 0, length > 0, offset <= file.length - length else {
                throw Failure.unrecognized
            }
            var skip = offset, left = length
            for extent in file.extents {
                if skip >= extent.length { skip -= extent.length; continue }
                let take = min(left, extent.length - skip)
                guard extents.count < 65_536 else { throw Failure.unrecognized }
                extents.append(.init(start: extent.start + skip, length: take))
                left -= take
                if left == 0 { return }
                skip = 0
            }
            throw Failure.unrecognized
        }
        if format == 3 {
            guard logical > 0, logical <= count else { throw Failure.unrecognized }
            try append(partition: address.partition, offset: address.block * Self.sector + Int64(begin), length: logical)
        } else {
            guard format == 0 || format == 1 else { throw Failure.unrecognized }
            let step = format == 0 ? 8 : 16
            var descriptors = Array(b[begin..<(begin + count)])
            var visited = Set<Address>()
            while !descriptors.isEmpty {
                try Task.checkCancellation()
                guard descriptors.count % step == 0 else { throw Failure.unrecognized }
                var next: [UInt8] = []
                for i in stride(from: 0, to: descriptors.count, by: step) {
                    let size = descriptors.udf32(i), mode = size >> 30
                    let bytes = Int64(size & 0x3fff_ffff)
                    let number = Int64(descriptors.udf32(i + 4))
                    let part = format == 0 ? address.partition : descriptors.udf16(i + 8)
                    if mode == 3 {
                        let link = Address(partition: part, block: number)
                        guard i + step == descriptors.count, visited.count < 512, visited.insert(link).inserted else {
                            throw Failure.unrecognized
                        }
                        let area = try block(link)
                        guard area.udfTag(258), area.udf32(20) <= 2_024 else { throw Failure.unrecognized }
                        next = Array(area[24..<(24 + area.udf32(20))])
                    } else {
                        guard mode == 0 else { throw Failure.unrecognized }
                        try append(partition: part, offset: number * Self.sector, length: bytes)
                    }
                }
                descriptors = next
            }
        }
        return try NativeDiscFile(image: image, length: logical, extents: extents)
    }

    private func children(_ address: Address) throws -> [String: Address] {
        if let cached = entries[address] { return cached }
        let directory = try file(at: address, kind: 4)
        guard directory.length <= 4 * 1_024 * 1_024, directory.length <= remaining else { throw Failure.unrecognized }
        remaining -= Int(directory.length)
        let b = try directory.read(at: 0, count: Int(directory.length))
        var p = 0, result = [String: Address]()
        while p < b.count {
            try Task.checkCancellation()
            guard p + 38 <= b.count, b.udfTag(257, at: p) else { throw Failure.unrecognized }
            let n = Int(b[p + 19]), start = p + 38 + b.udf16(p + 36)
            guard start + n <= b.count else { throw Failure.unrecognized }
            let next = (start + n + 3) & ~3
            defer { p = next }
            // Skip deleted and parent entries. Only ASCII disc structure
            // components are ever queried. Never follow directory symlinks.
            guard b[p + 18] & 0x0c == 0, n > 1 else { continue }
            var name: [UInt8] = []
            if b[start] == 8 { name = Array(b[(start + 1)..<(start + n)]) }
            else if b[start] == 16 && n % 2 == 1 {
                for i in stride(from: start + 1, to: start + n, by: 2) {
                    if b[i] != 0 { name.removeAll(); break }
                    name.append(b[i + 1])
                }
            }
            guard !name.isEmpty, name.allSatisfy({ (32...126).contains($0) }) else { continue }
            let key = String(decoding: name, as: UTF8.self).uppercased()
            guard result[key] == nil else { throw Failure.unrecognized }
            result[key] = Address(b, at: p + 20)
        }
        entries[address] = result
        return result
    }

    private func lookup(_ path: [String]) throws -> Address {
        var address = root
        for component in path {
            guard let next = try children(address)[component.uppercased()] else { throw Failure.unrecognized }
            address = next
        }
        return address
    }

    func names(_ path: [String]) throws -> [String] { Array(try children(lookup(path)).keys) }
    func regular(_ path: [String]) throws -> NativeDiscFile { try file(at: lookup(path), kind: 5) }
}

private extension Array where Element == UInt8 {
    func udf16(_ p: Int) -> Int { Int(self[p]) | Int(self[p + 1]) << 8 }
    func udf32(_ p: Int) -> Int { udf16(p) | udf16(p + 2) << 16 }

    func udfTag(_ id: Int, at p: Int = 0) -> Bool {
        guard p + 16 <= count, udf16(p) == id, (2...3).contains(udf16(p + 2)) else { return false }
        var sum: UInt8 = 0
        for i in 0..<16 where i != 4 { sum &+= self[p + i] }
        return sum == self[p + 4]
    }
}
