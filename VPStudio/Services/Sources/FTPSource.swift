import Foundation

/// Passive, binary FTP. A data channel is always opened to the viewer's
/// configured host; an EPSV reply supplies only the port.
struct FTPSource: Sendable {
    let endpoint: ShareEndpoint
    let account: SourceAccount?
    let connect: ShareTCP.Connect

    init(address: String, account: SourceAccount?, connect: @escaping ShareTCP.Connect = ShareTCP.connect) throws {
        let tls = address.lowercased().hasPrefix("ftps:")
        endpoint = try ShareEndpoint(address: address, scheme: tls ? "ftps" : "ftp", defaultPort: tls ? 990 : 21)
        if let account {
            // The address is at fault here, not the sign-in: the same answer as for HTTP.
            guard endpoint.tls || SourceAddressPolicy.allowsUnencrypted(endpoint.host) else { throw SourceIssue.address }
            guard !account.username.isEmpty,
                  [account.username, account.password].allSatisfy({
                      $0.utf8.count <= 1024 && $0.rangeOfCharacter(from: .controlCharacters) == nil
                  }) else { throw SourceIssue.authentication }
        }
        self.account = account
        self.connect = connect
    }

    /// Plain FTP to a place that is not the viewer's own network: only when they agree.
    var leavesOwnNetworkUnprotected: Bool { !endpoint.tls && LocalNetworkAddress.kind(of: endpoint.host) == nil }

    func contents(path: String) async throws -> [SourceItem] {
        let absolute = try endpoint.path(path)
        let control = try await login()
        defer { control.socket.close() }
        let data = try await passive(control)
        defer { data.close() }
        _ = try await control.command("MLSD " + absolute, accepts: [125, 150])
        let limit = 16 * 1024 * 1024
        var body = Data()
        while true {
            let bytes = try await data.receive(maximum: limit + 1 - body.count)
            if bytes.isEmpty { break }
            guard body.count + bytes.count <= limit else { throw SourceIssue.tooLarge }
            body.append(bytes)
        }
        _ = try await control.reply(accepts: [226, 250])
        guard let text = String(data: body, encoding: .utf8) else { throw SourceIssue.invalidResponse }
        var rows = [SourceItem]()
        var seen = Set<String>()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        for line in text.split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let name = String(parts[1])
            guard SourceItem.isLeaf(name) else { continue }
            var facts = [String: String]()
            for fact in parts[0].split(separator: ";") {
                let pair = fact.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { facts[pair[0].lowercased()] = String(pair[1]) }
            }
            guard let type = facts["type"]?.lowercased(), type == "file" || type == "dir",
                  seen.insert(name).inserted else { continue }
            let modified = facts["modify"].flatMap { formatter.date(from: String($0.prefix(14))) }
            let item = SourceItem(id: path.isEmpty ? name : path + "/" + name, name: name, isFolder: type == "dir",
                                  size: facts["size"].flatMap(Int64.init), modified: modified)
            rows.append(item)
        }
        return rows
    }

    func open(_ item: SourceItem, siblings: [SourceItem] = []) async throws -> SourceRangeInput {
        guard item.playable else { throw SourceIssue.unsupported }
        let path = try endpoint.path(item.id)
        let original: (length: Int64, modified: String)
        do {
            let control = try await login()
            defer { control.socket.close() }
            original = try await control.inspect(path)
        }
        guard item.size == nil || original.length == item.size else { throw SourceIssue.changed }
        let captions = try await SourceSiblingSubtitles.load(for: item, siblings: siblings, size: { $0.size }) { sibling, bytes in
            try await readWhole(sibling, bytes: bytes)
        }
        return try SourceRangeInput(length: original.length, subtitles: captions,
                                    checkMode: { try endpoint.checkMode() }) { range in
            let command = try await login()
            defer { command.socket.close() }
            let current = try await command.inspect(path)
            guard original == current else { throw SourceIssue.changed }
            let data = try await passive(command)
            defer { data.close() }
            if range.lowerBound > 0 {
                _ = try await command.command("REST \(range.lowerBound)", accepts: [350])
            }
            _ = try await command.command("RETR " + path, accepts: [125, 150])
            var body = Data()
            while body.count < range.count {
                let bytes = try await data.receive(maximum: range.count - body.count)
                guard !bytes.isEmpty else { throw SourceIssue.changed }
                body.append(bytes)
            }
            return body
        }
    }

    /// One small file read whole on its own connection, only at its listed size.
    private func readWhole(_ item: SourceItem, bytes: Int) async throws -> Data {
        let path = try endpoint.path(item.id)
        let control = try await login()
        defer { control.socket.close() }
        guard try await control.inspect(path).length == Int64(bytes) else { throw SourceIssue.changed }
        let data = try await passive(control)
        defer { data.close() }
        _ = try await control.command("RETR " + path, accepts: [125, 150])
        var body = Data()
        while body.count < bytes {
            let chunk = try await data.receive(maximum: bytes - body.count)
            guard !chunk.isEmpty else { throw SourceIssue.changed }
            body.append(chunk)
        }
        return body
    }

    private func login() async throws -> Control {
        try endpoint.checkMode()
        let control = Control(socket: try connect(endpoint, endpoint.port))
        do {
            _ = try await control.reply(accepts: [220])
            let user = try await control.command("USER " + (account?.username ?? "anonymous"), accepts: [230, 331])
            if user.hasPrefix("331") {
                _ = try await control.command("PASS " + (account?.password ?? "anonymous@"), accepts: [230])
            }
            if endpoint.tls {
                _ = try await control.command("PBSZ 0", accepts: [200])
                _ = try await control.command("PROT P", accepts: [200])
            }
            _ = try await control.command("TYPE I", accepts: [200])
            return control
        } catch {
            control.socket.close()
            throw error
        }
    }

    private func passive(_ control: Control) async throws -> any ShareSocket {
        let line = try await control.command("EPSV", accepts: [229])
        guard let start = line.firstIndex(of: "("), let end = line.lastIndex(of: ")"), start < end else {
            throw SourceIssue.invalidResponse
        }
        let value = line[line.index(after: start)..<end]
        guard let separator = value.first, value.prefix(3).allSatisfy({ $0 == separator }), value.last == separator,
              let port = UInt16(value.dropFirst(3).dropLast()), port >= 1024 else { throw SourceIssue.invalidResponse }
        try endpoint.checkMode()
        return try connect(endpoint, port)
    }

    private final class Control {
        let socket: any ShareSocket
        var buffer = Data()

        init(socket: any ShareSocket) { self.socket = socket }

        func inspect(_ path: String) async throws -> (length: Int64, modified: String) {
            let size = try await command("SIZE " + path, accepts: [213])
            let date = try await command("MDTM " + path, accepts: [213])
            guard let length = Int64(size.dropFirst(4)), length > 0, date.dropFirst(4).count >= 14 else {
                throw SourceIssue.invalidResponse
            }
            return (length, String(date.dropFirst(4)))
        }

        func command(_ text: String, accepts codes: [Int]) async throws -> String {
            try await socket.send(Data((text + "\r\n").utf8))
            return try await reply(accepts: codes)
        }

        func reply(accepts codes: [Int]) async throws -> String {
            var multiline: String?
            for _ in 0..<64 {
                while !buffer.contains(10) {
                    guard buffer.count < 8192 else { throw SourceIssue.invalidResponse }
                    let bytes = try await socket.receive(maximum: 8192 - buffer.count)
                    guard !bytes.isEmpty else { throw SourceIssue.unavailable }
                    buffer.append(bytes)
                }
                let bytes = buffer.prefix { $0 != 10 }
                let line = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .newlines)
                buffer.removeFirst(bytes.count + 1)
                if let multiline, !line.hasPrefix(multiline) { continue }
                guard let code = Int(line.prefix(3)) else { throw SourceIssue.invalidResponse }
                if line.dropFirst(3).first == "-" { multiline = "\(code) "; continue }
                switch code {
                case 530, 532: throw SourceIssue.authentication
                case 550: throw SourceIssue.missing
                case 421, 425, 426: throw SourceIssue.unavailable
                case 500, 501, 502, 504: throw SourceIssue.range
                default: guard codes.contains(code) else { throw SourceIssue.invalidResponse }
                }
                return line
            }
            throw SourceIssue.invalidResponse
        }
    }
}
