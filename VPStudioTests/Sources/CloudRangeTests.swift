import Foundation
import Synchronization
import Testing
@testable import VPStudio

@Suite("Cloud source playback, captions and skip ranges")
struct CloudRangeTests {
    private static let length = 12 * 1024 * 1024
    private static let caption = Data("1\n00:00:01,000 --> 00:00:04,000\nHarbor\n\n".utf8)

    private struct Recorded: Sendable {
        var locations = [Int]()
        var captions = 0
        var inspections = 0
        var denied = false
    }

    private final class Peer: Sendable {
        let kind: MediaSource.Kind
        let state = Mutex(Recorded())
        let scenario: String
        init(kind: MediaSource.Kind, scenario: String = "") {
            self.kind = kind
            self.scenario = scenario
        }

        func reply(_ request: URLRequest) throws -> CloudReply {
            guard let url = request.url else { throw SourceIssue.invalidResponse }
            let isDelivery = url.host == "cdn.files.1drv.com"
            guard (request.value(forHTTPHeaderField: "Authorization") == nil) == isDelivery else {
                throw SourceIssue.authentication
            }
            let id: String
            let inspection: Bool
            switch kind {
            case .googleDrive:
                id = url.lastPathComponent
                inspection = CloudFixture.query(url)["alt"] != "media"
            case .dropbox:
                inspection = url.path == "/2/files/get_metadata"
                let payload = inspection ? request.httpBody :
                    request.value(forHTTPHeaderField: "Dropbox-API-Arg").map { Data($0.utf8) }
                guard let payload, let fields = try JSONSerialization.jsonObject(with: payload) as? [String: String],
                      let path = fields["path"], path.hasPrefix("id:") else { throw SourceIssue.invalidResponse }
                id = path
            case .oneDrive:
                id = url.lastPathComponent
                inspection = !isDelivery
            default: throw SourceIssue.address
            }
            guard id == "id:film" || id == "id:sub" else { throw SourceIssue.invalidResponse }
            let sub = id == "id:sub"
            if inspection {
                let sequence = state.withLock { $0.inspections += 1; return $0.inspections }
                let name = sub ? "Clip.en.srt" : "Clip.mp4"
                let size = sub ? caption.count : length
                let version = scenario == "replaced" && sequence > 1 ? "v2" : "v1"
                switch kind {
                case .googleDrive:
                    return try .json(["id": id, "name": name, "size": String(size), "version": version,
                                      "mimeType": sub ? "text/plain" : "video/mp4", "parents": ["root"]])
                case .dropbox:
                    return try .json([".tag": "file", "id": id, "name": name, "size": size, "rev": version])
                default:
                    let host = scenario == "foreign" ? "cdn.files.1drv.com.example.invalid" : "cdn.files.1drv.com"
                    let link = "https://" + host + "/" + id + "?v=" + UUID().uuidString
                    return try .json(["id": id, "name": name, "size": size, "eTag": version, "file": [:],
                                      "parentReference": ["id": "root"], "@microsoft.graph.downloadUrl": link])
                }
            }
            if sub {
                state.withLock { $0.captions += 1 }
                return CloudReply(body: caption)
            }
            guard let range = request.value(forHTTPHeaderField: "Range"),
                  request.value(forHTTPHeaderField: "Accept-Encoding") == "identity" else { throw SourceIssue.range }
            let numbers = range.dropFirst(6).split(separator: "-").compactMap { Int($0) }
            guard numbers.count == 2, numbers[0] >= 0, numbers[1] < length,
                  (0..<4 * 1024 * 1024).contains(numbers[1] - numbers[0]) else { throw SourceIssue.range }
            let start = numbers[0], end = numbers[1]
            let probe = end == 0
            guard probe || request.value(forHTTPHeaderField: "If-Range") == "\"revision\"" else { throw SourceIssue.range }
            let deny = state.withLock {
                $0.locations.append(start)
                guard !probe, !$0.denied, ["renew", "replaced"].contains(scenario) else { return false }
                $0.denied = true
                return true
            }
            if deny { return CloudReply(status: 403) }
            if scenario == "no-range" { return CloudReply(status: 200) }
            var headers = ["Content-Range": "bytes \(start)-\(end)/\(length)"]
            if scenario != "unsigned" {
                headers["ETag"] = !probe && scenario == "new-tag" ? "\"other\"" : "\"revision\""
            }
            return CloudReply(status: 206, headers: headers, body: Data(repeating: UInt8(start >> 20), count: end - start + 1))
        }

        var film: SourceItem {
            .init(id: "id:film", name: "Clip.mp4", isFolder: false, size: Int64(length),
                  cloudVersion: .init(parent: "root", revision: "v1"))
        }

        var siblings: [SourceItem] {
            [SourceItem(id: "id:sub", name: "Clip.en.srt", isFolder: false, size: Int64(caption.count),
                        cloudVersion: .init(parent: "root", revision: "v1")),
             SourceItem(id: "different", name: "Clip.de.srt", isFolder: false, size: 20,
                        cloudVersion: .init(parent: "other", revision: "v1"))]
        }
    }

    @Test(arguments: [MediaSource.Kind.googleDrive, .dropbox, .oneDrive])
    func forgettingAnOpenDriveStopsItsNextUncachedSeek(_ kind: MediaSource.Kind) async throws {
        let peer = Peer(kind: kind)
        let calls = Mutex(0)
        let fixture = CloudFixture {
            calls.withLock { $0 += 1 }
            return try peer.reply($0)
        }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(kind)
        let input = try await drive.open(peer.film, siblings: [])
        let playback = try await SourcePlayback.prepare(stream: input.stream(for: peer.film), source: drive.source,
                                                        item: peer.film, store: drive.store)
        let bound = try #require(playback.request.stream.sourceInput)
        try await Task.detached {
            let reader = try bound.makeReader()
            defer { reader.cancel() }
            var byte: UInt8 = 0
            let count = try reader.read(into: &byte, count: 1)
            try #require(count == 1)
            let before = calls.withLock { $0 }
            try #require(before > 0)
            try await drive.store.forget(drive.source)
            #expect(throws: NativeSourceFailure.sourceRemoved) {
                _ = try reader.seek(to: 8 * 1024 * 1024, relativeTo: SEEK_SET)
                _ = try reader.read(into: &byte, count: 1)
            }
            #expect(calls.withLock { $0 } == before, "No provider request, including a link refresh")
        }.value
    }

    @Test(arguments: [MediaSource.Kind.googleDrive, .dropbox, .oneDrive])
    func captionProbeAndIndependentSeeksStayBound(_ kind: MediaSource.Kind) async throws {
        let peer = Peer(kind: kind)
        let fixture = CloudFixture { try peer.reply($0) }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(kind)
        let input = try await drive.open(peer.film, siblings: peer.siblings)
        #expect(input.subtitles.map(\.subtitle.language) == ["en"])
        let stream = try input.stream(for: peer.film)
        #expect(stream.requestHeaders == nil && PlaybackSessionScope.downloadsOnly.admits(stream))
        let serialized = String(decoding: try JSONEncoder().encode(stream), as: UTF8.self)
        let safe = !serialized.contains("1drv.com") && !serialized.contains("googleapis.com") &&
            !serialized.contains("dropboxapi.com") && !serialized.contains("Bearer")
        #expect(safe)
        let values = try await Task.detached {
            let reader = try input.makeReader()
            let preview = try input.makeReader()
            var value: UInt8 = 0
            _ = try reader.read(into: &value, count: 1)
            _ = try preview.seek(to: 8 * 1024 * 1024, relativeTo: SEEK_SET)
            _ = try preview.read(into: &value, count: 1)
            let start = value
            _ = try reader.read(into: &value, count: 1)
            let same = value
            _ = try reader.seek(to: -2 * 1024 * 1024, relativeTo: SEEK_END)
            _ = try reader.read(into: &value, count: 1)
            let end = value
            fixture.mode(.offline)
            do {
                _ = try reader.read(into: &value, count: 1)
                throw SourceIssue.invalidResponse
            } catch NativeSourceFailure.blocked {}
            return [start, same, end]
        }.value
        #expect(values == [8, 0, 10])
        let trace = peer.state.withLock { $0 }
        #expect(trace.captions == 1 && trace.inspections == 2)
        #expect(trace.locations == [0, 0, 8 * 1024 * 1024, 10 * 1024 * 1024])
    }

    @Test(arguments: ["no-range", "unsigned", "foreign"])
    func rejectsMissingValidatorOrRangeAndOffProviderDelivery(_ scenario: String) async throws {
        let peer = Peer(kind: .oneDrive, scenario: scenario)
        let fixture = CloudFixture { try peer.reply($0) }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(.oneDrive)
        let expected: SourceIssue = scenario == "foreign" ? .invalidResponse : .range
        await #expect(throws: expected) { _ = try await drive.open(peer.film, siblings: []) }
        #expect(peer.state.withLock { $0.locations.count } == (scenario == "foreign" ? 0 : 1))
    }

    @Test(arguments: ["renew", "replaced", "new-tag"])
    func deliveryExpiryRetriesTheSameOffsetButNotAChangedFile(_ scenario: String) async throws {
        let peer = Peer(kind: .oneDrive, scenario: scenario)
        let fixture = CloudFixture { try peer.reply($0) }
        defer { withExtendedLifetime(fixture) {} }
        let drive = try await fixture.source(.oneDrive)
        let input = try await drive.open(peer.film, siblings: [])
        let offset = 11 * 1024 * 1024
        let changed = try await Task.detached {
            let reader = try input.makeReader()
            _ = try reader.seek(to: Int64(offset), relativeTo: SEEK_SET)
            var byte: UInt8 = 0
            do {
                _ = try reader.read(into: &byte, count: 1)
                guard byte == 11 else { throw SourceIssue.invalidResponse }
                return false
            } catch NativeSourceFailure.changed { return true }
        }.value
        #expect(changed == (scenario != "renew"))
        let trace = peer.state.withLock { $0 }
        #expect(trace.locations == (scenario == "renew" ? [0, offset, offset] : [0, offset]))
        #expect(trace.inspections == (scenario == "new-tag" ? 1 : 2))
    }
}
