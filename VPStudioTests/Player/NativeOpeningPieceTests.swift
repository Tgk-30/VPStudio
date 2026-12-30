import Foundation
import Testing
@testable import VPStudio

/// How much VPStudio Player asks a server for at once. The first piece after
/// an opening or a seek is small, pieces grow while reading goes on, and a
/// seek doesn't wait for a long piece of the place the viewer has left.
@Suite("Opening pieces of a remote film", .serialized, .timeLimit(.minutes(1)))
struct NativeOpeningPieceTests {
    private typealias Reader = NativeMediaHTTPRangeReader
    private static let film = Data((0..<4_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 256) })

    @Test func piecesDoubleWhileReadingGoesOnAndEveryByteIsTheFilms() async throws {
        let asked = Ranges()
        let reader = try reader(opening: 4, chunk: 32, asked) { try Self.answer($0) }
        try await worker { () throws -> Void in
            #expect(try Self.read(reader, 200) == Self.film.prefix(200))
        }
        #expect(asked.values.prefix(6) == ["0-3", "4-11", "12-27", "28-59", "60-91", "92-123"])
    }

    @Test func aSeekStartsSmallExactlyWhereItLands() async throws {
        let asked = Ranges()
        let reader = try reader(opening: 4, chunk: 32, asked) { try Self.answer($0) }
        try await worker { () throws -> Void in
            _ = try Self.read(reader, 60)
            _ = try reader.seek(to: 1_001, relativeTo: SEEK_SET)
            #expect(try Self.read(reader, 12) == Self.film[1_001..<1_013])
            // Back inside a piece that is still held: nothing is asked for again.
            _ = try reader.seek(to: 30, relativeTo: SEEK_SET)
            #expect(try Self.read(reader, 20) == Self.film[30..<50])
        }
        #expect(asked.values == ["0-3", "4-11", "12-27", "28-59", "1001-1004", "1005-1012"])
    }

    @Test func pictureAndSoundReadInTurnFromTwoPlacesBothGrow() async throws {
        let asked = Ranges()
        let reader = try reader(opening: 4, chunk: 16, asked) { try Self.answer($0) }
        try await worker { () throws -> Void in
            for (picture, sound, count) in [(0, 2_000, 4), (4, 2_004, 8), (12, 2_012, 16), (28, 2_028, 16)] {
                for place in [picture, sound] {
                    _ = try reader.seek(to: Int64(place), relativeTo: SEEK_SET)
                    #expect(try Self.read(reader, count) == Self.film[place..<(place + count)])
                }
            }
        }
        #expect(asked.values == ["0-3", "2000-2003", "4-11", "2004-2011", "12-27", "2012-2027", "28-43", "2028-2043"])
    }

    /// Doubling a piece that already takes as long as the film it holds would stop the film.
    @Test func aPieceGrowsOnlyWhileTheLinkKeepsUp() {
        func next(_ bytes: Int, answer: Double, body: Double) -> Int {
            Reader.nextPieceBytes(after: bytes, opening: 256, limit: 4_096, answer: answer, body: body)
        }
        #expect(next(256, answer: 0.1, body: 0.2) == 512)
        #expect(next(4_096, answer: 0.1, body: 0.2) == 4_096)
        #expect(next(512, answer: 0.1, body: 1.4) == 512)
        #expect(next(2_048, answer: 0.1, body: 3.5) == 1_024)
        #expect(next(256, answer: 0.1, body: 9) == 256)
        // A slow answer: small pieces would spend the link on waiting.
        #expect(next(512, answer: 1, body: 1.4) == 1_024)
    }

    @Test func aSeekOnAFastLinkSparesASecondAnswer() {
        func first(_ bytes: Int, answer: Double, body: Double) -> Int {
            Reader.restartPieceBytes(after: bytes, opening: 256, limit: 4_096, answer: answer, body: body)
        }
        // As much as comes in one answer's time, from the small piece up to a full one.
        #expect(first(2_048, answer: 0.1, body: 0.2) == 1_024)
        #expect(first(4_096, answer: 0.1, body: 0.01) == 4_096)
        #expect(first(512, answer: 0.1, body: 1.4) == 256)
        // A server that is slow to answer must not make a slow link's first piece long.
        #expect(first(512, answer: 5, body: 0.5) == 256)
    }

    @Test func theLinksPaceReachesTheRequests() async throws {
        let fast = Ranges(), slow = Ranges()
        let quick = try reader(opening: 4, chunk: 32, fast, times: (0.1, 0.05)) { try Self.answer($0) }
        let late = try reader(opening: 4, chunk: 32, slow, times: (0.1, 2)) { try Self.answer($0) }
        try await worker { () throws -> Void in
            for reader in [quick, late] {
                _ = try Self.read(reader, 28)
                _ = try reader.seek(to: 1_000, relativeTo: SEEK_SET)
                #expect(try Self.read(reader, 4) == Self.film[1_000..<1_004])
            }
        }
        #expect(fast.values == ["0-3", "4-11", "12-27", "1000-1031"])
        #expect(slow.values == ["0-3", "4-7", "8-11", "12-15", "16-19", "20-23", "24-27", "1000-1003"])
    }

    @Test func aFilmShorterThanItsFirstPieceEndsCleanly() async throws {
        let asked = Ranges(), film = Data(0..<10)
        let short = try reader(opening: 64, chunk: 256, asked) { try Self.answer($0, film: film) }
        let grown = try reader(opening: 4, chunk: 256, asked) { try Self.answer($0, film: film) }
        try await worker { () throws -> Void in
            for reader in [short, grown] {
                #expect(try Self.read(reader, 100) == film)
                #expect(try reader.size() == 10)
            }
        }
        #expect(asked.values == ["0-63", "0-3", "4-11"])
    }

    @Test(arguments: [(200, NativeMediaHTTPRangeReader.Failure.unsupportedRange), (416, .unsupportedRange), (403, .linkUnavailable)])
    func aGrownPieceIsRefusedLikeAnyOther(status: Int, failure: NativeMediaHTTPRangeReader.Failure) async throws {
        let asked = Ranges()
        let reader = try reader(opening: 4, chunk: 32, asked) { request in
            asked.values.count < 3 ? try Self.answer(request) : try Self.answer(request, status: status)
        }
        try await worker { () throws -> Void in
            #expect(try Self.read(reader, 12) == Self.film.prefix(12))
            #expect(throws: failure) { try Self.read(reader, 1) }
        }
        #expect(asked.values.count == 3)
    }

    @Test func aChangedFileIsNeverJoinedToTheOldOne() async throws {
        let asked = Ranges()
        let reader = try reader(opening: 4, chunk: 32, asked) { try Self.answer($0, tag: asked.values.count < 3 ? "\"one\"" : "\"two\"") }
        try await worker { () throws -> Void in
            _ = try Self.read(reader, 12)
            #expect(throws: Reader.Failure.changedRepresentation) { try Self.read(reader, 1) }
        }
    }

    // MARK: An answer that comes in parts

    private static let long = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ $0 / 65_536) })
    private static let small = 200_000, large = 1_600_000

    @Test func aConnectionThatBreaksInsideAPieceIsReadAgainFromItsStart() async throws {
        let parts = Parts(film: Self.long, breakRequest: 2, after: 150_000)
        let reader = try parts.reader(opening: Self.small, chunk: Self.large)
        try await worker { () throws -> Void in
            #expect(try Self.read(reader, 1_000_000) == Self.long.prefix(1_000_000))
        }
        #expect(parts.asked.prefix(4) == ["0-199999", "200000-599999", "200000-599999", "600000-1399999"])
    }

    @Test func aSeekGetsWhatHasArrivedAndGoesOnFromThere() async throws {
        let parts = Parts(film: Self.long, holdRequest: 3, after: 100_000)
        let reader = try parts.reader(opening: Self.small, chunk: Self.large)
        try await worker { () throws -> Void in
            #expect(try Self.read(reader, 600_000) == Self.long.prefix(600_000))
            // The third piece (800,000 bytes) stops coming after 100,000. The viewer seeks.
            DispatchQueue.global().async { parts.waitUntilHeld(); reader.abandonReadAhead() }
            let began = ProcessInfo.processInfo.systemUptime
            #expect(try Self.read(reader, 50_000) == Self.long[600_000..<650_000])
            #expect(ProcessInfo.processInfo.systemUptime - began < 5, "the read didn't wait for the rest")
            // The demuxer may still finish its packet: the film goes on, in a small piece.
            #expect(try Self.read(reader, 100_000) == Self.long[650_000..<750_000])
            _ = try reader.seek(to: 2_000_001, relativeTo: SEEK_SET)
            #expect(try Self.read(reader, 1_000) == Self.long[2_000_001..<2_001_001])
            // What did arrive was the film's own, and is kept.
            _ = try reader.seek(to: 600_000, relativeTo: SEEK_SET)
            #expect(try Self.read(reader, 100_000) == Self.long[600_000..<700_000])
        }
        #expect(parts.asked == ["0-199999", "200000-599999", "600000-1399999", "700000-899999", "2000001-2200000"])
        #expect(parts.mostAtOnce == 1, "a link may allow one connection")
    }

    @Test func aSeekBeforeAnythingArrivedTakesTheFirstBytesThatCome() async throws {
        let parts = Parts(film: Self.long, holdRequest: 2, after: 0)
        let reader = try parts.reader(opening: Self.small, chunk: Self.large)
        try await worker { () throws -> Void in
            _ = try Self.read(reader, Self.small)
            DispatchQueue.global().async {
                parts.waitUntilHeld()
                // Time for the answer's head to arrive, and then for a wrong stop to show.
                Thread.sleep(forTimeInterval: 0.2); reader.abandonReadAhead()
                Thread.sleep(forTimeInterval: 0.2); parts.sendMore(90_000)
            }
            #expect(try Self.read(reader, 90_000) == Self.long[200_000..<290_000])
        }
        #expect(parts.asked == ["0-199999", "200000-599999"])
    }

    enum Ending: CaseIterable, Sendable { case ourStop, brokenConnection, readerCancelled }

    /// Bytes on their way when we stop still land, and may leave too little to
    /// be worth stopping. That is no broken connection, but a real one still is.
    @Test(arguments: Ending.allCases)
    func bytesThatLandAfterAStopDoNotLookLikeABreak(ending: Ending) async throws {
        // No server has this address, so the connection stays silent and the test gives the answers.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PartsProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let stream = Fixtures.stream(url: "https://93.184.216.34/media", fileName: "movie.mkv")
        var asked = URLRequest(url: stream.streamURL)
        asked.setValue("bytes=0-399999", forHTTPHeaderField: "Range")
        let (response, body) = try Self.answer(asked, film: Self.long)
        let request = NativeMediaRangeRequest(stream: stream, start: 0, end: 399_999, previous: nil)
        let task = session.dataTask(with: asked)
        let fetched = Task.detached { [asked] in
            try request.fetch(asked, deadline: ProcessInfo.processInfo.systemUptime + 20, canRetry: false,
                              session: session, router: NativeMediaRangeRouter())
        }
        // Once it has begun it has its task, the one a stop cancels.
        while request.course.began == 0 { try await Task.sleep(for: .milliseconds(1)) }
        request.urlSession(session, dataTask: task, didReceive: response) { #expect($0 == .allow) }
        request.urlSession(session, dataTask: task, didReceive: Data(body.prefix(100_000)))
        request.settleForWhatArrived()
        request.urlSession(session, dataTask: task, didReceive: Data(body[100_000..<290_000]))
        if ending == .readerCancelled { request.cancel() }
        request.urlSession(session, task: task, didCompleteWithError:
                            URLError(ending == .brokenConnection ? .networkConnectionLost : .cancelled))
        switch ending {
        case .ourStop:
            let result = try await fetched.value
            #expect(result.cut)
            #expect(result.bytes == Self.long.prefix(290_000))
        case .brokenConnection:
            await #expect(throws: Reader.Failure.transport) { _ = try await fetched.value }
        case .readerCancelled:
            await #expect(throws: Reader.Failure.cancelled) { _ = try await fetched.value }
        }
    }

    @Test func aStopStillEndsTheReader() async throws {
        let parts = Parts(film: Self.long, holdRequest: 2, after: 50_000)
        let reader = try parts.reader(opening: Self.small, chunk: Self.large)
        try await worker { () throws -> Void in
            _ = try Self.read(reader, Self.small)
            DispatchQueue.global().async { parts.waitUntilHeld(); reader.cancel(); reader.abandonReadAhead() }
            #expect(throws: Reader.Failure.cancelled) { try Self.read(reader, 1) }
        }
    }

    /// Previews, captions and Apple's player ask for the same pieces as ever.
    @Test func aReaderWithoutOpeningPiecesIsNotCutShort() async throws {
        let parts = Parts(film: Self.long, holdRequest: 1, after: 50_000)
        let reader = try parts.reader(opening: nil, chunk: Self.large)
        try await worker { () throws -> Void in
            DispatchQueue.global().async {
                parts.waitUntilHeld(); reader.abandonReadAhead(); parts.sendMore(Self.large)
            }
            #expect(try Self.read(reader, Self.large) == Self.long.prefix(Self.large))
        }
        #expect(parts.asked == ["0-1599999"])
    }

    /// The way the player opens a film. The bytes aren't one, so it reads no further.
    @Test func thePlayerOpensAFilmWithASmallPiece() async throws {
        let server = try NativeMediaMultiFixtureServer(resources: ["/film.avi": Data(count: 5_000_000)])
        defer { server.stop() }
        let stream = Fixtures.stream(url: try server.start().appendingPathComponent("film.avi").absoluteString, fileName: "film.avi")
            .markingTrustedConfiguredServerURL()
        try await worker { _ = try? NativeEngineSource.open(stream) }
        #expect(server.timedRanges.first?.range.hasSuffix("bytes=0-262143") == true, "\(server.timedRanges)")
    }

    // MARK: -

    private final class Ranges: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var values: [String] { lock.withLock { all } }
        func add(_ request: URLRequest) {
            let range = request.value(forHTTPHeaderField: "Range")?.replacingOccurrences(of: "bytes=", with: "") ?? "none"
            lock.withLock { all.append(range) }
        }
    }

    private func reader(opening: Int?, chunk: Int, _ asked: Ranges, times: (answer: Double, body: Double) = (0, 0.1),
                        answer: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) throws -> Reader {
        let session = URLProtocolHarness.makeSession { request in asked.add(request); return try answer(request) }
        defer { session.invalidateAndCancel() }
        let reader = try Reader(stream: Fixtures.stream(url: "https://93.184.216.34/media", fileName: "movie.mkv"), chunkBytes: chunk,
                                openingPieceBytes: opening, configuration: session.configuration, representationPin: .init())
        reader.pieceTimes = { times }
        return reader
    }

    fileprivate static func answer(_ request: URLRequest, film: Data = film, status: Int = 206,
                                   tag: String = "\"film\"") throws -> (HTTPURLResponse, Data) {
        let bounds = try #require(request.value(forHTTPHeaderField: "Range")).dropFirst(6).split(separator: "-").compactMap { Int($0) }
        let end = min(bounds[1], film.count - 1)
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Range": "bytes \(bounds[0])-\(end)/\(film.count)", "ETag": tag,
                           "Content-Type": "video/x-matroska"]))
        return (response, film.subdata(in: bounds[0]..<(end + 1)))
    }

    /// Reads on until `count` bytes or the end, as the demuxer does.
    private static func read(_ reader: Reader, _ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count), filled = 0
        while filled < count {
            let amount = try bytes.withUnsafeMutableBufferPointer { try reader.read(into: $0.baseAddress! + filled, count: count - filled) }
            if amount == 0 { break }
            filled += amount
        }
        return Data(bytes.prefix(filled))
    }

    private func worker<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try body() }.value
    }
}

/// A server whose answer to one request stops part of the way.
private final class Parts: @unchecked Sendable {
    let film: Data
    /// Its own, so that a late request of the test before never counts here.
    let path = "/media-\(UUID().uuidString)"
    private let holdRequest: Int?, breakRequest: Int?, after: Int
    private let lock = NSLock()
    private var ranges: [String] = [], running = 0, most = 0
    private var held: (answer: PartsProtocol, rest: Data)?
    private let holding = DispatchSemaphore(value: 0)

    var asked: [String] { lock.withLock { ranges } }
    var mostAtOnce: Int { lock.withLock { most } }

    init(film: Data, holdRequest: Int? = nil, breakRequest: Int? = nil, after: Int) {
        self.film = film; self.holdRequest = holdRequest; self.breakRequest = breakRequest; self.after = after
    }

    func reader(opening: Int?, chunk: Int) throws -> NativeMediaHTTPRangeReader {
        PartsProtocol.server = self
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PartsProtocol.self]
        let reader = try NativeMediaHTTPRangeReader(stream: Fixtures.stream(url: "https://93.184.216.34\(path)", fileName: "movie.mkv"),
                                              chunkBytes: chunk, openingPieceBytes: opening, timeout: 20,
                                              configuration: configuration, representationPin: .init())
        reader.pieceTimes = { (0, 0.1) }
        return reader
    }

    func waitUntilHeld() { _ = holding.wait(timeout: .now() + 15) }

    func sendMore(_ count: Int) {
        guard let (answer, rest) = lock.withLock({ defer { held = nil }; return held }) else { return }
        answer.send(rest.prefix(count))
        if count >= rest.count { answer.finish() }
    }

    fileprivate func begin(_ answer: PartsProtocol) {
        let number = lock.withLock {
            ranges.append((answer.request.value(forHTTPHeaderField: "Range") ?? "").replacingOccurrences(of: "bytes=", with: ""))
            running += 1; most = max(most, running)
            return ranges.count
        }
        guard let (response, body) = try? NativeOpeningPieceTests.answer(answer.request, film: film) else { return }
        answer.open(response)
        if number == holdRequest {
            if after > 0 { answer.send(body.prefix(after)) }
            lock.withLock { held = (answer, Data(body.dropFirst(after))) }
            holding.signal()
        } else if number == breakRequest {
            answer.send(body.prefix(after)); answer.breakOff()
        } else {
            answer.send(body); answer.finish()
        }
    }

    fileprivate func ended() { lock.withLock { running -= 1 } }
}

private final class PartsProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var server: Parts?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var mine: Parts? { Self.server?.path == request.url?.path ? Self.server : nil }
    override func startLoading() { mine?.begin(self) }
    override func stopLoading() { mine?.ended() }
    func open(_ response: URLResponse) { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
    func send(_ bytes: Data) { client?.urlProtocol(self, didLoad: Data(bytes)) }
    func finish() { client?.urlProtocolDidFinishLoading(self) }
    func breakOff() { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)) }
}
