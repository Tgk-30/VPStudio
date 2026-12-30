import Foundation
import Testing
@testable import VPStudio

@Suite("Native media loopback request boundary")
struct NativeMediaLoopbackRequestTests {
    typealias Request = NativeMediaLoopbackRequest

    @Test func structuredResourcesRoundTripWithoutAcceptingPathsOrURLs() throws {
        let resources: [NativeMediaLoopbackResource] = [.master, .playlist(track: 0), .initialization(track: 31),
            .segment(track: 1, sequence: 99_999), .subtitle(track: 3, sequence: 0)]
        for resource in resources {
            let request = try parse(path: resource.path)
            #expect(request.resource == resource)
            #expect(NativeMediaLoopbackResource(path: resource.path) == resource)
            #expect(!request.isHead && request.range == nil)
        }
        for path in ["../master.m3u8", "t0/../master.m3u8", "t00/init.mp4", "t-1/init.mp4", "t32/init.mp4",
                     "t0/s000.m4s", "t0/s-1.m4s", "t0/s100000.m4s", "t0/s1.m4s?token=x", "t0/s1.m4s#f",
                     "t0/s1.m4s/", "t0//s1.m4s", "t0/s１.m4s", "%2e%2e/master.m3u8", "master.m3u8?url=http://x",
                     "http://example.com/movie", "file:///private/data", "/master.m3u8"] {
            #expect(throws: (any Error).self) { try parse(path: path) }
        }
    }

    @Test func rejectsOtherHostsCapabilitiesAndBrowserCredentials() throws {
        for header in ["Host: localhost:1234", "Host: 127.0.0.1:4321", "Host: malicious.example:1234",
                       "Host: 127.0.0.1:1234\r\nOrigin: https://malicious.example", "Host: 127.0.0.1:1234\r\nCookie: secret=x",
                       "Host: 127.0.0.1:1234\r\nAuthorization: Bearer private"] {
            #expect(throws: Request.Failure.forbidden) { try parse(fields: header) }
        }
        #expect(throws: Request.Failure.notFound) { try parse(target: "/vp/another/master.m3u8") }
        #expect(throws: Request.Failure.notFound) { try parse(target: "http://127.0.0.1:1234/vp/owned/master.m3u8") }
    }

    @Test func rejectsBodiesPipeliningFoldsAndMalformedHeaderSyntax() throws {
        for fields in ["", "Host: 127.0.0.1:1234\r\nHOST: 127.0.0.1:1234", "Host : 127.0.0.1:1234",
                       "Host: 127.0.0.1:1234\r\n X: folded", "Host: 127.0.0.1:1234\r\nX: bare\nline",
                       "Host: 127.0.0.1:1234\r\nContent-Length: 1", "Host: 127.0.0.1:1234\r\nTransfer-Encoding: chunked",
                       "Host: 127.0.0.1:1234\r\nRange: bytes=0-1\r\nRange: bytes=2-3"] {
            #expect(throws: (any Error).self) { try parse(fields: fields) }
        }
        for suffix in ["x", "GET /vp/owned/master.m3u8 HTTP/1.1\r\nHost: 127.0.0.1:1234\r\n\r\n", "\0"] {
            let bytes = Data(("GET /vp/owned/master.m3u8 HTTP/1.1\r\nHost: 127.0.0.1:1234\r\n\r\n" + suffix).utf8)
            #expect(throws: Request.Failure.malformed) { try Request(header: bytes, capability: "owned", port: 1234) }
        }
        #expect(throws: Request.Failure.methodNotAllowed) { try parse(method: "POST") }
        #expect(throws: Request.Failure.malformed) { try parse(fields: "Host: 127.0.0.1:1234\r\nX: " + String(repeating: "x", count: 16_384)) }
        #expect(throws: Request.Failure.malformed) { try parse(fields: "Host: 127.0.0.1:1234\r\n" + (0..<65).map { "X-\($0): x" }.joined(separator: "\r\n")) }
    }

    @Test func rangesResolveExactlyWithoutWrappingAndHeadIgnoresThem() throws {
        let cases: [(String, Range<Int>)] = [("bytes=0-0", 0..<1), ("bytes=2-5", 2..<6), ("bytes=8-999", 8..<10),
            ("bytes=7-", 7..<10), ("bytes=-3", 7..<10), ("bytes=-100", 0..<10)]
        for (text, expected) in cases {
            let request = try parse(fields: "Host: 127.0.0.1:1234\r\nRange: \(text)")
            #expect(try request.range?.resolve(length: 10) == expected)
        }
        for text in ["bytes=1-0", "bytes=-0", "bytes=", "bytes=+1-2", "bytes=1-2,4-5", "bytes=1--2", "Bytes=0-1",
                     "bytes=999999999999999999999999-", "bytes=１-２"] {
            #expect(throws: (any Error).self) { try parse(fields: "Host: 127.0.0.1:1234\r\nRange: \(text)") }
        }
        #expect(throws: Request.Failure.invalidRange) { try Request.ByteRange.from(10).resolve(length: 10) }
        #expect(throws: Request.Failure.invalidRange) { try Request.ByteRange.from(0).resolve(length: 0) }
        let head = try parse(method: "HEAD", fields: "Host: 127.0.0.1:1234\r\nRange: invalid")
        #expect(head.isHead && head.range == nil)
        #expect(try parse(fields: "Host: 127.0.0.1:1234\r\nRange: bytes=0-1\r\nIf-Range: \"unknown\"").range == nil)
    }

    private func parse(path: String = "master.m3u8", target: String? = nil, method: String = "GET",
                       fields: String = "Host: 127.0.0.1:1234") throws -> Request {
        try Request(header: Data("\(method) \(target ?? "/vp/owned/" + path) HTTP/1.1\r\n\(fields)\r\n\r\n".utf8), capability: "owned", port: 1234)
    }
}
