import Foundation

/// A closed resource namespace, not a filesystem or upstream URL. A playback
/// session supplies these resources without exposing its source authorization.
enum NativeMediaLoopbackResource: Hashable, Sendable {
    case master
    case playlist(track: Int32)
    case initialization(track: Int32)
    case segment(track: Int32, sequence: Int)
    case subtitle(track: Int32, sequence: Int)

    var path: String {
        switch self {
        case .master: return "master.m3u8"
        case .playlist(let track): return "t\(track)/index.m3u8"
        case .initialization(let track): return "t\(track)/init.mp4"
        case .segment(let track, let sequence): return "t\(track)/s\(sequence).m4s"
        case .subtitle(let track, let sequence): return "t\(track)/s\(sequence).vtt"
        }
    }

    var contentType: String {
        switch self {
        case .master, .playlist: return "application/vnd.apple.mpegurl"
        case .initialization, .segment: return "video/mp4"
        case .subtitle: return "text/vtt; charset=utf-8"
        }
    }

    var maximumBytes: Int {
        switch self {
        case .master, .playlist: return 1_024 * 1_024
        case .initialization, .segment: return 16 * 1_024 * 1_024
        case .subtitle: return 512 * 1_024
        }
    }

    init?(path: String) {
        if path == "master.m3u8" { self = .master; return }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2, components[0].first == "t",
              let track = Self.number(components[0].dropFirst(), maximum: 31) else { return nil }
        let name = components[1]
        if name == "index.m3u8" { self = .playlist(track: Int32(track)); return }
        if name == "init.mp4" { self = .initialization(track: Int32(track)); return }
        guard name.first == "s", let dot = name.firstIndex(of: "."),
              let sequence = Self.number(name[name.index(after: name.startIndex)..<dot], maximum: 99_999) else { return nil }
        switch name[dot...] {
        case ".m4s": self = .segment(track: Int32(track), sequence: sequence)
        case ".vtt": self = .subtitle(track: Int32(track), sequence: sequence)
        default: return nil
        }
    }

    private static func number(_ text: Substring, maximum: Int) -> Int? {
        guard !text.isEmpty, text.count <= 5, text == "0" || text.first != "0",
              text.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(text), value <= maximum else { return nil }
        return value
    }
}

struct NativeMediaLoopbackRequest: Sendable {
    enum Failure: Error, Equatable { case malformed, forbidden, notFound, methodNotAllowed, invalidRange }
    enum ByteRange: Equatable, Sendable {
        case bounded(Int, Int), from(Int), suffix(Int)

        func resolve(length: Int) throws -> Range<Int> {
            guard length > 0 else { throw Failure.invalidRange }
            switch self {
            case .bounded(let start, let end):
                guard start >= 0, start < length, end >= start else { throw Failure.invalidRange }
                return start..<(min(end, length - 1) + 1)
            case .from(let start):
                guard start >= 0, start < length else { throw Failure.invalidRange }
                return start..<length
            case .suffix(let count):
                guard count > 0 else { throw Failure.invalidRange }
                return max(0, length - count)..<length
            }
        }

        init(_ text: String) throws {
            guard text.hasPrefix("bytes="), text.count <= 64 else { throw Failure.invalidRange }
            let fields = text.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard fields.count == 2 else { throw Failure.invalidRange }
            func integer(_ value: Substring) throws -> Int {
                guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(value) else { throw Failure.invalidRange }
                return number
            }
            if fields[0].isEmpty {
                let count = try integer(fields[1]); guard count > 0 else { throw Failure.invalidRange }
                self = .suffix(count)
            } else {
                let start = try integer(fields[0])
                if fields[1].isEmpty { self = .from(start) }
                else {
                    let end = try integer(fields[1]); guard end >= start else { throw Failure.invalidRange }
                    self = .bounded(start, end)
                }
            }
        }
    }

    static let maximumHeaderBytes = 16 * 1_024
    let resource: NativeMediaLoopbackResource
    let isHead: Bool
    let range: ByteRange?

    init(header: Data, capability: String, port: UInt16) throws {
        guard header.count <= Self.maximumHeaderBytes, header.count >= 4,
              header.suffix(4) == Data("\r\n\r\n".utf8),
              header.utf8ASCIIWithoutControls,
              let text = String(data: header.dropLast(4), encoding: .ascii) else { throw Failure.malformed }
        // CRLF is one Swift Character. Remove the four framing bytes before
        // conversion, or a last Host/Range field loses two valid characters.
        let lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty, lines.count <= 65, !lines.contains(where: { $0.isEmpty }) else { throw Failure.malformed }
        let request = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard request.count == 3, request[2] == "HTTP/1.1" else { throw Failure.malformed }
        guard request[0] == "GET" || request[0] == "HEAD" else { throw Failure.methodNotAllowed }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard line.utf8.allSatisfy({ (32...126).contains($0) || $0 == 9 }),
                  let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw Failure.malformed }
            let key = String(line[..<colon]).lowercased()
            guard key.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  fields[key] == nil else { throw Failure.malformed }
            fields[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard fields["host"] == "127.0.0.1:\(port)" else { throw Failure.forbidden }
        guard fields["origin"] == nil, fields["authorization"] == nil, fields["cookie"] == nil else { throw Failure.forbidden }
        guard fields["transfer-encoding"] == nil, fields["content-length"] == nil || fields["content-length"] == "0" else { throw Failure.malformed }
        let prefix = "/vp/\(capability)/"
        guard request[1].hasPrefix(prefix),
              let resource = NativeMediaLoopbackResource(path: String(request[1].dropFirst(prefix.count))) else { throw Failure.notFound }
        self.resource = resource
        isHead = request[0] == "HEAD"
        // Range applies to GET. With no published validator, If-Range cannot
        // match; serve the complete representation instead of a stale slice.
        range = !isHead && fields["if-range"] == nil ? try fields["range"].map(ByteRange.init) : nil
    }
}

private extension Data {
    var utf8ASCIIWithoutControls: Bool {
        allSatisfy { (32...126).contains($0) || $0 == 13 || $0 == 10 || $0 == 9 }
    }
}
