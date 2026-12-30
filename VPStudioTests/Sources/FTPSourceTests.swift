import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Read-only FTP and implicit FTPS")
struct FTPSourceTests {
    private final class Socket: ShareSocket, Sendable {
        let bytes: Mutex<Data>
        let observed: Mutex<[String]>
        init(_ data: Data) {
            bytes = Mutex(data)
            observed = Mutex([])
        }
        func send(_ data: Data) async throws {
            let text = String(decoding: data, as: UTF8.self)
            let verb = String(text.prefix { !$0.isWhitespace })
            observed.withLock { $0.append(verb == "REST" ? text.trimmingCharacters(in: .newlines) : verb) }
        }
        func receive(maximum: Int) async throws -> Data {
            bytes.withLock { buffer in
                let size = min(13, maximum, buffer.count)
                let result = Data(buffer.prefix(size))
                buffer.removeFirst(size)
                return result
            }
        }
        func close() {}
    }

    @Test(arguments: [false, true])
    func readsAnMLSDPageAndRestartsAtTheRequestedOffset(tls: Bool) async throws {
        let login = "220-Ready\r\n220 Online\r\n331 Login\r\n230 Welcome\r\n"
            + (tls ? "200 OK\r\n200 OK\r\n" : "") + "200 Binary\r\n"
        let passive = "229 Extended (|||55001|)\r\n"
        let inspect = "213 10000000\r\n213 20261201003000\r\n"
        let list = Socket(Data((login + passive + "150 Opening\r\n226 Complete\r\n").utf8))
        let rows = Socket(Data("type=cdir; .\r\ntype=dir; Shows\r\ntype=file;size=10000000; My Film.mkv\r\n".utf8))
        let info = Socket(Data((login + inspect).utf8))
        let transfer = Socket(Data((login + inspect + passive + "350 Restart\r\n150 Data\r\n").utf8))
        let body = Socket(Data([1, 2, 3, 4]))
        let queue = Mutex([list, rows, info, transfer, body])
        let service = try FTPSource(address: (tls ? "ftps" : "ftp") + "://127.0.0.1/movies", account: nil) { endpoint, port in
            guard endpoint.host == "127.0.0.1", endpoint.tls == tls else { throw SourceIssue.address }
            return try queue.withLock { sockets in
                guard !sockets.isEmpty else { throw SourceIssue.unavailable }
                let socket = sockets.removeFirst()
                let data = socket === rows || socket === body
                guard port == (data ? 55001 : tls ? 990 : 21) else { throw SourceIssue.address }
                return socket
            }
        }
        let items = try await service.contents(path: "")
        #expect(items.map(\.name) == ["Shows", "My Film.mkv"])
        let movie = try #require(items.last)
        let input = try await service.open(movie)
        let bytes = try await Task.detached {
            let reader = try input.makeReader()
            _ = try reader.seek(to: -4, relativeTo: SEEK_END)
            var result = [UInt8](repeating: 0, count: 4)
            _ = try result.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress!, count: 4) }
            return result
        }.value
        #expect(bytes == [1, 2, 3, 4])
        let verbs = transfer.observed.withLock { $0 }
        #expect(verbs.suffix(3).elementsEqual(["EPSV", "REST 9999996", "RETR"]))
        #expect(verbs.contains("PROT") == tls)
        #expect(queue.withLock { $0.isEmpty })
    }

    // Subtitles beside the film attach on open, each read whole on its own
    // connection; another folder, another stem or an oversized file is never
    // requested, and a refused transfer is skipped while the film still opens.
    @Test @MainActor func siblingSubtitlesAttachFromTheFilmsOwnFolderOnly() async throws {
        let caption = Data("1\n00:00:01,000 --> 00:00:03,000\nWind\n".utf8)
        let login = "220 Online\r\n331 Login\r\n230 Welcome\r\n200 Binary\r\n"
        let passive = "229 Extended (|||55001|)\r\n"
        let film = Socket(Data((login + "213 10000000\r\n213 20261201003000\r\n").utf8))
        let english = Socket(Data((login + "213 \(caption.count)\r\n213 20261201003000\r\n" + passive + "150 Data\r\n").utf8))
        let englishBody = Socket(caption)
        let french = Socket(Data((login + "213 \(caption.count)\r\n213 20261201003000\r\n" + passive + "550 Refused\r\n").utf8))
        let frenchBody = Socket(Data())
        let queue = Mutex([film, english, englishBody, french, frenchBody])
        let service = try FTPSource(address: "ftp://127.0.0.1/movies", account: nil) { endpoint, port in
            guard endpoint.host == "127.0.0.1" else { throw SourceIssue.address }
            return try queue.withLock { sockets in
                guard !sockets.isEmpty else { throw SourceIssue.unavailable }
                let socket = sockets.removeFirst()
                let data = socket === englishBody || socket === frenchBody
                guard port == (data ? 55001 : 21) else { throw SourceIssue.address }
                return socket
            }
        }
        func row(_ id: String, size: Int) -> SourceItem {
            SourceItem(id: id, name: (id as NSString).lastPathComponent, isFolder: false, size: Int64(size))
        }
        let movie = row("Film.mkv", size: 10_000_000)
        let siblings = [movie, row("Film.en.srt", size: caption.count), row("Film.fr.srt", size: caption.count),
                        row("Other/Film.de.srt", size: caption.count), row("Trailer.srt", size: caption.count),
                        row("Film.ja.srt", size: SourceSiblingSubtitles.maximumBytes + 1)]
        let input = try await service.open(movie, siblings: siblings)
        #expect(input.subtitles.map(\.subtitle.fileName) == ["Film.en.srt"])
        #expect(queue.withLock { $0.isEmpty }, "only the two same-folder candidates were requested")
        #expect(english.observed.withLock { $0 }.suffix(2).elementsEqual(["EPSV", "RETR"]))
        let engine = VPPlayerEngine()
        input.installSubtitles(in: engine)
        let attached = try #require(input.subtitles.first)
        let track = try #require(engine.loadedSubtitleTrackID(for: attached.localFileTrackKey))
        engine.currentTime = 2
        engine.selectSubtitleTrack(track)
        #expect(engine.currentSubtitleText == "Wind")
    }

    @Test func wrongPasswordAndUnsupportedAddressAreNotRetried() async throws {
        let socket = Socket(Data("220 Ready\r\n331 Login\r\n530 Refused\r\n".utf8))
        let account = SourceAccount(username: "viewer", password: UUID().uuidString)
        let server = try FTPSource(address: "ftp://127.0.0.1", account: account) { _, _ in socket }
        await #expect(throws: SourceIssue.authentication) { try await server.contents(path: "") }
        #expect(socket.observed.withLock { $0 } == ["USER", "PASS"])
        await #expect(throws: SourceIssue.address) { try await server.contents(path: "Folder/../private") }
    }
}
