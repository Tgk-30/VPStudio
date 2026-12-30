import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Read-only NFSv3 source")
struct NFSSourceTests {
    /// A fragmented TCP peer. Decode the wire call, not a higher-level mock
    /// of lookup/read, so a missing procedure number or offset fails the test.
    private final class Peer: ShareSocket, Sendable {
        let port: UInt16
        let calls: Mutex<[UInt32]>
        let reply = Mutex(Data())
        let changed: Bool

        init(port: UInt16, calls: consuming Mutex<[UInt32]>, changed: Bool) {
            self.port = port
            self.calls = calls
            self.changed = changed
        }

        private static func words(_ values: [UInt32]) -> Data {
            var data = Data()
            for word in values { withUnsafeBytes(of: word.bigEndian) { data.append(contentsOf: $0) } }
            return data
        }

        func send(_ data: Data) async throws {
            guard data.count >= 72 else { throw SourceIssue.invalidResponse }
            func field(_ offset: Int) -> UInt32 {
                data.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            }
            guard field(8) == 0, field(12) == 2, field(20) == 3, field(28) == 1,
                  field(52) == 65534, field(56) == 65534 else { throw SourceIssue.authentication }
            let procedure = field(24)
            calls.withLock { $0.append(procedure) }
            let attributes: [UInt32] = [
                1, // attributes present
                1, 0, 1, 0, 0, // regular file
                0, 9_000_004, 0, 9_000_004, 0, 0, 0, 1, 0, 42,
                0, 0, 123, 0, 456, 0
            ]
            var result = Self.words([field(4), 1, 0, 0, 0, 0, 0])
            switch (port, field(16), procedure) {
            case (20048, 100005, 1):
                result.append(Self.words([4, 1, 1, 1]))
            case (2049, 100003, 17):
                guard data.count >= 104, field(76) == 1 else { throw SourceIssue.invalidResponse }
                result.append(Self.words([0, 0, 7])) // post-op attrs + verifier
                if field(84) == 0 {
                    result.append(Self.words([1, 0, 42, 8]))
                    result.append(Data("Film.mkv".utf8))
                    result.append(Self.words([0, 45] + attributes + [1, 4, 2, 0, 0]))
                } else {
                    guard field(84) == 45, field(92) == 7 else { throw SourceIssue.invalidResponse }
                    result.append(Self.words([0, 1]))
                }
            case (2049, 100003, 3):
                guard data.suffix(8) == Data("Film.mkv".utf8) else { throw SourceIssue.invalidResponse }
                result.append(Self.words([4, 2] + attributes + [0]))
            case (2049, 100003, 6):
                guard data.count == 92, field(76) == 2, field(80) == 0,
                      field(84) == 9_000_000, field(88) == 4 else { throw SourceIssue.range }
                var pinned = attributes
                if changed { pinned[20] = 457 }
                result.append(Self.words(pinned + [4, 1, 4, 0x01020304]))
            default: throw SourceIssue.invalidResponse
            }
            var packet = Self.words([8])
            packet.append(result.prefix(8))
            packet.append(Self.words([0x80000000 | UInt32(result.count - 8)]))
            packet.append(result.dropFirst(8))
            reply.withLock { $0 = packet }
        }

        func receive(maximum: Int) async throws -> Data {
            reply.withLock { bytes in
                let chunk = Data(bytes.prefix(min(11, maximum)))
                bytes.removeFirst(chunk.count)
                return chunk
            }
        }
        func close() {}
    }

    @Test(arguments: [false, true])
    func anonymousMountPagedDirectoryAndPinnedRandomRead(changed: Bool) async throws {
        let peers = Mutex<[Peer]>([])
        let source = try NFSSource(address: "nfs://127.0.0.1:20048/Share") { endpoint, port in
            guard endpoint.host == "127.0.0.1" else { throw SourceIssue.address }
            let peer = Peer(port: port, calls: Mutex([]), changed: changed)
            peers.withLock { $0.append(peer) }
            return peer
        }
        let page = try await source.page(path: "")
        let item = try #require(page.rows.first)
        #expect(item.id == "Film.mkv" && item.size == 9_000_004 && item.playable)
        let cursor = try #require(page.nfsCursor)
        let end = try await source.page(path: "", cursor: cursor, offset: 1)
        #expect(end.rows.isEmpty && end.nextOffset == nil)
        let input = try await source.open(item)
        let result = try await Task.detached { () throws -> [UInt8] in
            let reader = try input.makeReader()
            _ = try reader.seek(to: -4, relativeTo: SEEK_END)
            var bytes = [UInt8](repeating: 0, count: 4)
            do {
                _ = try bytes.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress!, count: 4) }
            } catch NativeSourceFailure.changed { return [] }
            return bytes
        }.value
        #expect(result == (changed ? [] : [1, 2, 3, 4]))
        let calls = peers.withLock { $0 }.flatMap { $0.calls.withLock { $0 } }
        #expect(calls == [1, 17, 1, 17, 1, 3, 6])
    }

    /// A one-folder NFS peer serving several files by name, decoded from the
    /// wire like `Peer`. A file without bytes answers its read with an error.
    private final class FolderPeer: ShareSocket, Sendable {
        struct File: Sendable { let handle: UInt32; let size: UInt32; let bytes: Data? }
        let port: UInt16
        let files: [String: File]
        let looked = Mutex<[String]>([])
        let reply = Mutex(Data())

        init(port: UInt16, files: [String: File]) { self.port = port; self.files = files }

        static func words(_ values: [UInt32]) -> Data {
            var data = Data()
            for word in values { withUnsafeBytes(of: word.bigEndian) { data.append(contentsOf: $0) } }
            return data
        }
        static func attributes(size: UInt32, fileID: UInt32) -> [UInt32] {
            [1, 1, 0, 1, 0, 0, 0, size, 0, size, 0, 0, 0, 1, 0, fileID, 0, 0, 123, 0, 456, 0]
        }
        static func version(size: UInt32, fileID: UInt32) -> NFSSource.Version {
            .init(size: Int64(size), fileID: UInt64(fileID), modified: 123 << 32, changed: 456 << 32)
        }

        func send(_ data: Data) async throws {
            guard data.count >= 72 else { throw SourceIssue.invalidResponse }
            func field(_ offset: Int) -> UInt32 {
                data.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            }
            var status: UInt32 = 0
            var body = Data()
            switch (port, field(16), field(24)) {
            case (20048, 100005, 1):
                body = Self.words([4, 1, 1, 1])
            case (2049, 100003, 3):
                let length = Int(field(80))
                let name = String(decoding: data[84..<(84 + length)], as: UTF8.self)
                looked.withLock { $0.append(name) }
                if let file = files[name] {
                    body = Self.words([4, file.handle] + Self.attributes(size: file.size, fileID: file.handle) + [0])
                } else {
                    status = 2
                }
            case (2049, 100003, 6):
                guard let file = files.values.first(where: { $0.handle == field(76) }) else { throw SourceIssue.range }
                guard let bytes = file.bytes else { status = 5; break }
                let offset = Int(field(84)), count = Int(field(88))
                let slice = bytes.subdata(in: offset..<min(bytes.count, offset + count))
                var padded = slice
                padded.append(Data(count: (4 - slice.count % 4) % 4))
                body = Self.words(Self.attributes(size: file.size, fileID: file.handle)
                    + [UInt32(slice.count), offset + slice.count == bytes.count ? 1 : 0, UInt32(slice.count)])
                body.append(padded)
            default: throw SourceIssue.invalidResponse
            }
            var result = Self.words([field(4), 1, 0, 0, 0, 0, status])
            result.append(body)
            var packet = Self.words([0x80000000 | UInt32(result.count)])
            packet.append(result)
            reply.withLock { $0 = packet }
        }

        func receive(maximum: Int) async throws -> Data {
            reply.withLock { bytes in
                let chunk = Data(bytes.prefix(min(11, maximum)))
                bytes.removeFirst(chunk.count)
                return chunk
            }
        }
        func close() {}
    }

    // Subtitles beside the film attach on open; one from another folder, with
    // another stem or over the size budget is never looked up, and one that
    // fails to read is skipped while the film still opens.
    @Test @MainActor func siblingSubtitlesAttachFromTheFilmsOwnFolderOnly() async throws {
        let caption = Data("1\n00:00:01,000 --> 00:00:03,000\nWind\n".utf8)
        let film = FolderPeer.File(handle: 2, size: 9_000_004, bytes: nil)
        let english = FolderPeer.File(handle: 3, size: UInt32(caption.count), bytes: caption)
        let french = FolderPeer.File(handle: 4, size: UInt32(caption.count), bytes: nil)
        let files = ["Film.mkv": film, "Film.en.srt": english, "Film.fr.srt": french]
        let peers = Mutex<[FolderPeer]>([])
        let source = try NFSSource(address: "nfs://127.0.0.1:20048/Share") { endpoint, port in
            guard endpoint.host == "127.0.0.1" else { throw SourceIssue.address }
            let peer = FolderPeer(port: port, files: files)
            peers.withLock { $0.append(peer) }
            return peer
        }
        func row(_ id: String, size: UInt32, fileID: UInt32) -> SourceItem {
            SourceItem(id: id, name: (id as NSString).lastPathComponent, isFolder: false, size: Int64(size),
                       modified: nil, nfsVersion: FolderPeer.version(size: size, fileID: fileID))
        }
        let movie = row("Film.mkv", size: film.size, fileID: 2)
        let siblings = [row("Film.en.srt", size: english.size, fileID: 3), row("Film.fr.srt", size: french.size, fileID: 4),
                        row("Other/Film.de.srt", size: english.size, fileID: 5), row("Trailer.srt", size: english.size, fileID: 6),
                        row("Film.ja.srt", size: UInt32(SourceSiblingSubtitles.maximumBytes + 1), fileID: 7)]
        let input = try await source.open(movie, siblings: [movie] + siblings)
        #expect(input.subtitles.map(\.subtitle.fileName) == ["Film.en.srt"])
        #expect(input.subtitles.first?.subtitle.language == "en")
        let looked = peers.withLock { $0 }.flatMap { $0.looked.withLock { $0 } }
        #expect(looked == ["Film.mkv", "Film.en.srt", "Film.fr.srt"])
        let engine = VPPlayerEngine()
        input.installSubtitles(in: engine)
        let attached = try #require(input.subtitles.first)
        let track = try #require(engine.loadedSubtitleTrackID(for: attached.localFileTrackKey))
        engine.currentTime = 2
        engine.selectSubtitleTrack(track)
        #expect(engine.currentSubtitleText == "Wind")
    }
}
