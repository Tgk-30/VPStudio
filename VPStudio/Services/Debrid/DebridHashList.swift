import Foundation
import zlib

/// Only the v1 info hash and an optional label cross the clipboard. No
/// transfer IDs, provider links, tracker parameters or account details.
struct DebridHashList: Sendable {
    static let prefix = "dshl1:"
    static let maximumCharacters = 256 * 1024
    static let maximumBytes = 4 * 1024 * 1024
    static let maximumCount = 10_000

    enum Failure: Error, Equatable {
        case empty, invalid, tooLarge, changed, noMatches, noIndexers
    }

    struct Entry: Identifiable, Equatable, Sendable, Encodable {
        let id: String
        let name: String?

        enum CodingKeys: String, CodingKey {
            case id = "h", name = "n"
        }

        init?(hash: String, name: String? = nil) {
            let candidate = hash.trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidate.utf8.count == 40,
                  let normalized = DebridHashValidator.normalizedInfoHash(candidate) else { return nil }
            id = normalized
            if let name, !name.contains("://"), !name.localizedCaseInsensitiveContains("magnet:"),
               !name.contains("?"), !name.contains("=") {
                self.name = DebridCloudTransfer.displayText(name)
            } else {
                self.name = nil
            }
        }
    }

    let entries: [Entry]
    let omitted: Int

    init(transfers: [DebridCloudTransfer]) {
        self.init(candidates: transfers.map { row in
            row.hash.flatMap { Entry(hash: $0, name: row.title) }
        })
    }

    init(candidates: [Entry?]) {
        var seen = Set<String>()
        entries = candidates.compactMap { entry in
            guard let entry, seen.insert(entry.id).inserted else { return nil }
            return entry
        }
        omitted = candidates.count - entries.count
    }

    private struct Payload: Encodable {
        let v = 1
        let items: [Entry]
    }

    private struct Parsed: Decodable {
        enum Keys: String, CodingKey { case v, items }
        let list: DebridHashList

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            guard try fields.decode(Int.self, forKey: .v) == 1 else { throw Failure.invalid }
            var items = try fields.nestedUnkeyedContainer(forKey: .items)
            guard let count = items.count, count <= maximumCount else { throw Failure.tooLarge }
            var candidates: [Entry?] = []
            while !items.isAtEnd {
                let record = try items.superDecoder()
                guard let row = try? record.container(keyedBy: Entry.CodingKeys.self),
                      let hash = try? row.decode(String.self, forKey: .id) else {
                    candidates.append(nil)
                    continue
                }
                candidates.append(Entry(hash: hash, name: try? row.decode(String.self, forKey: .name)))
            }
            list = DebridHashList(candidates: candidates)
        }
    }

    @concurrent static func parse(_ input: String) async throws -> Self {
        guard input.utf8.count <= maximumCharacters + 64 else { throw Failure.tooLarge }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let list: Self
        if text.hasPrefix(prefix) {
            let body = text.dropFirst(prefix.count)
            guard body.utf8.count <= maximumCharacters else { throw Failure.tooLarge }
            var base64 = body.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            base64 += String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
            guard let data = Data(base64Encoded: base64), !data.isEmpty else { throw Failure.invalid }
            let json = try expand(data)
            do { list = try JSONDecoder().decode(Parsed.self, from: json).list }
            catch let error as Failure { throw error }
            catch { throw Failure.invalid }
        } else {
            // Do not truncate a 64-character v2 hash or extract a token from a URL.
            let tokens = text.split { $0.isWhitespace || $0 == "," || $0 == ";" }
            guard tokens.count <= maximumCount else { throw Failure.tooLarge }
            list = Self(candidates: tokens.map { Entry(hash: String($0)) })
        }
        try Task.checkCancellation()
        guard !list.entries.isEmpty else { throw Failure.empty }
        return list
    }

    @concurrent static func encode(_ entries: [Entry], includeNames: Bool) async throws -> String {
        guard entries.count <= maximumCount else { throw Failure.tooLarge }
        let items = Self(candidates: entries.map { includeNames ? $0 : Entry(hash: $0.id) }).entries
        guard !items.isEmpty else { throw Failure.empty }
        let json = try JSONEncoder().encode(Payload(items: items))
        guard json.count <= maximumBytes else { throw Failure.tooLarge }
        var length = compressBound(uLong(json.count))
        var bytes = Data(count: Int(length))
        let status = bytes.withUnsafeMutableBytes { buffer in
            json.withUnsafeBytes { input in
                compress2(buffer.bindMemory(to: Bytef.self).baseAddress, &length,
                          input.bindMemory(to: Bytef.self).baseAddress, uLong(input.count), Z_DEFAULT_COMPRESSION)
            }
        }
        guard status == Z_OK else { throw Failure.invalid }
        try Task.checkCancellation()
        let body = bytes.prefix(Int(length)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard body.utf8.count <= maximumCharacters else { throw Failure.tooLarge }
        return prefix + body
    }

    private static func expand(_ data: Data) throws -> Data {
        // Mac uses pako.deflate (zlib envelope), but also accepts gzip.
        // Read one extra byte so a stream over the limit cannot look complete.
        var output = Data(count: maximumBytes + 1)
        var stream = z_stream()
        guard inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw Failure.invalid
        }
        defer { inflateEnd(&stream) }
        let status = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { input in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(destination.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard stream.total_out <= maximumBytes else { throw Failure.tooLarge }
        guard status == Z_STREAM_END, stream.avail_in == 0 else { throw Failure.invalid }
        output.count = Int(stream.total_out)
        return output
    }
}

protocol DebridCloudTransferAdding: DebridCloudTransferProviding {
    /// A confirmed, single attempt. It must not unlock a stream or select files.
    func addCloudTransfer(_ entry: DebridHashList.Entry) async throws
}
