import Foundation

/// NFSv3 over TCP, anonymous AUTH_SYS only. No port mapper, writes, locking,
/// symlink traversal or server referral. The address names the export and
/// mountd's TCP port; file operations use the same host on port 2049.
struct NFSSource: Sendable {
    struct Cursor: Sendable {
        let cookie: UInt64
        let verifier: UInt64
    }

    struct Version: Hashable, Sendable {
        let size: Int64
        let fileID: UInt64
        let modified: UInt64
        let changed: UInt64
    }

    private struct Attributes {
        let type: UInt32
        let version: Version
    }

    let endpoint: ShareEndpoint
    let connect: ShareTCP.Connect

    init(address: String, connect: @escaping ShareTCP.Connect = ShareTCP.connect) throws {
        endpoint = try ShareEndpoint(address: address, scheme: "nfs", defaultPort: 20048)
        guard SourceAddressPolicy.allowsUnencrypted(endpoint.host), endpoint.root.utf8.count <= 1024 else { throw SourceIssue.address }
        self.connect = connect
    }

    private func mount() async throws -> Data {
        try endpoint.checkMode()
        let socket = try connect(endpoint, endpoint.port)
        defer { socket.close() }
        var arguments = XDR()
        arguments.putOpaque(Data(endpoint.root.utf8))
        var reply = try await RPC(socket: socket).call(.mount, arguments: arguments)
        let handle = try reply.handle()
        let count = try reply.word()
        guard count <= 32 else { throw SourceIssue.invalidResponse }
        var allowed = false
        for _ in 0..<count {
            let flavor = try reply.word()
            if flavor == 1 { allowed = true }
        }
        guard allowed else { throw SourceIssue.exportAccess }
        return handle
    }

    private func lookup(_ path: String, using rpc: RPC, root: Data, folder: Bool) async throws -> (Data, Version?) {
        _ = try endpoint.path(path)
        let components = path.split(separator: "/")
        guard components.count <= 32 else { throw SourceIssue.address }
        var handle = root
        var version: Version?
        for (index, name) in components.enumerated() {
            guard name.utf8.count <= 255 else { throw SourceIssue.address }
            var arguments = XDR()
            arguments.putOpaque(handle)
            arguments.putOpaque(Data(name.utf8))
            var reply = try await rpc.call(.lookup, arguments: arguments)
            handle = try reply.handle()
            guard let attr = try reply.attributes(),
                  attr.type == (folder || index + 1 < components.count ? 2 : 1) else { throw SourceIssue.changed }
            version = attr.version
        }
        return (handle, version)
    }

    func page(path: String, cursor: Cursor? = nil, offset: Int = 0) async throws -> ServerPage {
        let root = try await mount()
        let socket = try connect(endpoint, 2049)
        defer { socket.close() }
        let rpc = RPC(socket: socket)
        let (folder, _) = try await lookup(path, using: rpc, root: root, folder: true)
        var arguments = XDR()
        arguments.putOpaque(folder)
        arguments.putLong(cursor?.cookie ?? 0)
        arguments.putLong(cursor?.verifier ?? 0)
        arguments.put(8192)
        arguments.put(32 * 1024)
        var reply = try await rpc.call(.list, arguments: arguments)
        _ = try reply.attributes()
        let verifier = try reply.long()
        guard cursor == nil || cursor?.verifier == verifier else { throw SourceIssue.changed }
        var cookie = cursor?.cookie ?? 0
        var rows = [SourceItem]()
        var seen = Set<String>()
        while try reply.flag() {
            try Task.checkCancellation()
            _ = try reply.long()
            let nameData = try reply.opaque(maximum: 255)
            cookie = try reply.long()
            let attr = try reply.attributes()
            if try reply.flag() { _ = try reply.handle() }
            guard let name = String(data: nameData, encoding: .utf8), SourceItem.isLeaf(name),
                  let attr, attr.type == 1 || attr.type == 2, seen.insert(name).inserted else { continue }
            let id = path.isEmpty ? name : path + "/" + name
            let modified = Date(timeIntervalSince1970: Double(attr.version.modified >> 32))
            rows.append(SourceItem(id: id, name: name, isFolder: attr.type == 2,
                                   size: attr.type == 1 ? attr.version.size : nil,
                                   modified: modified, nfsVersion: attr.version))
        }
        let eof = try reply.flag()
        guard eof || cookie != (cursor?.cookie ?? 0), offset >= 0, offset < 100_000 else { throw SourceIssue.invalidResponse }
        return ServerPage(rows: rows, nextOffset: eof ? nil : offset + 1,
                          nfsCursor: eof ? nil : Cursor(cookie: cookie, verifier: verifier))
    }

    func open(_ item: SourceItem, siblings: [SourceItem] = []) async throws -> SourceRangeInput {
        guard item.playable, let expected = item.nfsVersion else { throw SourceIssue.unsupported }
        let root = try await mount()
        let file: Data
        do {
            let socket = try connect(endpoint, 2049)
            defer { socket.close() }
            let (handle, version) = try await lookup(item.id, using: RPC(socket: socket), root: root, folder: false)
            guard expected == version else { throw SourceIssue.changed }
            file = handle
        }
        let captions = try await SourceSiblingSubtitles.load(for: item, siblings: siblings,
                                                             size: { $0.nfsVersion?.size }) { sibling, bytes in
            try await readWhole(sibling, root: root, bytes: bytes)
        }
        return try SourceRangeInput(length: expected.size, chunkBytes: 1024 * 1024, subtitles: captions,
                                    checkMode: { try endpoint.checkMode() }) { range in
            try endpoint.checkMode()
            let reader = try connect(endpoint, 2049)
            defer { reader.close() }
            return try await Self.read(file, expected: expected, range: range, using: RPC(socket: reader))
        }
    }

    /// One small file read whole, pinned to the version it was listed with.
    private func readWhole(_ item: SourceItem, root: Data, bytes: Int) async throws -> Data {
        guard let expected = item.nfsVersion, expected.size == Int64(bytes) else { throw SourceIssue.changed }
        try endpoint.checkMode()
        let socket = try connect(endpoint, 2049)
        defer { socket.close() }
        let rpc = RPC(socket: socket)
        let (file, version) = try await lookup(item.id, using: rpc, root: root, folder: false)
        guard expected == version else { throw SourceIssue.changed }
        return try await Self.read(file, expected: expected, range: 0..<expected.size, using: rpc)
    }

    private static func read(_ file: Data, expected: Version, range: Range<Int64>, using rpc: RPC) async throws -> Data {
        var result = Data()
        var offset = range.lowerBound
        var calls = 0
        while offset < range.upperBound {
            try Task.checkCancellation()
            guard calls < 64 else { throw SourceIssue.range }
            calls += 1
            let count = min(64 * 1024, Int(range.upperBound - offset))
            var arguments = XDR()
            arguments.putOpaque(file)
            arguments.putLong(UInt64(offset))
            arguments.put(UInt32(count))
            var reply = try await rpc.call(.read, arguments: arguments)
            guard try reply.attributes()?.version == expected else { throw SourceIssue.changed }
            let reported = try reply.word()
            let eof = try reply.flag()
            let data = try reply.opaque(maximum: count)
            guard !data.isEmpty, data.count == reported else { throw SourceIssue.range }
            result.append(data)
            offset += Int64(data.count)
            if eof && offset != expected.size { throw SourceIssue.changed }
        }
        return result
    }

    private struct RPC {
        enum Operation { case mount, lookup, list, read }
        let socket: any ShareSocket

        func call(_ operation: Operation, arguments: XDR) async throws -> XDR {
            let xid = UInt32.random(in: .min ... .max)
            var packet = XDR()
            packet.put(xid)
            packet.put(0) // CALL
            packet.put(2) // RPC version
            packet.put(operation == .mount ? 100005 : 100003)
            packet.put(3)
            switch operation {
            case .mount: packet.put(1)
            case .lookup: packet.put(3)
            case .list: packet.put(17)
            case .read: packet.put(6)
            }
            var auth = XDR()
            auth.put(xid)
            auth.putOpaque(Data("VPStudio".utf8))
            auth.put(65534)
            auth.put(65534)
            auth.put(0)
            packet.put(1)
            packet.putOpaque(auth.bytes)
            packet.put(0)
            packet.put(0)
            packet.bytes.append(arguments.bytes)
            var framed = XDR()
            framed.put(0x80000000 | UInt32(packet.bytes.count))
            framed.bytes.append(packet.bytes)
            try await socket.send(framed.bytes)
            var response = XDR()
            for fragment in 0..<16 {
                var header = XDR(bytes: try await exact(4))
                let marker = try header.word()
                let count = Int(marker & 0x7fffffff)
                guard count > 0, count <= 128 * 1024 - response.bytes.count else { throw SourceIssue.invalidResponse }
                response.bytes.append(try await exact(count))
                if marker & 0x80000000 != 0 { break }
                if fragment == 15 { throw SourceIssue.invalidResponse }
            }
            guard try response.word() == xid, try response.word() == 1 else { throw SourceIssue.invalidResponse }
            guard try response.word() == 0 else { throw SourceIssue.authentication }
            _ = try response.word()
            _ = try response.opaque(maximum: 400)
            guard try response.word() == 0 else { throw SourceIssue.invalidResponse }
            switch try response.word() {
            case 0: return response
            case 1, 13: throw SourceIssue.exportAccess
            case 2, 20, 70: throw SourceIssue.missing
            case 10003: throw SourceIssue.changed
            default: throw SourceIssue.invalidResponse
            }
        }

        private func exact(_ count: Int) async throws -> Data {
            var result = Data()
            while result.count < count {
                let bytes = try await socket.receive(maximum: count - result.count)
                guard !bytes.isEmpty else { throw SourceIssue.unavailable }
                result.append(bytes)
            }
            return result
        }
    }

    private struct XDR {
        var bytes = Data()
        var position = 0
        mutating func put(_ value: UInt32) {
            withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
        }
        mutating func putLong(_ value: UInt64) {
            put(UInt32(value >> 32))
            put(UInt32(truncatingIfNeeded: value))
        }
        mutating func putOpaque(_ value: Data) {
            put(UInt32(value.count))
            bytes.append(value)
            bytes.append(Data(repeating: 0, count: (4 - value.count % 4) % 4))
        }
        mutating func word() throws -> UInt32 {
            guard bytes.count - position >= 4 else { throw SourceIssue.invalidResponse }
            defer { position += 4 }
            return bytes.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: position, as: UInt32.self)) }
        }
        mutating func long() throws -> UInt64 {
            let high = try word()
            return try (UInt64(high) << 32) | UInt64(word())
        }
        mutating func flag() throws -> Bool {
            let value = try word()
            guard value <= 1 else { throw SourceIssue.invalidResponse }
            return value == 1
        }
        mutating func opaque(maximum: Int) throws -> Data {
            let length = Int(try word())
            let padded = (length + 3) & ~3
            guard length <= maximum, bytes.count - position >= padded else { throw SourceIssue.invalidResponse }
            defer { position += padded }
            return bytes.subdata(in: position..<(position + length))
        }
        mutating func handle() throws -> Data {
            let data = try opaque(maximum: 64)
            guard !data.isEmpty else { throw SourceIssue.invalidResponse }
            return data
        }
        mutating func attributes() throws -> Attributes? {
            guard try flag() else { return nil }
            let type = try word()
            for _ in 0..<4 { _ = try word() } // mode, links, uid, gid
            guard let size = Int64(exactly: try long()) else { throw SourceIssue.invalidResponse }
            for _ in 0..<3 { _ = try long() } // allocated bytes, device, filesystem
            let fileID = try long()
            _ = try long() // atime
            let modified = try long()
            let changed = try long()
            return Attributes(type: type, version: Version(size: size, fileID: fileID, modified: modified, changed: changed))
        }
    }
}
