import Foundation
import Testing
@testable import VPStudio

/// The trace of what a server does while a film opens (F28). Real requests to
/// a server on this machine, read by the player's own reader.
@Suite("Opening delivery trace", .serialized, .timeLimit(.minutes(1)))
struct NativeOpeningDeliveryTests {
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ line: String) { lock.withLock { all.append(line) } }
        var values: [String] { lock.withLock { all } }
    }

    private struct Film {
        let server: NativeMediaMultiFixtureServer
        let reader: NativeMediaHTTPRangeReader
        let lines = Lines()

        init(path: String = "film.mkv", secure: Bool = false, timeout: TimeInterval = 10) throws {
            server = try NativeMediaMultiFixtureServer(resources: ["/film.mkv": Data(repeating: 7, count: 100_000)])
            let address = try server.start().appendingPathComponent(path).absoluteString
            let lines = lines
            reader = try NativeMediaHTTPRangeReader(
                stream: Fixtures.stream(url: secure ? address.replacingOccurrences(of: "http:", with: "https:") : address, fileName: "film.mkv")
                    .markingTrustedConfiguredServerURL(),
                chunkBytes: 10_000, timeout: timeout, delivery: NativeOpeningDelivery(write: { lines.add($0) }))
        }

        func read() throws -> Int {
            var bytes = [UInt8](repeating: 0, count: 10_000)
            return try bytes.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress!, count: $0.count) }
        }

        func close() { reader.cancel(); server.stop() }
    }

    private func value(_ name: String, in line: String?) -> String? {
        line?.split(separator: " ").first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
    }

    @Test func aHealthyServerSaysWhenItAnsweredAndWhatItSent() throws {
        let film = try Film()
        defer { film.close() }
        #expect(try film.read() == 10_000)
        #expect(try film.read() == 10_000)
        let lines = film.lines.values
        try #require(lines.count == 2, "\(lines)")
        for line in lines {
            #expect(value("end", in: line) == "complete" && value("bytes", in: line) == "10000", "\(line)")
            #expect(value("answer", in: line) != "none", "\(line)")
        }
        #expect(value("request", in: lines[1]) == "2")
        #expect(value("connect", in: lines[0])?.hasSuffix("s") == true, "\(lines[0])")
        #expect(value("connect", in: lines[1]) == "reused", "\(lines[1])")
        #expect(value("opening", in: lines[0]) == value("opening", in: lines[1]))
    }

    @Test func aServerThatConnectsAndSaysNothingIsSilent() throws {
        let film = try Film(timeout: 3)
        defer { film.close() }
        film.server.setResponseDelay(30)
        #expect(throws: NativeMediaHTTPRangeReader.Failure.self) { try film.read() }
        let lines = film.lines.values
        #expect(lines.count >= 2, "\(lines)")
        for line in lines {
            #expect(value("end", in: line) == "silent" && value("answer", in: line) == "none", "\(line)")
            #expect(value("bytes", in: line) == "0", "\(line)")
            #expect(value("connect", in: line) != "unfinished", "\(line)")
        }
        // It took the connection: the network was there, the answer was not. Only a request with time in reserve is sure
        // to have its figures: the last one uses the opening's time to the end, and its line may come before them.
        #expect(!["unfinished", "unknown", nil].contains(value("connect", in: lines.first)), "\(lines)")
        #expect(value("took", in: lines.first).flatMap { Double($0.dropLast()) } ?? 0 >= 1.4, "\(lines)")
    }

    /// The server takes the connection and never answers the security handshake.
    /// Nothing tells it from a server that isn't there, so no side is blamed.
    @Test func aHandshakeThatNeverEndsBlamesNoSide() throws {
        let film = try Film(secure: true, timeout: 3)
        defer { film.close() }
        #expect(throws: NativeMediaHTTPRangeReader.Failure.self) { try film.read() }
        #expect(film.server.acceptedConnections > 0 && film.server.receivedRequests.isEmpty)
        let lines = film.lines.values
        #expect(value("connect", in: lines.first) == "unfinished", "\(lines)")
        for line in lines {
            #expect(["unfinished", "unknown"].contains(value("connect", in: line)) && value("end", in: line) == "silent", "\(line)")
        }
    }

    /// The way the player opens a film: every request of it has its line, with
    /// and without a name that tells the container.
    @Test(arguments: ["film.m2ts", "film"]) func theOpeningOfAFilmWritesItsRequests(name: String) throws {
        let server = try NativeMediaMultiFixtureServer(resources: ["/" + name: Data(contentsOf: NativeEngineFixtures.url("NativeSeekM2TS.m2ts"))])
        defer { server.stop() }
        let stream = Fixtures.stream(url: try server.start().appendingPathComponent(name).absoluteString, fileName: name)
            .markingTrustedConfiguredServerURL()
        let lines = Lines()
        let input = try NativeOpeningDelivery.$log.withValue({ lines.add($0) }) { try NativeEngineSource.open(stream) }
        withExtendedLifetime(input) {}
        let asked = server.receivedRequests.count
        #expect(asked > 0 && lines.values.count == min(asked, NativeOpeningDelivery.requestsTraced), "\(asked) requests: \(lines.values)")
        #expect(lines.values.allSatisfy { $0.hasPrefix("delivery opening=") && value("end", in: $0) == "complete" }, "\(lines.values)")
        #expect(Set(lines.values.map { value("opening", in: $0) }).count == 1)
    }

    @Test func anUnusableAnswerSaysItsNumber() throws {
        let film = try Film()
        defer { film.close() }
        #expect(try film.read() == 10_000)
        film.server.set("/film.mkv", Data(repeating: 9, count: 90_000))
        #expect(throws: NativeMediaHTTPRangeReader.Failure.changedRepresentation) { try film.read() }
        #expect(film.lines.values.last?.hasSuffix(" end=unusable status=206") == true, "\(film.lines.values)")
        #expect(film.lines.values.first?.contains("status") == false)

        var course = NativeOpeningDelivery.Course()
        course.began = 1; course.answered = 2; course.status = 500
        #expect(NativeOpeningDelivery.line(opening: 1, request: 1, since: 1, course, .unsupportedRange, now: 3).hasSuffix(" end=unusable status=500"))
    }

    @Test func aRefusalAndABrokenConnectionAreNotSilence() throws {
        let refused = try Film(path: "gone.mkv")
        defer { refused.close() }
        #expect(throws: NativeMediaHTTPRangeReader.Failure.linkUnavailable) { try refused.read() }
        #expect(refused.lines.values.map { value("end", in: $0) } == ["refused"], "\(refused.lines.values)")
        #expect(value("answer", in: refused.lines.values.first) != "none")

        let broken = try Film(timeout: 3)
        defer { broken.close() }
        broken.server.setDropping(true)
        #expect(throws: NativeMediaHTTPRangeReader.Failure.self) { try broken.read() }
        #expect(Set(broken.lines.values.map { value("end", in: $0) }) == ["broken"], "\(broken.lines.values)")
    }

    /// The opening's own limit cancels the last request: its line must come too.
    @Test func aRequestStillRunningWhenTheOpeningGivesUpIsStopped() async throws {
        let film = try Film(timeout: 20)
        defer { film.close() }
        film.server.setResponseDelay(30)
        let reading = Task.detached { try? film.read() }
        try await Task.sleep(for: .milliseconds(600))
        film.reader.cancel()
        _ = await reading.value
        let lines = film.lines.values
        try #require(lines.count == 1, "\(lines)")
        #expect(value("end", in: lines[0]) == "stopped" && value("answer", in: lines[0]) == "none", "\(lines)")
        #expect(value("took", in: lines[0]).flatMap { Double($0.dropLast()) } ?? 0 >= 0.4, "\(lines)")
    }

    @Test func onlyTheOpeningsFirstRequestsAreWritten() throws {
        let film = try Film()
        defer { film.close() }
        for _ in 0..<9 { #expect(try film.read() == 10_000) }
        #expect(film.lines.values.count == NativeOpeningDelivery.requestsTraced, "\(film.lines.values)")
    }

    @Test func aSlowServerIsNotASilentOneAndNothingIsHiddenByTheCleaner() {
        var course = NativeOpeningDelivery.Course()
        course.began = 101; course.answered = 104.5; course.bytes = 8_388_608; course.connection = .made(0.123)
        let slow = NativeOpeningDelivery.line(opening: 1_234, request: 6, since: 100, course, .timedOut, now: 116)
        #expect(slow == "delivery opening=1234 request=6 at=1.00s connect=0.12s answer=3.50s bytes=8388608 took=15.00s end=slow")
        let film = NativeOpeningDelivery.film(transfer: "SMPTE_ST_2084_PQ", frameRate: 24_000.0 / 1_001, dolbyVision: 8)
        #expect(film == "transfer=pq film=23.976/s dolby=8")
        #expect(NativeOpeningDelivery.film(transfer: "ITU_R_2100_HLG", frameRate: nil, dolbyVision: nil)
            == "transfer=hlg film=unknown/s dolby=none")
        #expect(NativeOpeningDelivery.film(transfer: "ITU_R_709_2", frameRate: 25, dolbyVision: nil).hasPrefix("transfer=sdr "))
        for line in [slow, film] { #expect(IndexerLogSanitizer.redactedMessage(line) == line) }
    }
}
