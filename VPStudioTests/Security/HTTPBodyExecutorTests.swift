import Foundation
import Testing
import os
@testable import VPStudio

private final class HTTPDrainEvents: @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [HTTPBodyDrainDiagnostics.Event]())
    func record(_ event: HTTPBodyDrainDiagnostics.Event) { storage.withLock { $0.append(event) } }
    var values: [HTTPBodyDrainDiagnostics.Event] { storage.withLock { $0 } }
}

private func isHTTPTestCallerOnMainThread() -> Bool { Thread.isMainThread }

private final class PendingHTTPBodyProtocol: URLProtocol, @unchecked Sendable {
    struct State { var delivered = false; var stopped = false }
    static let states = OSAllocatedUnfairLock(initialState: [String: State]())

    override class func canInit(with request: URLRequest) -> Bool {
        states.withLock { $0[request.url?.lastPathComponent ?? ""] != nil }
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
            headerFields: ["Content-Length": "65536"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 0x61, count: 32 * 1_024))
        Self.states.withLock { if $0[url.lastPathComponent] != nil { $0[url.lastPathComponent]?.delivered = true } }
        // Leave the second half pending until the real URLSession task is cancelled.
    }
    override func stopLoading() {
        let key = request.url?.lastPathComponent ?? ""
        Self.states.withLock { if $0[key] != nil { $0[key]?.stopped = true } }
    }
}

@Suite("HTTP response body executor") @MainActor
struct HTTPBodyExecutorTests {
    @Test(arguments: [false, true])
    func bufferingFromTheUIActorRunsOffItsThread(useURLOverload: Bool) async throws {
        let payload = Data(repeating: 0x41, count: 256 * 1_024)
        let url = URL(string: "https://93.184.216.34/executor-body")!
        let session = URLProtocolHarness.makeSession { _ in
            (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, payload)
        }
        defer { session.invalidateAndCancel() }
        let events = HTTPDrainEvents()
        let (data, _) = try await HTTPBodyDrainDiagnostics.$observer.withValue({ events.record($0) }) {
            #expect(isHTTPTestCallerOnMainThread())
            if useURLOverload {
                return try await BoundedHTTPResponseLoader.data(from: url, session: session,
                    redirectPolicy: .sameOrigin, maximumBytes: payload.count)
            }
            return try await BoundedHTTPResponseLoader.data(for: URLRequest(url: url), session: session,
                redirectPolicy: .sameOrigin, maximumBytes: payload.count)
        }
        #expect(data == payload)
        let event = try #require(events.values.first)
        #expect(events.values.count == 1 && event.receivedBytes == payload.count)
        #expect(!event.startedOnMainThread && !event.finishedOnMainThread)
        print("HTTP_BODY_EXECUTOR bytes=\(event.receivedBytes) startMain=\(event.startedOnMainThread) endMain=\(event.finishedOnMainThread) wallMs=\(event.elapsedMilliseconds)")
    }

    @Test func anUnknownLengthResponseStillStopsAtTheFirstExcessByte() async throws {
        let url = URL(string: "https://93.184.216.34/unknown-length")!
        let session = URLProtocolHarness.makeSession { _ in
            (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(repeating: 1, count: 1_024))
        }
        defer { session.invalidateAndCancel() }
        let events = HTTPDrainEvents()
        do {
            _ = try await HTTPBodyDrainDiagnostics.$observer.withValue({ events.record($0) }) {
                try await BoundedHTTPResponseLoader.data(from: url, session: session, maximumBytes: 64)
            }
            Issue.record("An oversized body was accepted")
        } catch {
            #expect(error as? BoundedHTTPResponseError == .responseTooLarge(limitBytes: 64, receivedBytes: 65))
        }
        let event = try #require(events.values.first)
        #expect(event.receivedBytes == 65)
        #expect(!event.startedOnMainThread && !event.finishedOnMainThread)
    }

    @Test func aLineStreamCannotResetTheTotalBudgetAfterEachFrame() async throws {
        let url = URL(string: "https://93.184.216.34/framed-budget")!
        let session = URLProtocolHarness.makeSession { _ in
            (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "application/x-ndjson"])!, Data("{}\n{}\n".utf8))
        }
        defer { session.invalidateAndCancel() }
        let lengths = OSAllocatedUnfairLock(initialState: [Int]())
        await #expect(throws: BoundedHTTPResponseError.responseTooLarge(limitBytes: 5, receivedBytes: 6)) {
            try await BoundedHTTPResponseLoader.data(for: URLRequest(url: url), session: session, maximumBytes: 5) { frame in
                lengths.withLock { $0.append(frame.count) }
            }
        }
        #expect(lengths.withLock { $0 } == [2])
    }

    @Test(arguments: [0, 257])
    func emptyAndExactBudgetBodiesAreUnchanged(size: Int) async throws {
        let payload = Data(repeating: 0x53, count: size)
        let url = URL(string: "https://93.184.216.34/exact-budget")!
        let session = URLProtocolHarness.makeSession { _ in
            (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Length": "\(payload.count)"])!, payload)
        }
        defer { session.invalidateAndCancel() }
        let (data, _) = try await BoundedHTTPResponseLoader.data(from: url, session: session, maximumBytes: size)
        #expect(data == payload)
    }

    @Test func aDeclaredOversizeBodyIsRejectedBeforeBufferAllocation() async throws {
        let url = URL(string: "https://93.184.216.34/declared-budget")!
        let session = URLProtocolHarness.makeSession { _ in
            (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Length": "1024"])!, Data())
        }
        defer { session.invalidateAndCancel() }
        let events = HTTPDrainEvents()
        do {
            _ = try await HTTPBodyDrainDiagnostics.$observer.withValue({ events.record($0) }) {
                try await BoundedHTTPResponseLoader.data(from: url, session: session, maximumBytes: 64)
            }
            Issue.record("A declared oversized body was accepted")
        } catch {
            #expect(error as? BoundedHTTPResponseError == .declaredResponseTooLarge(limitBytes: 64, declaredBytes: 1_024))
        }
        #expect(events.values.isEmpty)
    }

    @Test func cancellingAPendingReadStopsItsTransportAndNeverReturnsPartialData() async throws {
        let key = UUID().uuidString
        let url = URL(string: "https://93.184.216.34/\(key)")!
        PendingHTTPBodyProtocol.states.withLock { $0[key] = .init() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingHTTPBodyProtocol.self]
        let session = URLSession(configuration: config)
        defer {
            session.invalidateAndCancel()
            PendingHTTPBodyProtocol.states.withLock { $0[key] = nil }
        }
        let events = HTTPDrainEvents()
        let task = Task {
            try await HTTPBodyDrainDiagnostics.$observer.withValue({ events.record($0) }) {
                try await BoundedHTTPResponseLoader.data(from: url, session: session, maximumBytes: 65_536)
            }
        }
        for _ in 0..<200 {
            if PendingHTTPBodyProtocol.states.withLock({ $0[key]?.delivered == true }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(PendingHTTPBodyProtocol.states.withLock { $0[key]?.delivered == true })
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("A cancelled response returned partial data")
        } catch {
            #expect(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        for _ in 0..<200 {
            if PendingHTTPBodyProtocol.states.withLock({ $0[key]?.stopped == true }) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(PendingHTTPBodyProtocol.states.withLock { $0[key]?.stopped == true })
        #expect(events.values.allSatisfy { !$0.startedOnMainThread && !$0.finishedOnMainThread && $0.receivedBytes <= 32 * 1_024 })
    }
}
